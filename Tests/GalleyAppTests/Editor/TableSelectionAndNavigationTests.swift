import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
private extension EditorHarness {
    /// Text by its place on the screen. TextKit only knows the tiny line that a finished row is laid out as.
    func box(of needle: String) -> CGRect {
        let range = range(needle)
        let fragment = fragment(of: needle)
        let origin = textView.textContainerOrigin
        guard fragment.isRenderedTableRow else {
            return controller.selectionFrames(for: range).first ?? .null
        }
        let boxes = fragment.boxes(ofText: range.location..<NSMaxRange(range), at: fragment.layoutFragmentFrame.origin)
        return (boxes.first ?? .null).offsetBy(dx: origin.x, dy: origin.y)
    }

    func start(of needle: String) -> NSPoint {
        let box = box(of: needle)
        return NSPoint(x: box.minX + 0.5, y: box.midY)
    }

    func end(of needle: String) -> NSPoint {
        let box = box(of: needle)
        return NSPoint(x: box.maxX - 0.5, y: box.midY)
    }

    func middle(of needle: String) -> NSPoint {
        let box = box(of: needle)
        return NSPoint(x: box.midX, y: box.midY)
    }

    private func event(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int, _ modifiers: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: textView.convert(point, to: nil), modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: clicks, pressure: 1
        )!
    }

    /// Selects what the menu will be about, like a press of the right button, and leaves the menu closed.
    func askForMenu(at point: NSPoint) {
        _ = textView.menu(for: event(.rightMouseDown, point, clicks: 1, []))
        finishEvent()
        layout()
    }

    /// Goes through AppKit's own loop, which follows the pointer until the button is up. The events come during the loop,
    /// like from a hand: late in a long test run, macOS 26 loses a mouse up that waits in the queue before the mouse down.
    func drag(_ points: [NSPoint], clicks: Int = 1, _ modifiers: NSEvent.ModifierFlags = []) {
        let up = event(.leftMouseUp, points.last!, clicks: clicks, modifiers)
        XCTAssertTrue(Self.waitUntilQueueKeepsPlace(of: up))
        while NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: nil, inMode: .default, dequeue: true) != nil {}
        Hand.send(points.dropFirst().map { event(.leftMouseDragged, $0, clicks: clicks, modifiers) } + [up], every: 0.01)
        textView.mouseDown(with: event(.leftMouseDown, points[0], clicks: clicks, modifiers))
        finishEvent()
        layout()
    }

    func clickTimes(_ count: Int, at point: NSPoint) {
        for clicks in 1...count {
            drag([point], clicks: clicks)
        }
    }

    var selected: String { (text as NSString).substring(with: textView.selectedRange()) }
    var caret: Int { textView.selectedRange().location }
    var caretAlpha: CGFloat? { textView.subviews.first { $0 is NSTextInsertionIndicator }?.alphaValue }

    func isOpen(_ needle: String) -> Bool { !fragment(of: needle).isRenderedTableRow }

    func press(_ command: Selector, times: Int = 1) {
        for _ in 0..<times {
            textView.doCommand(by: command)
            finishEvent()
            layout()
        }
    }

    func lineHeights() -> [CGFloat] {
        var heights: [CGFloat] = []
        let manager = textView.galleyTextLayoutManager
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) {
            heights.append($0.layoutFragmentFrame.height)
            return true
        }
        return heights
    }
}

private extension GalleyTextView {
    /// An open menu waits for the mouse. This one selects what the menu is about, and AppKit gets no menu to open.
    @objc dynamic func menuThatStaysClosed(for event: NSEvent) -> NSMenu? {
        // The two methods are exchanged, so this calls the real one.
        _ = menuThatStaysClosed(for: event)
        return nil
    }
}

private extension Selector {
    static let up = #selector(NSResponder.moveUp(_:))
    static let down = #selector(NSResponder.moveDown(_:))
    static let left = #selector(NSResponder.moveLeft(_:))
    static let right = #selector(NSResponder.moveRight(_:))
    static let shiftUp = #selector(NSResponder.moveUpAndModifySelection(_:))
    static let shiftDown = #selector(NSResponder.moveDownAndModifySelection(_:))
    static let shiftLeft = #selector(NSResponder.moveLeftAndModifySelection(_:))
    static let shiftRight = #selector(NSResponder.moveRightAndModifySelection(_:))
}

@MainActor
final class TableSelectionAndNavigationTests: XCTestCase {
    private let table = """
    Some words before the table

    | Name | Kind of thing | Notes |
    | --- | --- | --- |
    | alpha one | **bold** text | see [the link](other.md) now |
    | bravo two | `code here` too | plain words |
    | charlie | delta echo | last words |

    Some words after the table

    """

    private let wrapping = "Words that go on and on " + Array(repeating: "until they wrap at the edge", count: 12).joined(separator: " ")

    // MARK: Places

    /// Goes over the row in small steps. Each step has to end behind a whole visible character, and each has to come up.
    func testEveryPlaceInARowIsBetweenTwoVisibleCharacters() throws {
        let cells: [(source: String, visible: [String])] = [
            ("plain", ["p", "l", "a", "i", "n"]),
            ("a **bc** d", ["a", " ", "b", "c", " ", "d"]),
            ("x \\| y", ["x", " ", "|", " ", "y"]),
            ("[li](other.md)!", ["l", "i", "!"]),
            ("o 👩‍👩‍👧 🇱🇻 k", ["o", " ", "👩‍👩‍👧", " ", "🇱🇻", " ", "k"]),
            ("e\u{301}q\u{323}\u{307}z", ["e\u{301}", "q\u{323}\u{307}", "z"]),
            ("שלום", ["ש", "ל", "ו", "ם"]),
            ("ab שלום cd", ["a", "b", " ", "ש", "ל", "ו", "ם", " ", "c", "d"])
        ]
        for prefix in ["", "> "] {
            for (source, visible) in cells {
                let row = "\(prefix)| first | \(source) | |"
                let editor = openEditor("Intro\n\n\(prefix)| A | B | C |\n\(prefix)| --- | --- | --- |\n\(row)\n\nEnd\n")
                defer { editor.window.close() }
                editor.select(NSRange(location: 0, length: 0))
                let cell = editor.range(source)
                var places: [Int] = []
                var position = cell.location
                for character in visible {
                    let found = (editor.text as NSString).range(
                        of: character, options: .literal, range: NSRange(location: position, length: NSMaxRange(cell) - position)
                    )
                    places.append(found.location)
                    position = NSMaxRange(found)
                }
                let fragment = editor.fragment(of: row)
                let frame = fragment.layoutFragmentFrame
                let box = try XCTUnwrap(
                    fragment.boxes(ofText: cell.location..<NSMaxRange(cell), at: frame.origin).first, source
                )
                var found = Set<Int>()
                for x in stride(from: box.minX - 6, to: box.maxX + 6, by: 0.5) {
                    let offset = try XCTUnwrap(
                        fragment.hitTestRenderedTableUTF16Offset(atContainerPoint: CGPoint(x: x, y: box.midY))
                    )
                    found.insert(offset)
                }
                XCTAssertEqual(found.subtracting(places), [NSMaxRange(cell)], "\(prefix)\(source)")
                XCTAssertEqual(Set(places).subtracting(found), [], "\(prefix)\(source)")
            }
        }
    }

    func testRowsWithTooFewOrTooManyCells() throws {
        let editor = openEditor("| A | B | C |\n| --- | --- | --- |\n| one |\n| two | | x | hidden |\n| three | y |  \n\nEnd\n")
        editor.select(editor.range("End"))
        for row in ["| one |", "| two | | x | hidden |", "| three | y |"] {
            let fragment = editor.fragment(of: row)
            let line = editor.range(row)
            for x in stride(from: CGFloat(0), to: fragment.finishedLineCount(atX: 0) == nil ? 0 : 900, by: 3) {
                let point = CGPoint(x: x, y: fragment.layoutFragmentFrame.midY)
                let offset = try XCTUnwrap(fragment.hitTestRenderedTableUTF16Offset(atContainerPoint: point))
                XCTAssertTrue((line.location...NSMaxRange(line) + 2).contains(offset), "\(row) at \(x): \(offset)")
            }
        }
    }

    // MARK: Dragging

    func testADragSelectsTheWordsUnderIt() {
        let editor = openEditor(table)
        let heights = editor.lineHeights()
        let drags: [(from: NSPoint, to: NSPoint, expected: String)] = [
            (editor.start(of: "alpha"), editor.end(of: "alpha"), "alpha"),
            (editor.end(of: "alpha"), editor.start(of: "alpha"), "alpha"),
            (editor.start(of: "bold"), editor.end(of: "bold"), "bold"),
            (editor.start(of: "the link"), editor.end(of: "the link"), "the link"),
            (editor.start(of: "code here"), editor.end(of: "code here"), "code here"),
            (editor.start(of: "one"), editor.end(of: "bold"), "one | **bold"),
            (editor.start(of: "two"), editor.end(of: "charlie"), "two | `code here` too | plain words |\n| charlie"),
            (editor.start(of: "Name"), editor.end(of: "alpha"), "Name | Kind of thing | Notes |\n| --- | --- | --- |\n| alpha"),
            (editor.start(of: "before"), editor.end(of: "Name"), "before the table\n\n| Name"),
            (editor.start(of: "last"), editor.end(of: "after"), "last words |\n\nSome words after"),
            (editor.end(of: "after"), editor.start(of: "last"), "last words |\n\nSome words after")
        ]
        for (from, to, expected) in drags {
            let middle = NSPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
            editor.drag([from, middle, to])
            XCTAssertEqual(editor.selected, expected)
            XCTAssertEqual(editor.lineHeights(), heights, expected)
            for row in ["Name", "---", "alpha", "bravo", "charlie"] {
                XCTAssertFalse(editor.isOpen(row), "\(row) opened for \(expected)")
            }
        }
        XCTAssertTrue(editor.textView.hasEmptyRenderingAttributes())
    }

    func testCopyGivesTheMarkdownOfTheSelection() throws {
        let editor = openEditor(table)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        editor.textView.pasteboard = pasteboard
        editor.drag([editor.start(of: "one"), editor.end(of: "bold")])
        editor.textView.copy(nil)
        XCTAssertEqual(pasteboard.string(forType: .string), "one | **bold")
    }

    func testAClickOpensTheRowWhenTheButtonIsUp() {
        let editor = openEditor(table)
        let point = editor.middle(of: "two")
        var wasOpenBefore: Bool?
        var caretBefore: CGFloat?
        let timer = Timer(timeInterval: 0.02, repeats: false) { _ in
            MainActor.assumeIsolated {
                wasOpenBefore = editor.isOpen("two")
                caretBefore = editor.caretAlpha
                let up = editor.event(.leftMouseUp, at: point)
                NSApp.postEvent(up, atStart: false)
            }
        }
        RunLoop.current.add(timer, forMode: .eventTracking)
        editor.textView.mouseDown(with: editor.event(.leftMouseDown, at: point))
        editor.layout()
        XCTAssertEqual(wasOpenBefore, false)
        XCTAssertEqual(caretBefore, 0)
        XCTAssertTrue(editor.isOpen("two"))
        XCTAssertEqual(editor.textView.selectedRange().length, 0)
        XCTAssertTrue((0...3).contains(editor.caret - editor.range("two").location))
        XCTAssertEqual(editor.caretAlpha, 1)
    }

    /// The window can lose the focus with the button down. AppKit then gets the mouse up later, or none in the row.
    func testALostFocusWhileTheButtonIsDownLeavesNothingBehind() {
        let editor = openEditor(table)
        let timer = Timer(timeInterval: 0.02, repeats: false) { _ in
            MainActor.assumeIsolated {
                editor.window.isKey = false
                NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: editor.window)
                NSApp.postEvent(editor.event(.leftMouseUp, at: NSPoint(x: -500, y: -500)), atStart: false)
            }
        }
        RunLoop.current.add(timer, forMode: .eventTracking)
        editor.textView.mouseDown(with: editor.event(.leftMouseDown, at: editor.middle(of: "two")))
        editor.layout()
        XCTAssertEqual(editor.caretAlpha, 1)
        XCTAssertFalse(editor.isOpen("two"))
        XCTAssertTrue(editor.selected.hasPrefix("Some words before"), editor.selected)
        editor.window.isKey = true
        editor.drag([editor.start(of: "alpha"), editor.end(of: "alpha")])
        XCTAssertEqual(editor.selected, "alpha")
    }

    func testDoubleAndTripleClick() {
        let editor = openEditor(table)
        for word in ["alpha", "bold", "link", "here", "Kind", "words |"] {
            let needle = word == "words |" ? "words" : word
            let row = word == "words |" ? "plain words" : word
            editor.select(NSRange(location: 0, length: 0))
            let point = word == "words |" ? editor.end(of: row) : editor.end(of: word)
            editor.clickTimes(2, at: point)
            XCTAssertEqual(editor.selected, needle, "open \(editor.isOpen(row))")
        }
        editor.select(NSRange(location: 0, length: 0))
        editor.clickTimes(3, at: editor.middle(of: "delta"))
        XCTAssertEqual(editor.selected, "| charlie | delta echo | last words |\n")
        editor.select(NSRange(location: 0, length: 0))
        // In the blank below the text and next to it, the nearest word is meant.
        let alpha = editor.middle(of: "alpha")
        editor.clickTimes(2, at: NSPoint(x: alpha.x, y: alpha.y + 13))
        XCTAssertEqual(editor.selected, "alpha")
    }

    func testDragByWordTakesWholeWords() {
        let editor = openEditor(table)
        let (alpha, echo) = (editor.middle(of: "alpha"), editor.middle(of: "echo"))
        // Without the first click, the row under the pointer is still finished.
        editor.drag([alpha, echo], clicks: 2)
        XCTAssertTrue(editor.selected.hasPrefix("alpha one"), editor.selected)
        XCTAssertTrue(editor.selected.hasSuffix("| delta echo"), editor.selected)
    }

    func testShiftClickMovesTheNearerEnd() {
        let editor = openEditor(table)
        editor.drag([editor.start(of: "alpha"), editor.end(of: "bold")])
        editor.drag([editor.end(of: "delta")], .shift)
        XCTAssertTrue(editor.selected.hasPrefix("alpha one"), editor.selected)
        XCTAssertTrue(editor.selected.hasSuffix("| delta"), editor.selected)
        editor.drag([editor.start(of: "two")], .shift)
        XCTAssertFalse(editor.isOpen("charlie"))
        XCTAssertFalse(editor.isOpen("alpha"))
    }

    func testTheMenuIsAboutTheWordsUnderThePointer() {
        let editor = openEditor(table)
        defer { editor.window.close() }
        editor.select(NSRange(location: 0, length: 0))
        editor.drag([editor.start(of: "alpha one"), editor.end(of: "alpha one")])
        editor.askForMenu(at: editor.middle(of: "alpha"))
        XCTAssertEqual(editor.selected, "alpha one", "on the selected words")

        editor.askForMenu(at: editor.middle(of: "bravo"))
        XCTAssertEqual(editor.selected, "bravo", "on a word that was not selected")
        editor.textView.delete(nil)
        XCTAssertEqual(editor.text, table.replacingOccurrences(of: "bravo", with: ""))
    }

    func testTheMenuOverSeveralRowsKeepsTheirSelection() {
        let editor = openEditor(table)
        defer { editor.window.close() }
        editor.select(NSRange(location: 0, length: 0))
        editor.drag([editor.start(of: "text |"), editor.end(of: "bravo two")])
        let rows = editor.selected
        XCTAssertTrue(rows.contains("\n"), rows)
        for word in ["see", "bravo"] {
            editor.askForMenu(at: editor.middle(of: word))
            XCTAssertEqual(editor.selected, rows, word)
        }
        // This word stands in one of the two rows, but in front of the selection.
        editor.askForMenu(at: editor.middle(of: "alpha"))
        XCTAssertEqual(editor.selected, "alpha")
    }

    func testTheMenuFromTheKeyboardIsAboutTheSelection() throws {
        guard #available(macOS 15.0, *) else {
            throw XCTSkip("macOS 14 has no key for the menu")
        }
        let real = try XCTUnwrap(class_getInstanceMethod(GalleyTextView.self, #selector(NSView.menu(for:))))
        let closed = try XCTUnwrap(class_getInstanceMethod(GalleyTextView.self, #selector(GalleyTextView.menuThatStaysClosed(for:))))
        method_exchangeImplementations(real, closed)
        defer { method_exchangeImplementations(real, closed) }
        let editor = openEditor(table)
        defer { editor.window.close() }
        for isVoiceOver in [false, true] {
            for words in ["bravo", "charlie", "too | plain", "last words |\n\nSome", "before"] {
                editor.select(NSRange(location: 0, length: 0))
                editor.textView.setSelectedRange(editor.range(words))
                editor.finishEvent()
                editor.layout()
                if isVoiceOver {
                    XCTAssertTrue(editor.textView.accessibilityPerformShowMenu())
                } else {
                    editor.textView.showContextMenuForSelection(nil)
                }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                editor.finishEvent()
                XCTAssertEqual(editor.selected, words)
                // A command of the menu can select something else again.
                editor.textView.insertText("new", replacementRange: NSRange(location: NSNotFound, length: 0))
                XCTAssertEqual(editor.text, table.replacingOccurrences(of: words, with: "new"), "VoiceOver: \(isVoiceOver)")
                XCTAssertEqual(editor.caret, editor.range("new").location + 3)
                editor.undo()
            }
        }
    }

    /// Paste must not replace a word that the pointer is not on.
    func testTheMenuInABlankPartOfACellIsAboutThatPlace() {
        let editor = openEditor(table)
        defer { editor.window.close() }
        editor.select(NSRange(location: 0, length: 0))
        let end = editor.end(of: "charlie")
        editor.askForMenu(at: NSPoint(x: end.x + 12, y: end.y))
        XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: NSMaxRange(editor.range("charlie")), length: 0))
    }

    func testAClickFarAwayClosesTheOpenRow() {
        let lines = (0..<600).map { "Line \($0) of words" }.joined(separator: "\n\n")
        let editor = openEditor(table + "\n" + lines + "\n")
        editor.select(NSRange(location: editor.range("bravo").location, length: 0))
        XCTAssertTrue(editor.isOpen("bravo"))
        editor.textView.scrollRangeToVisible(editor.range("Line 500 "))
        editor.layout()
        editor.drag([editor.middle(of: "Line 500 ")])
        XCTAssertEqual(editor.caret, editor.range("Line 500 ").location, accuracy: 9)
        XCTAssertFalse(editor.isOpen("bravo"))
    }

    func testAnOpenRowStaysOpenWhileTheSelectionGrowsOutOfIt() {
        let editor = openEditor(table)
        let caret = editor.range("bravo").location
        editor.select(NSRange(location: caret, length: 0))
        XCTAssertTrue(editor.isOpen("bravo"))
        editor.press(.shiftDown)
        XCTAssertGreaterThan(editor.textView.selectedRange().length, 0)
        XCTAssertTrue(editor.isOpen("bravo"))
        XCTAssertFalse(editor.isOpen("charlie"))
        editor.select(editor.range("alpha"))
        XCTAssertFalse(editor.isOpen("bravo"))
        XCTAssertFalse(editor.isOpen("alpha"))
    }

    func testAFindStepOpensTheRowOfTheMatch() {
        let editor = openEditor(table)
        editor.select(editor.range("alpha"))
        XCTAssertFalse(editor.isOpen("alpha"))
        editor.openFind("alpha")
        editor.controller.find.step(.forward)
        editor.layout()
        XCTAssertEqual(editor.selected, "alpha")
        XCTAssertTrue(editor.isOpen("alpha"))
        editor.drag([editor.start(of: "bravo"), editor.end(of: "bravo")])
        XCTAssertEqual(editor.selected, "bravo")
        XCTAssertFalse(editor.isOpen("bravo"))
        XCTAssertFalse(editor.isOpen("alpha"))
    }

    func testCommandClickStillFollowsALinkInARow() throws {
        let editor = openEditor(table)
        editor.click(editor.middle(of: "the link"), .command)
        XCTAssertEqual(editor.followed, [.relativeFile(path: "other.md", anchor: nil)])
        XCTAssertFalse(editor.isOpen("alpha"))
    }

    /// The Markdown of the text at the end of a long selection still has to show and hide.
    func testALongSelectionShowsTheMarkdownItReaches() {
        let lines = (0..<400).map { "Line \($0) with **bold** words" }.joined(separator: "\n\n")
        let editor = openEditor(lines + "\n\n" + table)
        func isShown(_ number: Int) -> Bool {
            let start = editor.range("Line \(number) with ").location
            return editor.frame(at: (editor.text as NSString).range(of: "**", range: NSRange(location: start, length: 40)).location).width > 2
        }
        editor.textView.scrollRangeToVisible(editor.range("Line 200 "))
        editor.layout()
        let end = { (number: Int) in editor.range("Line \(number) ").location }
        editor.select(NSRange(location: 0, length: end(200)))
        XCTAssertEqual([199, 200, 201].map(isShown), [true, false, false])
        editor.select(NSRange(location: 0, length: end(202)))
        XCTAssertEqual([199, 200, 201, 202].map(isShown), [true, true, true, false])
        editor.select(NSRange(location: 0, length: end(201)))
        XCTAssertEqual([199, 200, 201, 202].map(isShown), [true, true, false, false])
        editor.select(NSRange(location: end(199), length: 0))
        XCTAssertEqual([10, 198, 200].map(isShown), [false, false, false])
    }

    // MARK: Drawing

    private func rowColors(_ editor: EditorHarness, _ needle: String) -> (inWords: Shot.Color, onGrid: Shot.Color, shot: Shot) {
        let shot = Shot(of: editor.controller.scrollView)
        let box = shot.box(editor.box(of: needle))
        let y = box.minY - 4
        return (shot.color((box.minX + box.maxX) / 2, y), shot.color(box.minX - 10, y), shot)
    }

    func testTheSelectionShowsInFinishedRows() {
        for (look, isDark) in [(NSAppearance.Name.aqua, false), (.darkAqua, true)] {
            let editor = openEditor(table)
            editor.window.appearance = NSAppearance(named: look)
            for needle in ["Name", "alpha", "bravo", "code here"] {
                for hasFocus in [true, false] {
                    editor.window.isKey = hasFocus
                    editor.select(NSRange(location: 0, length: 0))
                    let plain = rowColors(editor, needle)
                    editor.select(editor.range(needle))
                    let selected = rowColors(editor, needle)
                    XCTAssertGreaterThanOrEqual(
                        Shot.contrast(selected.inWords, plain.inWords), needle == "Name" && !hasFocus ? 1.2 : 1.3,
                        "\(needle) dark \(isDark) focus \(hasFocus)"
                    )
                    XCTAssertEqual(selected.onGrid, plain.onGrid, "Outside of \(needle)")
                }
            }
        }
    }

    func testCodeInAFinishedRowLetsTheSelectionThrough() {
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            let editor = openEditor("| `aa bb` x |\n| --- |\n| `cc dd` x |\n| `ee ff` x |\n\nEnd\n")
            editor.window.appearance = NSAppearance(named: look)
            for word in ["aa bb", "cc dd", "ee ff"] {
                func space(_ selection: NSRange) -> Shot.Color {
                    editor.select(selection)
                    let shot = Shot(of: editor.controller.scrollView)
                    let box = shot.box(editor.box(of: word))
                    return shot.color((box.minX + box.maxX) / 2, (box.minY + box.maxY) / 2)
                }
                let plain = space(NSRange(location: editor.range("End").location, length: 0))
                let fill = look == .aqua ? Shot.Color(0xF1, 0xF3, 0xF6) : Shot.Color(0x23, 0x27, 0x30)
                XCTAssertFalse(Shot.differ(plain, fill, by: 1), "\(word) \(look.rawValue): \(plain)")
                XCTAssertGreaterThanOrEqual(Shot.contrast(space(editor.range(word)), plain), 1.3, "\(word) \(look.rawValue)")
            }
        }
    }

    /// A paragraph on the screen keeps its picture until somebody asks for a new one.
    func testAChangeOfFocusRedrawsTheSelectedRows() {
        func waiting(in view: NSView) -> Int {
            view.subviews.reduce(view.subviews.isEmpty && view.layer?.needsDisplay() == true ? 1 : 0) { $0 + waiting(in: $1) }
        }
        let editor = openEditor(table)
        editor.select(NSRange(location: editor.range("alpha").location, length: 60))
        XCTAssertEqual(waiting(in: editor.textView), 0)
        editor.window.isKey = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: editor.window)
        XCTAssertGreaterThan(waiting(in: editor.textView), 1)
        XCTAssertEqual(
            editor.controller.layoutManagerDelegate.tableSelection?.color, .unemphasizedSelectedTextBackgroundColor
        )
        editor.layout()
        editor.window.isKey = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: editor.window)
        XCTAssertGreaterThan(waiting(in: editor.textView), 1)
        editor.window.makeFirstResponder(nil)
        XCTAssertEqual(
            editor.controller.layoutManagerDelegate.tableSelection?.color, .unemphasizedSelectedTextBackgroundColor
        )
    }

    func testTheSelectionRunsOverTheGridAndFillsTheRow() throws {
        let editor = openEditor(table)
        let row = editor.fragment(of: "bravo")
        let frame = row.layoutFragmentFrame
        guard case .pipeTable(let model) = row.decoration.blockSurface else {
            return XCTFail("no table")
        }
        let theme = GalleyEditorTheme.theme(for: .technicalIDE)
        func boxes(_ start: String, _ end: String) -> [CGRect] {
            let (first, last) = (editor.range(start), editor.range(end))
            return PipeTableLayoutEngine.selectionBoxes(
                ofSource: first.location..<NSMaxRange(last), in: model,
                cardRect: CGRect(x: 0, y: 0, width: model.tableWidth, height: frame.height), theme: theme
            )
        }
        let one = try XCTUnwrap(boxes("bravo", "bravo").first)
        XCTAssertEqual(one.height, frame.height)
        let across = boxes("bravo", "code here")
        XCTAssertEqual(across.count, 2)
        XCTAssertEqual(across[0].maxX, model.columnWidths[0], accuracy: 0.01)
        XCTAssertEqual(across[1].minX, model.columnWidths[0], accuracy: 0.01)
        let whole = boxes("| bravo", "plain words |\n")
        XCTAssertEqual(whole.first?.minX, 0)
        XCTAssertEqual(try XCTUnwrap(whole.last).maxX, model.tableWidth, accuracy: 0.01)
    }

    // MARK: Up and Down

    func testDownKeepsItsColumnThroughATableAndBlankLines() {
        let editor = openEditor(table)
        editor.select(NSRange(location: editor.range("before").location + 3, length: 0))
        let x = editor.caretX
        var rows: [String] = []
        for _ in 0..<8 {
            editor.press(.down)
            let line = (editor.text as NSString).lineRange(for: NSRange(location: editor.caret, length: 0))
            rows.append((editor.text as NSString).substring(with: line).prefix(9).trimmingCharacters(in: .newlines))
        }
        XCTAssertEqual(rows, ["", "| Name | ", "| alpha o", "| bravo t", "| charlie", "", "Some word", ""])
        editor.press(.up)
        XCTAssertEqual(editor.caretX, x, accuracy: 6)
        for _ in 0..<7 {
            editor.press(.up)
        }
        XCTAssertEqual(editor.caret, editor.range("before").location + 3)
        XCTAssertEqual(editor.caretX, x, accuracy: 0.01)
    }

    func testTheColumnIsAPlaceOnThePageAlsoInIndentedLines() {
        let text = "Some plain words here\n> Quoted words here\n\n- A list with plain words\n  - [ ] A task\n\n# A heading here\n\nEnd of it\n"
        let editor = openEditor(text)
        editor.select(NSRange(location: 14, length: 0))
        let x = editor.caretX
        for start in ["Quoted", "\n- A", "A list", "A task", "\n# A", "A heading", "\nEnd", "End"] {
            editor.press(.down)
            if start.hasPrefix("\n") {
                XCTAssertEqual(editor.caret, editor.range(start).location, start)
            } else {
                let caretX = editor.caretX
                let next = editor.frame(at: editor.caret).width
                XCTAssertEqual(caretX, start == "A task" || start == "End" ? min(x, caretX) : x, accuracy: max(8, next), start)
                XCTAssertGreaterThan(editor.caret, editor.range(start).location, start)
            }
        }
    }

    func testAnotherKeyAClickOrAnEditSetsANewColumn() {
        let editor = openEditor("A long line of words\n\nAnother long line of words\n")
        let start = editor.range("words").location
        let actions: [(name: String, run: () -> Void)] = [
            ("Left and Right", { editor.press(.right); editor.press(.left) }),
            ("click", { editor.click(NSPoint(x: editor.frame(at: 21).minX + 1, y: editor.frame(at: 21).midY)) }),
            ("edit", { editor.type("x"); editor.undo() })
        ]
        for (name, run) in actions {
            editor.select(NSRange(location: start, length: 0))
            editor.press(.down)
            XCTAssertEqual(editor.caret, 21, name)
            run()
            editor.select(NSRange(location: 21, length: 0))
            editor.press(.down)
            XCTAssertEqual(editor.caret, 22, name)
        }
        editor.select(NSRange(location: start, length: 0))
        editor.press(.down)
        editor.press(.left)
        editor.press(.right)
        editor.press(.down)
        XCTAssertEqual(editor.caret, 22)
    }

    func testLeftAndRightStillOpenTheDelimiterRow() {
        let editor = openEditor(table)
        editor.select(NSRange(location: NSMaxRange(editor.range("Notes |")), length: 0))
        editor.press(.right)
        XCTAssertTrue(editor.isOpen("---"))
    }

    func testShiftDownAndUpComeBackToTheStart() {
        let text = """
        Short

        \(wrapping)

        Some **bold words** and `code` in a line
        \(table)
        | Name | Wraps |
        | --- | --- |
        | one | \(wrapping) |
        | two | short |

        \(wrapping)

        - a list with **bold**
          - [ ] and more
        > a quote

        One
        Two
        Three
        Four

        """
        let editor = openEditor(text)
        let last = editor.range("One").location
        var offset = 0
        var failures: [String] = []
        while offset < last {
            for (out, back) in [(Selector.shiftDown, Selector.shiftUp), (.shiftUp, .shiftDown)] {
                editor.controller.setSelection(NSRange(location: offset, length: 0))
                var ends: [Int] = []
                for command in [out, out, out, back, back, back] {
                    editor.textView.doCommand(by: command)
                    let range = editor.textView.selectedRange()
                    ends.append(range.location == offset ? NSMaxRange(range) : range.location)
                }
                // At the start of the text there is no third line to go to.
                if ends[2] != 0, ends[5] != offset || editor.textView.selectedRange().length > 0 {
                    failures.append("\(offset) \(out): \(ends)")
                }
            }
            offset += offset % 7 == 0 ? 11 : 13
        }
        XCTAssertEqual(failures, [])
    }

    func testShiftComesBackFromTheVeryEndAndStartOfTheText() {
        let editor = openEditor("One line\nand more\n\nThe last line")
        for (words, out, back) in [("last", Selector.shiftDown, Selector.shiftUp), ("line", .shiftUp, .shiftDown)] {
            let caret = editor.range(words).location
            editor.select(NSRange(location: caret, length: 0))
            editor.press(out)
            let toEdge = words == "last" ? NSRange(location: caret, length: 9) : NSRange(location: 0, length: caret)
            XCTAssertEqual(editor.textView.selectedRange(), toEdge)
            editor.press(back)
            XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: caret, length: 0))
            // Nothing to go back to now, so it goes on.
            editor.press(back)
            XCTAssertGreaterThan(editor.textView.selectedRange().length, 0)
            XCTAssertNotEqual(editor.textView.selectedRange(), toEdge)
        }
    }

    func testAMoveWithoutShiftForgetsTheWayBackFromTheEnd() {
        let text = "One line\nand more\nThe last line"
        let editor = openEditor(text)
        let caret = editor.range("last").location
        for moves in [[Selector.down], [.shiftDown, .down]] {
            editor.select(NSRange(location: caret, length: 0))
            moves.forEach { editor.press($0) }
            XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: text.utf16.count, length: 0))
            editor.press(.shiftUp)
            XCTAssertLessThan(editor.textView.selectedRange().location, editor.range("The").location, "\(moves)")
        }
        editor.select(NSRange(location: 4, length: 0))
        editor.press(.up)
        editor.press(.shiftDown)
        XCTAssertGreaterThan(editor.textView.selectedRange().length, 8)
    }

    func testAnEscapedPipeIsSelectedWhole() {
        let text = "Top\n\n| Name | Note |\n| --- | --- |\n| one | left \\| right |\n| two | plain |\n"
        let editor = openEditor(text)
        let pipe = editor.start(of: "| right")
        editor.drag([pipe, editor.end(of: "right")])
        XCTAssertEqual(editor.selected, "\\| right")
        editor.textView.delete(nil)
        XCTAssertEqual(editor.text, text.replacingOccurrences(of: "\\| right", with: ""))
        editor.undo()
        editor.select(NSRange(location: 0, length: 0))
        editor.drag([editor.end(of: "right"), pipe])
        XCTAssertEqual(editor.selected, "\\| right")
        editor.select(NSRange(location: 0, length: 0))
        editor.drag([editor.start(of: "left"), pipe])
        XCTAssertEqual(editor.selected, "left ")
        editor.select(NSRange(location: 0, length: 0))
        editor.drag([pipe])
        XCTAssertEqual(editor.caret, editor.range("\\| right").location, "a letter typed here must not split the two")
    }

    func testShiftDownTakesOneLineAtATimeWhereTheTextWraps() {
        let editor = openEditor("\(wrapping)\n\nEnd\n")
        let lines = editor.fragment(of: "Words that").textLineFragments.map(\.characterRange)
        XCTAssertGreaterThan(lines.count, 2)
        // The end of the first line. The same offset is also the start of the second.
        editor.select(NSRange(location: 0, length: 0))
        editor.press(#selector(NSResponder.moveToEndOfLineAndModifySelection(_:)))
        let end = NSMaxRange(editor.textView.selectedRange())
        XCTAssertEqual(end, lines[1].location, accuracy: 1)
        editor.press(.shiftDown)
        let next = NSMaxRange(editor.textView.selectedRange())
        XCTAssertTrue((lines[1].location + 20...lines[2].location).contains(next), "\(next) in \(lines)")
        editor.press(.shiftUp)
        XCTAssertEqual(NSMaxRange(editor.textView.selectedRange()), end)
    }

    func testShiftLeftThenShiftDownMovesTheSameEnd() {
        let editor = openEditor("Same line of words\nSame line of words\nSame line of words\n")
        let start = 2 * 19 + 8
        editor.select(NSRange(location: start, length: 0))
        editor.press(.shiftLeft, times: 2)
        editor.press(.shiftUp)
        XCTAssertEqual(NSMaxRange(editor.textView.selectedRange()), start)
        editor.press(.shiftRight)
        XCTAssertEqual(NSMaxRange(editor.textView.selectedRange()), start)
        editor.press(.shiftDown)
        XCTAssertLessThan(editor.textView.selectedRange().length, 3)
        XCTAssertEqual(NSMaxRange(editor.textView.selectedRange()), start)
    }

    func testDownWhileComposingIsLeftToTheInputMethod() {
        let editor = openEditor(table)
        editor.select(NSRange(location: editor.range("bravo").location, length: 0))
        editor.compose("に")
        let before = editor.text
        editor.textView.doCommand(by: .down)
        XCTAssertEqual(editor.text, before)
    }

    func testDownScrollsTheCaretIntoView() {
        let rows = (0..<60).map { "| row \($0) | words |" }.joined(separator: "\n")
        let editor = openEditor("Start\n\n| A | B |\n| --- | --- |\n\(rows)\n\nEnd\n")
        editor.select(NSRange(location: 2, length: 0))
        editor.press(.down, times: 40)
        let caret = editor.controller.selectionFrames(for: NSRange(location: editor.caret, length: 1)).first
        XCTAssertGreaterThan(editor.scrollY, 100)
        XCTAssertTrue(editor.textView.visibleRect.intersects(caret ?? .null))
        XCTAssertTrue(editor.isOpen("row 37"))
    }
}
