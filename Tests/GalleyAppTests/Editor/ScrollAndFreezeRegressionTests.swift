import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// How many lines are laid out each time the editor gets another width.
@MainActor
private final class DragLog: NSObject {
    private let reader: Reader
    private(set) var laidOutLineCounts: [Int] = []

    init(_ reader: Reader) {
        self.reader = reader
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(widthChanged),
            name: NSView.frameDidChangeNotification,
            object: reader.controller.chromeRootView.editorStageView
        )
    }

    @objc private func widthChanged() {
        laidOutLineCounts.append(reader.laidOutLineCount)
    }
}

@MainActor
final class ScrollAndFreezeRegressionTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures")

    // MARK: - Scrolling

    func testWheelShowsEveryLineOfTheFirstSpec() throws {
        try assertWheelShowsEveryLine(of: Self.fixtures.appendingPathComponent("v1_SPEC.md"))
    }

    func testWheelShowsEveryLineOfTheSecondSpec() throws {
        try assertWheelShowsEveryLine(of: Self.fixtures.appendingPathComponent("v1.1_SPEC.md"))
    }

    func testWheelShowsEveryLineOfTheReadme() throws {
        try assertWheelShowsEveryLine(of: Self.fixtures.appendingPathComponent("README.md"))
    }

    func testWheelShowsEveryLineOfALongDocumentInTheIDE() throws {
        try assertWheelShowsEveryLineOfALongDocument(mode: .technicalIDE)
    }

    func testWheelShowsEveryLineOfALongDocumentInTheWriter() throws {
        try assertWheelShowsEveryLineOfALongDocument(mode: .monospaceWriter)
    }

    private func assertWheelShowsEveryLine(of file: URL, line: UInt = #line) throws {
        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
            for points in [40, 110] {
                let reader = try Reader(file, mode: mode)
                defer { reader.close() }
                XCTAssertEqual(turnWheelToTheEnd(reader, by: points).faults, [], "\(mode), down", line: line)
                XCTAssertEqual(reader.lines.last?.number, reader.lineCount, "the very end", line: line)
                XCTAssertEqual(turnWheelToTheEnd(reader, by: -points).faults, [], "\(mode), up", line: line)
                XCTAssertEqual(reader.lines.first?.number, 1, "the very top", line: line)
            }
        }
    }

    /// TextKit throws away the layout of so many lines. Laying them all out again took 120 ms a step, and the page
    /// hardly moved.
    func testWheelKeepsUpInADocumentOfManyShortLines() throws {
        let long = String(repeating: " and paint for the hull of every boat", count: 5)
        func turnWheel(lines: Int) throws -> [WheelTurn] {
            let text = (1...lines).map { "- Rope \($0)" + ($0 % 25 == 0 ? long : "") }.joined(separator: "\n") + "\n"
            XCTAssertLessThan(text.utf16.count, GalleyTextView.fullLayoutLimit.characters)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("galley-short-\(UUID().uuidString).md")
            try text.write(to: file, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: file) }
            let reader = try Reader(file, mode: .technicalIDE)
            defer { reader.close() }
            return [360, -360].map { turnWheelToTheEnd(reader, by: $0) }
        }
        let small = try turnWheel(lines: 500)
        let large = try turnWheel(lines: 5_000)
        XCTAssertEqual((small + large).flatMap(\.faults), [])
        // CI machines are ten times slower than a desk, so the small document sets the pace.
        for (small, large) in zip(small, large) {
            XCTAssertLessThan(large.milliseconds, 2 * small.milliseconds + 10, "for one step, \(small.milliseconds) in 500 lines")
        }
    }

    /// TextKit's guesses can put the first line far too low, and the page above it stayed blank.
    func testTheTopOfALongDocumentIsNeverBlank() throws {
        for points in [180, 220] {
            try assertWheelShowsEveryLineOfALongDocument(length: 110_000, by: points, mode: .monospaceWriter)
        }
    }

    /// Longer than a document that is kept laid out in full. TextKit guesses the heights there.
    private func assertWheelShowsEveryLineOfALongDocument(
        length: Int = 300_000,
        by points: Int = 360,
        mode: EditorChromeMode,
        line: UInt = #line
    ) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("galley-long-\(UUID().uuidString).md")
        try Self.unevenDocument(length: length).write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let reader = try Reader(file, mode: mode)
        defer { reader.close() }
        let down = turnWheelToTheEnd(reader, by: points)
        XCTAssertEqual(down.faults, [], "down, \(down.steps) steps", line: line)
        XCTAssertEqual(reader.lines.last?.number, reader.lineCount, "the very end", line: line)
        let up = turnWheelToTheEnd(reader, by: -points)
        XCTAssertEqual(up.faults, [], "up, \(up.steps) steps", line: line)
        XCTAssertEqual(reader.lines.first?.number, 1, "the very top", line: line)
    }

    /// The text gets shorter, and the page stood below its new end. TextKit moved the last lines down to the page, and
    /// further up there was a hole in the text, or nothing at all at its top.
    func testNoLineIsMissingAfterTheWindowGetsWider() throws {
        let file = try writeLongParagraphs()
        defer { try? FileManager.default.removeItem(at: file) }
        for (mode, part) in [(.technicalIDE, 0.6), (.technicalIDE, 1), (.monospaceWriter, 1)] as [(EditorChromeMode, CGFloat)] {
            let reader = try Reader(file, mode: mode, size: NSSize(width: 860, height: 800))
            defer { reader.close() }
            XCTAssertLessThan(reader.textView.galleyTextStorage.length, GalleyTextView.fullLayoutLimit.characters)
            for _ in 0..<2 {
                reader.jump(to: part)
            }
            let height = reader.textView.frame.height
            reader.window.setContentSize(NSSize(width: 1_440, height: 800))
            reader.finishEvent()
            XCTAssertLessThan(reader.textView.frame.height, height, "\(mode) at \(part)")
            assertWheelShowsEveryLineAfterAChange(reader, "\(mode) at \(part)")
        }
    }

    /// Both go back to the offset from before, and that is below the end of the shorter text.
    func testThePageIsNotEmptyInTheOtherModeOrBackInAWorkspace() throws {
        let file = try writeLongParagraphs()
        defer { try? FileManager.default.removeItem(at: file) }
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("galley-other-\(UUID().uuidString).md")
        try "# Shed\n".write(to: other, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: other) }

        let writer = try Reader(file, mode: .monospaceWriter)
        defer { writer.close() }
        for _ in 0..<2 {
            writer.jump(to: 1)
        }
        writer.controller.toggleViewMode(nil)
        writer.finishEvent()
        XCTAssertEqual(writer.lines.last?.number, writer.lineCount, "in the other mode")
        assertWheelShowsEveryLineAfterAChange(writer, "in the other mode")

        let reader = try Reader(file, mode: .technicalIDE, size: NSSize(width: 860, height: 800))
        defer { reader.close() }
        for _ in 0..<2 {
            reader.jump(to: 1)
        }
        let workspace = try XCTUnwrap(reader.controller.activeWorkspace)
        try reader.controller.openStandaloneFile(at: other, chromeMode: .technicalIDE)
        reader.window.setContentSize(NSSize(width: 1_440, height: 800))
        reader.finishEvent()
        _ = try reader.controller.selectWorkspace(id: workspace.id)
        reader.finishEvent()
        XCTAssertEqual(reader.lines.last?.number, reader.lineCount, "back in the Workspace")
        assertWheelShowsEveryLineAfterAChange(reader, "back in the Workspace")
    }

    private func writeLongParagraphs() throws -> URL {
        let paragraphs = (1...120).map { number in
            "Pier \(number). " + String(repeating: "Scrape the hull and look at every plank before the tide turns. ", count: 3 + number * 7 % 20)
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("galley-paragraphs-\(UUID().uuidString).md")
        try (paragraphs.joined(separator: "\n\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private func assertWheelShowsEveryLineAfterAChange(_ reader: Reader, _ moment: String, line: UInt = #line) {
        XCTAssertEqual(turnWheelToTheEnd(reader, by: -360).faults, [], "\(moment), up", line: line)
        XCTAssertEqual(reader.lines.first?.number, 1, "\(moment), the very top", line: line)
        XCTAssertEqual(turnWheelToTheEnd(reader, by: 360).faults, [], "\(moment), down", line: line)
        XCTAssertEqual(reader.lines.last?.number, reader.lineCount, "\(moment), the very end", line: line)
    }

    private struct WheelTurn {
        var steps = 0
        var faults: [String] = []
        /// What the middle one of all steps took.
        var milliseconds = 0.0
    }

    /// Turns the wheel until the text stops, and checks after every step that the text moved by what the wheel asked.
    private func turnWheelToTheEnd(_ reader: Reader, by points: Int) -> WheelTurn {
        let asked = CGFloat(points)
        var turn = WheelTurn()
        var times: [Double] = []
        var before = reader.lines
        // Reads the whole text, which once took two thirds of the time of these tests.
        let lineCount = reader.lineCount
        let mostSteps = 100 + 2 * Int(reader.textView.frame.height) / abs(points)
        while turn.steps < mostSteps {
            let width = reader.textView.frame.width
            let start = ContinuousClock.now
            reader.turnWheel(by: points)
            times.append(start.duration(to: .now) / .milliseconds(1))
            turn.steps += 1
            let after = reader.lines
            let place = "step \(turn.steps), line \(before.first?.number ?? 0)"
            defer { before = after }
            // macOS shows the scroll bars for good once it finds a mouse. That wraps the text anew.
            guard reader.textView.frame.width == width else {
                continue
            }
            guard let first = after.first, let last = after.last else {
                turn.faults.append("\(place): the page is empty")
                continue
            }
            let gapAbove = first.number > 1 && first.top > 1
            let gapBelow = last.number < lineCount && last.bottom < reader.pageHeight - 1
            if gapAbove || gapBelow {
                turn.faults.append("\(place): part of the page is empty")
            }
            if before.isEmpty {
                continue
            }
            let oldTops = Dictionary(uniqueKeysWithValues: before.map { ($0.number, $0.top) })
            let moves = after.compactMap { line in oldTops[line.number].map { $0 - line.top } }
            let isAtAnEnd = points > 0 ? last.number == lineCount : first.number == 1
            let least: CGFloat = isAtAnEnd ? min(asked, 0) : asked
            let most: CGFloat = isAtAnEnd ? max(asked, 0) : asked
            if moves.isEmpty {
                turn.faults.append("\(place): skipped to line \(first.number)")
            } else if let wrong = moves.first(where: { $0 < least - 1.01 || $0 > most + 1.01 }) {
                turn.faults.append("\(place): the text moved \(wrong) pt, not \(points)")
            }
            if after == before {
                turn.milliseconds = times.sorted()[times.count / 2]
                return turn
            }
        }
        turn.faults.append("\(turn.steps) steps did not reach the end")
        return turn
    }

    private static func unevenDocument(length: Int) -> String {
        var text = "# Harbour notes\n"
        var part = 0
        while text.utf16.count < length {
            part += 1
            let wind = String(repeating: "Then the tide turns and the crew waits for the wind. ", count: part % 9)
            let hull = String(repeating: "Scrape the hull and look at every plank. ", count: 1 + part % 4)
            let sails = String(repeating: "hoist(sail)\n", count: 1 + part % 12)
            text += """

            ## Pier \(part)

            The boats at pier \(part) are **painted** every spring, and `rope \(part)` is [checked](https://example.com/\(part)) before the first of them leaves. \(wind)

            - Bring the ladder.
            - Bring paint for \(part) hulls, and enough brushes that nobody has to stand around and wait for one to come free again.
            \t- Blue below the line.
            - [ ] Close the shed.

            | Boat | Work |
            |---|---|
            | Gull \(part) | \(hull) |

            ```swift
            \(sails)```

            """
        }
        return text
    }

    // MARK: - Text far from the screen

    func testOpeningAFenceAtTheTopRestylesEveryLineBelow() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("galley-fence-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let mixed = folder.appendingPathComponent("mixed.md")
        try Self.unevenDocument(length: 40_000).write(to: mixed, atomically: true, encoding: .utf8)
        // The fence stands on an empty line here, and no other fence closes it.
        let plain = folder.appendingPathComponent("plain.md")
        var text = "Harbour\n\n\n"
        for part in 1...60 {
            text += "\n## Pier \(part)\n\nRopes at **pier** \(part).\n\n| Boat | Work |\n|---|---|\n| Gull | \(part) |\n\n- Ladder\n- Paint\n"
        }
        try text.write(to: plain, atomically: true, encoding: .utf8)

        for (file, place) in [(Self.fixtures.appendingPathComponent("v1.1_SPEC.md"), 0), (mixed, 0), (plain, 9)] {
            let reader = try Reader(file, mode: .technicalIDE)
            defer { reader.close() }
            _ = turnWheelToTheEnd(reader, by: 110)
            _ = turnWheelToTheEnd(reader, by: -110)
            reader.editor.setSelection(NSRange(location: place, length: 0))
            for _ in 0..<3 {
                reader.type("`")
            }
            try assertLooksFreshlyOpened(reader, "after the fence", in: folder)
            reader.undo()
            XCTAssertEqual(reader.textView.galleyTextStorage.string, try String(contentsOf: file, encoding: .utf8))
            try assertLooksFreshlyOpened(reader, "after Undo", in: folder)
        }
    }

    func testLinesFarFromTheScreenFollowTheModeAndTheWidth() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("galley-far-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("mixed.md")
        try Self.unevenDocument(length: 40_000).write(to: file, atomically: true, encoding: .utf8)
        let reader = try Reader(file, mode: .technicalIDE)
        defer { reader.close() }

        reader.controller.toggleViewMode(nil)
        reader.finishEvent()
        try assertLooksFreshlyOpened(reader, "in the other mode", in: folder)

        reader.window.setContentSize(NSSize(width: 900, height: 800))
        reader.finishEvent()
        try assertLooksFreshlyOpened(reader, "in a narrower window", in: folder)

        reader.editor.setSelection(NSRange(location: 0, length: reader.textView.galleyTextStorage.length))
        reader.finishEvent()
        reader.editor.setSelection(NSRange(location: 0, length: 0))
        reader.finishEvent()
        try assertLooksFreshlyOpened(reader, "after Select All", in: folder)
    }

    /// The empty last line has no paragraph of its own, so its height shows only in the height of the document.
    func testAnOpenFenceGivesTheDocumentTheHeightOfAFreshCopy() {
        let edited = openEditor("Harbour\n\n\n\n## Pier\n\n- Ladder\n")
        edited.controller.setSelection(NSRange(location: 9, length: 0))
        for _ in 0..<3 {
            edited.type("`")
        }
        let fresh = openEditor(edited.text)
        XCTAssertEqual(edited.fragment(of: "Ladder").layoutFragmentFrame, fresh.fragment(of: "Ladder").layoutFragmentFrame)
    }

    func testEveryRowOfATableHasTheSameColumns() {
        let editor = openEditor((1...60).map { part in
            """
            Pier \(part)

            | Boat | Work |
            |---|---|
            | Gull | Paint |
            | Tern | Rope |
            | **Heron** | `scrape` the **whole** hull |

            """
        }.joined(separator: "\n"))
        var columns: [String: Set<[CGFloat]>] = [:]
        let layoutManager = editor.textView.galleyTextLayoutManager
        var pier = ""
        layoutManager.enumerateTextLayoutFragments(from: layoutManager.documentRange.location, options: []) { fragment in
            let text = (fragment.textElement as! NSTextParagraph).attributedString.string
            if text.hasPrefix("Pier") {
                pier = text
            }
            if case .pipeTable(let row) = (fragment as! GalleyLayoutFragment).decoration.blockSurface {
                columns[pier, default: []].insert(row.columnWidths)
            }
            return true
        }
        XCTAssertEqual(columns.count, 60)
        XCTAssertEqual(columns.filter { $0.value.count > 1 }.keys.sorted(), [], "tables with crooked columns")
    }

    /// The table reaches further than the lines around the screen, and one cell decides the width of its column.
    func testAnEditInOneRowOfALongTableChangesEveryRow() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("galley-table-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("table.md")
        let around = (1...150).map { "Rope \($0)\n" }.joined(separator: "\n")
        let rows = (1...120).map { "| Gull \($0) | Paint |" }.joined(separator: "\n")
        let text = "\(around)\n| Boat | Work |\n|---|---|\n\(rows)\n\n\(around)"
        try text.write(to: file, atomically: true, encoding: .utf8)
        for row in [1, 120] {
            let reader = try Reader(file, mode: .technicalIDE)
            defer { reader.close() }
            let cell = (text as NSString).range(of: "| Gull \(row) |")
            reader.editor.setSelection(NSRange(location: NSMaxRange(cell) - 2, length: 0))
            reader.textView.scrollRangeToVisible(cell)
            reader.finishEvent()
            for letter in ["s", " ", "a", "n", "d", " ", "t", "e", "r", "n", "s"] {
                reader.type(letter)
            }
            try assertLooksFreshlyOpened(reader, "after typing in row \(row)", in: folder)
        }
    }

    /// Every step after Replace All took half a second in 50,000 lines, because the plan of the page covered all of them.
    func testChangingAllTextKeepsThePlanToThePage() {
        let text = (1...5_000).map { "Rope **number** \($0)" }.joined(separator: "\n") + "\n"
        let editor = openEditor(text)
        let all = NSRange(location: 0, length: (text as NSString).length)
        func plannedLines() -> Int {
            let lines = editor.controller.documentState.viewportLineRange
            return lines.upperBound.rawValue - lines.lowerBound.rawValue + 1
        }

        editor.textView.insertText(text.replacingOccurrences(of: "Rope", with: "Sail"), replacementRange: all)
        XCTAssertLessThan(plannedLines(), 500, "after replacing all text")
        editor.undo()
        XCTAssertLessThan(plannedLines(), 500, "after Undo")
    }

    /// The caret opens the Markdown marks of the block it stands in, and that must not move what is above it.
    func testThePageStaysWhenTheCaretOpensABlock() throws {
        let (file, source) = try documentOfManyBlocks(lines: 3_200, marksInQuotes: true)
        defer { try? FileManager.default.removeItem(at: file) }
        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
            let reader = try Reader(file, mode: mode)
            defer { reader.close() }
            for block in ["| x ", "> quote", "```swift"] {
                for _ in 0..<25 {
                    reader.turnWheel(by: 360)
                }
                let clicked = try scroll(reader, to: block, below: 150, in: source)
                let before = reader.lines
                reader.click(clicked)
                assertStays(before.filter { $0.number <= clicked.number }, on: reader, "after a click on '\(block)' in the \(mode)")
            }
            let list = try scroll(reader, to: "- one", below: 50, in: source)
            reader.turnWheel(by: Int(list.top) - 50)
            let before = reader.lines
            let start = try XCTUnwrap(before.first { $0.number == list.number })
            reader.click(start)
            for step in 1...12 {
                reader.textView.moveDown(nil)
                reader.finishEvent()
                assertStays(before.filter { $0.number <= start.number }, on: reader, "after \(step) times Down in the \(mode)")
            }
        }
    }

    /// The lines went below the old end of the document, and the page could not follow them.
    func testThePageStaysAfterAJumpToTheEndAndAClick() throws {
        let (file, _) = try documentOfManyBlocks(lines: 2_100)
        defer { try? FileManager.default.removeItem(at: file) }
        let reader = try Reader(file, mode: .technicalIDE)
        defer { reader.close() }
        reader.jump(to: 0.9)
        reader.finishEvent()
        let before = reader.lines
        let clicked = try XCTUnwrap(before.dropFirst(before.count / 2).first)
        reader.click(clicked)
        assertStays(before.filter { $0.number <= clicked.number }, on: reader, "after the click")
    }

    /// About 21 lines a part. An opened quote takes more lines on the page when it has many marks.
    private func documentOfManyBlocks(lines count: Int, marksInQuotes: Bool = false) throws -> (file: URL, lines: [String]) {
        var lines: [String] = []
        for part in 1...(count / 20) {
            let marks = marksInQuotes ? String(repeating: " **oil** and", count: 6 + part % 14) : ""
            lines += ["## Pier \(part)", "", "Some **bold** rope \(part) with `cord`.", "", "- one", "- two", "\t1. deep", "- [ ] task", ""]
            lines += ["> quote \(part)\(marks)", "", "| A | B |", "|---|---|", "| x \(part) | **y** |", ""]
            lines += ["```swift", "let x = \(part)", "```", "", "---", ""]
            if part % 6 == 0 {
                lines += [String(repeating: "The crew waits for wind. ", count: 6 + part % 9), ""]
            }
        }
        lines = Array(lines.prefix(count))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("galley-blocks-\(UUID().uuidString).md")
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        return (file, lines)
    }

    /// The screens of CI machines are lower than one part of the document.
    private func scroll(_ reader: Reader, to start: String, below top: CGFloat, in source: [String]) throws -> Reader.Line {
        func line() -> Reader.Line? {
            reader.lines.first { $0.top > top && $0.bottom < reader.pageHeight && source[$0.number - 1].hasPrefix(start) }
        }
        for _ in 0..<30 where line() == nil {
            reader.turnWheel(by: 60)
        }
        return try XCTUnwrap(line(), "no '\(start)' on the page")
    }

    private func assertStays(_ lines: [Reader.Line], on reader: Reader, _ moment: String, line: UInt = #line) {
        let now = reader.lines
        let moved = lines.filter { old in !now.contains { $0.number == old.number && abs($0.top - old.top) <= 1 } }
        XCTAssertEqual(moved.map(\.number), [], "lines that moved \(moment), page now \(now.first?.number ?? 0) to \(now.last?.number ?? 0)", line: line)
    }

    /// On the way up the guesses put the first line far too low, and TextKit found nothing to show above it.
    func testAJumpAboveTheFirstLineIsNeverBlank() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("galley-top-\(UUID().uuidString).md")
        try Self.unevenDocument(length: 110_000).write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let reader = try Reader(file, mode: .monospaceWriter)
        defer { reader.close() }
        _ = turnWheelToTheEnd(reader, by: 180)
        while let first = reader.lines.first, first.number > 6 {
            reader.turnWheel(by: -180)
        }
        reader.jump(to: 0)
        XCTAssertEqual(reader.lines.first?.number, 1)
    }

    /// No line is on the page both before and after such a step, so nothing told where the text belonged.
    func testAFastScrollShowsNothingAboveTheFirstLine() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("galley-fast-\(UUID().uuidString).md")
        try Self.unevenDocument(length: 300_000).write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let steps: [(EditorChromeMode, Int)] = [(.technicalIDE, 800), (.technicalIDE, 2_600), (.monospaceWriter, 3_400)]
        for (mode, points) in steps {
            let reader = try Reader(file, mode: mode)
            defer { reader.close() }
            for way in [points, -points] {
                var before: [Reader.Line] = []
                while reader.lines != before {
                    before = reader.lines
                    reader.turnWheel(by: way)
                    if let first = reader.lines.first, first.number == 1 {
                        XCTAssertLessThanOrEqual(first.top, 25, "\(mode), \(way)")
                    }
                }
            }
            XCTAssertEqual(reader.lines.first?.number, 1, "\(mode), \(points)")
        }
    }

    /// TextKit laid out the last lines 100,000 points below the page.
    func testTheEndOfALongDocumentIsNeverBlank() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("galley-words-\(UUID().uuidString).md")
        try ((1...12_000).map { "w\($0 % 997)" }.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let reader = try Reader(file, mode: .technicalIDE)
        defer { reader.close() }
        for part in [0.05, 0.6, 0.0] as [CGFloat] {
            reader.jump(to: part)
            let lines = reader.lines
            XCTAssertFalse(lines.isEmpty, "at \(part)")
            if !lines.isEmpty {
                reader.click(lines[lines.count / 2])
            }
            reader.type("a")
            reader.jump(to: 1 - part)
            reader.type("c")
        }
        reader.jump(to: 1)
        XCTAssertEqual(reader.lines.last?.number, reader.lineCount, "the last line on the page at the very end")
    }

    func testTheCaretClosesTheLineItLeaves() {
        let editor = openEditor((1...300).map { "Rope **number** \($0)\n" }.joined(separator: "\n"))
        func marksShown(on needle: String) -> Bool {
            let line = editor.fragment(of: needle).textElement as! NSTextParagraph
            let font = line.attributedString.attribute(.font, at: 5, effectiveRange: nil) as! NSFont
            return font.pointSize > 2
        }
        editor.select(NSRange(location: editor.range("number** 20\n").location, length: 0))
        XCTAssertTrue(marksShown(on: "Rope **number** 20\n"))
        editor.textView.scrollToEndOfDocument(nil)
        editor.layout()
        editor.select(NSRange(location: editor.range("number** 290\n").location, length: 0))
        XCTAssertFalse(marksShown(on: "Rope **number** 20\n"))
        XCTAssertTrue(marksShown(on: "Rope **number** 290\n"))
    }

    private func assertLooksFreshlyOpened(_ reader: Reader, _ moment: String, in folder: URL, line: UInt = #line) throws {
        let copy = folder.appendingPathComponent("copy-\(UUID().uuidString).md")
        try reader.textView.galleyTextStorage.string.write(to: copy, atomically: true, encoding: .utf8)
        let fresh = try Reader(copy, mode: reader.controller.layoutState.mode, size: reader.window.contentLayoutRect.size)
        defer { fresh.close() }
        fresh.window.setFrame(reader.window.frame, display: false)
        fresh.editor.setSelection(reader.textView.selectedRange())
        fresh.finishEvent()
        let (edited, expected) = (reader.pictures, fresh.pictures)
        XCTAssertEqual(expected.count, fresh.lineCount, "every line of a short document is laid out", line: line)
        let wrong = Set(edited.keys).union(expected.keys).filter { edited[$0] != expected[$0] }.sorted()
        XCTAssertEqual(wrong, [], "lines that look different \(moment)", line: line)
    }

    // MARK: - Dragging a window edge or the divider

    /// AppKit counts a drag of the divider as a live resize of everything beside it, like a drag of the window edge.
    func testADragLaysOutOnlyTheScreenUntilItEnds() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("galley-drag-\(UUID().uuidString).md")
        try Self.unevenDocument(length: 60_000).write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let reader = try Reader(file, mode: .technicalIDE)
        defer { reader.close() }
        XCTAssertEqual(reader.laidOutLineCount, reader.lineCount)

        let sidebar = reader.controller.chromeRootView.sidebarContainerView
        let split = try XCTUnwrap(sidebar.superview as? NSSplitView)
        let divider = split.convert(NSPoint(x: sidebar.frame.maxX, y: 200), to: nil)
        func mouse(_ type: NSEvent.EventType, draggedBy distance: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(
                with: type,
                location: NSPoint(x: divider.x + distance, y: divider.y),
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: reader.window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )!
        }
        let log = DragLog(reader)

        let width = sidebar.frame.width
        var events = stride(from: CGFloat(10), through: 50, by: 10).map { mouse(.leftMouseDragged, draggedBy: $0) }
        events.append(mouse(.leftMouseUp, draggedBy: 50))
        Hand.send(events, every: 0.1)
        split.mouseDown(with: mouse(.leftMouseDown, draggedBy: 0))
        XCTAssertEqual(sidebar.frame.width, width + 50, accuracy: 1)
        // The first step still counts what was laid out before the drag.
        let laterSteps = log.laidOutLineCounts.dropFirst()
        XCTAssertGreaterThanOrEqual(laterSteps.count, 4)
        XCTAssertLessThan(laterSteps.max() ?? 0, 200)
        reader.finishEvent()
        XCTAssertEqual(reader.laidOutLineCount, reader.lineCount)
    }

    // MARK: - Select All

    /// The short document has the same lines at the start, and all of it is laid out.
    func testSelectAllInALongDocumentLaysOutOnlyTheTextNearThePage() throws {
        let long = try documentOfManyBlocks(lines: 3_000)
        let short = try documentOfManyBlocks(lines: 900)
        defer { [long.file, short.file].forEach { try? FileManager.default.removeItem(at: $0) } }
        let reader = try Reader(long.file, mode: .technicalIDE)
        let expected = try Reader(short.file, mode: .technicalIDE)
        let counters = [LayoutCounter(expected), LayoutCounter(reader)]
        defer { withExtendedLifetime(counters) { [reader, expected].forEach { $0.close() } } }

        func assertLooksLikeTheShortOne(_ moment: String) {
            let pictures = expected.pictures
            for part in [0.02, 0.2, 0.1] as [CGFloat] {
                reader.jump(to: part)
                let shown = reader.pictures
                let lines = reader.lines.map(\.number).filter { $0 < 890 }
                XCTAssertGreaterThan(lines.count, 5, moment)
                XCTAssertEqual(lines.filter { shown[$0] != pictures[$0] }, [], "lines that look different \(moment), at \(part)")
            }
        }
        [expected, reader].forEach { $0.jump(to: 0.1) }
        let opened = counters[1].count
        for selected in [expected, reader] {
            selected.textView.selectAll(nil)
            selected.finishEvent()
        }
        XCTAssertLessThan(counters[1].count - opened, 1_000, "lines")
        assertLooksLikeTheShortOne("with everything selected")
        let scrolled = counters[1].count
        for selected in [expected, reader] {
            selected.editor.setSelection(NSRange(location: 0, length: 0))
            selected.finishEvent()
        }
        XCTAssertLessThan(counters[1].count - scrolled, 1_000, "lines")
        assertLooksLikeTheShortOne("after a click")
    }

    /// The first key after a scroll brings the page back to the caret. It laid out all lines of the document on the way.
    func testAKeyFarFromThePageLaysOutOnlyTheTextNearTheCaret() throws {
        let document = try documentOfManyBlocks(lines: 4_000)
        defer { try? FileManager.default.removeItem(at: document.file) }
        for (pier, part) in [("Pier 60", 0.7), ("Pier 140", 0.3), ("Pier 120", 0.4)] as [(String, CGFloat)] {
            let reader = try Reader(document.file, mode: .technicalIDE)
            let counter = LayoutCounter(reader)
            defer { withExtendedLifetime(counter) { reader.close() } }
            // The line below the heading. A letter in a code fence would change all the text after it.
            let caret = try XCTUnwrap(document.lines.firstIndex(of: "## \(pier)")) + 2
            let start = document.lines.prefix(caret).reduce(0) { $0 + $1.utf16.count + 1 }
            reader.editor.setSelection(NSRange(location: start, length: 0))
            reader.jump(to: part)
            let scrolled = counter.count
            reader.type("a")
            XCTAssertLessThan(counter.count - scrolled, 1_000, "lines, for \(pier)")
            XCTAssertTrue(reader.lines.contains { $0.number == caret + 1 }, "page \(reader.lines.first?.number ?? 0)")
        }
    }

    // MARK: - Replace All

    func testReplaceAllInALongDocumentLaysOutOnlyTheTextNearThePage() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("galley-replace-\(UUID().uuidString).md")
        // One list, and its first and last item stay the same. So the parser marks more lines than the edit covers.
        let text = "- first\n" + (1...3_000).map { "- word \($0)\n" }.joined() + "- last\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let reader = try Reader(file, mode: .monospaceWriter)
        defer { reader.close() }
        let find = reader.editor.find
        find.open(showingReplace: true)
        find.bar.query = "word"
        find.findBarQueryDidChange(find.bar)
        find.bar.replacementField.stringValue = "text"
        waitUntilAddressesAreKnown(find)
        reader.finishEvent()
        let counter = LayoutCounter(reader)
        find.findBarReplaceAll(find.bar)
        reader.finishEvent()
        XCTAssertFalse(reader.textView.string.contains("word"))
        XCTAssertGreaterThan(counter.count, 0)
        XCTAssertLessThan(counter.count, 1_000, "lines")
    }

    /// Above 2,000 lines TextKit guesses the height of lines far away, and every line gets another height here.
    func testReplaceAllFarFromTheCaretKeepsTheLineAtTheTopAndUndoShowsTheCaret() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("galley-replace-\(UUID().uuidString).md")
        let text = (1...3_000).map { "word \($0)\n" }.joined(separator: "\n")
        try text.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let reader = try Reader(file, mode: .monospaceWriter)
        defer { reader.close() }
        let middle = (text as NSString).range(of: "word 1500\n").location
        let find = reader.editor.find
        find.open(showingReplace: true)
        find.bar.query = "word"
        find.findBarQueryDidChange(find.bar)
        find.bar.replacementField.stringValue = "-"
        reader.editor.setSelection(NSRange(location: middle, length: 0))
        reader.editor.jump(to: (text as NSString).range(of: "word 500\n"), placing: .top)
        waitUntilPageStands(reader)
        waitUntilAddressesAreKnown(find)
        let before = try XCTUnwrap(reader.lines.first { $0.top >= 0 })

        find.findBarReplaceAll(find.bar)
        reader.finishEvent()
        XCTAssertFalse(reader.textView.string.contains("word"))
        let after = try XCTUnwrap(reader.lines.first { $0.number == before.number }, "\(reader.lines.first?.number ?? 0)")
        XCTAssertEqual(after.top, before.top, accuracy: 1)

        reader.undo()
        waitUntilPageStands(reader)
        XCTAssertEqual(reader.textView.string, text)
        let caret = reader.textView.selectedRange().location
        let line = (text as NSString).substring(to: caret).filter { $0 == "\n" }.count + 1
        XCTAssertTrue(reader.lines.contains { $0.number == line }, "caret \(line), page \(reader.lines.first?.number ?? 0)")
    }

    /// Replace All waits for them, because it asks before it changes one.
    private func waitUntilAddressesAreKnown(_ find: FindController) {
        for _ in 0..<2_000 where !find.isUpToDate {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    private func waitUntilPageStands(_ reader: Reader) {
        for _ in 0..<100 where reader.editor.isJumping {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        reader.finishEvent()
    }

    // MARK: - Freezes

    /// Sessions 60, 84, 92, 130 and 201 froze v1.1.0. Session 143 froze once the pruning was gone and the document
    /// was not yet kept laid out in full.
    func testRecordedSessionsNeverFreeze() {
        runSessions([60, 84, 92, 130, 143, 201])
    }

    /// These froze while documents over 2,000 lines were left to TextKit alone.
    func testRecordedSessionsInLongDocumentsNeverFreeze() {
        runSessions([4, 185, 304, 439], isLong: true)
    }

    /// Before a release, run 300 of them: `GALLEY_SESSIONS=0..<300`.
    func testRandomSessionsNeverFreeze() throws {
        guard let range = ProcessInfo.processInfo.environment["GALLEY_SESSIONS"] else {
            throw XCTSkip("Set GALLEY_SESSIONS to a range such as 0..<60")
        }
        let bounds = range.components(separatedBy: "..<").compactMap(Int.init)
        try XCTSkipUnless(bounds.count == 2 && bounds[0] < bounds[1], "GALLEY_SESSIONS is not a range: \(range)")
        runSessions(Array(bounds[0]..<bounds[1]))
        runSessions(Array(bounds[0]..<bounds[1]), isLong: true)
    }

    private func runSessions(_ seeds: [Int], isLong: Bool = false) {
        let memory = MemoryGuard()
        defer { memory.stop() }
        for seed in seeds {
            memory.restart()
            var session = EditingSession(seed: seed, isLong: isLong)
            session.run(reporting: memory.note)
            XCTAssertEqual(session.slowSteps, [], "steps over a second")
            // A run of many sessions takes minutes, and the watchdog stops a run that says nothing.
            FileHandle.standardError.write(Data("[Session] \(seed)\(isLong ? " long" : "") ended\n".utf8))
        }
    }
}

/// Counts the lines that TextKit makes a layout for.
@MainActor
private final class LayoutCounter: NSObject, NSTextLayoutManagerDelegate {
    private let delegate: any NSTextLayoutManagerDelegate
    private(set) var count = 0

    init(_ reader: Reader) {
        let layoutManager = reader.textView.galleyTextLayoutManager
        delegate = layoutManager.delegate!
        super.init()
        layoutManager.delegate = self
    }

    nonisolated func textLayoutManager(
        _ layoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation,
        in element: NSTextElement
    ) -> NSTextLayoutFragment {
        nonisolated(unsafe) let (layoutManager, location, element) = (layoutManager, location, element)
        nonisolated(unsafe) var fragment: NSTextLayoutFragment!
        MainActor.assumeIsolated {
            count += 1
            fragment = delegate.textLayoutManager!(layoutManager, textLayoutFragmentFor: location, in: element)
        }
        return fragment
    }
}
