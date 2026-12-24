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

/// Sends the next mouse event each time its timer fires.
@MainActor
private final class Hand: NSObject {
    private var events: [NSEvent]

    init(_ events: [NSEvent]) {
        self.events = events
    }

    @objc func move(_ timer: Timer) {
        NSApp.postEvent(events.removeFirst(), atStart: false)
        if events.isEmpty {
            timer.invalidate()
        }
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
            let gapBelow = last.number < reader.lineCount && last.bottom < reader.pageHeight - 1
            if gapAbove || gapBelow {
                turn.faults.append("\(place): part of the page is empty")
            }
            if before.isEmpty {
                continue
            }
            let oldTops = Dictionary(uniqueKeysWithValues: before.map { ($0.number, $0.top) })
            let moves = after.compactMap { line in oldTops[line.number].map { $0 - line.top } }
            let isAtAnEnd = points > 0 ? last.number == reader.lineCount : first.number == 1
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
        // One event at a time, as from a hand. macOS 15 lays nothing out between events that already wait.
        var events = stride(from: CGFloat(10), through: 50, by: 10).map { mouse(.leftMouseDragged, draggedBy: $0) }
        events.append(mouse(.leftMouseUp, draggedBy: 50))
        let hand = Hand(events)
        RunLoop.current.add(
            Timer(timeInterval: 0.1, target: hand, selector: #selector(Hand.move), userInfo: nil, repeats: true),
            forMode: .eventTracking
        )
        split.mouseDown(with: mouse(.leftMouseDown, draggedBy: 0))
        XCTAssertEqual(sidebar.frame.width, width + 50, accuracy: 1)
        // The first step still counts what was laid out before the drag.
        let laterSteps = log.laidOutLineCounts.dropFirst()
        XCTAssertGreaterThanOrEqual(laterSteps.count, 4)
        XCTAssertLessThan(laterSteps.max() ?? 0, 200)
        reader.finishEvent()
        XCTAssertEqual(reader.laidOutLineCount, reader.lineCount)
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
        }
    }
}
