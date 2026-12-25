import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// One line on screen. A long paragraph has several.
private struct ScreenLine: CustomStringConvertible {
    let start: Int
    let end: Int
    /// Below the top edge of the editor, which stays where it is when a bar opens.
    let top: CGFloat

    var description: String { "characters \(start) to \(end) at \(top) pt" }
}

private extension Reader {
    var screenLines: [ScreenLine] {
        let layoutManager = textView.galleyTextLayoutManager
        let storage = textView.galleyContentStorage
        guard let viewport = layoutManager.textViewportLayoutController.viewportRange else {
            return []
        }
        let page = editor.scrollView.contentView
        let above = textView.textContainerOrigin.y - page.bounds.minY + page.frame.minY
        var lines: [ScreenLine] = []
        layoutManager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            guard fragment.rangeInElement.location.compare(viewport.endLocation) == .orderedAscending else {
                return false
            }
            let start = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
            for line in fragment.textLineFragments where fragment.state == .layoutAvailable {
                let top = fragment.layoutFragmentFrame.minY + line.typographicBounds.minY + above
                if top < page.frame.maxY, top + line.typographicBounds.height > page.frame.minY {
                    lines.append(ScreenLine(
                        start: start + line.characterRange.location,
                        end: start + NSMaxRange(line.characterRange),
                        top: top
                    ))
                }
            }
            return true
        }
        return lines
    }

    /// The first line that starts on the page.
    var topLine: ScreenLine? {
        screenLines.first { $0.top >= editor.scrollView.contentView.frame.minY - 0.5 }
    }

    /// The last line of the text stands at the bottom of the page, above the margin there, or the page cannot go further
    /// down because the last heading is at its top.
    var isAtTheEnd: Bool {
        let page = editor.scrollView.contentView
        guard let last = screenLines.last, last.end == textView.galleyTextStorage.length else {
            return false
        }
        return page.frame.maxY - last.top < 80 || textView.frame.height - page.bounds.maxY < 1
    }

    func scroll(to share: CGFloat) {
        let page = editor.scrollView.contentView
        for _ in 0..<4 {
            page.scroll(to: NSPoint(x: 0, y: ((textView.frame.height - page.bounds.height) * share).rounded()))
            editor.scrollView.reflectScrolledClipView(page)
            finishEvent()
        }
        // The wheel is how a person gets there, and it lets TextKit settle its guesses.
        turnWheel(by: share == 0 ? 0 : 7)
        turnWheel(by: 0)
    }

    /// Screen readers ask where characters stand. TextKit then measures the text around them, and with that its guess
    /// of the height above the page changes, without a scroll.
    func answerAScreenReader(around character: Int) {
        for near in max(0, character - 400)..<min(character + 60, textView.galleyTextStorage.length) {
            _ = textView.accessibilityFrame(for: NSRange(location: near, length: 1))
        }
    }

    func setWidth(_ width: CGFloat) {
        window.setContentSize(NSSize(width: width, height: window.contentView!.frame.height))
        finishEvent()
    }
}

@MainActor
final class ReadingPositionTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("galley-place-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: folder)
    }

    private static let spec = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/v1.1_SPEC.md")

    /// Paragraphs of up to ten lines, in between short ones, tables, lists and code.
    private static func wrappedDocument(length: Int) -> String {
        var text = "# Harbour log\n"
        var day = 0
        while text.utf16.count < length {
            day += 1
            let wind = String(repeating: "The wind turned before noon and the crew of the *Gull* waited for the tide. ", count: 1 + day * 5 % 13)
            let stores = String(repeating: "Rope, tar and lamp oil came ashore. ", count: 1 + day % 5)
            let code = String(repeating: "hoist(sail, at: \(day))\n", count: 1 + day % 6)
            text += """

            ## Day \(day)

            Day \(day) began **quiet**. \(wind)

            - \(stores)
            - Paint for \(day) hulls.

            | Boat | Stores |
            |---|---|
            | Gull \(day) | \(stores) |

            ```swift
            \(code)```

            """
        }
        return text
    }

    private func write(_ text: String, as name: String) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    /// TextKit guesses the height of most of the last one.
    private func documents() throws -> [URL] {
        [
            Self.spec,
            try write(Self.wrappedDocument(length: 60_000), as: "wrapped.md"),
            try write(Self.wrappedDocument(length: 260_000), as: "long.md")
        ]
    }

    private func forEachPlace(
        of files: [URL],
        shares: [CGFloat] = [0, 0.13, 0.42, 0.71],
        _ body: (Reader, _ place: String) throws -> Void
    ) throws {
        for file in files {
            for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
                let reader = try Reader(file, mode: mode)
                defer { reader.close() }
                for share in shares {
                    reader.scroll(to: share)
                    try body(reader, "\(file.lastPathComponent), \(mode), at \(share)")
                }
            }
        }
    }

    private func assertStays(
        _ before: ScreenLine?,
        in reader: Reader,
        within tolerance: CGFloat? = nil,
        _ moment: String,
        line: UInt = #line
    ) {
        guard let before else {
            return XCTFail("\(moment): there was no line to keep", line: line)
        }
        let lines = reader.screenLines
        guard let now = lines.first(where: { $0.start <= before.start && before.start < $0.end }) else {
            let shown = lines.first.map(\.description) ?? "an empty page"
            return XCTFail("\(moment): \(before) left the screen, which now starts with \(shown)", line: line)
        }
        // AppKit rounds the offset to a pixel, and the end of the text to a whole point.
        XCTAssertEqual(now.top, before.top, accuracy: tolerance ?? 0.5 + reader.pixel, "\(moment): \(before)", line: line)
    }

    // MARK: - Width

    func testAnotherWindowWidthKeepsTheLineAtTheTop() throws {
        try forEachPlace(of: documents()) { reader, place in
            let before = reader.topLine
            for width in [CGFloat(1_000), 860, 1_440, 1_280] {
                reader.setWidth(width)
                assertStays(before, in: reader, "\(place), \(width) wide")
            }
        }
    }

    /// AppKit counts a drag of the divider as a live resize of everything beside it, like a drag of the window edge.
    func testDraggingTheDividerKeepsTheLineAtTheTop() throws {
        for file in try documents() {
            let reader = try Reader(file, mode: .technicalIDE)
            defer { reader.close() }
            for share in [CGFloat(0), 0.13, 0.42, 0.71] {
                reader.scroll(to: share)
                let before = reader.topLine
                let place = "\(file.lastPathComponent), at \(share)"
                let sidebar = reader.controller.chromeRootView.sidebarContainerView
                let split = try XCTUnwrap(sidebar.superview as? NSSplitView)
                let divider = split.convert(NSPoint(x: sidebar.frame.maxX, y: 200), to: nil)
                let watcher = StageWatcher(reader) { [unowned reader] step in
                    self.assertStays(before, in: reader, "\(place), step \(step)")
                }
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
                XCTAssertTrue(EditorHarness.waitUntilQueueKeepsPlace(of: mouse(.leftMouseUp, draggedBy: 1)), place)
                let drags = [CGFloat(30), 60, 90, 120, 80, 40, 1].map { mouse(.leftMouseDragged, draggedBy: $0) }
                Hand.send(drags + [mouse(.leftMouseUp, draggedBy: 1)], every: 0.03)
                split.mouseDown(with: mouse(.leftMouseDown, draggedBy: 0))
                XCTAssertGreaterThanOrEqual(watcher.steps, 6, place)
                watcher.stop()
                reader.finishEvent()
                assertStays(before, in: reader, "\(place), after the drag")
            }
        }
    }

    /// Text that gets shorter cannot leave its first line where it was. The page then ends with the text, or with the room
    /// that lets the last heading reach the top.
    func testTheEndOfTheTextStaysOnThePage() throws {
        try forEachPlace(of: documents(), shares: [1]) { reader, place in
            assertTheEndStays(in: reader, "\(place), below the text")
            reader.scroll(to: 0)
            reader.textView.scrollToEndOfDocument(nil)
            reader.finishEvent()
            assertTheEndStays(in: reader, "\(place), end of the text")
        }
    }

    private func assertTheEndStays(in reader: Reader, _ place: String) {
        let before = reader.topLine
        XCTAssertTrue(reader.isAtTheEnd, place)
        let changes: [(String, () -> Void)] = [
            ("1440 wide", { reader.setWidth(1_440) }),
            ("the other view mode", { reader.controller.toggleViewMode(nil) }),
            ("narrower", { reader.setWidth(1_000) }),
            ("the first view mode", { reader.controller.toggleViewMode(nil) })
        ]
        for (name, change) in changes {
            change()
            reader.finishEvent()
            if !reader.isAtTheEnd {
                assertStays(before, in: reader, "\(place), \(name)")
            }
        }
        reader.setWidth(1_280)
        assertStays(before, in: reader, "\(place), as before")
    }

    // MARK: - View mode

    func testTheOtherViewModeAndBackKeepTheLineAtTheTop() throws {
        try forEachPlace(of: documents()) { reader, place in
            let before = reader.topLine
            for turn in ["there", "back"] {
                reader.controller.toggleViewMode(nil)
                reader.finishEvent()
                assertStays(before, in: reader, "\(place), \(turn)")
            }
        }
    }

    // MARK: - Bars

    func testTheFindBarCoversTextWithoutMovingIt() throws {
        try forEachPlace(of: documents()) { reader, place in
            let before = reader.screenLines.first { $0.top > 120 }
            reader.editor.find.open()
            reader.finishEvent()
            assertStays(before, in: reader, "\(place), Find open")
            reader.editor.find.open(showingReplace: true)
            reader.finishEvent()
            assertStays(before, in: reader, "\(place), Replace open")
            reader.editor.find.close()
            reader.finishEvent()
            assertStays(before, in: reader, "\(place), Find closed")
        }
    }

    /// AppKit arranges the scroll view again on many occasions, such as a switch to Dark.
    func testArrangingTheOpenBarAgainLeavesTheTextAlone() throws {
        try forEachPlace(of: [Self.spec], shares: [1]) { reader, place in
            reader.editor.find.open(showingReplace: true)
            reader.finishEvent()
            let before = reader.topLine
            reader.editor.scrollView.tile()
            reader.finishEvent()
            assertStays(before, in: reader, place)
        }
    }

    func testTheConflictBannerCoversTextWithoutMovingIt() throws {
        for file in try documents() {
            for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
                let reader = try Reader(file, mode: mode)
                defer { reader.close() }
                reader.type("x")
                for share in [CGFloat(0), 0.42, 0.71] {
                    reader.scroll(to: share)
                    let before = reader.screenLines.first { $0.top > 120 }
                    let place = "\(file.lastPathComponent), \(mode), at \(share)"
                    showConflict(in: reader, file: file)
                    XCTAssertFalse(reader.editor.conflictBannerView.isHidden)
                    assertStays(before, in: reader, "\(place), banner open")
                    reader.editor.keepMyEdits()
                    reader.finishEvent()
                    XCTAssertTrue(reader.editor.conflictBannerView.isHidden)
                    assertStays(before, in: reader, "\(place), banner closed")
                }
            }
        }
    }

    private func showConflict(in reader: Reader, file: URL) {
        let onDisk = FileIdentity.sha256(of: Data("# Other\n".utf8))
        reader.editor.handleWatcherEvent(.documentReloaded(
            url: file,
            outcome: .conflictDetected(diskInode: 9, diskSHA256: onDisk, diskText: "# Other\n"),
            state: .conflict(baseInode: 1, diskInode: 9, diskSHA256: onDisk)
        ))
        reader.finishEvent()
    }

    /// An edit turned the last heading into text while it was at the top. The room below it goes when the reader scrolls
    /// away, and with nothing else.
    func testAFormerHeadingKeepsItsPlace() throws {
        let others = try (1...6).map { try write("# Other \($0)\n", as: "other-\($0).md") }
        let lines = (1...3_000).map { $0 % 100 == 0 ? "## Part \($0 / 100)" : "Line \($0)" }.joined(separator: "\n") + "\n"
        // Another width moves the end of the first one by more than a page.
        let prose = Self.proseDocument(paragraphs: 100) + "\n## The end\n\nThe kettle is cold.\n"
        let texts = [prose, Self.wrappedDocument(length: 260_000), lines]
        for (index, text) in texts.enumerated() {
            for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
                let file = try write(text, as: "\(index)-\(mode).md")
                let reader = try Reader(file, mode: mode)
                defer { reader.close() }
                reader.editor.reducesMotion = { true }
                let heading = try XCTUnwrap(reader.controller.symbols.last)
                reader.controller.jumpToSymbol(heading)
                reader.finishEvent()
                reader.editor.setSelection(NSRange(location: heading.contentUTF16Range.lowerBound.rawValue, length: 0))
                reader.textView.deleteBackward(nil)
                reader.finishEvent()
                reader.finishOutline()
                XCTAssertNotEqual(reader.controller.symbols.last?.title, heading.title)

                let top = reader.topLine
                let uncovered = reader.screenLines.first { $0.top > 120 }
                let workspace = try XCTUnwrap(reader.controller.activeWorkspace)
                func setHeight(_ height: CGFloat) {
                    reader.window.setContentSize(NSSize(width: 1_280, height: height))
                }
                func showOthers(_ count: Int) throws {
                    for other in others.prefix(count) {
                        try reader.controller.openStandaloneFile(at: other)
                    }
                    XCTAssertEqual(workspace.isDehydrated, count == 6)
                    _ = try reader.controller.selectWorkspace(id: workspace.id)
                }
                let changes: [(String, () throws -> Void, () throws -> Void)] = [
                    ("Find", { reader.editor.find.open() }, { reader.editor.find.close() }),
                    ("Replace", { reader.editor.find.open(showingReplace: true) }, { reader.editor.find.close() }),
                    ("banner", { self.showConflict(in: reader, file: file) }, { reader.editor.keepMyEdits() }),
                    ("taller", { setHeight(900) }, { setHeight(800) }),
                    ("lower", { setHeight(620) }, { setHeight(800) }),
                    ("narrower", { reader.setWidth(1_000) }, { reader.setWidth(1_280) }),
                    ("view mode", { reader.controller.toggleViewMode(nil) }, { reader.controller.toggleViewMode(nil) }),
                    ("loaded", { try showOthers(1) }, {}),
                    ("unloaded", { try showOthers(6) }, {})
                ]
                for (name, change, back) in changes {
                    let place = "\(file.lastPathComponent), \(name)"
                    try change()
                    reader.finishEvent()
                    if !["Find", "Replace", "banner"].contains(name) {
                        assertStays(top, in: reader, place)
                    } else if let uncovered {
                        assertStays(uncovered, in: reader, place)
                    }
                    try back()
                    reader.finishEvent()
                    assertStays(top, in: reader, "\(place), and back")
                }

                for step in [-1_500, 1_500, 1_500, 1_500] {
                    reader.turnWheel(by: step)
                }
                XCTAssertTrue(reader.isAtTheEnd, file.lastPathComponent)
                XCTAssertLessThan(try XCTUnwrap(reader.topLine?.start), heading.utf16Range.lowerBound.rawValue, file.lastPathComponent)
            }
        }
    }

    // MARK: - A place the reader has left

    /// A long paragraph on a wide page. The text then ends on another line than on a narrow page.
    private static func proseDocument(paragraphs: Int) -> String {
        (1...paragraphs).map { number in
            "Paragraph \(number). " + String(repeating: "The kettle hums while rain drums on the zinc roof. ", count: 3 + number * 7 % 25)
        }.joined(separator: "\n\n") + "\n"
    }

    private func documentsWithProse() throws -> [URL] {
        try documents() + [write(Self.proseDocument(paragraphs: 120), as: "prose.md")]
    }

    /// The wider page ends with the text, so the line from before cannot be at the top. The reader then scrolls away, and
    /// at the end the scroll offset is the same again.
    func testComingBackToTheEndIsANewPlace() throws {
        for distance in [2, 40, 1_200] {
            try forEachPlace(of: documentsWithProse(), shares: [1]) { reader, place in
                reader.setWidth(860)
                reader.scroll(to: 1)
                reader.turnWheel(by: -200)
                reader.setWidth(1_440)
                reader.turnWheel(by: -distance)
                reader.turnWheel(by: distance + 400)
                XCTAssertTrue(reader.isAtTheEnd, place)
                let before = reader.topLine
                reader.setWidth(860)
                assertStays(before, in: reader, "\(place), \(distance) pt away and back")
            }
        }
    }

    func testComingBackToTheTopIsANewPlace() throws {
        for distance in [2, 40, 1_200] {
            try forEachPlace(of: documentsWithProse(), shares: [0]) { reader, place in
                reader.editor.find.open()
                reader.finishEvent()
                reader.turnWheel(by: -500)
                reader.editor.find.close()
                reader.finishEvent()
                reader.turnWheel(by: distance)
                reader.turnWheel(by: -distance - 400)
                let before = reader.screenLines.first { $0.top > 130 }
                reader.editor.find.open()
                reader.finishEvent()
                assertStays(before, in: reader, "\(place), \(distance) pt away and back")
            }
        }
    }

    /// TextKit corrects its guess of the text above by moving the text and the offset together.
    func testATextThatMovesWithTheOffsetDoesNotEndThePlace() throws {
        try forEachPlace(of: [Self.spec], shares: [0.42]) { reader, place in
            // The page then starts with a line that is not the first one of the place.
            reader.setWidth(860)
            reader.scroll(to: 1)
            reader.setWidth(1_440)
            let before = reader.editor.readingPosition
            let page = reader.editor.scrollView.contentView
            let inset = reader.textView.textContainerInset
            reader.textView.textContainerInset = NSSize(width: inset.width, height: inset.height + 17)
            page.scroll(to: NSPoint(x: 0, y: page.bounds.minY + 17))
            XCTAssertEqual(reader.editor.readingPosition, before, "\(place), with the text")
            page.scroll(to: NSPoint(x: 0, y: page.bounds.minY - 2))
            XCTAssertNotEqual(reader.editor.readingPosition, before, "\(place), without it")
        }
    }

    /// AppKit arranges the bars and resizes the text on many occasions, and scrolls for a moment.
    func testThePlaceHoldsUntilTheReaderScrolls() throws {
        let other = try write("# Other\n", as: "other.md")
        try forEachPlace(of: documentsWithProse(), shares: [0.42, 0.71, 1]) { reader, place in
            reader.setWidth(1_000)
            let before = reader.editor.readingPosition
            let workspace = try XCTUnwrap(reader.controller.activeWorkspace)
            let sidebar = reader.controller.chromeRootView.sidebarContainerView
            let split = try XCTUnwrap(sidebar.superview as? NSSplitView)
            for round in 1...3 {
                let changes: [(String, () throws -> Void)] = [
                    ("Find open", { reader.editor.find.open(showingReplace: round == 2) }),
                    ("divider", { split.setPosition(CGFloat(220 + 47 * round), ofDividerAt: 0) }),
                    ("arranged again", { reader.editor.scrollView.tile() }),
                    ("width", { reader.setWidth(CGFloat(1_310 - 133 * round)) }),
                    ("mode", { reader.controller.toggleViewMode(nil) }),
                    ("Workspace", {
                        try reader.controller.openStandaloneFile(at: other)
                        reader.finishEvent()
                        _ = try reader.controller.selectWorkspace(id: workspace.id)
                    }),
                    ("divider back", { split.setPosition(240, ofDividerAt: 0) }),
                    ("Find closed", { reader.editor.find.close() })
                ]
                for (name, change) in changes {
                    try change()
                    reader.finishEvent()
                    XCTAssertEqual(reader.editor.readingPosition, before, "\(place), round \(round), \(name)")
                }
            }
        }
    }

    func testATextThatNeverSettlesShowsTheClosestStep() throws {
        let reader = try Reader(write(Self.wrappedDocument(length: 60_000), as: "wrapped.md"), mode: .technicalIDE)
        defer { reader.close() }
        reader.scroll(to: 0.4)
        let page = reader.editor.scrollView.contentView
        var misses: [CGFloat] = [300, 200, 5, 400, 300, 200, 100, 90, 80]
        var closest: CGFloat?
        reader.editor.scroll {
            let miss = misses.removeFirst()
            if miss == 5 {
                closest = page.bounds.minY
            }
            return page.bounds.minY + miss
        }
        XCTAssertTrue(misses.isEmpty)
        XCTAssertEqual(page.bounds.minY, try XCTUnwrap(closest), accuracy: 1)
    }

    // MARK: - Workspaces

    func testALoadedWorkspaceComesBackAtTheSameLine() throws {
        let other = try write("# Other\n", as: "other.md")
        try forEachPlace(of: documents(), shares: [0, 0.13, 0.42, 0.71]) { reader, place in
            let before = reader.topLine
            let workspace = try XCTUnwrap(reader.controller.activeWorkspace)
            for round in 0...3 {
                if round > 0 {
                    reader.setWidth(900)
                    reader.setWidth(1_280)
                    reader.answerAScreenReader(around: before?.start ?? 0)
                }
                try reader.controller.openStandaloneFile(at: other)
                XCTAssertFalse(workspace.isDehydrated)
                _ = try reader.controller.selectWorkspace(id: workspace.id)
                reader.finishEvent()
                assertStays(before, in: reader, "\(place), round \(round)")
            }
        }
    }

    func testAnUnloadedWorkspaceComesBackAtTheSameLine() throws {
        let others = try (1...6).map { try write("# Other \($0)\n", as: "other-\($0).md") }
        try forEachPlace(of: documents(), shares: [0, 0.42, 0.71]) { reader, place in
            let before = reader.topLine
            let workspace = try XCTUnwrap(reader.controller.activeWorkspace)
            for other in others {
                try reader.controller.openStandaloneFile(at: other)
            }
            XCTAssertTrue(workspace.isDehydrated)
            _ = try reader.controller.selectWorkspace(id: workspace.id)
            reader.finishEvent()
            assertStays(before, in: reader, "\(place), after it was unloaded")
        }
    }

    /// The room for the last heading stood in for height that AppKit had not counted yet, and the text ended halfway down.
    func testTheEndOfAnUnloadedWorkspaceIsNotBlank() throws {
        let others = try (1...6).map { try write("# Other \($0)\n", as: "other-\($0).md") }
        let files = try [60_000, 90_000, 260_000].map { try write(Self.wrappedDocument(length: $0), as: "\($0).md") }
        try forEachPlace(of: files, shares: [0.8]) { reader, place in
            let workspace = try XCTUnwrap(reader.controller.activeWorkspace)
            let lineCount = reader.lineCount
            @MainActor func assertFull(_ moment: String) {
                guard let first = reader.lines.first, let last = reader.lines.last else {
                    return XCTFail("\(place), \(moment): the page is blank")
                }
                XCTAssertTrue(first.number == 1 || first.top <= 1, "\(place), \(moment): nothing above \(first)")
                XCTAssertTrue(last.number == lineCount || last.bottom >= reader.pageHeight - 1, "\(place), \(moment): nothing below \(last)")
            }
            for withScroller in [false, true] {
                reader.scroll(to: 0.8)
                for other in others {
                    try reader.controller.openStandaloneFile(at: other)
                }
                XCTAssertTrue(workspace.isDehydrated)
                _ = try reader.controller.selectWorkspace(id: workspace.id)
                reader.finishEvent()
                assertFull("back")
                if withScroller {
                    reader.jump(to: 1)
                    assertFull("scroller at the bottom")
                }
                for step in 1...20 {
                    reader.turnWheel(by: 4_000)
                    assertFull("step \(step)")
                }
                XCTAssertTrue(reader.isAtTheEnd, place)
                // Before this, every height is a guess of TextKit.
                XCTAssertEqual(reader.lines.last?.number, lineCount, "\(place): more than a page of room below the text")
            }
        }
    }

    func testAWorkspaceKeepsItsLineWhileTheWindowChangesWithoutIt() throws {
        let others = try (1...6).map { try write("# Other \($0)\n", as: "other-\($0).md") }
        try forEachPlace(of: documents(), shares: [0, 0.42]) { reader, place in
            let before = reader.topLine
            let width = reader.window.contentLayoutRect.width
            let workspace = try XCTUnwrap(reader.controller.activeWorkspace)
            for (count, moment) in [(1, "loaded"), (6, "unloaded")] {
                for other in others.prefix(count) {
                    try reader.controller.openStandaloneFile(at: other)
                }
                XCTAssertEqual(workspace.isDehydrated, count == 6)
                reader.setWidth(width == 1_280 && count == 1 ? 900 : 1_280)
                _ = try reader.controller.selectWorkspace(id: workspace.id)
                reader.finishEvent()
                assertStays(before, in: reader, "\(place), \(moment)")
            }
        }
    }
}

/// Calls back each time the editor gets another width.
@MainActor
private final class StageWatcher: NSObject {
    private let check: (Int) -> Void
    private(set) var steps = 0

    init(_ reader: Reader, check: @escaping (Int) -> Void) {
        self.check = check
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(changed),
            name: NSView.frameDidChangeNotification,
            object: reader.controller.chromeRootView.editorStageView
        )
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func changed() {
        steps += 1
        // One step late, so that the last step has been drawn.
        if steps > 1 {
            check(steps - 1)
        }
    }
}
