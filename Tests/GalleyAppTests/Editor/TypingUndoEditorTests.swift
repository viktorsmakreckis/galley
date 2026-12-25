import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
final class TypingUndoEditorTests: XCTestCase {
    private func type(_ text: String, in editor: EditorHarness) {
        for character in text {
            editor.type(String(character))
        }
    }

    private func command(_ selector: Selector, in editor: EditorHarness) {
        editor.textView.doCommand(by: selector)
        editor.finishEvent()
        editor.layout()
    }

    private func backspace(_ editor: EditorHarness) {
        command(#selector(NSResponder.deleteBackward(_:)), in: editor)
    }

    private func wait(_ milliseconds: Int, in editor: EditorHarness) {
        editor.typingTime = editor.typingTime.advanced(by: .milliseconds(milliseconds))
    }

    /// Undoes everything and then redoes it. `expected` has the text and the caret after every step, the last one first.
    private func assertSteps(
        _ expected: [String],
        in editor: EditorHarness,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var undone = [editor.marked]
        while editor.textView.undoManager!.canUndo, undone.count < 30 {
            editor.undo()
            undone.append(editor.marked)
        }
        XCTAssertEqual(undone, expected, "undo", file: file, line: line)
        var redone = [editor.text]
        while editor.textView.undoManager!.canRedo, redone.count < 30 {
            editor.redo()
            redone.append(editor.text)
        }
        let texts = expected.reversed().map { $0.replacingOccurrences(of: "¦", with: "") }
        XCTAssertEqual(redone, texts, "redo", file: file, line: line)
    }

    // MARK: - Where a step ends

    func testTypingWithoutAPauseIsOneStep() {
        let editor = openEditor("")
        type("a **bold** word, `code` and [x](y).", in: editor)
        assertSteps(["a **bold** word, `code` and [x](y).¦", "¦"], in: editor)
    }

    func testAPauseStartsAStep() {
        let editor = openEditor("")
        type("before", in: editor)
        wait(999, in: editor)
        type(" and", in: editor)
        wait(1_000, in: editor)
        type(" after", in: editor)
        assertSteps(["before and after¦", "before and¦", "¦"], in: editor)
    }

    func testASentenceIsAStep() {
        let editor = openEditor("")
        type("One. Two! 3? 🎉 Four. 中文", in: editor)
        assertSteps(["One. Two! 3? 🎉 Four. 中文¦", "One. Two! 3? 🎉 Four. ¦", "One. ¦", "¦"], in: editor)
    }

    func testDeletingIsAStepOfItsOwnAndEndsAtAPause() {
        let editor = openEditor("")
        type("hello world", in: editor)
        backspace(editor)
        backspace(editor)
        wait(1_200, in: editor)
        backspace(editor)
        command(#selector(NSResponder.deleteToBeginningOfLine(_:)), in: editor)
        type("you", in: editor)
        // AppKit itself keeps letters apart from words and lines.
        assertSteps(["you¦", "¦", "hello wo¦", "hello wor¦", "hello world¦", "¦"], in: editor)
    }

    /// Return is taken back on its own, whether AppKit inserts the line break or a Markdown edit does.
    func testReturnIsAStepOfItsOwnInAParagraphAndInAList() {
        for (before, after) in [("", "\n"), ("- ", "\n- "), ("> ", "\n> "), ("1. ", "\n2. ")] {
            let editor = openEditor(before)
            editor.select(NSRange(location: before.utf16.count, length: 0))
            type("one", in: editor)
            editor.press(.enter)
            type("two", in: editor)
            assertSteps(
                [
                    "\(before)one\(after)two¦",
                    "\(before)one\(after)¦",
                    "\(before)one¦",
                    "\(before)¦"
                ],
                in: editor
            )
        }
    }

    func testReturnThatRemovesAnEmptyItemIsAStep() {
        let editor = openEditor("- one\n- ")
        editor.select(NSRange(location: 8, length: 0))
        editor.press(.enter)
        let left = editor.marked
        type("two", in: editor)
        let typed = editor.marked
        assertSteps([typed, left, "- one\n- ¦"], in: editor)
    }

    func testMovingTheCaretAwayAndBackEndsTheStep() {
        let editor = openEditor("")
        type("ab", in: editor)
        command(#selector(NSResponder.moveLeft(_:)), in: editor)
        command(#selector(NSResponder.moveRight(_:)), in: editor)
        type("cd", in: editor)
        assertSteps(["abcd¦", "ab¦", "¦"], in: editor)
    }

    func testAPasteACommandAndADropAreStepsOfTheirOwn() {
        let editor = openEditor("")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("PASTE", forType: .string)
        type("ab", in: editor)
        XCTAssertTrue(editor.textView.readSelection(from: pasteboard, type: .string))
        editor.finishEvent()
        type("cd", in: editor)
        editor.run(.toggleBold)
        type("e", in: editor)
        let bold = editor.marked
        var undone: [String] = []
        for _ in 0..<5 {
            undone.append(editor.text)
            editor.undo()
        }
        XCTAssertEqual(undone.first, bold.replacingOccurrences(of: "¦", with: ""))
        XCTAssertEqual(Array(undone.suffix(3)), ["abPASTEcd", "abPASTE", "ab"])
        XCTAssertEqual(editor.text, "")
    }

    func testDraggingTextIsOneStepAndTypingAfterItAnother() {
        let editor = openEditor("one two three")
        type("x", in: editor)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("two ", forType: .string)
        editor.select(NSRange(location: 5, length: 4))
        let textView = editor.textView
        // What AppKit does for a move inside the same view, in one event.
        XCTAssertTrue(textView.shouldChangeText(in: NSRange(location: 5, length: 4), replacementString: ""))
        textView.galleyTextStorage.replaceCharacters(in: NSRange(location: 5, length: 4), with: "")
        textView.didChangeText()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertTrue(textView.readSelection(from: pasteboard, type: .string))
        editor.finishEvent()
        type("y", in: editor)
        XCTAssertEqual(editor.text, "two yxone three")
        editor.undo()
        XCTAssertEqual(editor.text, "two xone three")
        editor.undo()
        XCTAssertEqual(editor.text, "xone two three")
        editor.undo()
        XCTAssertEqual(editor.text, "one two three")
    }

    /// Text replacement, smart quotes and spelling correction change text through `shouldChangeText`.
    func testACorrectionIsAStepOfItsOwn() {
        let editor = openEditor("")
        type("teh ", in: editor)
        let textView = editor.textView
        XCTAssertTrue(textView.shouldChangeText(in: NSRange(location: 0, length: 3), replacementString: "the"))
        textView.galleyTextStorage.replaceCharacters(in: NSRange(location: 0, length: 3), with: "the")
        textView.didChangeText()
        editor.finishEvent()
        type("cat", in: editor)
        XCTAssertEqual(editor.text, "the cat")
        editor.undo()
        XCTAssertEqual(editor.text, "the ")
        editor.undo()
        XCTAssertEqual(editor.text, "teh ")
        editor.undo()
        XCTAssertEqual(editor.text, "")
    }

    func testDictationThatRewritesItsWordsStaysOneStep() {
        let editor = openEditor("")
        editor.textView.insertText("hello word", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.finishEvent()
        wait(1_500, in: editor)
        editor.textView.insertText("Hello world", replacementRange: NSRange(location: 0, length: 10))
        editor.finishEvent()
        assertSteps(["Hello world¦", "¦"], in: editor)
    }

    func testTheAccentMenuStaysInTheStep() {
        let editor = openEditor("")
        type("cafe", in: editor)
        wait(2_000, in: editor)
        editor.textView.insertText("é", replacementRange: NSRange(location: 3, length: 1))
        editor.finishEvent()
        type(" au lait", in: editor)
        assertSteps(["café au lait¦", "¦"], in: editor)
    }

    func testASaveEndsTheStepAndUndoReturnsToTheSavedText() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("galley-undo-\(UUID().uuidString).md")
        try Data("- one\n".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let editor = openEditor("")
        try editor.controller.loadFile(at: url)
        editor.controller.stopWatching()
        type("ab", in: editor)
        _ = try await editor.controller.saveDocument()
        type("cd", in: editor)
        XCTAssertEqual(editor.controller.bufferSyncState?.isDirty, true)
        editor.undo()
        XCTAssertEqual(editor.text, "ab- one\n")
        XCTAssertEqual(editor.controller.bufferSyncState?.isDirty, false)
    }

    func testAReloadEndsTheStepAlsoWhenTheCaretStays() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("galley-undo-\(UUID().uuidString).md")
        try Data("text\n".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let editor = openEditor("")
        try editor.controller.loadFile(at: url)
        editor.controller.stopWatching()
        type("ab", in: editor)
        try Data("abnew\n".utf8).write(to: url)
        _ = try await editor.controller.reloadFromDisk()
        XCTAssertEqual(editor.marked, "ab¦new\n")
        type("c", in: editor)
        editor.undo()
        XCTAssertEqual(editor.marked, "ab¦new\n")
    }

    /// An edit with an undo step of its own that NSTextView knows nothing about and that leaves the caret alone.
    func testAnEditNextToTheTextViewEndsTheStep() {
        let editor = openEditor("\nend")
        type("ab", in: editor)
        let storage = editor.textView.galleyTextStorage
        editor.textView.undoManager!.registerUndo(withTarget: storage) { storage in
            storage.replaceCharacters(in: NSRange(location: 3, length: 3), with: "end")
        }
        storage.replaceCharacters(in: NSRange(location: 3, length: 3), with: "END")
        editor.finishEvent()
        type("c", in: editor)
        XCTAssertEqual(editor.text, "abc\nEND")
        editor.undo()
        XCTAssertEqual(editor.text, "ab\nEND")
        editor.undo()
        XCTAssertEqual(editor.text, "ab\nend")
        editor.undo()
        XCTAssertEqual(editor.text, "\nend")
    }

    // MARK: - Compositions and predictions

    func testADeadKeyStaysInTheStepAndCanStartASentence() {
        let editor = openEditor("")
        type("un caf", in: editor)
        editor.compose("´")
        editor.finishEvent()
        wait(1_500, in: editor)
        type("é. ", in: editor)
        editor.compose("´")
        editor.finishEvent()
        type("était", in: editor)
        assertSteps(["un café. était¦", "un café. ¦", "¦"], in: editor)
    }

    func testAnInputMethodCompositionIsNeverSplit() {
        for commitsItself in [false, true] {
            let editor = openEditor("")
            type("a. ", in: editor)
            for reading in ["n", "に", "にほ", "日本"] {
                editor.compose(reading)
                editor.finishEvent()
                wait(1_500, in: editor)
            }
            if commitsItself {
                editor.type("日本")
            } else {
                editor.press(.enter)
            }
            type("語", in: editor)
            assertSteps(["a. 日本語¦", "a. ¦", "¦"], in: editor)
        }
    }

    private func openSavedFile(_ text: String) throws -> EditorHarness {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("galley-undo-\(UUID().uuidString).md")
        try Data(text.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let editor = openEditor("")
        try editor.controller.loadFile(at: url)
        editor.controller.stopWatching()
        return editor
    }

    private func predict(_ text: String, in editor: EditorHarness) {
        editor.textView.predict(text)
        editor.finishEvent()
    }

    /// A prediction is marked text too, but a pause under it still ends the step, and Undo never leaves it behind.
    func testAPredictionIsNeitherTypedNorAComposition() {
        let editor = openEditor("")
        type("The we", in: editor)
        predict("ather", in: editor)
        wait(1_200, in: editor)
        type("a", in: editor)
        predict("ther", in: editor)
        type("ther", in: editor)
        assertSteps(["The weather¦", "The we¦", "¦"], in: editor)
    }

    func testUndoAndRedoNeverBringAPredictionBack() {
        let editor = openEditor("")
        type("The we", in: editor)
        predict("ather", in: editor)
        editor.undo()
        XCTAssertEqual(editor.marked, "¦")
        predict("ather", in: editor)
        editor.redo()
        XCTAssertEqual(editor.marked, "The we¦")
        assertSteps(["The we¦", "¦"], in: editor)
    }

    /// Tab, for example, takes a prediction by ending the marked text. AppKit can also send it as typed text.
    func testATakenPredictionIsTypedText() {
        for takesIt: (EditorHarness) -> Void in [
            { $0.textView.unmarkText() },
            { $0.textView.insertText("ather", replacementRange: $0.textView.markedRange()) }
        ] {
            let editor = openEditor(" today")
            type("The we", in: editor)
            predict("ather", in: editor)
            takesIt(editor)
            editor.finishEvent()
            type(" is", in: editor)
            assertSteps(["The weather is¦ today", "¦ today"], in: editor)
        }
    }

    func testMovingTheCaretAwayFromAPredictionKeepsUndoInPlace() {
        let editor = openEditor(" today")
        type("The we", in: editor)
        predict("ather", in: editor)
        editor.select(NSRange(location: 0, length: 0))
        XCTAssertFalse(editor.textView.hasMarkedText())
        let left = editor.text
        editor.compose("´")
        editor.finishEvent()
        type("é", in: editor)
        XCTAssertEqual(editor.text, "é" + left)
        editor.undo()
        XCTAssertEqual(editor.text, left)
        editor.undo()
        XCTAssertEqual(editor.text, " today")
        XCTAssertFalse(editor.textView.undoManager!.canUndo)
        editor.redo()
        XCTAssertEqual(editor.text, left)
    }

    func testAPredictionThatNobodyTookLeavesNoStepAndNoUnsavedText() throws {
        let editor = try openSavedFile("text\n")
        predict("ather", in: editor)
        predict("", in: editor)
        XCTAssertEqual(editor.text, "text\n")
        XCTAssertFalse(editor.textView.undoManager!.canUndo)
        XCTAssertEqual(editor.controller.bufferSyncState?.isDirty, false)
        predict("here", in: editor)
        type("a", in: editor)
        XCTAssertEqual(editor.controller.bufferSyncState?.isDirty, true)
        editor.undo()
        XCTAssertEqual(editor.text, "text\n")
        XCTAssertFalse(editor.textView.undoManager!.canUndo)
        XCTAssertEqual(editor.controller.bufferSyncState?.isDirty, false)
    }

    /// Whatever happens to the marked text, only the letters of the prediction may ever be left out.
    func testOtherLettersInThePlaceOfAPredictionAreText() throws {
        let editor = try openSavedFile("text\n")
        predict("ather", in: editor)
        editor.textView.galleyTextStorage.replaceCharacters(in: editor.textView.markedRange(), with: "other")
        XCTAssertEqual(editor.controller.bufferSyncState?.isDirty, true)
        XCTAssertEqual(editor.controller.textToKeep.fullString(), "othertext\n")
        XCTAssertEqual(editor.controller.requestSave().text, "othertext\n")
        editor.window.makeFirstResponder(nil)
        XCTAssertEqual(editor.text, "othertext\n")
    }

    func testAPredictionGoesAwayWithTheFocus() throws {
        let editor = try openSavedFile("text\n")
        predict("ather", in: editor)
        editor.window.makeFirstResponder(nil)
        XCTAssertEqual(editor.text, "text\n")
        XCTAssertFalse(editor.textView.hasMarkedText())
        XCTAssertFalse(editor.textView.undoManager!.canUndo)
        XCTAssertEqual(editor.controller.bufferSyncState?.isDirty, false)
    }

    /// An empty undo step is fine. Typed text that counts as saved is not.
    func testAnEditAfterACompositionThatChangedNothingIsUnsaved() throws {
        let nowhere = NSRange(location: NSNotFound, length: 0)
        let ways: [(name: String, compose: (EditorHarness) -> Void)] = [
            ("the same text in one event", {
                $0.textView.setMarkedText("公園", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 2))
                $0.textView.insertText("公園", replacementRange: nowhere)
            }),
            ("given up in one event", {
                $0.compose("n")
                $0.compose("")
            }),
            ("given up", {
                $0.compose("n")
                $0.finishEvent()
                $0.compose("")
            })
        ]
        for (name, compose) in ways {
            let editor = try openSavedFile("公園 end\n")
            editor.select(NSRange(location: 6, length: 0))
            type("x", in: editor)
            editor.select(NSRange(location: 2, length: 0))
            wait(2_000, in: editor)
            compose(editor)
            editor.finishEvent()
            XCTAssertEqual(editor.text, "公園 endx\n", name)
            XCTAssertEqual(editor.controller.bufferSyncState?.isDirty, true, name)
            XCTAssertEqual(editor.textView.undoManager?.isUndoRegistrationEnabled, true, name)
            type("abc", in: editor)
            while editor.textView.undoManager!.canUndo {
                editor.undo()
            }
            XCTAssertEqual(editor.text, "公園 end\n", name)
            while editor.textView.undoManager!.canRedo {
                editor.redo()
            }
            XCTAssertEqual(editor.text, "公園abc endx\n", name)
        }
    }

    /// The composition replaced text, or it gave some. Then Undo has something to bring back.
    func testACompositionThatChangedTheTextIsAStep() {
        let editor = openEditor("one two")
        editor.select(NSRange(location: 4, length: 3))
        editor.compose("に")
        editor.finishEvent()
        editor.compose("")
        editor.finishEvent()
        XCTAssertEqual(editor.text, "one ")
        editor.undo()
        XCTAssertEqual(editor.text, "one two")
        editor.select(NSRange(location: 0, length: 3))
        editor.compose("123")
        editor.finishEvent()
        type("456", in: editor)
        XCTAssertEqual(editor.text, "456 two")
        editor.undo()
        XCTAssertEqual(editor.text, "one two")
    }

    private enum Commit: CaseIterable {
        case insertText, unmarkText, enter
    }

    /// An input method can take text again that is already there.
    func testACompositionOverTextIsAStep() throws {
        let cases: [(old: String, new: String)] = [
            ("公園", "講演"), ("公園", "公"), ("公園", "公演会"), ("e", "é"), ("\u{212B}", "\u{C5}"), ("公園", "公園")
        ]
        for (old, new) in cases {
            for commit in Commit.allCases {
                for isSelected in [false, true] {
                    let name = "\(old) to \(new), \(commit), selected \(isSelected)"
                    let before = "x \(old) end\n"
                    let after = "x \(new) end\n"
                    let editor = try openSavedFile(before)
                    let range = NSRange(location: 2, length: old.utf16.count)
                    let nowhere = NSRange(location: NSNotFound, length: 0)
                    editor.select(isSelected ? range : NSRange(location: NSMaxRange(range), length: 0))
                    for (index, text) in ["ん", new].enumerated() {
                        editor.textView.setMarkedText(
                            text,
                            selectedRange: NSRange(location: text.utf16.count, length: 0),
                            replacementRange: isSelected || index > 0 ? nowhere : range
                        )
                        editor.finishEvent()
                    }
                    switch commit {
                    case .insertText: editor.type(new)
                    case .unmarkText: editor.textView.unmarkText()
                    case .enter: editor.press(.enter)
                    }
                    editor.finishEvent()
                    func assertText(_ expected: String, _ place: String) {
                        // Swift takes the two ways to write `Å` for the same.
                        XCTAssertEqual(Array(editor.text.utf16), Array(expected.utf16), "\(name), \(place)")
                    }
                    let isEdit = Array(old.utf16) != Array(new.utf16)
                    assertText(after, "committed")
                    XCTAssertTrue(editor.controller.bufferSyncState?.isDirty == true || !isEdit, name)
                    XCTAssertTrue(editor.textView.undoManager!.canUndo || !isEdit, name)
                    guard isEdit else {
                        continue
                    }
                    editor.undo()
                    assertText(before, "undo")
                    XCTAssertEqual(editor.controller.bufferSyncState?.isDirty, false, name)
                    editor.redo()
                    assertText(after, "redo")
                }
            }
        }
    }

    func testAYankIsAStepOfItsOwn() {
        let editor = openEditor("")
        type("ab", in: editor)
        command(#selector(NSResponder.deleteToBeginningOfLine(_:)), in: editor)
        type("cd ", in: editor)
        command(#selector(NSResponder.yank(_:)), in: editor)
        type("e", in: editor)
        assertSteps(["cd abe¦", "cd ab¦", "cd ¦", "¦", "ab¦", "¦"], in: editor)
    }

    // MARK: - Undo and Redo

    func testUndoOfReturnBringsTheSelectionBack() {
        for text in ["---\ntitle: one two\n---\n", "one two three\n", "- one two\n", "```\none two\n```\n"] {
            let editor = openEditor(text)
            editor.select(editor.range("two"))
            let before = editor.marked
            editor.press(.enter)
            let after = editor.marked
            XCTAssertNotEqual(after, before)
            editor.undo()
            XCTAssertEqual(editor.marked, before)
            editor.redo()
            XCTAssertEqual(editor.marked, after)
        }
    }

    /// The text comes back with the caret far below, and its beginning lies outside the lines around that.
    func testUndoOfALongDeletionBringsTheLookBackAboveIt() {
        let lines = (0..<150).map { "Line \($0) of the log.\n\n" }.joined()
        for (block, start) in [
            ("| Name | Kind |\n| --- | --- |\n| a much longer name | two |\n| c | d |\n", "two |"),
            ("Some **bold words** here\n", "words"),
            ("```swift\nlet a = 1\nlet b = 2\n```\n", "let b")
        ] {
            let editor = openEditor("Top\n\n" + block + "\n" + lines)
            func look() -> Shot {
                editor.select(NSRange(location: 0, length: 0))
                editor.textView.scrollToBeginningOfDocument(nil)
                editor.layout()
                let fragments = block.split(separator: "\n").map { editor.fragment(of: String($0)) }
                return Shot(of: fragments, appearance: editor.textView.effectiveAppearance)
            }
            let before = look()
            let from = editor.range(start).location
            editor.select(NSRange(location: from, length: editor.range("Line 140").location - from))
            command(#selector(NSResponder.deleteBackward(_:)), in: editor)
            editor.undo()
            XCTAssertEqual(look().rows(differingFrom: before), [], block)
        }
    }

    func testTypingAfterUndoOrRedoIsAStepOfItsOwn() {
        let editor = openEditor("")
        type("ab", in: editor)
        wait(1_000, in: editor)
        type("cd", in: editor)
        editor.undo()
        type("e", in: editor)
        editor.undo()
        XCTAssertEqual(editor.marked, "ab¦")
        editor.redo()
        type("f", in: editor)
        assertSteps(["abef¦", "abe¦", "ab¦", "¦"], in: editor)
    }

    private static let paragraphs = (0..<900).map { "Paragraph \($0) with **some** words in it.\n\n" }.joined()

    private func assertCaretIsOnScreen(
        at offset: Int,
        in editor: EditorHarness,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: offset, length: 0), file: file, line: line)
        let frame = editor.frame(at: offset)
        XCTAssertTrue(
            editor.textView.visibleRect.contains(NSPoint(x: frame.minX, y: frame.midY)),
            "\(frame) is outside \(editor.textView.visibleRect)",
            file: file,
            line: line
        )
    }

    func testUndoAndRedoShowTheChange() {
        for text in [Self.paragraphs, String(repeating: Self.paragraphs, count: 6)] {
            let editor = openEditor(text)
            let place = editor.range("Paragraph 450").location
            editor.select(NSRange(location: place, length: 0))
            editor.textView.scrollRangeToVisible(NSRange(location: place, length: 0))
            editor.layout()
            type("Typed ", in: editor)
            backspace(editor)
            for away in [0, editor.text.utf16.count] {
                editor.select(NSRange(location: away, length: 0))
                editor.textView.scrollRangeToVisible(NSRange(location: away, length: 0))
                editor.layout()
                editor.undo()
                assertCaretIsOnScreen(at: place + 6, in: editor)
                editor.select(NSRange(location: away, length: 0))
                editor.textView.scrollRangeToVisible(NSRange(location: away, length: 0))
                editor.layout()
                editor.redo()
                assertCaretIsOnScreen(at: place + 5, in: editor)
            }
        }
    }

    func testUndoLeavesThePageAloneWhenTheChangeIsOnScreen() {
        let editor = openEditor(Self.paragraphs)
        let place = editor.range("Paragraph 450").location
        editor.select(NSRange(location: place, length: 0))
        editor.textView.scrollRangeToVisible(NSRange(location: place, length: 0))
        editor.layout()
        type("Typed", in: editor)
        for shift in [CGFloat(40), 200] {
            let clipView = editor.controller.scrollView.contentView
            clipView.scroll(to: NSPoint(x: 0, y: editor.frame(at: place).minY - shift))
            editor.controller.scrollView.reflectScrolledClipView(clipView)
            editor.layout()
            let page = editor.scrollY
            editor.undo()
            XCTAssertEqual(editor.scrollY, page, accuracy: 0.5)
            editor.redo()
            XCTAssertEqual(editor.scrollY, page, accuracy: 0.5)
        }
    }

    func testUndoBelongsToTheWorkspaceOnScreen() throws {
        TestApplication.start()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("galley-undo-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let controller = MainWindowController(
            contentRect: NSRect(x: 0, y: 0, width: 1_200, height: 760),
            autoWatchFiles: false,
            sessionStore: SessionStore(fileURL: base.appendingPathComponent("session.json"))
        )
        defer {
            controller.shutdownWorkspaces()
            controller.close()
        }
        func type(_ text: String) {
            let textView = controller.editorController.textView
            textView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            RunLoop.current.run(until: Date())
        }
        var text: String { controller.editorController.textView.galleyTextStorage.string }
        var undoManager: UndoManager { controller.editorController.textView.undoManager! }

        var workspaces: [WorkspaceID] = []
        for name in ["A", "B"] {
            let folder = base.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("\(name)\n".utf8).write(to: folder.appendingPathComponent("README.md"))
            workspaces.append(try controller.openWorkspace(at: folder).id)
            type("typed ")
        }
        undoManager.undo()
        XCTAssertEqual(text, "B\n")
        XCTAssertFalse(undoManager.canUndo)
        _ = try controller.selectWorkspace(id: workspaces[0])
        XCTAssertEqual(text, "typed A\n")
        undoManager.undo()
        XCTAssertEqual(text, "A\n")
        undoManager.redo()
        XCTAssertEqual(text, "typed A\n")
    }
}
