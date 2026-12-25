import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

extension EditorHarness {
    var find: FindController { controller.find }
    var bar: FindBarView { controller.find.bar }
    var count: String { bar.statusLabel.stringValue }
    var selection: NSRange { textView.selectedRange() }
    var selectedText: String { (text as NSString).substring(with: selection) }
    var fieldEditor: NSTextView? { window.firstResponder as? NSTextView }
    var highlighted: [String] { highlights.ranges.map { (text as NSString).substring(with: $0.nsRange) } }
    var highlights: MatchHighlights { controller.layoutManagerDelegate.matchHighlights }

    func typeInField(_ text: String) {
        for character in text {
            fieldEditor!.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
            finishEvent()
        }
        layout()
    }

    func openFind(_ query: String, replacement: String? = nil, _ options: DocumentSearchOptions = []) {
        startFind(query, replacement: replacement, options)
        waitForSearch()
    }

    /// For `async` tests, with `searchEnds` behind it.
    func startFind(_ query: String, replacement: String? = nil, _ options: DocumentSearchOptions = []) {
        find.open(showingReplace: replacement != nil)
        if options.contains(.caseSensitive) { bar.caseButton.performClick(nil) }
        if options.contains(.wholeWord) { bar.wholeWordButton.performClick(nil) }
        if options.contains(.regularExpression) { bar.regularExpressionButton.performClick(nil) }
        window.makeFirstResponder(bar.queryField)
        typeInField(query)
        if let replacement {
            window.makeFirstResponder(bar.replacementField)
            typeInField(replacement)
        }
    }

    /// Not in an `async` test. That one holds the main actor, where the search ends, and this waits until the deadline.
    func waitForSearch() {
        let deadline = Date(timeIntervalSinceNow: 20)
        repeat {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        } while !find.isUpToDate && Date() < deadline
        layout()
    }

    func searchEnds() async throws {
        for _ in 0..<4_000 where !find.isUpToDate {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(find.isUpToDate, "the search never ended")
    }

    func waitForScrolling() {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        layout()
    }

    /// Starts a search for `cat` that is slow in `slowText`.
    func startSlowSearch(replacement: String) {
        find.startSlowSearch(replacement: replacement)
    }

    func waitUntilASlowSearchWouldHaveEnded() {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 2))
        layout()
    }

    static let slowText = slowText(22)
    /// Every further letter doubles the time.
    static func slowText(_ letters: Int) -> String {
        "x\n" + String(repeating: "a", count: letters) + "b\ncat cat\n"
    }

    var currentMatchIsVisible: Bool {
        let frames = controller.selectionFrames(for: selection)
        return frames.contains { $0.width > 1 && textView.visibleRect.contains($0) }
    }
}

extension FindController {
    func startSlowSearch(replacement: String) {
        open(showingReplace: true)
        bar.regularExpressionButton.state = .on
        bar.replacementField.stringValue = replacement
        bar.query = "(a+)+$|cat"
        findBarQueryDidChange(bar)
        XCTAssertFalse(isUpToDate)
    }
}

@MainActor
final class FindEditorTests: XCTestCase {
    private let numbered = (1...2_000).map { "Line \($0) has a word in it." }.joined(separator: "\n") + "\n"

    // MARK: Opening

    func testCommandFFillsTheFieldFromAOneLineSelection() {
        let editor = openEditor("alpha beta\nalpha gamma\nalpha delta\n")
        editor.select(NSRange(location: 11, length: 5))
        editor.find.open()
        XCTAssertEqual(editor.bar.query, "alpha")
        XCTAssertEqual(editor.count, "2 of 3")
        XCTAssertEqual(editor.fieldEditor?.selectedRange(), NSRange(location: 0, length: 5))

        editor.press(.escape)
        editor.select(NSRange(location: 0, length: 16))
        editor.find.open()
        XCTAssertEqual(editor.bar.query, "alpha", "a selection of two lines keeps the last query")
    }

    func testCommandFAgainSelectsTheQuery() {
        let editor = openEditor("one two three\n")
        editor.openFind("two")
        editor.fieldEditor?.setSelectedRange(NSRange(location: 3, length: 0))
        editor.find.open()
        XCTAssertEqual(editor.fieldEditor?.selectedRange(), NSRange(location: 0, length: 3))
        XCTAssertEqual(editor.bar.query, "two")
    }

    func testASelectionIsEscapedWhenPatternsAreOn() {
        let editor = openEditor("cost (net) 1.5\ncost xnetx 1x5\n")
        editor.openFind("cost", .regularExpression)
        editor.press(.escape)
        editor.select(editor.range("(net) 1.5"))
        editor.find.open()
        editor.waitForSearch()
        XCTAssertEqual(editor.bar.query, #"\(net\) 1\.5"#)
        XCTAssertEqual(editor.count, "1 of 1")
    }

    func testTheFirstMatchShownIsTheOneNearestTheCaret() {
        let editor = openEditor("word a\nword b\nword c\nword d\n")
        editor.select(NSRange(location: 9, length: 0))
        editor.openFind("word")
        XCTAssertEqual(editor.count, "3 of 4")
        XCTAssertEqual(editor.selection.location, 14)
    }

    func testTypingMoreKeepsSearchingFromTheCaret() {
        let editor = openEditor("start\nca\ncat\ncar\ncart\n")
        editor.select(NSRange(location: 2, length: 0))
        editor.openFind("ca")
        XCTAssertEqual(editor.selection.location, 6)
        editor.typeInField("r")
        XCTAssertEqual(editor.selection, editor.range("car"))
        XCTAssertEqual(editor.count, "1 of 2")
    }

    // MARK: Stepping

    func testReturnStepsBothWaysAndWraps() {
        let editor = openEditor("word a\nword b\nword c\n")
        editor.openFind("word")
        var counts = [editor.count]
        for key in [EditorHarness.Key.enter, .enter, .enter, .shiftEnter, .shiftEnter] {
            editor.press(key)
            counts.append(editor.count)
        }
        XCTAssertEqual(counts, ["1 of 3", "2 of 3", "3 of 3", "1 of 3", "3 of 3", "2 of 3"])
        XCTAssertEqual(editor.text, "word a\nword b\nword c\n")
        XCTAssertTrue(editor.fieldEditor?.isDescendant(of: editor.bar.queryField) == true, "the field keeps the focus")
        XCTAssertEqual(editor.fieldEditor?.selectedRange(), NSRange(location: 4, length: 0), "and its caret")
    }

    func testSteppingFromTheEditorStartsAtTheCaret() {
        let editor = openEditor("word a\nword b\nword c\nword d\n")
        editor.openFind("word")
        editor.window.makeFirstResponder(editor.textView)
        editor.select(NSRange(location: 16, length: 0))
        XCTAssertEqual(editor.count, "4 matches")
        XCTAssertFalse(editor.textView.selectedTextAttributes.isEmpty)
        editor.find.step(.forward)
        XCTAssertTrue(editor.textView.selectedTextAttributes.isEmpty, "the highlight takes the place of the selection color")
        XCTAssertEqual(editor.count, "4 of 4")
        editor.select(NSRange(location: 16, length: 0))
        editor.find.step(.backward)
        XCTAssertEqual(editor.count, "2 of 4", "the caret is inside the third match")
        XCTAssertTrue(editor.window.firstResponder === editor.textView, "stepping leaves the focus alone")
    }

    func testSteppingWorksAfterTheBarIsClosedAndOpensItWithoutAQuery() {
        let editor = openEditor("word a\nword b\n")
        editor.find.step(.forward)
        XCTAssertTrue(editor.find.isOpen)
        editor.typeInField("word")
        editor.press(.escape)
        XCTAssertEqual(editor.selection, NSRange(location: 0, length: 0))
        for location in [0, 7] {
            editor.find.step(.forward)
            XCTAssertFalse(editor.find.isOpen)
            XCTAssertEqual(editor.selection, NSRange(location: location, length: 4))
        }
        XCTAssertTrue(editor.highlights.ranges.isEmpty)
    }

    func testEmptyMatchesAreCountedAndSteppedOneByOne() {
        let editor = openEditor("a\n\nb\n")
        editor.openFind("^", .regularExpression)
        XCTAssertEqual(editor.count, "1 of 3")
        editor.press(.enter)
        XCTAssertEqual(editor.selection, NSRange(location: 2, length: 0))
        editor.press(.enter)
        XCTAssertEqual(editor.selection, NSRange(location: 3, length: 0))
        editor.press(.enter)
        XCTAssertEqual(editor.selection, NSRange(location: 0, length: 0))
    }

    func testSteppingRevealsMatchesInHiddenText() {
        let table = "| Name | Link |\n| --- | --- |\n| cell | [site](https://hidden.example) |\n"
        let editor = openEditor("Intro\n\nSome **bold** text and [a link](https://hidden.example/path).\n\n\(table)\nEnd\n")
        editor.openFind("hidden.example")
        XCTAssertEqual(editor.count, "1 of 2, 2 hidden")
        XCTAssertTrue(editor.currentMatchIsVisible, "in a link's address")
        editor.press(.enter)
        editor.waitForScrolling()
        XCTAssertEqual(editor.count, "2 of 2, 2 hidden")
        XCTAssertTrue(editor.currentMatchIsVisible, "in a link's address in a table")

        editor.bar.query = ""
        editor.window.makeFirstResponder(editor.bar.queryField)
        editor.typeInField("**")
        XCTAssertEqual(editor.count, "1 of 2")
        XCTAssertTrue(editor.currentMatchIsVisible, "a bold marker")
    }

    func testAMatchFarAwayIsScrolledToTheMiddle() {
        for (query, options) in [("Line 1500 ", DocumentSearchOptions()), ("(?=1500 )", .regularExpression)] {
            let editor = openEditor(numbered)
            editor.openFind(query, options)
            editor.waitForScrolling()
            XCTAssertEqual(editor.count, "1 of 1")
            let line = editor.frame(at: editor.selection.location)
            let visible = editor.textView.visibleRect
            XCTAssertEqual(line.midY, visible.midY, accuracy: 1, query)
        }
    }

    func testAMatchFarAwayIsCenteredAtOnceWithoutAnimation() {
        let editor = openEditor(numbered)
        editor.window.orderOut(nil)
        editor.controller.jump(to: editor.range("Line 1500 "), placing: .center)
        let line = editor.frame(at: editor.range("Line 1500 ").location)
        XCTAssertEqual(line.midY, editor.textView.visibleRect.midY, accuracy: 1)
    }

    func testAStallDoesNotLeaveTheScrollingUnfinished() {
        let editor = openEditor(numbered)
        editor.controller.jump(to: editor.range("Line 1500 "), placing: .center)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
        Thread.sleep(forTimeInterval: 0.5)
        editor.waitForScrolling()
        let line = editor.frame(at: editor.range("Line 1500 ").location)
        XCTAssertEqual(line.midY, editor.textView.visibleRect.midY, accuracy: 1)
    }

    func testANewDocumentStopsTheScrollingInTheOldOne() {
        let editor = openEditor(numbered)
        editor.controller.jump(to: editor.range("Line 1500 "), placing: .center)
        editor.controller.loadDocument(text: numbered, stabilize: true)
        editor.waitForScrolling()
        XCTAssertEqual(editor.scrollY, 0)
    }

    // MARK: Closing

    func testEscapeReturnsToTheExactPlace() {
        let editor = openEditor(numbered)
        editor.select(NSRange(location: 40, length: 3))
        let scrollY = editor.scrollY
        editor.find.open()
        editor.fieldEditor?.selectAll(nil)
        editor.typeInField("Line 1500 ")
        editor.waitForScrolling()
        XCTAssertNotEqual(editor.selection, NSRange(location: 40, length: 3))
        editor.press(.escape)
        XCTAssertFalse(editor.find.isOpen)
        XCTAssertEqual(editor.selection, NSRange(location: 40, length: 3))
        XCTAssertEqual(editor.scrollY, scrollY, accuracy: 0.01)
        XCTAssertTrue(editor.window.firstResponder === editor.textView)
        XCTAssertTrue(editor.highlights.ranges.isEmpty)
    }

    func testEscapeAfterMovingTheCaretStaysThere() {
        let editor = openEditor("word a\nword b\nword c\n")
        editor.openFind("word")
        editor.window.makeFirstResponder(editor.textView)
        editor.select(NSRange(location: 12, length: 0))
        editor.window.makeFirstResponder(editor.bar.queryField)
        editor.press(.escape)
        XCTAssertEqual(editor.selection, NSRange(location: 12, length: 0))
    }

    func testEscapeAfterSteppingStaysOnTheMatch() {
        let editor = openEditor("word a\nword b\nword c\n")
        editor.openFind("word", replacement: "x")
        editor.window.makeFirstResponder(editor.bar.queryField)
        editor.press(.enter)
        editor.window.makeFirstResponder(editor.bar.replacementField)
        editor.press(.escape)
        XCTAssertEqual(editor.selection, NSRange(location: 7, length: 4))
        XCTAssertTrue(editor.window.firstResponder === editor.textView)
    }

    func testOpeningAndClosingLeavesTheTextWhereItIs() {
        let editor = openEditor(numbered)
        func screenY(_ offset: Int) -> CGFloat {
            editor.textView.convert(editor.frame(at: offset), to: nil).minY
        }
        editor.controller.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 3_000))
        editor.layout()
        let offset = editor.range("Line 130 ").location
        let before = screenY(offset)
        editor.find.open()
        XCTAssertEqual(screenY(offset), before, accuracy: 0.01)
        editor.find.open(showingReplace: true)
        XCTAssertEqual(screenY(offset), before, accuracy: 0.01)
        editor.press(.escape)
        XCTAssertEqual(screenY(offset), before, accuracy: 0.01)

        editor.controller.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 5))
        let nearTop = screenY(0)
        editor.find.open()
        XCTAssertEqual(screenY(0), nearTop, accuracy: 0.01, "almost at the top")
        editor.press(.escape)
        XCTAssertEqual(screenY(0), nearTop, accuracy: 0.01)

        editor.controller.scrollView.contentView.scroll(to: .zero)
        let top = screenY(0)
        editor.find.open()
        XCTAssertEqual(screenY(0), top, accuracy: 0.01, "at the top the bar covers the first lines")
        editor.press(.escape)
        XCTAssertEqual(screenY(0), top, accuracy: 0.01)
    }

    // MARK: Fields

    func testReturnAndTabInTheFieldsStayInTheFields() {
        let editor = openEditor("- item\n- item\n")
        editor.openFind("item", replacement: "x")
        editor.window.makeFirstResponder(editor.bar.queryField)
        editor.press(.tab)
        XCTAssertTrue(editor.fieldEditor?.isDescendant(of: editor.bar.replacementField) == true)
        editor.press(.backtab)
        XCTAssertTrue(editor.fieldEditor?.isDescendant(of: editor.bar.queryField) == true)
        editor.press(.enter)
        XCTAssertEqual(editor.text, "- item\n- item\n")
        XCTAssertEqual(editor.bar.query, "item")
    }

    func testComposingInTheFieldSearchesOnlyWhenCommitted() {
        let editor = openEditor("東京と京都\n東京\n")
        editor.find.open()
        let field = editor.fieldEditor!
        let anywhere = NSRange(location: NSNotFound, length: 0)
        field.setMarkedText("とうきょう", selectedRange: NSRange(location: 5, length: 0), replacementRange: anywhere)
        editor.bar.controlTextDidChange(
            Notification(name: NSControl.textDidChangeNotification, object: editor.bar.queryField)
        )
        XCTAssertEqual(editor.count, "")
        editor.find.open()
        XCTAssertTrue(field.hasMarkedText(), "Cmd+F does not end the composition")
        field.insertText("東京", replacementRange: anywhere)
        XCTAssertEqual(editor.bar.query, "東京")
        XCTAssertEqual(editor.count, "1 of 2")
    }

    func testUndoInTheFieldUndoesTheTypingThere() {
        let editor = openEditor("word\n")
        editor.type("typed ")
        editor.openFind("word")
        editor.bar.undo(nil)
        editor.finishEvent()
        XCTAssertNotEqual(editor.bar.query, "word")
        XCTAssertEqual(editor.text, "typed word\n")
    }

    func testClosingShowsTheSelectionAndLeavesNothingRunning() {
        let editor = openEditor("word a\nword b\n")
        editor.openFind("word")
        editor.press(.enter)
        XCTAssertTrue(editor.textView.selectedTextAttributes.isEmpty)
        editor.press(.escape)
        XCTAssertEqual(editor.selectedText, "word")
        XCTAssertFalse(editor.textView.selectedTextAttributes.isEmpty)

        let searching = openEditor(EditorHarness.slowText)
        searching.startSlowSearch(replacement: "dog")
        searching.find.findBarReplaceAll(searching.bar)
        searching.find.close()
        searching.waitUntilASlowSearchWouldHaveEnded()
        XCTAssertEqual(searching.text, EditorHarness.slowText)
        XCTAssertFalse(searching.find.isUpToDate, "the search was cancelled")
    }

    func testEscapeStopsTheScrollingUnderWay() {
        for start in [CGFloat(0), 3_000] {
            let editor = openEditor(numbered)
            editor.controller.scrollView.contentView.scroll(to: NSPoint(x: 0, y: start))
            editor.layout()
            let line = editor.textView.characterIndexForInsertion(at: NSPoint(x: 200, y: start + 300))
            editor.select(NSRange(location: line, length: 0))
            func screenY() -> CGFloat {
                editor.textView.convert(editor.frame(at: line), to: nil).minY
            }
            let before = screenY()
            editor.find.open()
            editor.typeInField("Line 1500 ")
            XCTAssertNotEqual(screenY(), before)
            editor.press(.escape)
            editor.waitForScrolling()
            XCTAssertEqual(editor.selection, NSRange(location: line, length: 0))
            XCTAssertEqual(screenY(), before, accuracy: 0.01, "started at \(start)")
        }
    }

    // MARK: Editing while the bar is open

    func testTypingInTheDocumentMovesTheHighlightsAndRecounts() {
        let editor = openEditor("word a\nword b\nword c\n")
        editor.openFind("word")
        editor.window.makeFirstResponder(editor.textView)
        editor.select(NSRange(location: 7, length: 0))
        editor.textView.insertText("ab", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(editor.highlighted, ["word", "word", "word"], "at once, before the next search")
        editor.waitForSearch()
        XCTAssertEqual(editor.count, "3 matches")

        editor.textView.insertText(" word", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.find.step(.forward)
        XCTAssertEqual(editor.count, "3 of 4", "stepping never uses matches from before an edit")
        XCTAssertEqual(editor.selectedText, "word")

        editor.textView.insertText("other", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(editor.highlighted, ["word", "word", "word"], "the match that was typed over is gone at once")
    }

    func testALongDocumentIsCountedAgainAfterAnEdit() {
        for options in [DocumentSearchOptions(), .regularExpression] {
            let editor = openEditor(String(repeating: numbered, count: 10))
            editor.openFind("word", options)
            editor.window.makeFirstResponder(editor.textView)
            editor.select(NSRange(location: 0, length: 0))
            editor.type("word ")
            editor.waitForSearch()
            XCTAssertEqual(editor.count, "20,001 matches")
        }
    }

    func testAnEditStopsTheSearchForAPattern() {
        let editor = openEditor(numbered)
        editor.openFind("Line 7 ", .regularExpression)
        editor.window.makeFirstResponder(editor.textView)
        editor.select(NSRange(location: 0, length: 0))
        editor.textView.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.find.step(.forward)
        editor.textView.insertText("y", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.waitForSearch()
        XCTAssertEqual(editor.selection, NSRange(location: 2, length: 0), "the step asked for before the edit is dropped")
        XCTAssertEqual(editor.highlighted, ["Line 7 "])
    }

    func testAnEditWithTheBarClosedDropsTheMatches() {
        let editor = openEditor("word a\nword b\n")
        editor.openFind("word")
        editor.press(.escape)
        editor.find.step(.forward)
        XCTAssertEqual(editor.selection, NSRange(location: 0, length: 4))
        editor.select(NSRange(location: 0, length: 0))
        editor.type("a ")
        editor.find.step(.forward)
        XCTAssertEqual(editor.selection, NSRange(location: 2, length: 4))
        editor.find.step(.forward)
        XCTAssertEqual(editor.selection, NSRange(location: 9, length: 4))
    }

    // MARK: Replacing

    func testEscapeAfterReplacingStaysThere() {
        let editor = openEditor(numbered)
        editor.openFind("Line 1500 ", replacement: "Row 1500 ")
        editor.waitForScrolling()
        func screenY() -> CGFloat {
            editor.textView.convert(editor.frame(at: editor.range("Line 1499 ").location), to: nil).minY
        }
        let before = screenY()
        editor.press(.enter)
        editor.press(.escape)
        XCTAssertEqual(editor.selection, NSRange(location: NSMaxRange(editor.range("Row 1500 ")), length: 0))
        XCTAssertEqual(screenY(), before, accuracy: 0.01)
    }

    func testReplaceGoesOneByOneWithAnUndoStepEach() {
        let editor = openEditor("one cat\ntwo cat\nthree cat\n")
        editor.openFind("cat", replacement: "dog")
        editor.press(.enter)
        XCTAssertEqual(editor.text, "one dog\ntwo cat\nthree cat\n")
        XCTAssertEqual(editor.count, "1 of 2")
        editor.press(.enter)
        XCTAssertEqual(editor.text, "one dog\ntwo dog\nthree cat\n")
        editor.undo()
        XCTAssertEqual(editor.text, "one dog\ntwo cat\nthree cat\n")
        XCTAssertEqual(editor.selection, NSRange(location: 12, length: 3))
        editor.undo()
        XCTAssertEqual(editor.text, "one cat\ntwo cat\nthree cat\n")
    }

    func testReplaceAllIsOneUndoStepFromTheBarOrTheEditor() {
        let original = "cat one\ncat two\n\n| cat | b |\n| --- | --- |\n| c | cat |\n"
        let editor = openEditor(original)
        editor.openFind("cat", replacement: "horse")
        editor.bar.replaceAllButton.performClick(nil)
        editor.finishEvent()
        editor.layout()
        let replaced = original.replacingOccurrences(of: "cat", with: "horse")
        XCTAssertEqual(editor.text, replaced)
        XCTAssertEqual(editor.count, "4 replaced")
        XCTAssertEqual(editor.selection, NSRange(location: 5, length: 0), "no selection is left on the replaced match")
        XCTAssertFalse(editor.bar.nextButton.isEnabled)
        XCTAssertTrue(editor.textView.hasEmptyRenderingAttributes())

        editor.bar.undo(nil)
        editor.finishEvent()
        XCTAssertEqual(editor.text, original)
        editor.redo()
        XCTAssertEqual(editor.text, replaced)
        editor.undo()
        XCTAssertEqual(editor.text, original)
    }

    func testMatchesInsideTheReplacementCanStillBeVisited() {
        let editor = openEditor("cat one\ncat two\n")
        editor.openFind("cat", replacement: "cats")
        editor.bar.replaceAllButton.performClick(nil)
        editor.layout()
        XCTAssertEqual(editor.text, "cats one\ncats two\n")
        XCTAssertEqual(editor.count, "2 replaced")
        XCTAssertEqual(editor.highlighted, ["cat", "cat"])
        editor.bar.nextButton.performClick(nil)
        XCTAssertEqual(editor.count, "2 of 2")
    }

    func testReplaceAllKeepsTheCaretInItsText() {
        let editor = openEditor("cat cat here cat\n")
        editor.openFind("cat", replacement: "horse")
        editor.window.makeFirstResponder(editor.textView)
        editor.select(NSRange(location: 10, length: 0))
        editor.bar.replaceAllButton.performClick(nil)
        XCTAssertEqual(editor.marked, "horse horse he¦re horse\n")
    }

    func testReplacingEmptyMatchesMovesOn() {
        let editor = openEditor("a\nb\n")
        editor.openFind("$", replacement: ";", .regularExpression)
        editor.press(.enter)
        editor.waitForSearch()
        XCTAssertEqual(editor.text, "a;\nb\n")
        editor.press(.enter)
        editor.waitForSearch()
        XCTAssertEqual(editor.text, "a;\nb;\n")
    }

    func testNothingIsReplacedWhileComposingInAField() {
        func compose(in editor: EditorHarness, _ field: NSTextField) {
            editor.window.makeFirstResponder(field)
            editor.fieldEditor!.setMarkedText(
                "か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)
            )
        }
        for field in [\FindBarView.queryField, \.replacementField] {
            let editor = openEditor("cat cat\n")
            editor.openFind("cat", replacement: "dog")
            compose(in: editor, editor.bar[keyPath: field])
            editor.bar.replaceButton.performClick(nil)
            editor.bar.replaceAllButton.performClick(nil)
            XCTAssertEqual(editor.text, "cat cat\n")
            XCTAssertTrue(editor.fieldEditor!.hasMarkedText())

        }

        for replace in [FindController.findBarReplace, FindController.findBarReplaceAll] {
            for composesFirst in [true, false] {
                let waiting = openEditor(EditorHarness.slowText)
                waiting.select(waiting.range("cat"))
                waiting.startSlowSearch(replacement: "dog")
                if composesFirst {
                    compose(in: waiting, waiting.bar.replacementField)
                    replace(waiting.find)(waiting.bar)
                    waiting.fieldEditor!.unmarkText()
                } else {
                    replace(waiting.find)(waiting.bar)
                    compose(in: waiting, waiting.bar.replacementField)
                }
                XCTAssertFalse(waiting.find.isUpToDate)
                waiting.waitForSearch()
                XCTAssertEqual(waiting.text, EditorHarness.slowText, "composes first: \(composesFirst)")
            }
        }
    }

    func testAnEditIsOnlyAppliedToTheTextItWasComputedFor() {
        let editor = openEditor("cat dog\n")
        let edit = DocumentSearchEdit(range: UTF16Range(nsRange: editor.range("dog"))!, replacement: "bird")
        let revision = editor.controller.editRevision
        func apply(for revision: UInt64) -> Bool {
            editor.controller.applySearchEdit(
                edit, computedFor: revision, actionName: "Replace", selection: NSRange(location: 0, length: 0)
            )
        }
        editor.select(editor.range("cat"))
        editor.type("cow")
        XCTAssertFalse(apply(for: revision))
        XCTAssertEqual(editor.text, "cow dog\n")
        XCTAssertTrue(apply(for: editor.controller.editRevision))
        XCTAssertEqual(editor.text, "cow bird\n")

        let emptied = openEditor("cat cat\n")
        emptied.openFind("cat", replacement: "dog")
        let storage = emptied.textView.galleyTextStorage
        storage.delegate = nil
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: "")
        emptied.find.findBarReplaceAll(emptied.bar)
        XCTAssertEqual(emptied.count, "2 matches", "nothing is reported as replaced")
        emptied.find.findBarReplace(emptied.bar)
        XCTAssertEqual(emptied.text, "")
    }

    func testNothingIsReplacedDuringAComposition() {
        let editor = openEditor("cat cat\n")
        editor.openFind("cat", replacement: "dog")
        editor.compose("か")
        let text = editor.text
        editor.find.findBarReplace(editor.bar)
        editor.find.findBarReplaceAll(editor.bar)
        editor.find.step(.forward)
        editor.bar.caseButton.performClick(nil)
        XCTAssertEqual(editor.text, text)
        XCTAssertTrue(editor.textView.hasMarkedText())

        let match = openEditor("cat\n")
        match.openFind("か", replacement: "dog")
        match.window.makeFirstResponder(match.textView)
        match.textView.setMarkedText(
            "か", selectedRange: NSRange(location: 0, length: 1), replacementRange: NSRange(location: 0, length: 0)
        )
        XCTAssertEqual(match.selectedText, "か")
        match.find.findBarReplace(match.bar)
        XCTAssertEqual(match.text, "かcat\n", "the text being composed is itself a match")
        XCTAssertTrue(match.textView.hasMarkedText())
    }

    func testANewlineInAReplacementIsSavedWithTheFilesLineEnding() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("find-\(UUID().uuidString).md")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        try Data("one, two\r\nthree, four\r\n".utf8).write(to: url)
        let editor = openEditor("")
        try editor.controller.loadFile(at: url)
        editor.find.open(showingReplace: true)
        editor.bar.regularExpressionButton.performClick(nil)
        editor.typeInField(", ")
        editor.bar.replacementField.stringValue = #"\n"#
        try await editor.searchEnds()
        editor.bar.replaceAllButton.performClick(nil)
        XCTAssertEqual(editor.text, "one\ntwo\nthree\nfour\n")
        _ = try await editor.controller.saveDocument()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "one\r\ntwo\r\nthree\r\nfour\r\n")
        editor.controller.stopWatching()
    }

    // MARK: Replacing what the page hides

    /// `cat` stands 3 times in the text and 4 times in addresses and titles.
    private let linked = "cat [cat](https://cat.example/a \"cat\")\n\n![pic](cat.png) and cat\n\n[b](cat)\n"
    private var linkedInText: String { "cow [cow](https://cat.example/a \"cat\")\n\n![pic](cat.png) and cow\n\n[b](cat)\n" }

    private func askAboutLinks(_ text: String? = nil) -> EditorHarness {
        let editor = openEditor(text ?? linked)
        editor.openFind("cat", replacement: "cow")
        editor.bar.replaceAllButton.performClick(nil)
        editor.finishEvent()
        return editor
    }

    private func titles(_ editor: EditorHarness) -> [String] {
        [editor.bar.replaceButton.title, editor.bar.replaceAllButton.title]
    }

    private let question = ["Replace 3 in Text", "Replace All 7"]
    private let noQuestion = ["Replace", "Replace All"]

    func testTheReadoutCountsHiddenMatches() {
        let editor = openEditor(linked)
        editor.openFind("cat")
        XCTAssertEqual(editor.count, "1 of 7, 4 hidden")
        editor.press(.enter)
        editor.press(.enter)
        XCTAssertEqual(editor.count, "3 of 7, 4 hidden", "it still steps to a match in an address")
        XCTAssertTrue(editor.currentMatchIsVisible)
        editor.window.makeFirstResponder(editor.textView)
        editor.select(NSRange(location: 0, length: 0))
        XCTAssertEqual(editor.count, "7 matches, 4 hidden")
        editor.type("[x](cat) ")
        editor.waitForSearch()
        XCTAssertEqual(editor.count, "8 matches, 5 hidden")
    }

    /// To parse every link again at each pause takes long, and in a long document it leaves gaps in the memory.
    func testAPauseWhileTypingParsesOnlyTheEditedParagraph() {
        let editor = openEditor((1...50).map { "Line \($0) has [a cat](cat).\n\n" }.joined())
        editor.openFind("cat")
        XCTAssertEqual(editor.find.classifier?.parsedCount, 50)
        editor.window.makeFirstResponder(editor.textView)
        for _ in 0..<2 {
            editor.type("a cat ")
            editor.waitForSearch()
            XCTAssertEqual(editor.find.classifier?.parsedCount, 1)
        }
        XCTAssertEqual(editor.count, "101 matches, 50 hidden", "the first letter took the place of the selected match")
        editor.find.close()
        editor.find.open()
        editor.waitForSearch()
        XCTAssertEqual(editor.find.classifier?.parsedCount, 50, "a closed bar keeps nothing in memory")
        editor.find.documentWillUnload()
        editor.find.documentWasReplaced()
        editor.waitForSearch()
        XCTAssertEqual(editor.find.classifier?.parsedCount, 50, "a text that goes away keeps nothing either")
    }

    func testAnotherFileKeepsNothingOfTheOneBeforeAndAReloadKeepsItsLinks() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("find-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("a.md")
        let second = folder.appendingPathComponent("b.md")
        let text = (1...50).map { "Line \($0) has [a cat](cat).\n\n" }.joined()
        try Data(text.utf8).write(to: first)
        try Data(text.utf8).write(to: second)
        let editor = openEditor("")
        try editor.controller.loadFile(at: first)
        editor.startFind("cat")
        try await editor.searchEnds()
        XCTAssertEqual(editor.find.classifier?.parsedCount, 50)
        try editor.controller.loadFile(at: second)
        try await editor.searchEnds()
        XCTAssertEqual(editor.find.classifier?.parsedCount, 50, "another file")

        try Data(("[a](cat)\n\n" + text).utf8).write(to: second)
        _ = try await editor.controller.reloadFromDisk()
        try await editor.searchEnds()
        XCTAssertEqual(editor.find.classifier?.parsedCount, 1, "the same file with one more link")
        editor.controller.stopWatching()
    }

    func testReplaceAllAsksBeforeItChangesHiddenMatches() {
        let editor = askAboutLinks()
        XCTAssertEqual(editor.text, linked)
        XCTAssertFalse(editor.textView.undoManager!.canUndo)
        XCTAssertEqual(titles(editor), question)
        XCTAssertEqual(editor.count, "1 of 7, 4 hidden")
        XCTAssertEqual(editor.bar.announcement, "1 of 7, 4 hidden. Replace 3 in Text, or Replace All 7.")
        XCTAssertEqual(editor.bar.replaceButton.accessibilityTitle(), "Replace 3 in Text")
    }

    func testEachAnswerIsOneUndoStep() {
        let everything = linked.replacingOccurrences(of: "cat", with: "cow")
        for (answer, expected, count) in [
            (\FindBarView.replaceButton, linkedInText, "3 replaced"), (\.replaceAllButton, everything, "7 replaced")
        ] {
            let editor = openEditor(linked + String(repeating: "\nline\n", count: 300))
            let tail = String(editor.text.dropFirst(linked.count))
            editor.openFind("cat", replacement: "cow")
            editor.window.makeFirstResponder(editor.textView)
            editor.select(NSRange(location: linked.utf16.count + 400, length: 3))
            editor.controller.jump(to: editor.selection, placing: .center)
            editor.waitForScrolling()
            let selected = editor.selection
            let scrollY = editor.scrollY
            XCTAssertGreaterThan(scrollY, 100)
            editor.bar.replaceAllButton.performClick(nil)
            XCTAssertEqual(editor.text, linked + tail, count)
            XCTAssertEqual(editor.scrollY, scrollY, accuracy: 0.01)
            editor.bar[keyPath: answer].performClick(nil)
            editor.finishEvent()
            editor.layout()
            XCTAssertEqual(editor.text, expected + tail)
            XCTAssertEqual(editor.count, count)
            XCTAssertEqual(titles(editor), noQuestion)
            XCTAssertEqual(editor.selection, selected, "every word is as long as before")
            editor.undo()
            XCTAssertEqual(editor.text, linked + tail)
            XCTAssertEqual(editor.selection, selected)
            XCTAssertEqual(editor.scrollY, scrollY, accuracy: 0.01)
            XCTAssertFalse(editor.textView.undoManager!.canUndo, "one step")
            editor.redo()
            XCTAssertEqual(editor.text, expected + tail)
        }
    }

    func testReplacingInTextKeepsASelectedAddressSelected() {
        let editor = openEditor("cat [b](cat) cat\n")
        editor.openFind("cat", replacement: "horse")
        editor.press(.shiftEnter)
        editor.press(.shiftEnter)
        XCTAssertEqual(editor.marked, "cat [b](‹cat›) cat\n")
        editor.bar.replaceAllButton.performClick(nil)
        editor.bar.replaceButton.performClick(nil)
        XCTAssertEqual(editor.marked, "horse [b](‹cat›) horse\n")
    }

    func testMatchesOfOneKindAreReplacedAtOnce() {
        for text in ["cat cat [b](c)\n", "[b](cat) ![c](cat.png)\n", "[cat]\n\n[cat]: cat\n"] {
            XCTAssertEqual(askAboutLinks(text).text, text.replacingOccurrences(of: "cat", with: "cow"))
        }
    }

    func testTheQuestionEndsWhenAnythingChanges() {
        let changes: [(String, (EditorHarness) -> Void)] = [
            ("the replacement", { $0.typeInField("s") }),
            ("the query", { $0.window.makeFirstResponder($0.bar.queryField); $0.typeInField("cat") }),
            ("an option", { $0.bar.caseButton.performClick(nil) }),
            ("the text", { $0.textView.insertText("a", replacementRange: NSRange(location: 0, length: 0)) }),
            ("the replace row", { $0.bar.replaceRowButton.performClick(nil) }),
            ("Esc", { $0.press(.escape) }),
            ("Esc on a button", { $0.window.makeFirstResponder($0.bar.replaceButton); $0.press(.escape) })
        ]
        for (name, change) in changes {
            let editor = askAboutLinks()
            XCTAssertEqual(titles(editor), question)
            change(editor)
            XCTAssertEqual(titles(editor), noQuestion, name)
            XCTAssertTrue(editor.bar.replaceButton.keyEquivalent.isEmpty, name)
            XCTAssertTrue(editor.find.isOpen, name)
        }
        let editor = askAboutLinks()
        editor.bar.doneButton.performClick(nil)
        XCTAssertFalse(editor.find.isOpen, "Done closes at once")
        XCTAssertEqual(titles(editor), noQuestion)
    }

    func testReturnGivesTheDefaultAnswerFromEitherFieldAndFromTheButton() {
        for index in 0..<3 {
            let editor = askAboutLinks()
            let controls: [NSView] = [editor.bar.queryField, editor.bar.replacementField, editor.bar.replaceButton]
            editor.window.makeFirstResponder(controls[index])
            editor.press(.enter)
            XCTAssertEqual(editor.text, linkedInText, "control \(index)")
        }
        let editor = askAboutLinks()
        editor.window.makeFirstResponder(editor.textView)
        editor.select(NSRange(location: 0, length: 0))
        editor.press(.enter)
        XCTAssertEqual(editor.text, "\n" + linked, "in the text Return is a new line")
    }

    func testAHeldReturnStopsAtItsAnswer() {
        for index in 0..<3 {
            let editor = askAboutLinks()
            let controls: [NSView] = [editor.bar.queryField, editor.bar.replacementField, editor.bar.replaceButton]
            editor.window.makeFirstResponder(controls[index])
            editor.press(.enter)
            for _ in 0..<4 {
                editor.press(.enter, isRepeat: true)
            }
            XCTAssertEqual(editor.text, linkedInText, "control \(index)")
            XCTAssertEqual(titles(editor), noQuestion)
        }
        let editor = openEditor("cat cat cat cat\n")
        editor.openFind("cat", replacement: "cow")
        editor.window.makeFirstResponder(editor.bar.replacementField)
        editor.press(.enter)
        editor.press(.enter, isRepeat: true)
        editor.press(.enter, isRepeat: true)
        XCTAssertEqual(editor.text, "cow cow cow cat\n", "without a question a held Return replaces one by one")
    }

    /// AppKit gives a button the space bar only while the Mac has keyboard navigation turned on, so this presses it.
    func testAPressByKeyboardMovesTheFocusToTheDefaultAnswer() {
        let editor = openEditor(linked)
        editor.openFind("cat", replacement: "cow")
        editor.window.makeFirstResponder(editor.bar.replaceAllButton)
        editor.bar.replaceAllButton.performClick(nil)
        XCTAssertEqual(editor.text, linked)
        XCTAssertEqual(titles(editor), question)
        XCTAssertTrue(editor.window.firstResponder === editor.bar.replaceButton)
        editor.press(.enter)
        XCTAssertEqual(editor.text, linkedInText)
    }

    func testADoubleClickOnReplaceAllOnlyAsks() {
        let editor = askAboutLinks()
        for button in [editor.bar.replaceButton, editor.bar.replaceAllButton] {
            let place = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            func mouse(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(
                    with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: editor.window.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 1
                )!
            }
            // It waits in the queue, because a button that takes the click tracks the mouse until it sees one.
            NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
            button.mouseDown(with: mouse(.leftMouseDown))
            _ = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true)
            XCTAssertEqual(editor.text, linked)
            XCTAssertEqual(titles(editor), question)
        }
    }

    func testReplaceAllWaitsUntilTheAddressesAreKnown() {
        let text = String(repeating: linked + "\n", count: 3_000)
        let editor = openEditor(text)
        editor.find.open(showingReplace: true)
        editor.bar.replacementField.stringValue = "cow"
        editor.typeInField("cat")
        editor.bar.replaceAllButton.performClick(nil)
        XCTAssertEqual(editor.text, text)
        editor.waitForSearch()
        XCTAssertEqual(editor.text, text)
        XCTAssertEqual(titles(editor), ["Replace 9,000 in Text", "Replace All 21,000"])
    }

    // MARK: Status

    func testTheReadoutSaysWhatWentWrong() {
        let editor = openEditor("word\n")
        editor.openFind("zebra")
        XCTAssertEqual(editor.count, "No matches")
        XCTAssertFalse(editor.bar.nextButton.isEnabled)
        editor.press(.enter)
        editor.press(.shiftEnter)
        XCTAssertEqual(editor.selection, NSRange(location: 0, length: 0), "there is nothing to step to")
        editor.bar.query = "("
        editor.bar.regularExpressionButton.performClick(nil)
        editor.waitForSearch()
        XCTAssertEqual(editor.count, "Invalid pattern")
        XCTAssertTrue(editor.highlights.ranges.isEmpty)
        editor.bar.query = ""
        editor.find.findBarQueryDidChange(editor.bar)
        XCTAssertEqual(editor.count, "")
    }

    func testASlowPatternSaysSoAndGivesWayToTheNextQuery() {
        let editor = openEditor(String(repeating: "a", count: 5_000) + "b\n")
        editor.openFind("b", .regularExpression)
        XCTAssertEqual(editor.highlighted, ["b"])
        editor.bar.query = "(a+)+$"
        editor.find.findBarQueryDidChange(editor.bar)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
        XCTAssertEqual(editor.count, "Searching…")
        XCTAssertEqual(editor.highlighted, [], "the matches of the last query are gone")

        editor.bar.query = "ab"
        editor.find.findBarQueryDidChange(editor.bar)
        editor.waitForSearch()
        XCTAssertEqual(editor.count, "1 of 1")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertEqual(editor.highlighted, ["ab"], "the search that was given up does not report back")
    }

    func testASearchThatWasGivenUpChangesNothingWhileItStillRuns() {
        let editor = openEditor(String(repeating: "a", count: 40_000) + "\n")
        editor.bar.query = #"(a*)\1\1c"#
        editor.bar.regularExpressionButton.state = .on
        editor.find.open()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        editor.bar.query = "a{40000}"
        editor.find.findBarQueryDidChange(editor.bar)
        editor.waitForSearch()
        XCTAssertEqual(editor.highlights.ranges.count, 1)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
        XCTAssertEqual(editor.highlights.ranges.count, 1)
        XCTAssertEqual(editor.count, "1 of 1")
    }

    // MARK: Other documents

    func testUnloadingAWorkspaceDropsAReplacementThatWaits() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("find-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let main = MainWindowController(
            contentRect: NSRect(x: 0, y: 0, width: 1_000, height: 700), initialMode: .technicalIDE,
            autoWatchFiles: false, sessionStore: SessionStore(fileURL: folder.appendingPathComponent("session.json"))
        )
        defer {
            main.shutdownWorkspaces()
            main.window?.orderOut(nil)
        }
        main.window?.orderBack(nil)
        let others = (1..<WarmWorkspaceCache.defaultWarmCapacity).map {
            main.openScratchDocument(text: "other\n", title: "\($0)", chromeMode: .technicalIDE)
        }
        let text = EditorHarness.slowText(24)
        let first = main.openScratchDocument(text: text, title: "First", chromeMode: .technicalIDE)
        let editor = main.editorController
        let find = editor.find
        find.open(showingReplace: true)
        find.bar.regularExpressionButton.state = .on
        find.bar.query = "(a+)+$|cat"
        find.findBarQueryDidChange(find.bar)
        find.findBarReplaceAll(find.bar)
        for other in others {
            _ = try main.selectWorkspace(id: other.id)
        }
        _ = main.openScratchDocument(text: "last\n", title: "Last", chromeMode: .technicalIDE)
        XCTAssertEqual(editor.textView.galleyTextStorage.length, 0, "the first workspace is unloaded")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 3))
        XCTAssertFalse(find.isUpToDate, "and its search is cancelled")

        _ = try main.selectWorkspace(id: first.id)
        XCTAssertTrue(main.editorController === editor)
        XCTAssertEqual(editor.textView.galleyTextStorage.string, text)
        let deadline = Date(timeIntervalSinceNow: 20)
        while !find.isUpToDate, Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertTrue(find.isOpen)
        XCTAssertEqual(find.bar.statusLabel.stringValue, "2 matches", "the bar counts again")
        XCTAssertEqual(editor.textView.galleyTextStorage.string, text)
    }

    func testAReloadFromDiskSearchesAgainAndDropsAReplacementThatWaits() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("find-\(UUID().uuidString).md")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        try Data(EditorHarness.slowText.utf8).write(to: url)
        let editor = openEditor("")
        try editor.controller.loadFile(at: url)
        editor.startFind("cat")
        try await editor.searchEnds()
        XCTAssertEqual(editor.count, "1 of 2")
        let longer = "cat " + EditorHarness.slowText
        try Data(longer.utf8).write(to: url)
        _ = try await editor.controller.reloadFromDisk()
        XCTAssertEqual(editor.count, "2 of 3", "the match that was selected still is")
        XCTAssertEqual(editor.highlighted, ["cat", "cat", "cat"])

        editor.select(NSRange(location: 0, length: 0))
        editor.startSlowSearch(replacement: "dog")
        editor.find.findBarReplaceAll(editor.bar)
        try Data(EditorHarness.slowText.utf8).write(to: url)
        _ = try await editor.controller.reloadFromDisk()
        try await editor.searchEnds()
        XCTAssertEqual(editor.text, EditorHarness.slowText)
        XCTAssertEqual(editor.count, "2 matches")
        editor.controller.stopWatching()
    }

    func testAnotherFileKeepsTheQueryAndDropsTheOldMatches() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("find-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("a.md")
        let second = folder.appendingPathComponent("b.md")
        try Data("word word word\n".utf8).write(to: first)
        try Data("other\n\none word\n".utf8).write(to: second)

        let editor = openEditor("")
        try editor.controller.loadFile(at: first)
        editor.select(NSRange(location: 7, length: 0))
        editor.openFind("word")
        XCTAssertEqual(editor.count, "3 of 3")
        try editor.controller.loadFile(at: second)
        XCTAssertTrue(editor.find.isOpen)
        XCTAssertEqual(editor.bar.query, "word")
        XCTAssertEqual(editor.count, "1 match")
        XCTAssertEqual(editor.highlights.ranges.map(\.nsRange), [NSRange(location: 11, length: 4)])
        XCTAssertEqual(editor.selection, NSRange(location: 0, length: 0), "the new file is not scrolled")
        editor.window.makeFirstResponder(editor.bar.queryField)
        editor.press(.escape)
        XCTAssertEqual(editor.selection, NSRange(location: 0, length: 0), "Esc has no place in the old file to return to")
        editor.controller.stopWatching()
    }

    // MARK: Drawing

    func testHighlightsLeaveRenderingAttributesEmpty() {
        let editor = openEditor("# word\n\nword `word` **word**\n\n| word | b |\n| --- | --- |\n| word | c |\n\n```\nword\n```\n")
        editor.openFind("word")
        for _ in 0..<7 {
            XCTAssertTrue(editor.textView.hasEmptyRenderingAttributes())
            editor.press(.enter)
        }
        XCTAssertEqual(editor.controller.diagnosticsSnapshot().willSwitchToNSLayoutManagerCount, 0)
    }
}
