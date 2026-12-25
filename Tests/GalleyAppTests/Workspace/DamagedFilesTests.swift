import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// Files with bytes that are no UTF-8, and files in Windows-1252, from opening to saving.
@MainActor
final class DamagedFilesTests: FileLifecycleTestCase {
    /// `¿` is the byte FF, and `¡` the byte 81.
    private func bytes(_ text: String) -> Data {
        var bytes = Data()
        for character in text {
            switch character {
            case "¿": bytes.append(0xFF)
            case "¡": bytes.append(0x81)
            default: bytes += Data(String(character).utf8)
            }
        }
        return bytes
    }

    private let standIn = "\u{10FFFF}"
    /// Enough letters of two bytes for eight damaged ones.
    private let latvian = "# Rīga, Jūrmala, Rēzekne, Ķekava, Līvāni, Ērgļi\n\n"

    private func open(_ data: Data, watches: Bool = false) async throws -> Desk {
        let desk = try makeDesk(watches: watches)
        try data.write(to: desk.url("notes/a.md"))
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        if watches {
            try await letTheWatchersStart(desk)
        }
        return desk
    }

    private func onDisk(_ desk: Desk, _ path: String = "notes/a.md") throws -> Data {
        try Data(contentsOf: desk.url(path))
    }

    private func save(_ desk: Desk) async throws {
        desk.press("s")
        try await waitForSaves(desk)
    }

    private func select(_ needle: String, _ desk: Desk) {
        desk.editor.setSelection((desk.text as NSString).range(of: needle))
    }

    private func undo(_ desk: Desk) {
        desk.editor.undoManager(for: desk.editor.textView)?.undo()
    }

    private func encoding(_ desk: Desk) -> String {
        desk.controller.statusStripView.model.encodingDisplay
    }

    /// With pasteboards of its own, so that a test never touches the one of the user.
    private func makePasteboard(_ text: String? = nil) -> NSPasteboard {
        let pasteboard = NSPasteboard.withUniqueName()
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        if let text {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
        return pasteboard
    }

    // MARK: - Saving

    func testOneWordIsAOneLineDiffNextToADamagedByte() async throws {
        func git(_ desk: Desk, _ arguments: String...) throws -> String {
            try OracleProcessRunner.runGit(arguments, in: desk.root).stdout
        }
        let contents = [
            latvian + "caf¿ bar\n\nold prose\n", latvian + "¡¿\r\n\nold prose\r\nx\r", "\u{FEFF}" + latvian + "¿ old prose"
        ]
        for content in contents {
            let desk = try await open(bytes(content))
            _ = try git(desk, "init", "-q")
            _ = try git(desk, "add", ".")
            XCTAssertTrue(encoding(desk).hasPrefix("UTF-8"))
            XCTAssertFalse(desk.controller.isDocumentDirty)

            select("old", desk)
            desk.typeKeys("new")
            try await save(desk)
            XCTAssertEqual(try onDisk(desk), bytes(content.replacingOccurrences(of: "old", with: "new")))
            // Git takes `\r` for a part of the line.
            XCTAssertEqual(try git(desk, "diff", "--numstat"), "1\t1\ta.md\n")
            XCTAssertFalse(desk.controller.isDocumentDirty)
            XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")

            desk.saveTo = desk.url("notes/other.md")
            desk.press("S", [.command, .shift])
            try await waitUntil { desk.openFiles == ["other.md"] }
            XCTAssertEqual(try onDisk(desk, "notes/other.md"), try onDisk(desk))
        }
    }

    func testAnEditThatLeavesAsManyDamagedBytesAsLettersKeepsTheEncoding() async throws {
        let desk = try await open(bytes("Rīga, Ērgļi ¿¡\n"))
        XCTAssertTrue(encoding(desk).hasPrefix("UTF-8"))
        select("Ērgļi", desk)
        desk.typeKeys("ā")
        try await save(desk)
        XCTAssertEqual(try onDisk(desk), bytes("Rīga, ā ¿¡\n"))

        let next = try makeDesk()
        try onDisk(desk).write(to: next.url("notes/a.md"))
        _ = try next.controller.openStandaloneFile(at: next.url("notes/a.md"))
        XCTAssertTrue(encoding(next).hasPrefix("UTF-8"))
        XCTAssertEqual(next.text, "Rīga, ā \(standIn)\u{10FF81}\n")
    }

    func testReloadsAndUndoKeepTheBytesOfTheirVersion() async throws {
        let damaged = bytes(latvian + "¿ one\n")
        // Its last character is no stand-in.
        let healthy = Data((latvian + "\(standIn) two\n").utf8)
        let desk = try await open(damaged, watches: true)
        for next in [healthy, damaged, healthy] {
            try next.write(to: desk.url("notes/a.md"), options: .atomic)
            try await waitUntil { desk.editor.documentState.metadata.hasDamagedBytes == (next == damaged) }
        }
        XCTAssertTrue(desk.text.hasSuffix("\(standIn) two\n"))
        desk.type("x")
        try await save(desk)
        XCTAssertEqual(try onDisk(desk), Data("x".utf8) + healthy)

        undo(desk)
        undo(desk)
        XCTAssertTrue(desk.text.hasSuffix("\(standIn) one\n"))
        try await save(desk)
        XCTAssertEqual(try onDisk(desk), damaged)
    }

    // MARK: - On the page

    private func drawn(_ needle: String, _ editor: EditorHarness) -> String {
        (editor.fragment(of: needle).textElement as? NSTextParagraph)?.attributedString.string ?? ""
    }

    private func openEditor(damaged content: String) -> EditorHarness {
        let editor = openEditor("")
        let document = FileCodec.decode(bytes(latvian + content))
        XCTAssertTrue(document.metadata.hasDamagedBytes)
        editor.controller.loadDocument(text: document.text, metadata: document.metadata)
        editor.layout()
        return editor
    }

    func testThePageShowsAReplacementCharacter() throws {
        let editor = openEditor(damaged: """
            plain caf¿ bar

            ```sw¿ft
            let x = "¿"
            ```

            | ab¿c | **d¿** |
            | --- | --- |
            | one | two |

            ## Head¿ing

            end
            """)
        let shown = "\u{FFFD}\u{034F}"
        XCTAssertEqual(drawn("plain", editor), "plain caf\(shown) bar\n")
        XCTAssertEqual(drawn("let x", editor), "let x = \"\(shown)\"\n")
        XCTAssertEqual(drawn("Head", editor), "## Head\(shown)ing\n")
        XCTAssertFalse(editor.textView.accessibilityValue()?.contains(standIn) ?? true)
        XCTAssertTrue(editor.textView.accessibilityValue()?.contains("caf\(shown) bar") ?? false)
        XCTAssertEqual(editor.textView.accessibilityNumberOfCharacters(), editor.textView.accessibilityValue()?.utf16.count)
        XCTAssertEqual(
            DocumentSymbolExtractor.extract(from: editor.controller.documentState.engine).map(\.title),
            ["Rīga, Jūrmala, Rēzekne, Ķekava, Līvāni, Ērgļi", "Head\u{FFFD}ing"]
        )

        guard case .pipeTable(let row) = editor.fragment(of: "ab").decoration.blockSurface else {
            return XCTFail("no table")
        }
        XCTAssertEqual(row.cells.map(\.displayAttributedString.string), ["ab\(shown)c", "d\(shown)"])
        // All of it is as long as in the text, so the places still fit.
        XCTAssertEqual(row.cells[0].proseToSourceUTF16Offsets.last, editor.range("ab\(standIn)c").upperBound)
        XCTAssertTrue(editor.text.contains("caf\(standIn) bar"))
    }

    func testTheCaretTakesItForOneCharacter() {
        let editor = openEditor(damaged: "caf¿¿x")
        let textView = editor.textView
        let start = editor.range("caf").upperBound
        textView.setSelectedRange(NSRange(location: start, length: 0))
        var places: [Int] = []
        for _ in 0..<3 {
            textView.moveRight(nil)
            places.append(textView.selectedRange().location - start)
        }
        XCTAssertEqual(places, [2, 4, 5])
        for _ in 0..<2 {
            textView.moveLeft(nil)
        }
        XCTAssertEqual(textView.selectedRange().location, start + 2)
        textView.moveRightAndModifySelection(nil)
        XCTAssertEqual(textView.selectedRange(), NSRange(location: start + 2, length: 2))

        let before = editor.text
        textView.setSelectedRange(NSRange(location: start + 2, length: 0))
        textView.deleteBackward(nil)
        XCTAssertTrue(editor.text.hasSuffix("caf\(standIn)x"))
        editor.controller.undoManager(for: textView)?.undo()
        XCTAssertEqual(editor.text, before)

        // No click ends up in the middle of it.
        let frame = editor.controller.selectionFrames(for: NSRange(location: start, length: 2)).first ?? .null
        XCTAssertGreaterThan(frame.width, 4)
        for x in stride(from: frame.minX - 3, through: frame.maxX + 3, by: 1) {
            let place = textView.characterIndexForInsertion(at: NSPoint(x: x, y: frame.midY)) - start
            XCTAssertNotEqual(place, 1, "\(x)")
        }
    }

    // MARK: - Out of the document

    func testWhatLeavesTheDocumentHasAReplacementCharacter() throws {
        let editor = openEditor(damaged: "caf¿ [x](r¿.md) [y][z] end\n\n[z]: /¿ \"t¿\"\n")
        let textView = editor.textView
        let line = editor.range("caf\(standIn) [x](r\(standIn).md) [y][z] end")
        let clean = "caf\u{FFFD} [x](r\u{FFFD}.md) [y][z] end"

        textView.pasteboard = makePasteboard()
        textView.focusContextProvider = { .editor }
        textView.setSelectedRange(line)
        XCTAssertEqual(textView.performCopyMarkdown(), .wroteMarkdown(clean))
        XCTAssertEqual(textView.pasteboard.string(forType: .string), clean)

        guard case .wroteRichText(let payload) = textView.performCopyRenderedRichText() else {
            return XCTFail("nothing copied")
        }
        let healthy = DualGrammarEngine(editor.text.replacingOccurrences(of: standIn, with: "\u{FFFD}"))
        let healthyLine = (healthy.buffer.fullString() as NSString).range(of: clean)
        XCTAssertEqual(
            payload, ClipboardFormatter.formatRenderedRichText(in: healthy, utf16Range: UTF16Range(nsRange: healthyLine)!)
        )
        XCTAssertTrue(payload.html.contains("caf\u{FFFD}"))

        // Text that is dragged out, and Services.
        let other = makePasteboard()
        XCTAssertTrue(textView.writeSelection(to: other, types: textView.writablePasteboardTypes))
        XCTAssertEqual(other.string(forType: .string), clean)
        for type in other.types ?? [] {
            let text = String(decoding: other.data(forType: type) ?? Data(), as: UTF8.self)
            XCTAssertFalse(text.contains(standIn), type.rawValue)
        }
    }

    /// AppKit always cuts to the pasteboard of the user.
    func testCutAndUndo() {
        let editor = openEditor(damaged: "caf¿ end")
        let saved = GalleyPasteboardSnapshot.capture()
        defer { saved.restore() }
        editor.textView.setSelectedRange(editor.range("caf\(standIn)"))
        editor.textView.cut(nil)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "caf\u{FFFD}")
        XCTAssertTrue(editor.text.hasSuffix("\n end"))
        editor.controller.undoManager(for: editor.textView)?.undo()
        XCTAssertTrue(editor.text.hasSuffix("caf\(standIn) end"))
    }

    /// There, the character is one like any other.
    func testAHealthyFileCopiesTheCharacterItself() {
        let editor = openEditor("a \(standIn) b")
        editor.textView.pasteboard = makePasteboard()
        editor.textView.focusContextProvider = { .editor }
        editor.textView.setSelectedRange(NSRange(location: 0, length: 6))
        XCTAssertEqual(editor.textView.performCopyMarkdown(), .wroteMarkdown("a \(standIn) b"))
        editor.textView.setSelectedRange(NSRange(location: 6, length: 0))
        editor.textView.pasteText(asIs: true, actionName: "Paste")
        XCTAssertEqual(editor.text, "a \(standIn) ba \(standIn) b")
    }

    private func kill(in editor: EditorHarness, before word: String = "\u{10FFFF}end") {
        editor.textView.setSelectedRange(NSRange(location: editor.range(word).location, length: 0))
        editor.textView.doCommand(by: #selector(NSResponder.deleteToEndOfParagraph(_:)))
        XCTAssertFalse(editor.text.contains(standIn))
    }

    /// Returns what Ctrl+Y has inserted at the end of the text.
    private func yank(in editor: EditorHarness) -> String {
        let length = (editor.text as NSString).length
        editor.textView.setSelectedRange(NSRange(location: length, length: 0))
        editor.textView.doCommand(by: #selector(NSResponder.yank(_:)))
        return (editor.text as NSString).substring(from: length)
    }

    func testKilledTextIsAByteOnlyInDamagedFiles() {
        let damaged = openEditor(damaged: "a ¿end")
        kill(in: damaged)
        XCTAssertEqual(yank(in: openEditor("plain")), "\u{FFFD}end")
        XCTAssertEqual(yank(in: damaged), standIn + "end", "the byte moves, also after a visit to another file")
        XCTAssertEqual(yank(in: openEditor("plain")), "\u{FFFD}end")

        let healthy = openEditor("a \(standIn)end")
        kill(in: healthy)
        XCTAssertEqual(yank(in: openEditor(damaged: "¿ plain")), "\u{FFFD}end")
        XCTAssertEqual(yank(in: healthy), standIn + "end", "a character like any other")
        XCTAssertEqual(yank(in: openEditor("plain")), standIn + "end")
    }

    /// There is nothing to cut behind the caret, so what was cut before stays what it is.
    func testKillingNothingButASuggestion() {
        kill(in: openEditor(damaged: "a ¿end"))
        XCTAssertEqual(yank(in: openEditor("plain")), "\u{FFFD}end")
        let editor = openEditor(damaged: "¿ text")
        editor.textView.setSelectedRange(NSRange(location: editor.text.utf16.count, length: 0))
        let text = editor.text
        editor.textView.predict("ure")
        editor.textView.doCommand(by: #selector(NSResponder.deleteToEndOfParagraph(_:)))
        XCTAssertEqual(editor.text, text)
        XCTAssertEqual(yank(in: editor), standIn + "end")
        XCTAssertEqual(yank(in: openEditor("plain")), "\u{FFFD}end")
    }

    /// AppKit joins them, and Ctrl+Y brings all of it back.
    func testKillingSeveralTimesInARow() {
        let editor = openEditor(damaged: "a ¿end\nnext")
        kill(in: editor)
        editor.textView.doCommand(by: #selector(NSResponder.deleteToEndOfParagraph(_:)))
        editor.textView.doCommand(by: #selector(NSResponder.deleteToEndOfParagraph(_:)))
        XCTAssertEqual(yank(in: editor), standIn + "end\nnext")
        XCTAssertEqual(yank(in: openEditor("plain")), "\u{FFFD}end\nnext")
    }

    /// Some of these change what Ctrl+Y inserts, and some don't. That is for AppKit to say.
    func testDeletingInAHealthyFileAfterAKillInADamagedOne() {
        let commands = [
            "deleteWordForward:", "deleteWordBackward:", "deleteToEndOfLine:", "deleteToBeginningOfLine:",
            "deleteToEndOfParagraph:", "deleteToBeginningOfParagraph:", "deleteToMark:", "deleteForward:", "deleteBackward:"
        ]
        for command in commands {
            for selected in [0, 3] {
                kill(in: openEditor(damaged: "a ¿end"))
                let healthy = openEditor("one two three")
                healthy.textView.setSelectedRange(NSRange(location: 4, length: selected))
                healthy.textView.doCommand(by: Selector(command))
                XCTAssertFalse(yank(in: healthy).contains(standIn), "\(command) \(selected)")

                // The other way round, and the character of the healthy file must not become a byte.
                kill(in: openEditor("a \(standIn)end"))
                let damaged = openEditor(damaged: "¿\n\none two three")
                damaged.textView.setSelectedRange(NSRange(location: damaged.range("two").location, length: selected))
                damaged.textView.doCommand(by: Selector(command))
                XCTAssertFalse(yank(in: damaged).contains(standIn), "\(command) \(selected)")
            }
        }
        // And the byte itself, deleted like a word.
        for command in ["deleteWordForward:", "deleteToEndOfLine:"] {
            kill(in: openEditor("plain"), before: "plain")
            let damaged = openEditor(damaged: "a ¿end")
            damaged.textView.setSelectedRange(NSRange(location: damaged.range(standIn).location, length: 0))
            damaged.textView.doCommand(by: Selector(command))
            XCTAssertFalse(yank(in: openEditor("plain")).contains(standIn), command)
        }
    }

    func testKilledTextInTheFieldsOfTheFindBar() throws {
        for (killed, inserted) in [(openEditor(damaged: "a ¿end"), "\u{FFFD}end"), (openEditor("a \(standIn)end"), standIn + "end")] {
            kill(in: killed)
            let editor = openEditor("plain text")
            editor.openFind("plain", replacement: "")
            let replacement = try XCTUnwrap(editor.bar.replacementField.currentEditor() as? NSTextView)
            replacement.doCommand(by: #selector(NSResponder.yank(_:)))
            XCTAssertEqual(editor.bar.replacement, inserted)
            editor.find.findBarReplaceAll(editor.bar)
            XCTAssertEqual(editor.text, inserted + " text")

            editor.window.makeFirstResponder(editor.bar.queryField)
            let query = try XCTUnwrap(editor.bar.queryField.currentEditor() as? NSTextView)
            query.selectAll(nil)
            query.doCommand(by: #selector(NSResponder.yank(_:)))
            XCTAssertEqual(editor.bar.query, inserted)
        }
    }

    /// With real key events, down to the bytes on the disk.
    func testOptionDeleteBetweenCtrlKAndCtrlY() async throws {
        let desk = try await open(bytes(latvian + "a ¿end\n"))
        func press(_ character: String, _ modifier: NSEvent.ModifierFlags, _ plain: String, _ code: UInt16) {
            let window = desk.controller.window!
            window.makeFirstResponder(desk.editor.textView)
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                window.sendEvent(
                    NSEvent.keyEvent(
                        with: kind, location: .zero, modifierFlags: modifier, timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, characters: character,
                        charactersIgnoringModifiers: plain, isARepeat: false, keyCode: code
                    )!
                )
            }
            RunLoop.current.run(until: Date())
        }
        desk.editor.setSelection(NSRange(location: (desk.text as NSString).range(of: standIn).location, length: 0))
        press("\u{0B}", .control, "k", 40)
        XCTAssertFalse(desk.text.contains(standIn))
        try await save(desk)
        try Data("one two three\n".utf8).write(to: desk.url("notes/b.md"))
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        desk.editor.setSelection(NSRange(location: 7, length: 0))
        press("\u{7F}", .option, "\u{7F}", 51)
        press("\u{19}", .control, "y", 16)
        try await save(desk)
        XCTAssertEqual(try onDisk(desk, "notes/b.md"), Data("one \u{FFFD}end three\n".utf8))
    }

    // MARK: - Into the document

    /// Such a character of another app must not become a byte.
    func testWhatComesFromOutsideNeverBecomesAByte() throws {
        let foreign = "in\u{10FF80}\(standIn)"
        let clean = "in\u{FFFD}\u{FFFD}"
        let ways: [(String, (EditorHarness) -> Void)] = [
            ("paste", { $0.textView.pasteText(asIs: false, actionName: "Paste") }),
            ("paste as is", { $0.textView.pasteText(asIs: true, actionName: "Paste") }),
            ("drop", { XCTAssertTrue($0.textView.dropText(from: $0.textView.pasteboard)) }),
            ("service", { XCTAssertTrue($0.textView.readSelection(from: $0.textView.pasteboard, type: .string)) })
        ]
        for (name, insert) in ways {
            let editor = openEditor(damaged: "caf¿ end")
            editor.textView.pasteboard = makePasteboard(foreign)
            editor.textView.setSelectedRange(editor.range(" end"))
            insert(editor)
            XCTAssertTrue(editor.text.hasSuffix("caf\(standIn)\(clean)"), "\(name): \(editor.text.suffix(12))")
            let saved = try FileCodec.encode(editor.text, metadata: editor.controller.documentState.metadata)
            XCTAssertEqual(saved, bytes(latvian + "caf¿" + clean), name)
        }
    }

    func testFindAndReplace() throws {
        let editor = openEditor(damaged: "caf¿ b¡r end")
        let buffer = editor.controller.documentState.engine.buffer
        let found = try DocumentSearchEngine.search("\u{FFFD}", in: buffer).get()
        XCTAssertEqual(found.map(\.range.nsRange), [editor.range(standIn), editor.range("\u{10FF81}")])
        XCTAssertEqual(try DocumentSearchEngine.search("CAF\u{FFFD} b", in: buffer).get().count, 1)

        // With such a byte selected, Cmd+F looks for what the page shows.
        editor.textView.setSelectedRange(editor.range("caf\(standIn)"))
        editor.find.open()
        editor.waitForSearch()
        XCTAssertEqual(editor.bar.query, "caf\u{FFFD}")
        XCTAssertEqual(editor.count, "1 of 1")
        editor.find.close()
        editor.bar.query = ""
        editor.textView.setSelectedRange(NSRange(location: 0, length: 0))

        editor.openFind("end", replacement: "e\u{10FF80}")
        editor.find.findBarReplaceAll(editor.bar)
        XCTAssertTrue(editor.text.hasSuffix("caf\(standIn) b\u{10FF81}r e\u{FFFD}"), "\(editor.text.suffix(12))")
    }

    // MARK: - Convert to UTF-8

    private let windowsFile = Data([0x93, 0x63, 0x61, 0x66, 0xE9, 0x94, 0x0D, 0x0A, 0x81, 0x0A])
    private let windowsText = "“café”\n\u{81}\n"
    private var convertedFile: Data { Data("😀“café”\r\n\u{81}\n".utf8) }

    func testOnlyTheButtonConvertsAFile() async throws {
        let desk = try await open(windowsFile)
        XCTAssertEqual(desk.text, windowsText)
        XCTAssertEqual(encoding(desk), "Windows-1252")
        desk.type("x")
        try await save(desk)
        XCTAssertEqual(try onDisk(desk), Data("x".utf8) + windowsFile)
        XCTAssertEqual(desk.conversionQuestions, [])
        undo(desk)
        try await save(desk)

        desk.type("😀")
        for count in 1...2 {
            try await save(desk)
            XCTAssertEqual(desk.conversionQuestions.count, count, "every try asks")
            XCTAssertEqual(try onDisk(desk), windowsFile)
            XCTAssertEqual(desk.text, "😀" + windowsText)
            XCTAssertEqual(encoding(desk), "Windows-1252")
            XCTAssertTrue(desk.controller.isDocumentDirty)
        }

        desk.agreesToConvert = true
        try await save(desk)
        XCTAssertEqual(try onDisk(desk), convertedFile)
        XCTAssertEqual(desk.text, "😀" + windowsText)
        XCTAssertEqual(encoding(desk), "UTF-8")
        XCTAssertFalse(desk.controller.isDocumentDirty)

        undo(desk)
        XCTAssertTrue(desk.controller.isDocumentDirty)
        try await save(desk)
        XCTAssertEqual(try onDisk(desk), Data("“café”\r\n\u{81}\n".utf8), "it stays UTF-8")
        XCTAssertEqual(desk.conversionQuestions.count, 3)
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
    }

    func testUndoOfAReloadFromBeforeAConversionBringsTheEncodingBack() async throws {
        let desk = try await open(windowsFile, watches: true)
        try (Data("new ".utf8) + windowsFile).write(to: desk.url("notes/a.md"), options: .atomic)
        try await waitUntil("not reloaded") { desk.text == "new " + self.windowsText }
        desk.type("😀")
        desk.agreesToConvert = true
        try await save(desk)
        XCTAssertEqual(encoding(desk), "UTF-8")
        undo(desk)
        XCTAssertEqual(encoding(desk), "UTF-8")
        undo(desk)
        XCTAssertEqual(desk.text, windowsText)
        XCTAssertEqual(encoding(desk), "Windows-1252")
        try await save(desk)
        XCTAssertEqual(try onDisk(desk), windowsFile)
    }

    func testAConversionThatFailsChangesNothing() async throws {
        let desk = try await open(windowsFile)
        desk.type("😀")
        desk.agreesToConvert = true
        // Such a file is written in place, and there is no place for the copy that has to come first.
        XCTAssertEqual(chmod(desk.root.path, 0o555), 0)
        try await save(desk)
        XCTAssertEqual(desk.errors.count, 1)
        XCTAssertEqual(try onDisk(desk), windowsFile)
        XCTAssertTrue(desk.controller.isDocumentDirty)
        XCTAssertEqual(encoding(desk), "Windows-1252")
        XCTAssertEqual(desk.editor.documentState.metadata.encoding, .windows1252)
        undo(desk)
        XCTAssertFalse(desk.controller.isDocumentDirty, "that is what the file holds")

        XCTAssertEqual(chmod(desk.root.path, 0o755), 0)
        desk.type("😀")
        try await save(desk)
        XCTAssertEqual(desk.conversionQuestions.count, 2, "Galley never converts a file unasked")
        XCTAssertEqual(try onDisk(desk), convertedFile)
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    func testAFileThatChangesDuringTheQuestionIsNotReplaced() async throws {
        let desk = try await open(windowsFile)
        desk.type("😀")
        let newer = Data("newer\n".utf8)
        desk.controller.askToConvert = { _, _, completion in
            try? newer.write(to: desk.url("notes/a.md"), options: .atomic)
            completion(true)
        }
        try await save(desk)
        XCTAssertEqual(try onDisk(desk), newer)
        XCTAssertEqual(desk.text, "😀" + windowsText)
        XCTAssertTrue(desk.editor.conflictBannerState.isVisible)
        XCTAssertEqual((desk.errors as? [SaveFailure])?.map(\.reason), [.changedOnDisk])
    }

    func testAFileThatBecomesAProgramDuringTheQuestionIsNoticed() async throws {
        let desk = try await open(windowsFile, watches: true)
        desk.type("😀")
        var answers: [(Bool) -> Void] = []
        desk.controller.askToConvert = { _, _, completion in answers.append(completion) }
        desk.press("s")
        try await waitUntil { answers.count == 1 }
        try Data([0x7F, 0x45, 0x4C, 0x46, 0, 0, 0, 1]).write(to: desk.url("notes/a.md"), options: .atomic)
        // Longer than the watcher needs.
        try await Task.sleep(for: .milliseconds(900))
        answers[0](false)
        try await waitForSaves(desk)
        let bar = (desk.editor.scrollView as! GalleyEditorScrollView).newerVersionBannerView
        try await waitUntil("no bar") { !bar.isHidden }
        XCTAssertEqual(desk.text, "😀" + windowsText)
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
    }

    func testAQuitGoesOnAfterTheConversion() async throws {
        for agrees in [false, true] {
            let desk = try await open(windowsFile)
            desk.type("😀")
            desk.answers = [.save]
            desk.agreesToConvert = agrees
            XCTAssertEqual(desk.quit(), .terminateLater)
            try await waitUntil { desk.replies == [agrees] }
            XCTAssertEqual(try onDisk(desk), agrees ? convertedFile : windowsFile)
            XCTAssertEqual(desk.conversionQuestions.count, 1)
            XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        }
    }

    /// The user leaves the question open, saves in another place, and then answers it.
    func testAnAnswerForAnEarlierSaveAsTakesTheDocumentNowhere() async throws {
        let desk = try await open(windowsFile)
        desk.type("😀")
        var answers: [(Bool) -> Void] = []
        desk.controller.askToConvert = { _, _, completion in answers.append(completion) }
        saveCopy(desk, to: "notes/first.md")
        try await waitUntil { answers.count == 1 }
        saveCopy(desk, to: "notes/last.md")
        try await waitUntil { answers.count == 2 }
        answers[1](true)
        try await waitUntil { desk.openFiles == ["last.md"] }
        answers[0](true)
        try await waitForSaves(desk)
        XCTAssertEqual(desk.openFiles, ["last.md"])
        XCTAssertEqual(try onDisk(desk, "notes/last.md"), convertedFile)
        XCTAssertFalse(FileManager.default.fileExists(atPath: desk.url("notes/first.md").path))
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    /// Cmd+S asks about the old file, and the document moves to the new one before the answer.
    func testAnAnswerForTheFileThatSaveAsLeftWritesNothing() async throws {
        let desk = try await open(windowsFile)
        var answers: [(Bool) -> Void] = []
        desk.controller.askToConvert = { _, _, completion in answers.append(completion) }
        let oldDisk = try await startSlowSave(desk, of: "notes/a.md")
        desk.type("😀")
        desk.press("s")
        let newDisk = makeSlow(desk.url("notes/new.md"))
        saveCopy(desk, to: "notes/new.md")
        try await waitUntil { answers.count == 1 }
        answers[0](true)
        try await waitUntil { newDisk.isHoldingASave }
        desk.type("later ")
        oldDisk.letGo()
        try await waitUntil { answers.count == 2 }
        newDisk.letGo()
        try await waitUntil { desk.openFiles == ["new.md"] }
        answers[1](true)
        try await waitForSaves(desk)
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(desk.text, "later 😀" + windowsText)
        XCTAssertTrue(desk.controller.isDocumentDirty)
        XCTAssertEqual(try onDisk(desk), windowsFile)
        XCTAssertEqual(try onDisk(desk, "notes/new.md"), convertedFile)
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
    }

    /// The document gets its next file while the question is about the one before, and that file has newer text.
    func testAYesConvertsNoFileButTheOneInTheQuestion() async throws {
        for startsWithSaveAs in [true, false] {
            let desk = try await open(windowsFile)
            var questions: [(name: String, answer: (Bool) -> Void)] = []
            desk.controller.askToConvert = { _, failure, answer in questions.append((failure.fileName, answer)) }
            let name = startsWithSaveAs ? "x.md" : "a.md"
            let first = makeSlow(desk.url("notes/" + name))
            if startsWithSaveAs { saveCopy(desk, to: "notes/x.md") } else { desk.press("s") }
            try await waitUntil { first.isHoldingASave }
            desk.type("😀")
            desk.press("s")
            undo(desk)
            let second = makeSlow(desk.url("notes/y.md"))
            saveCopy(desk, to: "notes/y.md")
            try await waitUntil { second.isHoldingASave }
            first.letGo()
            try await waitUntil { questions.map(\.name) == [name] }
            second.letGo()
            try await waitUntil { desk.openFiles == ["y.md"] }

            questions[0].answer(true)
            try await waitForSaves(desk)
            XCTAssertEqual(questions.count, 1)
            XCTAssertEqual(try onDisk(desk, "notes/" + name), windowsFile)
            XCTAssertEqual(try onDisk(desk, "notes/y.md"), windowsFile)
            XCTAssertEqual(desk.text, windowsText)
            XCTAssertFalse(desk.controller.isDocumentDirty)
            XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        }
    }

    func testSaveAsConvertsOnlyTheNewFile() async throws {
        let desk = try await open(windowsFile)
        desk.type("😀")
        desk.agreesToConvert = true
        saveCopy(desk, to: "notes/new.md")
        try await waitUntil { desk.openFiles == ["new.md"] }
        try await waitForSaves(desk)
        XCTAssertEqual(try onDisk(desk, "notes/new.md"), convertedFile)
        XCTAssertEqual(try onDisk(desk), windowsFile)
        XCTAssertEqual(encoding(desk), "UTF-8")
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    /// The real sheets. The one about the slow save makes room for the question, and closing goes on after the answer.
    func testTheQuestionTakesThePlaceOfTheSheetAboutASlowSave() async throws {
        let desk = try await open(windowsFile)
        desk.controller.askToConvert = SavePrompts.showConversionSheet
        desk.type("x")
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        desk.type("😀")
        desk.press("s")
        desk.answers = [.save]
        desk.press("w")
        let window = desk.controller.window!
        try await waitUntil("no sheet about the slow save") {
            self.texts(in: window.attachedSheet).contains { $0.contains("still being saved") }
        }

        // A copy gets another encoding, and the document keeps its own.
        desk.saveTo = desk.url("copy.md")
        try click("Save a Copy…", in: window.attachedSheet)
        try await waitUntil("no question about the copy") {
            self.texts(in: window.attachedSheet).contains("“copy.md” couldn’t be saved.")
        }
        try click("Convert to UTF-8", in: window.attachedSheet)
        try await waitUntil { (try? self.onDisk(desk, "copy.md")) == Data("😀x“café”\r\n\u{81}\n".utf8) }
        XCTAssertEqual(encoding(desk), "Windows-1252")
        try await waitUntil("the sheet about the slow save is not back") {
            self.texts(in: window.attachedSheet).contains { $0.contains("still being saved") }
        }

        disk.letGo()
        try await waitUntil("no question") {
            self.texts(in: window.attachedSheet).contains("“a.md” couldn’t be saved.")
        }
        XCTAssertEqual(try onDisk(desk), Data("x".utf8) + windowsFile)
        let buttons = views(NSButton.self, in: window.attachedSheet).map(\.title).filter { !$0.isEmpty }
        XCTAssertEqual(Set(buttons), ["Convert to UTF-8", "Cancel"])
        try click("Convert to UTF-8", in: window.attachedSheet)
        try await waitUntil("not closed") { !desk.openFiles.contains("a.md") }
        XCTAssertEqual(try onDisk(desk), Data("😀x“café”\r\n\u{81}\n".utf8))
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
    }

    // MARK: - Everything at once

    /// Damages a file, changes one word in it, saves, and looks at every other byte. `GALLEY_DAMAGED_FILES=0..<5000` runs
    /// other files.
    func testRandomDamageStaysWhereItIs() async throws {
        let range = ProcessInfo.processInfo.environment["GALLEY_DAMAGED_FILES"] ?? "0..<60"
        let bounds = range.components(separatedBy: "..<").compactMap(Int.init)
        let editor = openEditor("")
        let desk = try makeDesk()
        let url = desk.url("notes/a.md")
        var changed: [TextEncoding: Int] = [:]
        for seed in bounds[0]..<bounds[1] {
            var dice = OraclePRNG(seed: UInt64(seed))
            let file = Self.damagedFile(&dice)
            try file.write(to: url)
            try editor.controller.loadFile(at: url)
            _ = try await editor.controller.saveDocument()
            XCTAssertEqual(try Data(contentsOf: url), file, "seed \(seed), nothing changed")

            let words = (0..<8).map { "word\($0);" }.filter { word in
                file.range(of: Data(word.utf8)) != nil && (editor.text as NSString).range(of: word).location != NSNotFound
            }
            guard !words.isEmpty else {
                continue
            }
            let word = words[dice.nextInt(upperBound: words.count)]
            let new = ["", "x", "two words", "ā"][dice.nextInt(upperBound: 4)]
            editor.textView.breakUndoCoalescing()
            editor.textView.insertText(new, replacementRange: (editor.text as NSString).range(of: word))
            editor.textView.breakUndoCoalescing()
            var expected = file
            expected.replaceSubrange(file.range(of: Data(word.utf8))!, with: Data(new.utf8))
            let encoding = editor.controller.documentState.metadata.encoding
            do {
                _ = try await editor.controller.saveDocument()
                XCTAssertEqual(try Data(contentsOf: url), expected, "seed \(seed), \(word) to \(new)")
            } catch CoordinatedDocumentIOError.codecError {
                XCTAssertEqual(encoding, .windows1252)
                XCTAssertEqual(new, "ā")
                XCTAssertEqual(try Data(contentsOf: url), file, "seed \(seed), refused")
            }
            changed[encoding, default: 0] += 1

            editor.controller.undoManager(for: editor.textView)?.undo()
            _ = try await editor.controller.saveDocument()
            XCTAssertEqual(try Data(contentsOf: url), file, "seed \(seed), back again")
        }
        print("[DamagedFiles] \(range): \(changed)")
        XCTAssertGreaterThan(changed[.utf8] ?? 0, (bounds[1] - bounds[0]) / 3)
        XCTAssertGreaterThan(changed[.windows1252] ?? 0, 0)
    }

    private static func damagedFile(_ dice: inout OraclePRNG) -> Data {
        let words = ["Rīga", "ērgļi", "plain", "日本語", "😀", "**bold**", "- item", "| a | b |", "`code`", "\u{FFFD}", "e\u{301}"]
        let endings = [["\n"], ["\r\n"], ["\r"], ["\n", "\r\n", "\r"]][dice.nextInt(upperBound: 4)]
        // Without many letters of several bytes, it is a file in Windows-1252.
        let usesWords = dice.nextInt(upperBound: 5) > 0 ? words : ["plain", "- item"]
        var text = dice.nextInt(upperBound: 6) == 0 ? "\u{FEFF}" : ""
        for number in 0..<8 {
            for _ in 0..<dice.nextInt(upperBound: 6) {
                text += usesWords[dice.nextInt(upperBound: usesWords.count)] + " "
            }
            text += "word\(number);" + (dice.nextInt(upperBound: 4) == 0 ? "" : endings[dice.nextInt(upperBound: endings.count)])
        }
        var file = Data(text.utf8)
        for _ in 0...dice.nextInt(upperBound: 5) {
            let place = dice.nextInt(upperBound: file.count)
            switch dice.nextInt(upperBound: 4) {
            case 0:
                file.insert(UInt8(0x80 + dice.nextInt(upperBound: 0x80)), at: place)
            case 1:
                file[place] = UInt8(0x80 + dice.nextInt(upperBound: 0x80))
            case 2:
                // Often leaves a part of a letter behind.
                file.remove(at: file.indices.first { $0 >= place && file[$0] >= 0x80 } ?? place)
            default:
                let more = (0..<3).map { _ in UInt8(1 + dice.nextInt(upperBound: 0xFF)) }
                file.insert(contentsOf: more, at: place)
            }
        }
        return file
    }
}
