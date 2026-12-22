import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
final class LinkAndTaskEditorTests: XCTestCase {
    private final class KeyWindow: NSWindow {
        var isKey = true
        override var isKeyWindow: Bool { isKey }
        override var canBecomeKey: Bool { true }
    }

    @MainActor
    private final class Editor {
        let window: KeyWindow
        let controller: GalleyEditorController
        var followed: [ResolvedLinkTarget] = []
        var textView: GalleyTextView { controller.textView }
        var text: String { textView.galleyTextStorage.string }
        var scrollY: CGFloat { controller.scrollView.contentView.bounds.origin.y }

        init(_ text: String, width: CGFloat = 1_000) {
            _ = NSApplication.shared
            window = KeyWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: 700),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            controller = GalleyEditorController(frame: window.contentLayoutRect, chromeMode: .technicalIDE)
            window.contentView = controller.scrollView
            window.orderBack(nil)
            window.makeFirstResponder(controller.textView)
            controller.loadDocument(text: text, stabilize: true)
            textView.onFollowLink = { [unowned self] in followed.append($0) }
            layout()
        }

        func layout() {
            window.layoutIfNeeded()
            controller.layoutVisibleViewport()
            window.displayIfNeeded()
        }

        func range(_ needle: String) -> NSRange {
            let range = (text as NSString).range(of: needle)
            precondition(range.location != NSNotFound, "'\(needle)' is not in the text")
            return range
        }

        func frame(at offset: Int) -> CGRect {
            controller.selectionFrames(for: NSRange(location: offset, length: 1)).first ?? .null
        }

        func center(of needle: String) -> NSPoint {
            let range = range(needle)
            let frame = frame(at: range.location + range.length / 2)
            return NSPoint(x: frame.midX, y: frame.midY)
        }

        func fragment(of needle: String) -> GalleyLayoutFragment {
            let storage = textView.galleyContentStorage
            let location = storage.location(storage.documentRange.location, offsetBy: range(needle).location)!
            return textView.galleyTextLayoutManager.textLayoutFragment(for: location) as! GalleyLayoutFragment
        }

        func tableTextPoint(onRowOf needle: String, target: String) -> NSPoint? {
            let y = fragment(of: needle).layoutFragmentFrame.midY + textView.textContainerOrigin.y
            return stride(from: CGFloat(0), to: textView.bounds.width, by: 2)
                .map { NSPoint(x: $0, y: y) }
                .first { textView.link(atViewPoint: $0)?.target == .relativeFile(path: target, anchor: nil) }
        }

        func checkboxCenter(onLineOf needle: String) -> NSPoint? {
            fragment(of: needle).taskCheckboxContainerHitRect().map {
                NSPoint(x: $0.midX + textView.textContainerOrigin.x, y: $0.midY + textView.textContainerOrigin.y)
            }
        }

        func event(_ type: NSEvent.EventType, at viewPoint: NSPoint, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(
                with: type,
                location: textView.convert(viewPoint, to: nil),
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )!
        }

        /// Sent to the view under the pointer, because `NSWindow.sendEvent` drops plain clicks while the test
        /// process is inactive. The mouse up waits in the queue first, because NSTextView tracks a plain click
        /// until it sees one.
        func click(_ point: NSPoint, _ modifiers: NSEvent.ModifierFlags = [], releaseAt release: NSPoint? = nil) {
            NSApp.postEvent(event(.leftMouseUp, at: release ?? point, modifiers), atStart: true)
            let down = event(.leftMouseDown, at: point, modifiers)
            let view = window.contentView!.superview!.hitTest(down.locationInWindow)!
            view.mouseDown(with: down)
            if let up = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) {
                view.mouseUp(with: up)
            }
            layout()
        }

        func pressCommand(_ isDown: Bool) {
            textView.flagsChanged(
                with: NSEvent.keyEvent(
                    with: .flagsChanged,
                    location: .zero,
                    modifierFlags: isDown ? .command : [],
                    timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil,
                    characters: "",
                    charactersIgnoringModifiers: "",
                    isARepeat: false,
                    keyCode: 55
                )!
            )
        }

        /// Ends the event's undo group, which AppKit does between two real events.
        func finishEvent() {
            RunLoop.current.run(until: Date())
        }

        func type(_ text: String) {
            textView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            finishEvent()
            layout()
        }

        func undo() {
            textView.undoManager!.undo()
            layout()
        }
    }

    func testEveryDrawnCharacterOfALinkHitsItAndItsSurroundingsDoNot() {
        let editor = Editor("""
        Top

        A [one](a.md), [two **bold** 👍 né](<b c.md> "T")[three](c.md) and [four][r] plus [r].
        See <https://example.com/x> or <me@example.com> in *text [five](e.md)*

        [r]: r.md
        """)
        for label in ["one", "two", "bold", "👍 né", "three", "four", "https://example.com/x", "me@example.com", "five"] {
            let range = editor.range(label)
            let expected = editor.controller.documentState.link(atUTF16Offset: range.location)
            XCTAssertNotNil(expected, label)
            for offset in range.location..<NSMaxRange(range) {
                let frame = editor.frame(at: offset)
                guard frame.width > 1 else { continue }
                for x in [frame.minX + 0.5, frame.midX, frame.maxX - 0.5] {
                    XCTAssertEqual(
                        editor.textView.link(atViewPoint: NSPoint(x: x, y: frame.midY)), expected, "\(label) \(offset)"
                    )
                }
            }
        }
        for plain in ["A ", " plus", " or ", "text "] {
            XCTAssertNil(editor.textView.link(atViewPoint: editor.center(of: plain)), plain)
        }
    }

    func testBlankSpaceAfterALineThatEndsInALinkIsNotTheLink() {
        let editor = Editor("Top\n\nEnds in [a link](a.md)\n\n[only](b.md)\n\n# Title [here](c.md)\n")
        for label in ["a link", "only", "here"] {
            let range = editor.range(label)
            let last = editor.frame(at: NSMaxRange(range) - 1)
            XCTAssertNotNil(editor.textView.link(atViewPoint: NSPoint(x: last.midX, y: last.midY)), label)
            for distance in [3.0, 40, 400] {
                XCTAssertNil(
                    editor.textView.link(atViewPoint: NSPoint(x: last.maxX + distance, y: last.midY)),
                    "\(label) + \(distance)"
                )
            }
        }
        XCTAssertNil(editor.textView.link(atViewPoint: NSPoint(x: 300, y: 690)), "below the text")
        XCTAssertNil(editor.textView.link(atViewPoint: NSPoint(x: 2, y: editor.center(of: "only").y)), "left margin")
    }

    func testALinkThatWrapsHitsOnBothLinesButNotBesideThem() {
        let label = Array(repeating: "word", count: 40).joined(separator: " ")
        let editor = Editor("Top\n\nStart [\(label)](a.md) end\n", width: 600)
        let range = editor.range(label)
        let first = editor.frame(at: range.location)
        let last = editor.frame(at: NSMaxRange(range) - 1)
        XCTAssertGreaterThan(last.midY, first.maxY)
        XCTAssertNotNil(editor.textView.link(atViewPoint: NSPoint(x: first.midX, y: first.midY)))
        XCTAssertNotNil(editor.textView.link(atViewPoint: NSPoint(x: last.midX, y: last.midY)))
        XCTAssertNil(editor.textView.link(atViewPoint: NSPoint(x: last.maxX + 60, y: last.midY)))
    }

    func testARevealedLinkCanBeFollowedFromItsVisibleSource() {
        let editor = Editor("See [guide](docs/a.md) now\n")
        editor.controller.setSelection(NSRange(location: editor.range("guide").location, length: 0))
        editor.layout()
        XCTAssertGreaterThan(editor.frame(at: editor.range("docs").location).width, 3)
        editor.click(editor.center(of: "docs/a.md"), .command)
        XCTAssertEqual(editor.followed, [.relativeFile(path: "docs/a.md", anchor: nil)])
    }

    func testLinksInARenderedTableHitOnlyOnTheirText() throws {
        let editor = Editor("""
        Top

        | Left | Center | Right |
        | :--- | :----: | ----: |
        | go [aa](a.md) x | [bbb](b.md) | see [cc][r] |
        | [first](d.md)<br>x | plain |  |

        [r]: c.md
        """)
        let row = editor.fragment(of: "| go")
        XCTAssertTrue(row.isRenderedTableRow)
        let frame = row.layoutFragmentFrame
        let y = frame.midY + editor.textView.textContainerOrigin.y

        var runs: [(target: ResolvedLinkTarget, width: CGFloat)] = []
        var previous: ResolvedLinkTarget?
        for x in stride(from: CGFloat(0), to: editor.textView.bounds.width, by: 1) {
            let target = editor.textView.link(atViewPoint: NSPoint(x: x, y: y))?.target
            if let target, target == previous {
                runs[runs.count - 1].width += 1
            } else if let target {
                runs.append((target, 1))
            }
            previous = target
        }
        XCTAssertEqual(runs.map(\.target), ["a.md", "b.md", "c.md"].map { .relativeFile(path: $0, anchor: nil) })
        for run in runs {
            XCTAssertTrue((10...40).contains(run.width), "\(run)")
        }
        XCTAssertNil(editor.textView.link(atViewPoint: NSPoint(x: frame.midX, y: y - frame.height)))
    }

    func testCommandClickFollowsOnReleaseAndLeavesTheCaretAlone() {
        let editor = Editor("Top\n\nSee [guide](a.md#x) now\n")
        let link = editor.center(of: "guide")

        editor.click(link, .command)
        XCTAssertEqual(editor.followed, [.relativeFile(path: "a.md", anchor: "x")])
        XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 0, length: 0))

        editor.click(link, .command, releaseAt: editor.center(of: "Top"))
        XCTAssertEqual(editor.followed.count, 1, "dragging off the link cancels")
        editor.click(link, [.command, .shift])
        XCTAssertEqual(editor.followed.count, 1)
    }

    func testAPlainClickOnALinkOnlyPlacesTheCaret() {
        let editor = Editor("Top\n\nSee [guide](https://example.com) and <https://example.com/x>\n")
        for label in ["guide", "example.com/x"] {
            let range = editor.range(label)
            editor.click(editor.center(of: label))
            XCTAssertTrue(NSLocationInRange(editor.textView.selectedRange().location, range), label)
            XCTAssertEqual(editor.textView.selectedRange().length, 0)
            XCTAssertTrue(editor.controller.documentState.currentPlan.revealedDelimiterSpans.contains {
                NSIntersectionRange($0.ownerNodeRange.nsRange, range).length > 0
            }, label)
        }
        XCTAssertEqual(editor.followed, [])
    }

    func testMarkedTextBlocksFollowingAndToggling() {
        let editor = Editor("Top \n\nSee [guide](a.md)\n\n- [ ] task\n")
        let link = editor.center(of: "guide")
        let checkbox = editor.checkboxCenter(onLineOf: "- [ ] task")!
        editor.controller.setSelection(NSRange(location: 4, length: 0))
        editor.textView.setMarkedText(
            "か",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertNil(editor.textView.pointerTarget(atWindowPoint: editor.textView.convert(link, to: nil), modifiers: .command))
        XCTAssertNil(editor.textView.pointerTarget(atWindowPoint: editor.textView.convert(checkbox, to: nil), modifiers: []))
        XCTAssertTrue(editor.text.contains("- [ ] task"))
        editor.textView.unmarkText()

        editor.controller.setSelection(NSRange(location: editor.range("guide").location + 2, length: 0))
        editor.textView.setMarkedText(
            "か",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertNotNil(editor.textView.linkAtCaret)
        editor.textView.followLink(nil)
        XCTAssertEqual(editor.followed, [])
        editor.textView.unmarkText()
        editor.textView.followLink(nil)
        XCTAssertEqual(editor.followed, [.relativeFile(path: "a.md", anchor: nil)])
    }

    func testAReferenceLinkFollowsItsLatestDefinition() {
        for newline in ["\n", "\r\n"] {
            let editor = Editor(["See [guide].", "", "[guide]: old.md", "  \"The Guide\"", ""].joined(separator: newline))
            func target() -> String? {
                editor.controller.setSelection(NSRange(location: editor.range("guide").location, length: 0))
                editor.followed = []
                editor.textView.followLink(nil)
                guard case .relativeFile(let path, _)? = editor.followed.first else { return nil }
                return path
            }
            func replace(_ old: String, with new: String) {
                editor.controller.setSelection(editor.range(old))
                editor.type(new)
            }
            XCTAssertEqual(target(), "old.md")
            replace("old.md", with: "new.md")
            XCTAssertEqual(target(), "new.md")
            replace("\"The Guide\"", with: "[faq]: faq.md")
            XCTAssertEqual(target(), "new.md")
            replace("[guide]: ", with: "")
            XCTAssertNil(target())
            for expected in ["new.md", "new.md", "old.md"] {
                editor.undo()
                XCTAssertEqual(target(), expected)
            }
            editor.textView.undoManager!.redo()
            XCTAssertEqual(target(), "new.md")
        }
    }

    func testFollowLinkUsesTheLinkAroundOrBeforeTheCaret() {
        let editor = Editor("x[a](a.md)[b](b.md) y\n")
        func target(at offset: Int) -> String? {
            editor.controller.setSelection(NSRange(location: offset, length: 0))
            if case .relativeFile(let path, _)? = editor.textView.linkAtCaret?.target { return path }
            return nil
        }
        XCTAssertNil(target(at: 0))
        XCTAssertEqual(target(at: 1), "a.md")
        XCTAssertEqual(target(at: 9), "a.md")
        XCTAssertEqual(target(at: 10), "b.md")
        XCTAssertEqual(target(at: 19), "b.md")
        XCTAssertNil(target(at: 20))
        editor.textView.followLink(nil)
        XCTAssertEqual(editor.followed, [])
        _ = target(at: 12)
        editor.textView.followLink(nil)
        XCTAssertEqual(editor.followed, [.relativeFile(path: "b.md", anchor: nil)])
    }

    func testThePointingHandFollowsTheCommandKeyThePointerAndTheKeyWindow() {
        let editor = Editor("Top\n\nSee [guide](a.md) and [undefined] now\n")
        let link = editor.center(of: "guide")
        func move(_ point: NSPoint, _ modifiers: NSEvent.ModifierFlags = []) {
            editor.textView.mouseMoved(with: editor.event(.mouseMoved, at: point, modifiers))
        }
        func assertHand(_ expected: Bool, _ step: String, line: UInt = #line) {
            XCTAssertEqual(NSCursor.current == .pointingHand, expected, step, line: line)
        }

        move(link)
        assertHand(false, "no Cmd")
        editor.pressCommand(true)
        assertHand(true, "Cmd pressed while hovering")
        editor.pressCommand(false)
        assertHand(false, "Cmd released while hovering")
        move(link, .command)
        assertHand(true, "moved with Cmd held")
        move(editor.center(of: "undefined"), .command)
        assertHand(false, "off the link")
        move(link, .command)
        editor.textView.mouseExited(
            with: NSEvent.enterExitEvent(
                with: .mouseExited,
                location: NSPoint(x: -50, y: -50),
                modifierFlags: .command,
                timestamp: 0,
                windowNumber: editor.window.windowNumber,
                context: nil,
                eventNumber: 0,
                trackingNumber: 0,
                userData: nil
            )!
        )
        assertHand(false, "left the view")
        editor.pressCommand(true)
        assertHand(false, "Cmd pressed after the pointer left")
        move(link, .command)
        editor.window.isKey = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: editor.window)
        assertHand(false, "window lost key")
        move(link, .command)
        assertHand(false, "hover in a window that is not key")
    }

    func testClickingACheckboxReplacesOneCharacterAndNothingElse() {
        let source = [
            "Top", "", "- [ ] open **bold**", "- [x] done", "  - [X] nested upper", "    1. [ ] deep ordered",
            "1. [ ] ordered", "2) [x] paren", "> - [ ] quoted", "* [ ] star 👩‍👩‍👧", "+ [ ] plus e\u{301}"
        ]
        for newline in ["\n", "\r\n"] {
            let text = source.joined(separator: newline) + newline
            let editor = Editor(text)
            editor.controller.setSelection(NSRange(location: 1, length: 1))
            editor.layout()

            for (line, label) in zip(source.dropFirst(2), ["open", "done", "nested", "deep", "ordered", "paren", "quoted", "star", "plus"]) {
                let isChecked = line.contains("[x]") || line.contains("[X]")
                let mark = editor.range(line).location + (line as NSString).range(of: "[").location + 1
                let expected = (text as NSString).replacingCharacters(
                    in: NSRange(location: mark, length: 1),
                    with: isChecked ? " " : "x"
                )
                guard let point = editor.checkboxCenter(onLineOf: line) else {
                    XCTFail("no checkbox for \(label)")
                    continue
                }
                editor.click(point)
                XCTAssertEqual(editor.text, expected, label)
                XCTAssertEqual(editor.controller.documentState.engine.buffer.fullString(), expected, label)
                XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 1, length: 1), label)
                editor.finishEvent()

                editor.undo()
                XCTAssertEqual(editor.text, text, "undo \(label)")
                XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 1, length: 1), "undo \(label)")
                XCTAssertFalse(editor.textView.undoManager!.canUndo, "one undo step for \(label)")
                XCTAssertNotNil(editor.checkboxCenter(onLineOf: line), "still drawn after undo \(label)")

                editor.textView.undoManager!.redo()
                XCTAssertEqual(editor.text, expected, "redo \(label)")
                editor.undo()
            }
            XCTAssertEqual(editor.textView.willSwitchToNSLayoutManagerCount, 0)
            XCTAssertTrue(editor.textView.hasEmptyRenderingAttributes())
        }
    }

    func testACheckboxClickIsItsOwnUndoStepAfterTyping() {
        let editor = Editor("Top\n\n- [ ] task\n")
        editor.controller.setSelection(NSRange(location: 3, length: 0))
        editor.type("a")
        editor.click(editor.checkboxCenter(onLineOf: "- [ ] task")!)
        editor.finishEvent()
        editor.type("b")
        XCTAssertEqual(editor.text, "Topab\n\n- [x] task\n")
        editor.undo()
        XCTAssertEqual(editor.text, "Topa\n\n- [x] task\n")
        editor.undo()
        XCTAssertEqual(editor.text, "Topa\n\n- [ ] task\n")
        editor.undo()
        XCTAssertEqual(editor.text, "Top\n\n- [ ] task\n")
    }

    func testClicksLandCorrectlyAfterTextAboveThemChanged() {
        let below = "\n\n- [ ] task\n\n| Head |\n| --- |\n| go [cell](c.md) |\n\nSee [guide](a.md)\n"
        let editor = Editor("Top" + below)
        for (typed, top) in [("abc", "Topabc"), ("👍é", "Topabc👍é"), ("\n\nnew ", "Topabc👍é\n\nnew ")] {
            editor.controller.setSelection(NSRange(location: (editor.text as NSString).range(of: below).location, length: 0))
            editor.type(typed)

            editor.followed = []
            editor.click(editor.center(of: "guide"), .command)
            editor.click(editor.tableTextPoint(onRowOf: "| go", target: "c.md")!, .command)
            XCTAssertEqual(editor.followed, ["a.md", "c.md"].map { .relativeFile(path: $0, anchor: nil) }, typed)

            editor.click(editor.checkboxCenter(onLineOf: "- [ ] task")!)
            XCTAssertEqual(editor.text, top + below.replacingOccurrences(of: "[ ]", with: "[x]"), typed)
            editor.click(editor.checkboxCenter(onLineOf: "- [x] task")!)
            XCTAssertEqual(editor.text, top + below, typed)
            editor.finishEvent()
        }
        editor.click(editor.tableTextPoint(onRowOf: "| go", target: "c.md")!)
        XCTAssertTrue(NSLocationInRange(editor.textView.selectedRange().location, editor.range("[cell](c.md)")))
    }

    func testACheckboxClickKeepsTheScrollPositionAndUndoBringsItBackIntoView() {
        let lines = (0..<300).map { "- [ ] task \($0) with some words\n" }.joined()
        let editor = Editor("Top\n\n" + lines)
        editor.controller.setSelection(NSRange(location: 0, length: 0))
        editor.textView.scrollRangeToVisible(editor.range("task 150 "))
        editor.layout()
        let scrollY = editor.scrollY
        XCTAssertGreaterThan(scrollY, 1_000)

        editor.click(editor.checkboxCenter(onLineOf: "- [ ] task 150 ")!)
        XCTAssertTrue(editor.text.contains("- [x] task 150 "))
        XCTAssertEqual(editor.scrollY, scrollY, accuracy: 0.01)
        XCTAssertEqual(editor.textView.selectedRange().location, 0)
        editor.finishEvent()

        editor.controller.scrollView.contentView.scroll(to: .zero)
        editor.layout()
        editor.undo()
        XCTAssertTrue(editor.text.contains("- [ ] task 150 "))
        XCTAssertTrue(editor.textView.visibleRect.contains(editor.frame(at: editor.range("task 150 ").location)))
    }

    func testClicksOnARevealedTaskOrBesideTheCheckboxPlaceTheCaret() {
        let editor = Editor("Top\n\n- [ ] task\n- [ ] other\n")
        let checkbox = editor.checkboxCenter(onLineOf: "- [ ] task")!
        editor.controller.setSelection(NSRange(location: editor.range("task").location, length: 0))
        editor.layout()
        XCTAssertNil(editor.checkboxCenter(onLineOf: "- [ ] task"))
        editor.click(checkbox)
        XCTAssertEqual(editor.text, "Top\n\n- [ ] task\n- [ ] other\n")
        XCTAssertTrue(NSLocationInRange(editor.textView.selectedRange().location, editor.range("- [ ] task")))

        editor.click(editor.center(of: "other"))
        XCTAssertEqual(editor.text, "Top\n\n- [ ] task\n- [ ] other\n")
        XCTAssertTrue(NSLocationInRange(editor.textView.selectedRange().location, editor.range("other")))
    }

    func testReleasingOffTheCheckboxCancels() {
        let editor = Editor("Top\n\n- [ ] task\n")
        editor.click(editor.checkboxCenter(onLineOf: "- [ ] task")!, releaseAt: editor.center(of: "Top"))
        XCTAssertEqual(editor.text, "Top\n\n- [ ] task\n")
        XCTAssertFalse(editor.textView.undoManager!.canUndo)
    }
}
