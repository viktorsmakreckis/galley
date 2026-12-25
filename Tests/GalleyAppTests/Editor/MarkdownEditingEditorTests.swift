import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
final class MarkdownEditingEditorTests: XCTestCase {
    private enum Action: CustomStringConvertible {
        case key(EditorHarness.Key)
        case command(CommandId)

        @MainActor
        func run(in editor: EditorHarness) {
            switch self {
            case .key(let key):
                editor.press(key)
            case .command(let command):
                editor.run(command)
            }
        }

        var description: String {
            switch self {
            case .key(let key):
                "\(key)"
            case .command(let command):
                command.rawValue
            }
        }
    }

    private static let edits: [(action: Action, before: String, after: String)] = [
        (.key(.enter), "- one¦\n", "- one\n- ¦\n"),
        (.key(.enter), "9. one ¦two\n", "9. one \n10. ¦two\n"),
        (.key(.enter), "- [x] one¦", "- [x] one\n- [ ] ¦"),
        (.key(.enter), "> one\n> ¦\n", "> one\n\n¦\n"),
        (.key(.enter), "- one\n- ¦", "- one\n\n¦"),
        (.key(.enter), "- one ‹two› 👩‍👩‍👧\n", "- one \n- ¦👩‍👩‍👧\n"),
        (.key(.enter), "1. one¦\n   1. two\n2. three\n", "1. one\n   1. ¦\n   2. two\n2. three\n"),
        (.key(.enter), "9. one¦\n10. two\n\n    text\n", "9. one\n10. ¦\n11. two\n\n    text\n"),
        (.key(.enter), "- one\n  - two\n  - ¦\n  - three\n", "- one\n  - two¦\n  - three\n"),
        (.key(.enter), "- one\n  - ¦\n", "- one\n- ¦\n"),
        (.key(.enter), "- **one¦**\n", "- **one**\n- ¦\n"),
        (.key(.enter), "- a\n  ```\n    one¦\n  ```\n", "- a\n  ```\n    one\n    ¦\n  ```\n"),
        (.key(.tab), "- one\n- tw¦o\n", "- one\n  - tw¦o\n"),
        (.key(.tab), "- one\n- t‹wo\n- thr›ee\n", "- one\n  - t‹wo\n  - thr›ee\n"),
        (.key(.backtab), "- one\n  - t‹wo\n  - thr›ee\n", "- one\n- t‹wo\n- thr›ee\n"),
        (.command(.toggleBold), "a ¦\n", "a **¦**\n"),
        (.command(.toggleBold), "a ‹word› b\n", "a **‹word›** b\n"),
        (.command(.toggleBold), "a **‹word›**\n", "a ‹word›\n"),
        (.command(.toggleItalic), "a ‹né 👍› b\n", "a *‹né 👍›* b\n"),
        (.command(.toggleStrikethrough), "a ‹word› b\n", "a ~~‹word›~~ b\n"),
        (.command(.toggleInlineCode), "a ‹word› b\n", "a `‹word›` b\n"),
        (.command(.insertLink), "a ‹word› b\n", "a [word](¦) b\n"),
        (.command(.toggleTaskCheckbox), "- [ ] on¦e\n", "- [x] on¦e\n"),
        (.command(.toggleTaskCheckbox), "on¦e\n", "- [ ] on¦e\n")
    ]

    private func makeEditor(_ marked: String) -> EditorHarness {
        let editor = openEditor("")
        let pasteboard = NSPasteboard.withUniqueName()
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        editor.textView.pasteboard = pasteboard
        editor.marked = marked
        return editor
    }

    func testEachActionIsOneUndoStepThatRestoresTheSelection() {
        for (action, before, after) in Self.edits {
            let editor = makeEditor(before)
            let undoManager = editor.textView.undoManager!
            action.run(in: editor)
            XCTAssertEqual(editor.marked, after, "\(action)")
            XCTAssertEqual(editor.controller.documentState.engine.buffer.fullString(), editor.text, "\(action)")

            for _ in 0..<2 {
                editor.select(NSRange(location: 0, length: 0))
                editor.undo()
                XCTAssertEqual(editor.marked, before, "undo \(action)")
                XCTAssertFalse(undoManager.canUndo, "\(action) is one step")
                editor.select(NSRange(location: 0, length: 0))
                editor.redo()
                XCTAssertEqual(editor.marked, after, "redo \(action)")
                XCTAssertFalse(undoManager.canRedo, "\(action)")
            }
            XCTAssertEqual(editor.textView.willSwitchToNSLayoutManagerCount, 0)
            XCTAssertTrue(editor.textView.hasEmptyRenderingAttributes())
        }
    }

    func testTabMovesSeveralLinesOfCodeInOneUndoStep() {
        let start = "- a\n  ```\n  ‹if x {\n  \ty\n\n  }›\n  ```\n- b\n"
        let indented = "- a\n  ```\n  \t‹if x {\n  \t\ty\n\n  \t}›\n  ```\n- b\n"
        let editor = makeEditor(start)
        for (key, before, after) in [(EditorHarness.Key.tab, start, indented), (.backtab, indented, start)] {
            editor.press(key)
            XCTAssertEqual(editor.marked, after, "\(key)")
            editor.select(NSRange(location: 0, length: 0))
            editor.undo()
            XCTAssertEqual(editor.marked, before, "undo \(key)")
            editor.redo()
            XCTAssertEqual(editor.marked, after, "redo \(key)")
        }
    }

    func testTypingAroundAnActionStaysOutOfItsUndoStep() {
        for (action, start, _) in Self.edits {
            let editor = makeEditor(start)
            var states = [editor.marked]
            editor.type("a")
            editor.type("b")
            states.append(editor.marked)
            action.run(in: editor)
            states.append(editor.marked)
            editor.type("c")
            editor.type("d")
            states.append(editor.marked)

            XCTAssertEqual(Set(states).count, 4, "\(action)")
            // Cmd+B at the end of bold text only moves the caret, so there is nothing to undo.
            let texts = states.map(Self.text).reduce(into: [String]()) { texts, text in
                if texts.last != text {
                    texts.append(text)
                }
            }
            for text in texts.dropLast().reversed() {
                editor.undo()
                XCTAssertEqual(editor.text, text, "\(action)")
            }
            XCTAssertFalse(editor.textView.undoManager!.canUndo, "\(action)")
            for text in texts.dropFirst() {
                editor.redo()
                XCTAssertEqual(editor.text, text, "\(action)")
            }
        }
    }

    private static let pastes: [(asIs: Bool, text: String, before: String, after: String)] = [
        (false, "x\ny", "- on‹e›\n- two\n", "- onx\n  y¦\n- two\n"),
        (false, "- x\n- y", "- one\n- ¦\n", "- one\n- x\n- y¦\n"),
        (false, "| A |\r|---|\r| 1 |\r", "one\n\n¦\n", "one\n\n| A |\n|---|\n| 1 |\n¦\n"),
        (false, "if x\r\n\ty\r\nfi", "1. a\n   ```\n   ¦\n   ```\n2. b\n", "1. a\n   ```\n   if x\n   \ty\n   fi¦\n   ```\n2. b\n"),
        (true, "x\r\ny", "- on‹e›\n- two\n", "- onx\ny¦\n- two\n")
    ]

    private func paste(_ text: String, asIs: Bool, in editor: EditorHarness) {
        editor.textView.pasteboard.clearContents()
        editor.textView.pasteboard.setString(text, forType: .string)
        editor.textView.doCommand(by: asIs ? #selector(GalleyTextView.pasteAsIs(_:)) : #selector(NSText.paste(_:)))
        editor.finishEvent()
        editor.layout()
    }

    func testAPasteIsOneUndoStepOfItsOwn() {
        for (asIs, text, before, after) in Self.pastes {
            let editor = makeEditor(before)
            let undoManager = editor.textView.undoManager!
            paste(text, asIs: asIs, in: editor)
            XCTAssertEqual(editor.marked, after)
            XCTAssertEqual(editor.controller.documentState.engine.buffer.fullString(), editor.text)
            XCTAssertEqual(undoManager.undoActionName, asIs ? "Paste as Is" : "Paste")
            editor.select(NSRange(location: 0, length: 0))
            editor.undo()
            XCTAssertEqual(editor.marked, before)
            XCTAssertFalse(undoManager.canUndo)
            editor.redo()
            XCTAssertEqual(editor.marked, after)

            editor.marked = before
            editor.type("a")
            let typed = editor.text
            paste(text, asIs: asIs, in: editor)
            let pasted = editor.text
            editor.type("b")
            editor.undo()
            XCTAssertEqual(editor.text, pasted)
            editor.undo()
            XCTAssertEqual(editor.text, typed)
            XCTAssertTrue(editor.textView.hasEmptyRenderingAttributes())
            XCTAssertEqual(editor.textView.willSwitchToNSLayoutManagerCount, 0)
        }
    }

    func testAClipboardWithoutTextLeavesTheSelection() throws {
        let png = try XCTUnwrap(Self.image.representation(using: .png, properties: [:]))
        let contents: [[NSPasteboard.PasteboardType: Data]] = [
            [:],
            [.string: Data()],
            [.png: png],
            // What a browser copies for an image.
            [.html: Data("<img src=\"data:,\">".utf8), .png: png]
        ]
        for content in contents {
            for command in [#selector(NSText.paste(_:)), #selector(GalleyTextView.pasteAsIs(_:))] {
                let editor = makeEditor("a ‹word› b\n")
                write(content, to: editor.textView.pasteboard)
                editor.textView.doCommand(by: command)
                editor.finishEvent()
                XCTAssertEqual(editor.marked, "a ‹word› b\n", "\(content.keys)")
                XCTAssertFalse(editor.textView.undoManager!.canUndo, "\(content.keys)")
            }
        }
    }

    func testAPasteReplacesEveryPartOfAColumn() {
        for asIs in [false, true] {
            let before = "gull one\ntern two\n"
            let editor = makeEditor("¦" + before)
            editor.textView.setSelectedRanges(
                [NSRange(location: 0, length: 4), NSRange(location: 9, length: 4)].map { NSValue(range: $0) },
                affinity: .downstream,
                stillSelecting: false
            )
            XCTAssertEqual(editor.textView.selectedRanges.count, 2)
            paste("boat", asIs: asIs, in: editor)
            XCTAssertEqual(editor.text, "boat one\n two\n")
            XCTAssertEqual(editor.controller.documentState.engine.buffer.fullString(), editor.text)
            XCTAssertEqual(editor.textView.undoManager?.undoActionName, asIs ? "Paste as Is" : "Paste")
            editor.undo()
            XCTAssertEqual(editor.text, before)
        }
    }

    func testTextWithoutAPlainVersionIsStillPasted() {
        let contents: [(NSPasteboard.PasteboardType, String, String)] = [
            (.rtf, "{\\rtf1 one\\par two}", "- one\n  two¦\n"),
            (.URL, "https://example.com/a", "- https://example.com/a¦\n"),
            (.fileURL, "file:///tmp/a%20b.png", "- /tmp/a b.png¦\n")
        ]
        for (type, content, after) in contents {
            let editor = makeEditor("- ¦\n")
            write([type: Data(content.utf8)], to: editor.textView.pasteboard)
            editor.textView.paste(nil)
            editor.finishEvent()
            XCTAssertEqual(editor.marked, after)
        }
    }

    func testNothingIsPastedOrDroppedDuringComposition() {
        let editor = makeEditor("- one ¦\n\n- two\n")
        write([.string: Data("x\ny".utf8)], to: editor.textView.pasteboard)
        editor.compose("かん")
        let text = editor.text
        editor.textView.paste(nil)
        editor.textView.pasteAsIs(nil)
        XCTAssertFalse(drop(on: "two", in: editor))
        XCTAssertEqual(editor.text, text)
        XCTAssertTrue(editor.textView.hasMarkedText())
    }

    func testADropStaysInTheContainerInOneUndoStep() {
        let editor = makeEditor("- one¦\n- two\n")
        editor.type("s")
        write([.string: Data("x\r\ny".utf8)], to: editor.textView.pasteboard)
        let listener = ChangeListener(undoManager: editor.textView.undoManager)
        let delegate = editor.textView.delegate
        editor.textView.delegate = listener
        XCTAssertTrue(drop(on: "two", in: editor))
        editor.textView.delegate = delegate
        editor.finishEvent()

        let dropped = editor.marked
        XCTAssertTrue(dropped.contains("‹x\n  y›"), dropped)
        XCTAssertEqual(dropped.replacingOccurrences(of: "‹x\n  y›", with: ""), "- ones\n- two\n")
        XCTAssertEqual(editor.controller.documentState.engine.buffer.fullString(), editor.text)
        // A move of text inside the document deletes the wrong characters without this.
        XCTAssertEqual(listener.replacements, ["x\n  y"])

        editor.undo()
        XCTAssertEqual(editor.text, "- ones\n- two\n")
        editor.undo()
        XCTAssertEqual(editor.text, "- one\n- two\n")
        XCTAssertFalse(editor.textView.undoManager!.canUndo)
    }

    func testADropInAFinishedTableRowLandsUnderThePointer() {
        let editor = makeEditor("¦Intro\n\n| A | B |\n| --- | --- |\n| alpha | bravo |\n| charlie | delta |\n\nEnd\n")
        write([.string: Data("new ".utf8)], to: editor.textView.pasteboard)
        let row = editor.fragment(of: "| alpha")
        XCTAssertTrue(row.isRenderedTableRow)
        let word = editor.range("bravo")
        let box = row.boxes(ofText: word.location..<NSMaxRange(word), at: row.layoutFragmentFrame.origin)[0]
        let origin = editor.textView.textContainerOrigin
        XCTAssertTrue(drop(at: NSPoint(x: box.minX + 0.5 + origin.x, y: box.midY + origin.y), in: editor))
        XCTAssertTrue(editor.text.contains("| alpha | new bravo |\n| charlie"), editor.text)
    }

    func testADroppedFileIsItsPath() {
        let editor = makeEditor("¦- one\n- two\n")
        write([.fileURL: Data("file:///tmp/a%20b.md".utf8)], to: editor.textView.pasteboard)
        XCTAssertTrue(drop(on: "two", in: editor))
        XCTAssertTrue(editor.text.contains("/tmp/a b.md"), editor.text)
    }

    private static let image = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: 1,
        pixelsHigh: 1,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    private func write(_ content: [NSPasteboard.PasteboardType: Data], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !content.isEmpty else {
            return
        }
        let item = NSPasteboardItem()
        for (type, data) in content {
            item.setData(data, forType: type)
        }
        pasteboard.writeObjects([item])
    }

    /// Drops what is on the editor's own pasteboard. A real drag would wait for a mouse button.
    private func drop(on needle: String, in editor: EditorHarness) -> Bool {
        drop(at: editor.center(of: needle), in: editor)
    }

    private func drop(at point: NSPoint, in editor: EditorHarness) -> Bool {
        let view = editor.textView
        let drag = Drag(
            draggingPasteboard: view.pasteboard,
            draggingDestinationWindow: editor.window,
            draggingLocation: view.convert(point, to: nil)
        )
        guard !view.draggingEntered(drag).isEmpty, view.prepareForDragOperation(drag), view.performDragOperation(drag) else {
            view.draggingExited(drag)
            return false
        }
        view.concludeDragOperation(drag)
        return true
    }

    func testPressingTheShortcutAgainEndsTheStyle() {
        let steps: [(steps: [Any], expected: String)] = [
            ([CommandId.toggleBold, "solid", CommandId.toggleBold, " plan"], "**solid** plan¦"),
            ([CommandId.toggleItalic, "solid", CommandId.toggleItalic, " plan"], "*solid* plan¦"),
            ([CommandId.toggleStrikethrough, "solid", CommandId.toggleStrikethrough, " plan"], "~~solid~~ plan¦"),
            ([CommandId.toggleInlineCode, "solid", CommandId.toggleInlineCode, " plan"], "`solid` plan¦"),
            ([CommandId.toggleBold, "solid ", CommandId.toggleBold, "plan"], "**solid** plan¦"),
            ([CommandId.toggleBold, "so", CommandId.toggleBold, CommandId.toggleBold, "lid", CommandId.toggleBold, " plan"], "**solid** plan¦"),
            ([CommandId.toggleBold, CommandId.toggleItalic, "a", CommandId.toggleItalic, " b", CommandId.toggleBold, " c"], "***a* b** c¦"),
            ([CommandId.toggleBold, CommandId.toggleItalic, "a", CommandId.toggleBold, " b", CommandId.toggleItalic, " c"], "***a** b* c¦"),
            ([CommandId.toggleBold, "a ", CommandId.toggleItalic, "b ", CommandId.toggleItalic, "c", CommandId.toggleBold, " d"], "**a *b* c** d¦"),
            ([CommandId.toggleBold, "solid ", CommandId.toggleItalic, "plan"], "**solid *plan¦***"),
            ([CommandId.toggleStrikethrough, "solid ", CommandId.toggleItalic, "plan"], "~~solid *plan¦*~~")
        ]
        let editor = makeEditor("¦")
        for (before, after) in [("", "\n\nNext\n"), ("We need a ", ""), ("We need a ", "."), ("(", ")"), ("We need a ", " now\n"), ("- ", "")] {
            for (steps, expected) in steps {
                editor.marked = "\(before)¦\(after)"
                for step in steps {
                    if let command = step as? CommandId {
                        editor.run(command)
                    } else {
                        editor.type(step as! String)
                    }
                }
                XCTAssertEqual(editor.marked, before + expected + after)
            }
        }
    }

    func testReturnEndsAStyleThatWasJustTyped() {
        for (command, mark) in [(CommandId.toggleBold, "**"), (.toggleItalic, "*"), (.toggleStrikethrough, "~~"), (.toggleInlineCode, "`")] {
            let editor = makeEditor("- ¦\n")
            editor.run(command)
            editor.type("one")
            editor.press(.enter)
            XCTAssertEqual(rememberedStyles(in: editor), [])
            editor.type("two")
            XCTAssertEqual(editor.marked, "- \(mark)one\(mark)\n- two¦\n")
        }
    }

    func testAStyleEndsWhateverItsTextLooksLike() {
        let cases: [(start: String, command: CommandId, text: String, rest: String, expected: String)] = [
            ("请点击¦", .toggleBold, "“确定”", "按钮。", "请点击**“确定”**按钮。¦"),
            ("report¦", .toggleBold, ".md", " file", "report**.md** file¦"),
            ("item¦ left", .toggleItalic, "(s)", ",", "item*(s)*,¦ left"),
            ("¦**Name**: x", .toggleBold, "Full", " ", "**Full** ¦**Name**: x"),
            ("from $5 ¦ to $7", .toggleInlineCode, "a", ",", "from $5 `a`,¦ to $7"),
            ("- ¦", .toggleStrikethrough, "-ish", "x", "- ~~-ish~~x¦")
        ]
        for (start, command, text, rest, expected) in cases {
            let editor = makeEditor(start)
            editor.run(command)
            text.forEach { editor.type(String($0)) }
            editor.run(command)
            rest.forEach { editor.type(String($0)) }
            XCTAssertEqual(editor.marked, expected)
        }

        let editor = makeEditor("请点击¦按钮")
        editor.run(.toggleBold)
        editor.compose("“que")
        editor.compose("“确")
        editor.type("“确定”")
        editor.run(.toggleBold)
        XCTAssertEqual(editor.marked, "请点击**“确定”**¦按钮")
    }

    /// The styles that are on must be in the text at all times.
    private func rememberedStyles(in editor: EditorHarness) -> [String] {
        let text = editor.text as NSString
        return editor.controller.documentState.openStyles.pairs.map { pair in
            text.substring(with: NSRange(pair.opening)) + "…" + text.substring(with: NSRange(pair.closing))
        }
    }

    /// Undo and redo may forget a style, but never keep one whose delimiters are gone.
    func testUndoAndRedoLeaveNoWrongStyleOn() {
        let editor = makeEditor("report¦ x")
        editor.run(.toggleBold)
        editor.type(".md")
        editor.run(.toggleItalic)
        editor.type("(s)")
        XCTAssertEqual(rememberedStyles(in: editor), ["**…**", "*…*"])
        let states = [
            ("report**.md*(s)*** x", [["**…**", "*…*"], ["**…**"], []]),
            ("report**.md**** x", [["**…**", "*…*"], ["**…**"], []]),
            ("report**.md** x", [["**…**"], []]),
            ("report**** x", [["**…**"], []]),
            ("report x", [[]])
        ]
        for _ in 0..<2 {
            for (text, remembered) in states.dropFirst() {
                editor.undo()
                XCTAssertEqual(editor.text, text)
                XCTAssertTrue(remembered.contains(rememberedStyles(in: editor)), "\(rememberedStyles(in: editor)) after undo to \(text)")
            }
            XCTAssertFalse(editor.textView.undoManager!.canUndo)
            for (text, remembered) in states.dropLast().reversed() {
                editor.redo()
                XCTAssertEqual(editor.text, text)
                XCTAssertTrue(remembered.contains(rememberedStyles(in: editor)), "\(rememberedStyles(in: editor)) after redo to \(text)")
            }
        }
    }

    func testAStyleIsForgottenOnceTheCaretOrTheDocumentIsElsewhere() {
        let editor = makeEditor("report¦ x")
        func start() {
            editor.marked = "report¦ x"
            editor.run(.toggleBold)
            editor.type(".md")
            XCTAssertEqual(rememberedStyles(in: editor), ["**…**"])
        }
        start()
        let caret = editor.textView.selectedRange()
        editor.select(NSRange(location: 0, length: 0))
        editor.select(caret)
        XCTAssertEqual(rememberedStyles(in: editor), [])

        start()
        editor.controller.loadDocument(text: editor.text, stabilize: true)
        XCTAssertEqual(rememberedStyles(in: editor), [])

        start()
        editor.press(.enter)
        XCTAssertEqual(rememberedStyles(in: editor), [])
    }

    func testAStyleStartsInsideExistingStyledTextBeforePunctuation() {
        let editor = makeEditor("This is **very important¦**.")
        editor.type(" ")
        editor.run(.toggleItalic)
        editor.type("now")
        XCTAssertEqual(editor.marked, "This is **very important *now¦***.")
    }

    func testEndingAStyleIsNotAnEdit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("galley-editing-\(UUID().uuidString).md")
        try Data("a **solid**\n".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let editor = makeEditor("¦")
        try editor.controller.loadFile(at: url)
        editor.controller.stopWatching()
        editor.select(NSRange(location: 9, length: 0))
        let undoManager = editor.textView.undoManager!
        for expected in ["a **solid**¦\n", "a **solid¦**\n", "a **solid**¦\n"] {
            editor.run(.toggleBold)
            XCTAssertEqual(editor.marked, expected)
            XCTAssertFalse(undoManager.canUndo)
            XCTAssertEqual(editor.controller.bufferSyncState?.isDirty, false)
        }

        editor.type(" plan")
        editor.undo()
        XCTAssertEqual(editor.text, "a **solid**\n")
        XCTAssertFalse(undoManager.canUndo)
        XCTAssertEqual(editor.controller.bufferSyncState?.isDirty, false)
    }

    func testTypingBeforeAndAfterTheEndOfAStyleAreSeparateUndoSteps() {
        let editor = makeEditor("a **¦**\n")
        editor.type("solid")
        editor.run(.toggleBold)
        editor.type(" plan")
        editor.undo()
        XCTAssertEqual(editor.text, "a **solid**\n")
        editor.undo()
        XCTAssertEqual(editor.text, "a ****\n")
    }

    func testDelimitersHideOnceTypingGoesOnAfterTheStyle() {
        let editor = makeEditor("a **solid¦**\n")
        let closing = NSRange(location: 9, length: 2)
        editor.run(.toggleBold)
        XCTAssertGreaterThan(editor.controller.concealedWidth(for: closing), 3)
        editor.type(" plan")
        XCTAssertLessThan(editor.controller.concealedWidth(for: closing), 1)
    }

    private static func text(_ marked: String) -> String {
        marked.filter { !"¦‹›".contains($0) }
    }

    func testKeysDuringCompositionOnlyCommitIt() {
        for key in [EditorHarness.Key.enter, .controlEnter, .tab, .backtab] {
            let editor = makeEditor("- one\n  - two\n  - three ¦\n")
            editor.compose("にほん")
            editor.press(key)
            XCTAssertEqual(editor.marked, "- one\n  - two\n  - three にほん¦\n", "\(key)")
            XCTAssertFalse(editor.textView.hasMarkedText(), "\(key)")

            editor.press(key)
            XCTAssertNotEqual(editor.marked, "- one\n  - two\n  - three にほん¦\n", "\(key) works again")
        }
    }

    func testKeysTellTheInputMethodThatTheCompositionIsOver() throws {
        final class InputContext: NSTextInputContext {
            nonisolated(unsafe) static var discards = 0
            override func discardMarkedText() {
                Self.discards += 1
                super.discardMarkedText()
            }
        }
        for key in [EditorHarness.Key.enter, .controlEnter, .tab, .backtab] {
            let editor = makeEditor("- one\n  - two ¦\n")
            object_setClass(try XCTUnwrap(editor.textView.inputContext), InputContext.self)
            InputContext.discards = 0
            editor.compose("にほん")
            XCTAssertEqual(InputContext.discards, 0, "\(key)")
            editor.press(key)
            XCTAssertEqual(InputContext.discards, 1, "\(key)")
        }
    }

    func testCommandsDuringCompositionDoNothing() {
        for command in Self.commands {
            let editor = makeEditor("- [ ] one ¦\n")
            editor.compose("にほん")
            editor.run(command)
            XCTAssertEqual(editor.marked, "- [ ] one にほん¦\n", "\(command)")
            XCTAssertTrue(editor.textView.hasMarkedText(), "\(command)")
            editor.textView.unmarkText()
            editor.run(command)
            XCTAssertNotEqual(editor.marked, "- [ ] one にほん¦\n", "\(command) works again")
        }
    }

    private static let commands: [CommandId] = [
        .toggleBold, .toggleItalic, .toggleStrikethrough, .toggleInlineCode, .insertLink, .toggleTaskCheckbox
    ]

    func testKeysKeepTheirNormalMeaningOutsideLists() {
        for (key, before, after) in [
            (EditorHarness.Key.enter, "one¦", "one\n¦"),
            (.enter, "¦", "\n¦"),
            (.enter, "```\n- a¦\n```\n", "```\n- a\n¦\n```\n"),
            (.enter, "---\ntags:\n- a¦\n---\n", "---\ntags:\n- a\n¦\n---\n"),
            (.controlEnter, "one¦", "one\n¦"),
            (.controlEnter, "- one¦\n- two\n", "- one\n¦\n- two\n"),
            (.controlEnter, "- ‹one›\n", "- \n¦\n"),
            (.tab, "one¦", "one\t¦"),
            (.tab, "¦", "\t¦"),
            (.tab, "‹one›\ntwo", "\t¦\ntwo"),
            (.tab, "```\n- a¦\n```\n", "```\n- a\t¦\n```\n"),
            (.backtab, "  one¦", "  one¦")
        ] {
            let editor = makeEditor(before)
            editor.press(key)
            XCTAssertEqual(editor.marked, after, "\(key) in \(before.debugDescription)")
            XCTAssertTrue(editor.window.firstResponder === editor.textView, "\(key)")
        }
    }

    func testTabAndShiftTabDoNothingAtTheirLimit() {
        for (key, text) in [
            (EditorHarness.Key.tab, "- one\n    - tw¦o\n"),
            (.backtab, "- on¦e\n"),
            (.tab, "‹one\ntwo\n\nthree›\n"),
            (.tab, "| a | b |\n|---|---|\n| ‹c | d |\n| e› | f |\n"),
            (.tab, "one ‹two\n\n```\nco›de\n```\n"),
            (.backtab, "```\n‹one\ntwo›\n```\n")
        ] {
            let editor = makeEditor(text)
            editor.press(key)
            XCTAssertEqual(editor.marked, text, "\(key)")
            XCTAssertFalse(editor.textView.undoManager!.canUndo, "\(key)")
        }
    }

    func testCommandLDoesWhatAClickOnTheCheckboxDoes() throws {
        let source = [
            "- [ ] open **bold**", "- [x] done", "  - [X] nested upper", "    1. [ ] deep ordered",
            "1. [ ] ordered", "2) [x] paren", "> - [ ] quoted", "> 1. [x] quoted ordered", "* [ ] star 👩‍👩‍👧", "+ [ ] plus e\u{301}"
        ]
        let text = "Top\n\n" + source.joined(separator: "\n") + "\n"
        for line in source {
            let clicked = makeEditor("¦" + text)
            try clicked.click(XCTUnwrap(clicked.checkboxCenter(onLineOf: line)))
            XCTAssertNotEqual(clicked.text, text, line)

            let toggled = makeEditor("¦" + text)
            toggled.select(NSRange(location: NSMaxRange(toggled.range(line)), length: 0))
            toggled.run(.toggleTaskCheckbox)
            XCTAssertEqual(toggled.text, clicked.text, line)
        }
    }

    func testATaskRightBelowABlockIsATask() throws {
        let containers = [("", ""), ("", "> "), ("- a\n", "  "), ("1. a\n", "   "), ("> - a\n", ">   "), ("- a\n  - b\n", "    ")]
        let blocks = [
            ["```", "code", "```"], ["~~~", "code", "~~~"], ["```", "code", "```", ""],
            ["", "    code"], ["    code"], ["", "    code", ""],
            ["<div>x</div>", ""], ["<!-- x -->"]
        ]
        let editor = makeEditor("¦")
        var clicks = 0
        for (head, prefix) in containers {
            for block in blocks {
                for indent in ["", " "] {
                    let above = head + block.map { prefix + $0 + "\n" }.joined() + prefix + indent
                    let text = above + "- [ ] task\nlast\n"
                    editor.marked = "¦" + text
                    // Right below a fence in a quote or item the editor draws the plain `- [ ]`.
                    if let checkbox = editor.checkboxCenter(onLineOf: "task") {
                        clicks += 1
                        editor.click(checkbox)
                        XCTAssertEqual(editor.text, above + "- [x] task\nlast\n", "click")
                    }

                    editor.marked = above + "- [ ] task¦\nlast\n"
                    editor.run(.toggleTaskCheckbox)
                    XCTAssertEqual(editor.marked, above + "- [x] task¦\nlast\n")
                    editor.marked = above + "- [ ] task¦\nlast\n"
                    editor.press(.enter)
                    XCTAssertEqual(editor.marked, above + "- [ ] task\n\(prefix)\(indent)- [ ] ¦\nlast\n")
                    editor.marked = above + "- [ ] task¦\nlast\n"
                    editor.press(.tab)
                    XCTAssertFalse(editor.text.contains("\t"), text)
                }
            }
        }
        XCTAssertGreaterThan(clicks, 70)
    }

    func testInsertLinkReadsThePasteboardOnlyWhenItRuns() throws {
        final class Provider: NSObject, NSPasteboardItemDataProvider {
            nonisolated(unsafe) var reads = 0
            func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
                reads += 1
                item.setString("https://example.com/a", forType: type)
            }
        }
        let provider = Provider()
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [.string])
        let editor = makeEditor("a ‹word› b\n")
        editor.textView.pasteboard.clearContents()
        editor.textView.pasteboard.writeObjects([item])

        let built = MainMenuBuilder.build(registry: .default)
        let menuItem = try XCTUnwrap(built.menuItem(for: .insertLink))
        XCTAssertTrue(editor.textView.validateUserInterfaceItem(menuItem))
        editor.run(.toggleBold)
        editor.undo()
        XCTAssertEqual(provider.reads, 0)

        editor.run(.insertLink)
        XCTAssertEqual(provider.reads, 1)
        XCTAssertEqual(editor.marked, "a [word](https://example.com/a)¦ b\n")
    }

    func testShiftArrowExtendsFromTheNewSelection() {
        let editor = makeEditor("a ‹w›ord b\n")
        editor.textView.moveRightAndModifySelection(nil)
        editor.textView.moveRightAndModifySelection(nil)
        XCTAssertEqual(editor.marked, "a ‹wor›d b\n")
        editor.run(.toggleInlineCode)
        XCTAssertEqual(editor.marked, "a `‹wor›`d b\n")
        editor.textView.moveLeftAndModifySelection(nil)
        XCTAssertEqual(editor.marked, "a ‹`wor›`d b\n")
    }

    func testSavedFilesKeepTheirLineEndings() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-editing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for ending in LineEnding.allCases {
            let url = directory.appendingPathComponent("\(ending).md")
            func written(_ text: String) -> String {
                text.replacingOccurrences(of: "\n", with: ending.string)
            }
            let original = "- one\n\nplain\n"
            try Data(written(original).utf8).write(to: url)

            let editor = makeEditor("¦")
            try editor.controller.loadFile(at: url)
            editor.controller.stopWatching()
            editor.select(NSRange(location: NSMaxRange(editor.range("one")), length: 0))
            editor.press(.enter)
            editor.type("two")
            editor.press(.tab)
            editor.select(NSRange(location: NSMaxRange(editor.range("plain")), length: 0))
            editor.press(.enter)
            editor.type("next")
            editor.select(editor.range("next"))
            editor.run(.toggleBold)
            XCTAssertEqual(editor.controller.bufferSyncState?.isDirty, true)
            _ = try await editor.controller.saveDocument()
            XCTAssertEqual(
                try String(decoding: Data(contentsOf: url), as: UTF8.self),
                written("- one\n  - two\n\nplain\n**next**\n"),
                "\(ending)"
            )

            while editor.textView.undoManager!.canUndo {
                editor.undo()
            }
            XCTAssertEqual(editor.controller.bufferSyncState?.isDirty, true)
            _ = try await editor.controller.saveDocument()
            XCTAssertEqual(try String(decoding: Data(contentsOf: url), as: UTF8.self), written(original), "\(ending)")
        }
    }

    func testUndoingEveryEditMakesTheFileCleanAgain() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("galley-editing-\(UUID().uuidString).md")
        try Data("- one\n".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let editor = makeEditor("¦")
        try editor.controller.loadFile(at: url)
        editor.controller.stopWatching()
        editor.select(NSRange(location: 5, length: 0))
        for action in [Action.key(.enter), .key(.tab), .command(.toggleBold), .command(.toggleTaskCheckbox)] {
            action.run(in: editor)
            XCTAssertEqual(editor.controller.bufferSyncState?.isDirty, true, "\(action)")
        }
        for _ in 0..<4 {
            XCTAssertEqual(editor.controller.bufferSyncState?.isDirty, true)
            editor.undo()
        }
        XCTAssertEqual(editor.text, "- one\n")
        XCTAssertEqual(editor.controller.bufferSyncState?.isDirty, false)
    }

    private static let scrolledActions: [Action] = [.key(.enter), .key(.tab), .key(.backtab)] + commands.map(Action.command)

    private func makeLongList() -> EditorHarness {
        makeEditor("¦Top\n\n" + (0..<300).map { "- one \($0) some words\n  - and \($0)\n  - two \($0) and **bold** text\n" }.joined())
    }

    private func caretFrame(in editor: EditorHarness) -> CGRect {
        editor.frame(at: editor.textView.selectedRange().location)
    }

    /// AppKit rounds the distance it scrolls to whole device pixels, so a line can end up half a pixel short.
    private func assertCaretLineInView(_ editor: EditorHarness, _ message: String, line: UInt = #line) {
        let caret = editor.textView.selectedRange().location
        let isAtTheEnd = caret == editor.text.utf16.count
        let frame = editor.frame(at: isAtTheEnd ? caret - 1 : caret)
        let halfPixel = 0.5 / editor.window.backingScaleFactor
        XCTAssertGreaterThan(frame.height, 0, message, line: line)
        XCTAssertTrue(
            editor.textView.visibleRect.insetBy(dx: 0, dy: -halfPixel - 0.001).contains(frame),
            "\(message): \(frame) in \(editor.textView.visibleRect)",
            line: line
        )
    }

    func testActionsOnAVisibleLineDoNotScroll() {
        for action in Self.scrolledActions {
            let editor = makeLongList()
            editor.textView.scrollRangeToVisible(editor.range("two 150 "))
            editor.layout()
            editor.controller.scrollView.contentView.scroll(to: NSPoint(x: 0, y: editor.scrollY + 300))
            editor.layout()
            editor.select(NSRange(location: editor.range("two 150 ").location + 3, length: 0))
            let scrollY = editor.scrollY
            XCTAssertGreaterThan(scrollY, 1_000)
            let text = editor.text

            action.run(in: editor)
            XCTAssertNotEqual(editor.text, text, "\(action)")
            XCTAssertEqual(editor.scrollY, scrollY, accuracy: 0.01, "\(action)")
            XCTAssertTrue(editor.textView.visibleRect.contains(caretFrame(in: editor)), "\(action)")
            editor.undo()
            XCTAssertEqual(editor.scrollY, scrollY, accuracy: 0.01, "undo \(action)")
            editor.redo()
            XCTAssertEqual(editor.scrollY, scrollY, accuracy: 0.01, "redo \(action)")
        }
    }

    func testActionsAndUndoBringTheCaretBackIntoView() {
        for action in Self.scrolledActions {
            let editor = makeLongList()
            editor.select(NSRange(location: editor.range("two 150 ").location + 3, length: 0))
            func scrollAway() {
                editor.controller.scrollView.contentView.scroll(to: .zero)
                editor.layout()
                XCTAssertFalse(editor.textView.visibleRect.contains(caretFrame(in: editor)))
            }
            scrollAway()
            action.run(in: editor)
            XCTAssertTrue(editor.textView.visibleRect.contains(caretFrame(in: editor)), "\(action)")
            scrollAway()
            editor.undo()
            XCTAssertTrue(editor.textView.visibleRect.contains(caretFrame(in: editor)), "undo \(action)")
        }

        let editor = makeLongList()
        editor.select(NSRange(location: NSMaxRange(editor.range("two 150 and **bold")), length: 0))
        let text = editor.text
        editor.controller.scrollView.contentView.scroll(to: .zero)
        editor.layout()
        editor.run(.toggleBold)
        XCTAssertEqual(editor.text, text)
        XCTAssertTrue(editor.textView.visibleRect.contains(caretFrame(in: editor)), "ending a style")
    }

    func testEnterAtTheBottomScrollsJustEnough() {
        let editor = makeLongList()
        editor.select(editor.range("two 150 "))
        editor.textView.scrollRangeToVisible(editor.textView.selectedRange())
        editor.layout()
        editor.select(NSRange(location: NSMaxRange(editor.range("two 150 and **bold** text")), length: 0))
        for _ in 0..<5 {
            let before = editor.scrollY
            editor.type("x")
            editor.press(.enter)
            assertCaretLineInView(editor, "after Return")
            XCTAssertLessThan(editor.scrollY - before, caretFrame(in: editor).height * 2.5)
            XCTAssertGreaterThanOrEqual(editor.scrollY, before)
        }
    }

    func testEnterAtTheEndOfTheFileKeepsTheCaretInView() {
        // Each length puts the last line at another fraction of a pixel.
        for count in 100..<110 {
            let editor = makeEditor((0..<count).map { "- item \($0)\n" }.joined() + "- last¦")
            editor.textView.scrollRangeToVisible(editor.textView.selectedRange())
            editor.layout()
            for _ in 0..<5 {
                editor.press(.enter)
                assertCaretLineInView(editor, "after Return")
                editor.type("more")
                assertCaretLineInView(editor, "after typing")
            }
            XCTAssertTrue(editor.text.hasSuffix("- last\n- more\n- more\n- more\n- more\n- more"))
        }
    }

    func testASelectionThatIsPartlyOnScreenDoesNotScroll() {
        for (first, last, visible) in [(20, 200, 100), (20, 100, 100), (100, 200, 100), (90, 100, 100), (100, 110, 100)] {
            for action in [Action.command(.toggleItalic), .key(.tab), .command(.toggleTaskCheckbox)] {
                let editor = makeLongList()
                let start = editor.range("one \(first) ").location
                editor.select(NSRange(location: start, length: editor.range("one \(last) ").location - start))
                editor.textView.scrollRangeToVisible(editor.range("two \(visible) "))
                editor.layout()
                editor.controller.scrollView.contentView.scroll(to: NSPoint(x: 0, y: editor.frame(at: editor.range("one \(visible) ").location).minY - 300))
                editor.layout()
                let scrollY = editor.scrollY
                let text = editor.text
                action.run(in: editor)
                XCTAssertNotEqual(editor.text, text)
                XCTAssertEqual(editor.scrollY, scrollY, accuracy: 0.01, "\(action) on \(first)-\(last)")
                editor.undo()
                XCTAssertEqual(editor.scrollY, scrollY, accuracy: 0.01, "undo \(action) on \(first)-\(last)")
            }
        }
    }

    func testANewItemKeepsItsPlaceOnceTyped() {
        let starts = [
            "- two¦", "- two¦\n", "- two\n  - deep¦", "> - two¦\n", "* two¦\n\nnext\n", "1. two¦\n", "+ one\n+ two¦\n+ three\n"
        ]
        for start in starts {
            for keys in [[EditorHarness.Key.enter], [.enter, .tab]] {
                for mode in EditorChromeMode.allCases {
                    let editor = makeEditor(start)
                    editor.controller.setChromeMode(mode)
                    let word = editor.range(editor.text.contains("deep") ? "deep" : "two")
                    let above = editor.frame(at: word.location)
                    keys.forEach(editor.press)
                    let empty = editor.caretX
                    XCTAssertEqual(editor.frame(at: word.location), above, "\(editor.marked) moved the item above")
                    editor.type("x")
                    XCTAssertEqual(empty, editor.frame(at: editor.textView.selectedRange().location - 1).minX, accuracy: 0.5, editor.marked)
                }
            }
        }
    }

    func testAHeadingUnderlinedByOneDashShowsOnceTheCaretLeaves() {
        let editor = makeEditor("- two\n  - ¦\n\nnext\n")
        let asItem = editor.frame(at: 2).height
        editor.select(editor.range("next"))
        XCTAssertGreaterThan(editor.frame(at: 2).height, asItem)
        editor.select(NSRange(location: 10, length: 0))
        XCTAssertEqual(editor.frame(at: 2).height, asItem)
    }

    private static let filler = String(repeating: "text\n\n", count: 1_000)

    func testTheCaretCanJumpFromOneEmptyItemToAnother() {
        for filler in ["", Self.filler] {
            let editor = makeEditor("- one\n  - ¦\n\n" + filler + "- two\n  - \n\nend")
            let (one, two) = (editor.range("one").location, editor.range("two").location)
            let first = editor.textView.selectedRange()
            let second = NSRange(location: NSMaxRange(editor.range("two\n  - ")), length: 0)
            let (asItem, asHeading) = (editor.frame(at: one).height, editor.frame(at: two).height)
            XCTAssertGreaterThan(asHeading, asItem)
            for _ in 0..<2 {
                editor.select(second)
                XCTAssertEqual(editor.frame(at: one).height, asHeading)
                XCTAssertEqual(editor.frame(at: two).height, asItem)
                editor.select(first)
                XCTAssertEqual(editor.frame(at: one).height, asItem)
                XCTAssertEqual(editor.frame(at: two).height, asHeading)
            }
        }
    }

    func testAnItemLeftAfterScrollingAwayTurnsIntoAHeading() {
        let editor = makeEditor("- two\n  - ¦\n\n" + Self.filler + "end")
        let asItem = editor.frame(at: 2).height
        let end = NSRange(location: editor.text.utf16.count, length: 0)
        editor.textView.scrollRangeToVisible(end)
        editor.layout()
        editor.layout()
        XCTAssertGreaterThan(editor.controller.documentState.viewportLineRange.lowerBound.rawValue, 1)
        editor.select(end)
        XCTAssertGreaterThan(editor.frame(at: 2).height, asItem)
    }

    func testAnItemLeftByAFarEditTurnsIntoAHeading() {
        let editor = makeEditor("- two\n  - ¦\n\n" + Self.filler + "end")
        let asItem = editor.frame(at: 2).height
        editor.textView.insertText("!", replacementRange: NSRange(location: editor.text.utf16.count, length: 0))
        editor.finishEvent()
        editor.layout()
        XCTAssertGreaterThan(editor.frame(at: 2).height, asItem)
    }

    func testAnItemLeftByUndoFarAwayTurnsIntoAHeading() {
        let editor = makeEditor("- two\n  - \n\n" + Self.filler + "end¦")
        let asHeading = editor.frame(at: 2).height
        editor.type("!")
        editor.select(NSRange(location: NSMaxRange(editor.range("- two\n  - ")), length: 0))
        XCTAssertLessThan(editor.frame(at: 2).height, asHeading)
        editor.undo()
        XCTAssertEqual(editor.frame(at: 2).height, asHeading)
    }

    func testALongParagraphAboveTheItemChangesAsAWhole() {
        let editor = makeEditor("- two\n" + String(repeating: "  more\n", count: 150) + "  - ¦\n\nend")
        let asItem = editor.frame(at: 2).height
        editor.select(NSRange(location: editor.text.utf16.count, length: 0))
        let last = (editor.text as NSString).range(of: "more", options: .backwards).location
        XCTAssertGreaterThan(editor.frame(at: last).height, asItem)
        XCTAssertGreaterThan(editor.frame(at: 2).height, asItem)
    }

    func testAnItemFarFromTheCaretTurnsIntoAHeadingAndBack() {
        let editor = makeEditor("- two\n  - ¦\n\n" + Self.filler + "end")
        let asItem = editor.frame(at: 2).height
        let caret = editor.textView.selectedRange()
        editor.select(NSRange(location: editor.text.utf16.count, length: 0))
        XCTAssertGreaterThan(editor.frame(at: 2).height, asItem)
        editor.select(caret)
        XCTAssertEqual(editor.frame(at: 2).height, asItem)
    }

    func testAFarCaretJumpLeavesTheTextInBetweenAlone() {
        let blocks = String(repeating: "## Section\n\n1. one\n2. two\n\n> quote\n\n", count: 400)
        let editor = makeEditor("¦start\n\n" + blocks + "middle\n\n" + blocks + "end")
        var redrawn: [NSRange] = []
        let observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification,
            object: editor.textView.galleyTextStorage,
            queue: nil
        ) { [editor] _ in
            MainActor.assumeIsolated { redrawn.append(editor.textView.galleyTextStorage.editedRange) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        for word in ["middle", "end", "start"] {
            editor.controller.setSelection(NSRange(location: editor.range(word).location, length: 0))
            XCTAssertEqual(redrawn, [], word)
        }
    }

    func testAnEmptyItemAtTheEndOfTheFileKeepsTheListInPlaceWhenTheCaretLeaves() {
        let editor = makeEditor("intro\n\n- one\n  - two\n  - ¦")
        let before = editor.frame(at: editor.range("two").location)
        editor.select(NSRange(location: 0, length: 0))
        editor.controller.setChromeMode(.monospaceWriter)
        editor.controller.setChromeMode(.technicalIDE)
        XCTAssertEqual(editor.frame(at: editor.range("two").location), before)
    }

    func testTheSelectionShowsThroughTheRevealedSpan() {
        let editor = openEditor("a plain word")
        editor.select(editor.range("plain"))
        editor.run(.toggleBold)
        let paragraph = editor.fragment(of: "plain").textElement as! NSTextParagraph
        let background = paragraph.attributedString.attribute(.backgroundColor, at: 5, effectiveRange: nil) as? NSColor
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            XCTAssertLessThan(background!.resolvedColor(for: NSAppearance(named: name)!).alphaComponent, 0.5)
        }
    }

    func testDelimitersShowAroundTheCaretAndHideAfterIt() {
        for (command, delimiter) in [
            (CommandId.toggleBold, "**"), (.toggleItalic, "*"), (.toggleStrikethrough, "~~"), (.toggleInlineCode, "`")
        ] {
            for mode in EditorChromeMode.allCases {
                let editor = makeEditor("Some ‹word› here\n\nNext\n")
                editor.controller.setChromeMode(mode)
                let opening = NSRange(location: 5, length: delimiter.count)
                let closing = NSRange(location: 9 + delimiter.count, length: delimiter.count)
                editor.run(command)
                XCTAssertGreaterThan(editor.controller.concealedWidth(for: opening), 3, "\(command)")
                XCTAssertGreaterThan(editor.controller.concealedWidth(for: closing), 3, "\(command)")

                editor.select(NSRange(location: editor.range("Next").location, length: 0))
                XCTAssertLessThan(editor.controller.concealedWidth(for: opening), 1, "\(command)")
                XCTAssertLessThan(editor.controller.concealedWidth(for: closing), 1, "\(command)")
            }
        }
    }

    func testTabAndShiftTabMoveAWholeItemInOneUndoStep() {
        let start = "8. a\n9. b¦\n\n   more\n   - c\n\n   ```\n   \tcode\n   ```\n10. d\n"
        let indented = "8. a\n   1. b¦\n\n      more\n      - c\n\n      ```\n      \tcode\n      ```\n9. d\n"
        let editor = makeEditor(start)
        editor.press(.tab)
        XCTAssertEqual(editor.marked, indented)
        editor.undo()
        XCTAssertEqual(editor.marked, start)
        XCTAssertEqual(editor.textView.undoManager?.canUndo, false)
        editor.redo()
        XCTAssertEqual(editor.marked, indented)
        editor.press(.backtab)
        XCTAssertEqual(editor.marked, start)
    }

    func testTabOnAFirstItemChangesNothing() {
        let editor = makeEditor("- a¦\n  - b\n")
        editor.press(.tab)
        XCTAssertEqual(editor.marked, "- a¦\n  - b\n")
        XCTAssertEqual(editor.textView.undoManager?.canUndo, false)
    }
}

private final class ChangeListener: NSObject, NSTextViewDelegate {
    let undoManager: UndoManager?
    var replacements: [String?] = []

    init(undoManager: UndoManager?) {
        self.undoManager = undoManager
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        undoManager
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        replacements.append(replacementString)
        return true
    }
}

@MainActor
private final class Drag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    let draggingSource: Any? = nil
    let draggingSourceOperationMask: NSDragOperation = [.copy, .generic]
    let draggingSequenceNumber = 1
    nonisolated var draggedImage: NSImage? { nil }
    let springLoadingHighlight = NSSpringLoadingHighlight.none
    var draggingFormation = NSDraggingFormation.none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1

    var draggedImageLocation: NSPoint { draggingLocation }

    init(draggingPasteboard: NSPasteboard, draggingDestinationWindow: NSWindow, draggingLocation: NSPoint) {
        self.draggingPasteboard = draggingPasteboard
        self.draggingDestinationWindow = draggingDestinationWindow
        self.draggingLocation = draggingLocation
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions,
        for view: NSView?,
        classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}
