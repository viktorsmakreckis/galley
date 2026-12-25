import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// Measures the drawing, from the top of a capital letter and from the baseline. `HHH` and `EHE` have neither
/// descenders nor overshoot, so their ink reaches exactly from one to the other.
@MainActor
final class LineMetricsAndSpacingTests: XCTestCase {
    private struct Kind {
        let name: String
        let text: String
        /// AppKit paints the selection under the paragraph, and these paint a card over it.
        var isOnCard = false
    }

    private let kinds = [
        Kind(name: "body", text: "Body HHH text"),
        Kind(name: "bold", text: "Some **bold HHH text** here"),
        Kind(name: "inline code", text: "Some `code HHH` here", isOnCard: true),
        Kind(name: "wrapped line", text: String(repeating: "word and ", count: 14) + "HHH end"),
        Kind(name: "heading 1", text: "# Title HHH here"),
        Kind(name: "heading 2", text: "## Title HHH here"),
        Kind(name: "heading 3", text: "### Title HHH here"),
        Kind(name: "heading 4", text: "#### Title HHH here"),
        Kind(name: "list", text: "- item HHH here"),
        Kind(name: "ordered list", text: "12. item HHH here"),
        Kind(name: "task", text: "- [ ] task HHH here"),
        Kind(name: "quote", text: "> quote HHH here"),
        Kind(name: "heading in a quote", text: "> ## Title HHH here"),
        Kind(name: "code", text: "```swift\nlet HHH = 1\n```", isOnCard: true),
        Kind(name: "code in a quote", text: "> ```swift\n> let HHH = 1\n> ```", isOnCard: true),
        Kind(name: "frontmatter", text: "---\ntitle: HHH\n---", isOnCard: true),
        Kind(name: "table header", text: "| Name HHH | Kind |\n| --- | --- |\n| a | b |", isOnCard: true),
        Kind(name: "table row", text: "| Name | Kind |\n| --- | --- |\n| a HHH | b |\n| c | d |", isOnCard: true)
    ]

    private func open(_ text: String, _ mode: EditorChromeMode, width: CGFloat = 1_000) -> EditorHarness {
        let editor = openEditor(text, width: width)
        editor.controller.setChromeMode(mode)
        editor.select(NSRange(location: editor.text.utf16.count, length: 0))
        return editor
    }

    private func moveCaret(behind needle: String, in editor: EditorHarness) {
        editor.select(NSRange(location: NSMaxRange(editor.range(needle)), length: 0))
    }

    /// The ink of the first capital of `needle`, in a picture of the page.
    private func capital(of needle: String, in shot: Shot, of editor: EditorHarness) throws -> Shot.Box {
        let frame = editor.frame(at: editor.range(needle).location)
        let box = shot.box(frame)
        let ground = shot.color(box.minX, box.minY + 4 * shot.scale)
        return try XCTUnwrap(shot.ink(in: box, on: ground), needle)
    }

    func testTheCaretAndTheSelectionStandEvenlyAroundTheText() throws {
        for mode in EditorChromeMode.allCases {
            for kind in kinds {
                let name = "\(kind.name) \(mode)"
                let editor = open(kind.text + "\n\nLast\n", mode)
                defer { editor.window.close() }
                let word = editor.range("HHH")
                moveCaret(behind: "HHH", in: editor)
                let caret = try XCTUnwrap(editor.textView.subviews.first { $0 is NSTextInsertionIndicator }, name).frame
                let plain = Shot(of: editor.controller.scrollView)
                let ink = try capital(of: "HHH", in: plain, of: editor)
                editor.select(word)
                let line = try XCTUnwrap(editor.controller.selectionFrames(for: word).first, name)

                for (what, frame) in [("caret", caret), ("selection", line)] {
                    let space = plain.space(around: ink, in: plain.box(frame))
                    XCTAssertEqual(space.above, space.below, accuracy: 0.5, "\(what) \(name)")
                    XCTAssertGreaterThan(space.above, 4, "\(what) \(name)")
                }
                if !kind.isOnCard {
                    let painted = try XCTUnwrap(plain.box(differingFrom: Shot(of: editor.controller.scrollView)), name)
                    let space = plain.space(around: ink, in: painted)
                    XCTAssertEqual(space.above, space.below, accuracy: 0.5, "painted selection \(name)")
                }
            }
        }
    }

    /// A column of pixels between the rounded corners of a card and its text.
    private func cardEdge(in editor: EditorHarness, of shot: Shot) -> Int {
        Int(editor.textView.textContainerOrigin.x + 10) * shot.scale
    }

    /// The room around the text of a card, from `first` in its first line to `last` in its last.
    private func space(from first: String, to last: String, in editor: EditorHarness) throws
        -> (above: Double, below: Double, left: Double, card: Shot.Box, shot: Shot)
    {
        let shot = Shot(of: editor.controller.scrollView)
        let (top, bottom) = (try capital(of: first, in: shot, of: editor), try capital(of: last, in: shot, of: editor))
        let x = cardEdge(in: editor, of: shot)
        // Just above the capitals, nothing is in the way of the edges beside them.
        let (upper, lower) = (shot.surface(aroundX: x, y: top.minY - 4), shot.surface(aroundX: x, y: bottom.minY - 4))
        let card = (minX: upper.minX, maxX: upper.maxX, minY: upper.minY, maxY: lower.maxY)
        return (
            shot.space(around: top, in: card).above, shot.space(around: bottom, in: card).below,
            shot.space(around: top, in: card).left, card, shot
        )
    }

    func testACodeBlockHasTheSameRoomOnAllSides() throws {
        let code = "```HEH\nHHH first\n  second\n\nEHE last\n```"
        for (name, text) in [("one line", "```HEH\nHHH EHE\n```"), ("many lines", code)] {
            for around in ["%\n\nLast\n", "Intro\n\n%\n\nLast\n", "Intro\n\n%"] {
                let editor = open(around.replacingOccurrences(of: "%", with: text), .monospaceWriter)
                if !around.hasPrefix("%") { editor.select(NSRange(location: 0, length: 0)) }
                let (above, below, left, card, shot) = try space(from: "HHH", to: "EHE", in: editor)
                let row = try capital(of: "HHH", in: shot, of: editor)
                let corner = (card.maxX - 60 * shot.scale, card.maxX - 2, row.minY - 8, row.maxY + 8)
                let language = try XCTUnwrap(shot.ink(in: corner, on: shot.color(card.maxX - 4, row.minY)), name)
                let right = Double(edge(of: shot, from: language.maxX + 2, y: row.minY) - language.maxX) / Double(shot.scale)
                for (side, room) in ["above": above, "below": below, "left": left, "right": right] {
                    XCTAssertEqual(room, 17.25, accuracy: 0.75, "\(side) \(name) in \(around.debugDescription)")
                }
                XCTAssertEqual(above, below, accuracy: 0.5, name)
                XCTAssertEqual(language.maxY, row.maxY, "the language stands on the line of the code")
            }
        }
    }

    private func edge(of shot: Shot, from x: Int, y: Int) -> Int {
        shot.surface(aroundX: x, y: y).maxX
    }

    func testCardsWhoseFencesAreLinesHaveTheSameRoomAboveAndBelow() throws {
        for (name, mode, text, inset) in [
            ("code", EditorChromeMode.technicalIDE, "```HHH\nEHE\n```", 1.0),
            ("frontmatter", .technicalIDE, "---\nHHH: 1\nEHE: 2\n---", 2.0),
            ("frontmatter", .monospaceWriter, "---\nHHH: 1\nEHE: 2\n---", 2.0)
        ] {
            let editor = open(text + "\n\nLast\n", mode)
            let line = Double(editor.frame(at: editor.range("EHE").location).height)
            let (above, below, _, _, _) = try space(from: "HHH", to: "EHE", in: editor)
            // The last line of each card is a fence, and the first line of frontmatter is too.
            let (roomAbove, roomBelow) = (above - (inset - 1) * line, below - line)
            XCTAssertEqual(roomAbove, roomBelow, accuracy: 0.5, "\(name) \(mode)")
            XCTAssertEqual(roomAbove, name == "code" ? 17 : 13, accuracy: 0.5, "\(name) \(mode)")
        }
    }

    private let table = "Intro\n\n| HHH | Kind |\n| --- | --- |\n| EHE | b |\n| HEH | b |\n| EEH | b |\n\nTail\n"

    func testTableRowsHaveTheSameRoomAboveAndBelow() throws {
        for mode in EditorChromeMode.allCases {
            for (row, needle) in [("header", "HHH"), ("first", "EHE"), ("middle", "HEH"), ("last", "EEH")] {
                let editor = open(table, mode)
                defer { editor.window.close() }
                let finished = try finishedRowSpace(of: needle, in: editor)
                XCTAssertEqual(finished.above, finished.below, accuracy: 0.5, "finished \(row) \(mode)")

                editor.select(NSRange(location: NSMaxRange((editor.text as NSString).lineRange(for: editor.range(needle))) - 1, length: 0))
                let shot = Shot(of: editor.controller.scrollView)
                let ink = try capital(of: needle, in: shot, of: editor)
                let card = shot.surface(aroundX: cardEdge(in: editor, of: shot), y: ink.maxY)
                let space = shot.space(around: ink, in: card)
                let start = (editor.text as NSString).lineRange(for: editor.range(needle)).location
                let left = Double(editor.frame(at: start).minX - editor.textView.textContainerOrigin.x)
                XCTAssertEqual(space.above, space.below, accuracy: 0.5, "raw \(row) \(mode)")
                for room in [space.above, space.below, left] {
                    XCTAssertTrue((10...12).contains(room), "raw \(row) \(mode): \(room)")
                }
            }
        }
    }

    private func finishedRowSpace(of needle: String, in editor: EditorHarness) throws -> (above: Double, below: Double) {
        let shot = Shot(of: editor.controller.scrollView)
        let (card, ink) = try finishedCell(of: needle, in: shot, of: editor)
        let space = shot.space(around: ink, in: card)
        return (space.above, space.below)
    }

    private func finishedCell(of needle: String, in shot: Shot, of editor: EditorHarness) throws -> (card: Shot.Box, ink: Shot.Box) {
        let middle = Int((editor.fragment(of: needle).layoutFragmentFrame.midY + editor.textView.textContainerOrigin.y)) * shot.scale
        let x = cardEdge(in: editor, of: shot)
        let card = shot.surface(aroundX: x, y: middle)
        let area = (x, x + 40 * shot.scale, card.minY, card.maxY)
        return (card, try XCTUnwrap(shot.ink(in: area, on: shot.color(x, middle)), needle))
    }

    func testLineNumbersAndMarksStandOnTheLineOfTheirText() throws {
        // A longer hanging mark takes the place of the number.
        for kind in kinds where !["wrapped line", "heading 4", "code in a quote"].contains(kind.name) {
            let editor = open(kind.text + "\n\nLast\n", .technicalIDE)
            defer { editor.window.close() }
            moveCaret(behind: "HHH", in: editor)
            let page = Shot(of: editor.controller.scrollView)
            let text = try capital(of: "HHH", in: page, of: editor)
            try assertNumber(standsNextTo: text, in: editor, kind.name)
        }
        for needle in ["HHH", "EHE", "HEH", "EEH"] {
            let editor = open(table, .technicalIDE)
            let cell = try finishedCell(of: needle, in: Shot(of: editor.controller.scrollView), of: editor)
            try assertNumber(standsNextTo: cell.ink, in: editor, "finished row \(needle)")
        }
        for mode in EditorChromeMode.allCases {
            let editor = open("Intro\n\n# HHH\n\nLast\n", mode)
            let page = Shot(of: editor.controller.scrollView)
            let text = try capital(of: "HHH", in: page, of: editor)
            let mark = try XCTUnwrap(
                page.ink(in: (text.minX - 40 * page.scale, text.minX - 4, text.minY - 6, text.maxY + 10), on: page.color(4, 4), by: 40)
            )
            XCTAssertEqual(mark.maxY, text.maxY, accuracy: 1, "the mark next to a heading in \(mode)")
        }
    }

    private func assertNumber(standsNextTo text: Shot.Box, in editor: EditorHarness, _ name: String) throws {
        let gutter = LineNumberGutterView(
            frame: NSRect(x: 0, y: 0, width: 72, height: editor.controller.scrollView.bounds.height),
            editorController: editor.controller
        )
        let numbers = Shot(of: gutter)
        let rows = (8, 68 * numbers.scale, text.minY - 6, text.maxY + 4)
        let digits = try XCTUnwrap(numbers.ink(in: rows, on: numbers.color(4, 4), by: 40), name)
        XCTAssertEqual(digits.maxY, text.maxY, accuracy: 1, "the number next to \(name)")
    }

    func testBulletsAndCheckboxesStandNextToTheMiddleOfTheirText() throws {
        for (name, text) in [("bullet", "- xxx HHH"), ("checkbox", "- [ ] xxx HHH")] {
            for mode in EditorChromeMode.allCases {
                let editor = open(text + "\n\nLast\n", mode)
                let page = Shot(of: editor.controller.scrollView)
                let small = try capital(of: "xxx", in: page, of: editor)
                let area = (small.minX - 24 * page.scale, small.minX - 4, small.minY - 16, small.maxY + 16)
                let mark = try XCTUnwrap(page.ink(in: area, on: page.color(4, 4), by: 40), name)
                XCTAssertEqual(mark.minY + mark.maxY, small.minY + small.maxY, accuracy: 2, "\(name) \(mode)")
                if name == "checkbox" {
                    let center = NSPoint(
                        x: CGFloat(mark.minX + mark.maxX) / 2 / CGFloat(page.scale),
                        y: CGFloat(mark.minY + 1) / CGFloat(page.scale)
                    )
                    XCTAssertNotNil(editor.textView.taskCheckbox(atViewPoint: center), "a click on its upper edge \(mode)")
                }
            }
        }
    }

    /// Puts the caret into each line in turn, and says how far the text below moves.
    private func movesBelow(_ text: String, in editor: EditorHarness) -> [String: CGFloat] {
        let rest = NSRange(location: editor.text.utf16.count, length: 0)
        var offset = editor.range(text).location
        editor.select(rest)
        let before = editor.fragment(of: "Tail").layoutFragmentFrame.minY
        var moves: [String: CGFloat] = [:]
        for line in text.components(separatedBy: "\n") {
            for place in [0, line.utf16.count / 2, line.utf16.count] {
                editor.select(NSRange(location: offset + place, length: 0))
                let move = editor.fragment(of: "Tail").layoutFragmentFrame.minY - before
                if move != 0 { moves[line] = move }
            }
            offset += line.utf16.count + 1
        }
        editor.select(rest)
        XCTAssertEqual(editor.fragment(of: "Tail").layoutFragmentFrame.minY, before, "after the caret has left")
        return moves
    }

    func testTheTextBelowStaysWhereItIsWhenMarksAppear() {
        for mode in EditorChromeMode.allCases {
            for text in [
                "Some **bold** text", "`code`", "*`x`*", "A [link](https://a.b)", "# Title", "# `code`", "Title\n===", "---",
                "- item", "1. item", "- [ ] task", "> quote", "> # Title", "> # `code`", "```ruby\nputs 1\n```",
                "> ```ruby\n> puts 1\n> ```", "<https://a.b>", "\\*", "Hi 👩‍👩‍👧 there"
            ] {
                let editor = open("Intro\n\n\(text)\n\nTail\n\nLast\n", mode)
                XCTAssertEqual(movesBelow(text, in: editor), [:], "\(mode) \(text.debugDescription)")
                editor.window.close()
            }
        }
    }

    func testTheTextBelowATableStaysWhereItIsWhenTheCaretEntersARow() {
        let words = String(repeating: "some words ", count: 40)
        let rows = [
            "| A | B |", "| a | b |", "| **a** | `b` \\| *c* |", "| \(words) | b |", "| \(words) | \(words) |",
            "| 日本語 | 😀 |", "| [a](https://example.com/a) | <https://a.b> |"
        ]
        for mode in EditorChromeMode.allCases {
            for (prefix, width) in [("", CGFloat(1_000)), ("> ", 1_000), ("", 620)] {
                let text = prefix + ([rows[0], "| --- | --- |"] + rows.dropFirst()).joined(separator: "\n" + prefix)
                let editor = open("Intro\n\n\(text)\n\nTail\n\nLast\n", mode, width: width)
                defer { editor.window.close() }
                let delimiter = prefix + "| --- | --- |"
                XCTAssertNotNil(movesBelow(delimiter, in: editor)[delimiter], "the folded row unfolds")
                for row in rows.map({ prefix + $0 }) {
                    let finished = editor.fragment(of: row).layoutFragmentFrame.height
                    let moves = movesBelow(row, in: editor)
                    moveCaret(behind: row, in: editor)
                    let lines = CGFloat(editor.fragment(of: row).textLineFragments.count)
                    let raw = lines * GalleyEditorTheme.theme(for: mode).tableLine.height + 2 * GalleyLayoutFragment.leastRawRowPadding
                    // Markdown that needs more lines than the finished row may take them, and nothing beyond them.
                    XCTAssertEqual(moves[row] ?? 0, max(0, raw - finished), "\(row.prefix(20)) \(mode) \(width)")
                }
            }
        }
    }

    func testLinesOfEverySizeAreWholePointsWithTheTextInTheMiddle() throws {
        for size in [6, 9, 11, 12.5, 14, 17, 24, 48, 96] as [CGFloat] {
            for font in [NSFont.systemFont(ofSize: size), .monospacedSystemFont(ofSize: size, weight: .bold)] {
                for multiple in [1.3, 1.45] as [CGFloat] {
                    let box = LineBox(font: font, multiple: multiple)
                    XCTAssertEqual(box.height, box.height.rounded())
                    XCTAssertEqual(box.room, box.room.rounded())
                    XCTAssertEqual(font.capHeight + 2 * box.room, box.height, accuracy: 0.5, "\(font)")
                    let style = NSMutableParagraphStyle()
                    style.minimumLineHeight = box.height
                    let text = NSAttributedString(string: "HHH", attributes: [.font: font, .paragraphStyle: style])
                    XCTAssertEqual(heightInTextKit(of: text), box.height, accuracy: 0.01, "\(font)")
                }
            }
        }
    }

    private func heightInTextKit(of text: NSAttributedString) -> CGFloat {
        let content = NSTextContentStorage()
        let layoutManager = NSTextLayoutManager()
        layoutManager.textContainer = NSTextContainer(size: NSSize(width: 1_000, height: 1_000))
        content.addTextLayoutManager(layoutManager)
        content.textStorage!.setAttributedString(text)
        layoutManager.ensureLayout(for: layoutManager.documentRange)
        return layoutManager.usageBoundsForTextContainer.height
    }

    /// A line of only code has smaller letters, but the lines of a heading still stand evenly under each other.
    func testALineOfOnlyCodeStandsLikeTheOtherLinesOfItsHeading() throws {
        let code = "`HHH " + String(repeating: "code HHH ", count: 40) + "end`"
        for heading in ["# Words HHH \(code) and HHH", "## \(code) and HHH", "## Words HHH \(code)"] {
            for mode in EditorChromeMode.allCases {
                let editor = open(heading + "\n\nLast\n", mode)
                defer { editor.window.close() }
                let shot = Shot(of: editor.controller.scrollView)
                let text = editor.text as NSString
                var below: Set<Double> = []
                var found = text.range(of: "HHH")
                while found.location != NSNotFound {
                    let box = shot.box(editor.frame(at: found.location))
                    let ground = shot.color(box.minX, box.minY + 8 * shot.scale)
                    let ink = try XCTUnwrap(shot.ink(in: box, on: ground, by: 100))
                    below.insert(shot.space(around: ink, in: box).below)
                    let next = NSMaxRange(found)
                    found = text.range(of: "HHH", range: NSRange(location: next, length: text.length - next))
                }
                let difference = try XCTUnwrap(below.max()) - XCTUnwrap(below.min())
                XCTAssertLessThanOrEqual(difference, 0.5, "\(heading.prefix(8)) \(mode): \(below.sorted())")
            }
        }
    }

    func testALongFirstLineOfCodeIsNotCutOffInTheMargin() {
        for line in ["```swift title=\"Sources/App.swift\"", "```javascript", String(repeating: "~", count: 30)] {
            let editor = open("Intro\n\n\(line)\ncode\n\nLast\n", .monospaceWriter)
            let shot = Shot(of: editor.controller.scrollView)
            let edge: Shot.Box = (0, 3 * shot.scale, 0, shot.height - 1)
            XCTAssertNil(shot.ink(in: edge, on: shot.color(0, 0), by: 12), line)
            let margin: Shot.Box = (0, 70 * shot.scale, 0, shot.height - 1)
            XCTAssertNotNil(shot.ink(in: margin, on: shot.color(0, 0), by: 12), line)
        }
    }

    func testWhatYouTypeInALongFirstLineOfCodeShowsInTheMargin() {
        let line = "```swift title=\"Sources/App.swift\" lines"
        for place in ["```swift", "Sources", "lines"] {
            let editor = open("Intro\n\n\(line)\ncode\n```\n\nLast\n", .monospaceWriter)
            func margin() -> Shot {
                Shot(of: editor.controller.scrollView, in: NSRect(x: 0, y: 0, width: 70, height: editor.controller.scrollView.bounds.height))
            }
            let atRest = margin()
            moveCaret(behind: place, in: editor)
            for letter in ["w", "x", "y", "z"] {
                let before = margin()
                editor.type(letter)
                XCTAssertFalse(margin().rows(differingFrom: before).isEmpty, "\(letter) behind \(place)")
            }
            let edge: Shot.Box = (0, 3 * 2, 0, margin().height - 1)
            XCTAssertNil(margin().ink(in: edge, on: margin().color(0, 0), by: 12), place)
            for _ in 0..<4 {
                editor.textView.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
                editor.finishEvent()
            }
            editor.select(NSRange(location: editor.text.utf16.count, length: 0))
            XCTAssertEqual(margin().rows(differingFrom: atRest), [], "at rest again, behind \(place)")
        }
    }

    func testTheMarginFollowsTheCaretInALongFirstLineOfCode() throws {
        let text = "Intro\n\n```swift title=\"אבגדהוזחטיכלמנ\" lines\ncode\n```\n\nLast\n"
        let editor = open(text, .monospaceWriter)
        let whole = NSRange(location: 0, length: text.utf16.count)
        func margin() throws -> (shot: Shot, ink: Shot.Box) {
            let shot = Shot(of: [editor.fragment(of: "```swift")], appearance: editor.textView.effectiveAppearance)
            return (shot, try XCTUnwrap(shot.ink(in: shot.whole, on: shot.color(0, 0), by: 40)))
        }
        moveCaret(behind: "```", in: editor)
        let beginning = try margin()
        for place in ["ט", "נ", "lines"] {
            let range = NSRange(location: NSMaxRange(editor.range(place)), length: 0)
            // This also tells the page to draw the line again.
            XCTAssertFalse(editor.controller.documentState.updateSelection(UTF16Range(nsRange: range)).isEmpty, place)
            editor.select(range)
            let now = try margin()
            XCTAssertFalse(now.shot.rows(differingFrom: beginning.shot).isEmpty, place)
            XCTAssertGreaterThan(now.ink.minX, beginning.ink.minX - 20, place)
        }
        editor.select(whole)
        XCTAssertEqual(try margin().shot.rows(differingFrom: beginning.shot), [])
    }

    func testTallLettersAreNotCutOff() throws {
        let words = ["HHH", "日本語", "😀👩‍👩‍👧", "ไทยที่ปี๊", "བོད་ཡིག ཨོཾ", "မြန်မာ", "Ǻ\u{301}Ế", "a\u{30A}\u{301}\u{302}\u{303}\u{304}"]
        for mode in EditorChromeMode.allCases {
            for (name, form) in [("body", "%"), ("heading", "# %"), ("code", "```\n%\n```"), ("table", "| % |\n| --- |\n| b |")] {
                for word in words {
                    let editor = open("Intro\n\n\n\n" + form.replacingOccurrences(of: "%", with: word) + "\n\nLast\n", mode)
                    defer { editor.window.close() }
                    editor.window.appearance = NSAppearance(named: .darkAqua)
                    editor.select(NSRange(location: editor.range(word).location, length: 0))
                    let page = Shot(of: editor.controller.scrollView)
                    let fragment = editor.fragment(of: word)
                    let alone = Shot(of: [fragment], appearance: editor.textView.effectiveAppearance)
                    let frame = try XCTUnwrap(editor.controller.selectionFrames(for: editor.range(word)).first)
                    let drawn = page.box(CGRect(x: frame.minX + 3, y: frame.minY - 40, width: 160, height: frame.height + 52))
                    let whole = alone.box(
                        CGRect(
                            x: 80 + frame.minX - editor.textView.textContainerOrigin.x + 3, y: 40, width: 160,
                            height: fragment.layoutFragmentFrame.height + 52
                        )
                    )
                    let ink = try XCTUnwrap(brightInk(of: page, in: drawn), "\(name) \(word)")
                    let expected = try XCTUnwrap(brightInk(of: alone, in: whole), "\(name) \(word)")
                    XCTAssertEqual(ink.maxY - ink.minY, expected.maxY - expected.minY, accuracy: 1, "\(name) \(word) \(mode)")
                }
            }
        }
    }

    /// Text is the only bright thing on a dark page.
    private func brightInk(of shot: Shot, in area: Shot.Box) -> Shot.Box? {
        shot.ink(in: area, on: Shot.Color(0x16, 0x18, 0x1D), by: 135)
    }
}
