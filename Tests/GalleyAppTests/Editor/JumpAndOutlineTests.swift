import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

private extension Reader {
    var page: NSRect { editor.scrollView.contentView.bounds }
    var symbols: [DocumentSymbol] { controller.symbols }
    var outline: NSTableView {
        controller.layoutState.mode == .technicalIDE
            ? controller.documentSymbolsView.tableView
            : controller.floatingOutlinePopoverView.tableView
    }

    /// Below the top edge of the page, or `nil` when the heading is not on it.
    func height(of symbol: DocumentSymbol) -> CGFloat? {
        lines.first { $0.number == symbol.line.oneBased }?.top
    }

    /// How far the last line of the text ends above the bottom edge of the page.
    var spaceBelowText: CGFloat? {
        lines.last.flatMap { $0.number >= lineCount ? pageHeight - $0.bottom : nil }
    }

    /// What a click on a row ends in.
    func click(_ index: Int) {
        if controller.layoutState.mode == .technicalIDE {
            controller.documentSymbolsView.activateSymbol(at: index)
        } else {
            controller.floatingOutlinePopoverView.activateSymbol(at: index)
        }
    }

    func waitForJump() {
        let deadline = Date(timeIntervalSinceNow: 5)
        while editor.isJumping, Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
        }
        finishEvent()
    }

    func scroll(to share: CGFloat) {
        for _ in 0..<4 {
            editor.scrollView.contentView.scroll(to: NSPoint(x: 0, y: (textView.frame.height - pageHeight) * share))
            editor.scrollView.reflectScrolledClipView(editor.scrollView.contentView)
            finishEvent()
        }
    }

    func press(_ character: Int, keyCode: UInt16) {
        let characters = String(UnicodeScalar(character)!)
        window.sendEvent(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: .function,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!)
        finishEvent()
    }

    func pressEnd() { press(NSEndFunctionKey, keyCode: 119) }
    func pressHome() { press(NSHomeFunctionKey, keyCode: 115) }
    func pressPageDown() { press(NSPageDownFunctionKey, keyCode: 121) }
}

@MainActor
final class JumpAndOutlineTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("galley-jump-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: folder)
    }

    private static let releaseSpec = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/release-and-homebrew/SPEC.md")

    /// Wrapped rows, code and prose, so that a guess of a height far away is wrong.
    private static func harbours(_ count: Int) -> String {
        let story = String(repeating: "The crew of the *Gull* waited for the tide and mended the nets. ", count: 4)
        let sections = (1...count).map { n -> String in
            let rows = (1...(3 + n % 5 * 4)).map { "| Gull \(n)-\($0) | \($0 % 3 == 0 ? story : "in port") |" }
            let code = (0..<(n % 4 * 9)).map { "hoist(sail, at: \($0))" }
            return "## Harbour \(n)\n\n\(story)\n\n| Boat | Story |\n|---|---|\n" + rows.joined(separator: "\n")
                + "\n\n```swift\n" + code.joined(separator: "\n") + "\n```\n\n"
        }
        return "# Harbours\n\n" + sections.joined() + "## Last harbour\n\nAll boats are home.\n"
    }

    /// Under 64 KB, so that the outline follows each letter at once.
    private static let manyHeadings = "# Title\n\n" + (1...60).map { "## Part \($0)\n\nText\n\n" }.joined()

    private func write(_ text: String, as name: String) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    /// TextKit guesses most heights in the last one.
    private func documents() throws -> [URL] {
        [
            Self.releaseSpec,
            try write(Self.harbours(20), as: "tables.md"),
            try write(Self.harbours(150), as: "long.md")
        ]
    }

    /// Over about 2,050 lines, TextKit forgets the heights off screen.
    private func manyLines() throws -> URL {
        let lines = (1...3_000).map { $0 % 100 == 0 ? "## Part \($0 / 100)" : "Line \($0)" }
        return try write(lines.joined(separator: "\n") + "\n", as: "many-lines.md")
    }

    /// Over 100,000 characters of real text. AppKit guesses the place of its end wrong, which not every long text shows.
    private func longSpecification() throws -> URL {
        let text = try String(contentsOf: Self.repositoryFile("docs/v1.2/SPEC.md"), encoding: .utf8)
        return try write([text, text, text].joined(separator: "\n"), as: "long-specification.md")
    }

    private func open(_ file: URL, _ mode: EditorChromeMode = .technicalIDE, animated: Bool = false) throws -> Reader {
        let reader = try Reader(file, mode: mode)
        reader.editor.reducesMotion = { !animated }
        if mode == .monospaceWriter {
            reader.controller.setOutlineVisible(true)
        }
        reader.finishEvent()
        addTeardownBlock { @MainActor in reader.close() }
        return reader
    }

    private func open(_ text: String, _ mode: EditorChromeMode = .technicalIDE, animated: Bool = false) throws -> Reader {
        try open(write(text, as: "\(UUID().uuidString).md"), mode, animated: animated)
    }

    private func assertHeight(
        of symbol: DocumentSymbol,
        in reader: Reader,
        _ moment: String = "",
        line: UInt = #line
    ) {
        guard let height = reader.height(of: symbol) else {
            return XCTFail("\(moment) \(symbol.title) is not on the page", line: line)
        }
        XCTAssertEqual(height, 24, accuracy: 1, "\(moment) \(symbol.title)", line: line)
    }

    // MARK: - Where a heading lands

    private func assertEveryHeadingLands(in file: URL, _ mode: EditorChromeMode) throws {
        let reader = try open(file, mode)
        let last = reader.symbols.count - 1
        let step = max(1, last / 4)
        for index in Array(stride(from: 0, to: last, by: step)) + [last - 1, last] {
            for (name, share) in [("top", 0), ("middle", 0.5), ("bottom", 1)] as [(String, CGFloat)] {
                reader.scroll(to: share)
                reader.click(index)
                reader.finishEvent()
                assertHeight(of: reader.symbols[index], in: reader, "\(file.lastPathComponent), \(mode), from the \(name):")
            }
            if index > 0 {
                reader.click(index - 1)
                reader.finishEvent()
                reader.click(index)
                reader.finishEvent()
                assertHeight(of: reader.symbols[index], in: reader, "\(file.lastPathComponent), \(mode), from the one before:")
            }
            XCTAssertEqual(reader.controller.activeSymbolIndex, index)
        }
    }

    func testEveryHeadingLandsAtTheHeightOfTheFirstLine() throws {
        for file in try documents() {
            try assertEveryHeadingLands(in: file, .technicalIDE)
        }
    }

    func testEveryHeadingLandsAtTheHeightOfTheFirstLineInTheWriter() throws {
        for file in try documents() {
            try assertEveryHeadingLands(in: file, .monospaceWriter)
        }
    }

    func testEveryHeadingOfManyLinesLandsAtTheHeightOfTheFirstLine() throws {
        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
            try assertEveryHeadingLands(in: manyLines(), mode)
        }
    }

    func testALinkToAHeadingLandsWhereAnOutlineClickDoes() throws {
        let reader = try open(Self.harbours(20))
        for symbol in [reader.symbols[20], reader.symbols[4], reader.symbols[21], reader.symbols[0]] {
            reader.textView.onFollowLink?(ResolvedLink(range: .zero, target: .documentAnchor(slug: symbol.slug), displayText: ""))
            reader.finishEvent()
            assertHeight(of: symbol, in: reader)
        }
        reader.scroll(to: 0.5)
        reader.textView.onFollowLink?(ResolvedLink(range: .zero, target: .documentAnchor(slug: ""), displayText: ""))
        XCTAssertEqual(reader.page.minY, 0)
    }

    func testAHeadingLandsBelowTheFindBar() throws {
        let reader = try open(Self.harbours(20))
        reader.editor.find.open()
        reader.finishEvent()
        for index in [21, 5, 20] {
            reader.click(index)
            reader.finishEvent()
            assertHeight(of: reader.symbols[index], in: reader)
        }
    }

    func testTheHeadingStaysWhereItLandedWhenThePageChanges() throws {
        let reader = try open(Self.harbours(20))
        let other = try write("# Other\n", as: "other.md")
        for index in [7, 21] {
            reader.click(index)
            reader.finishEvent()
            let heading = reader.symbols[index]
            XCTAssertEqual(reader.editor.readingPosition?.y ?? 0, 24, accuracy: 1)
            reader.window.setContentSize(NSSize(width: 1_000, height: 800))
            reader.finishEvent()
            assertHeight(of: heading, in: reader, "narrower")
            reader.controller.toggleViewMode(nil)
            reader.finishEvent()
            assertHeight(of: heading, in: reader, "the other view mode")
            reader.controller.toggleViewMode(nil)
            let workspace = try XCTUnwrap(reader.controller.activeWorkspace)
            try reader.controller.openStandaloneFile(at: other)
            _ = try reader.controller.selectWorkspace(id: workspace.id)
            reader.window.setContentSize(NSSize(width: 1_280, height: 800))
            reader.finishEvent()
            assertHeight(of: heading, in: reader, "back in the Workspace")
        }
    }

    // MARK: - Motion

    func testAFarJumpComesFromTheRightSideAndMarksOneRow() throws {
        let reader = try open(Self.harbours(20), animated: true)
        for (index, isBelow) in [(15, true), (3, false), (21, true)] {
            var rows: [Int?] = []
            reader.click(index)
            // Read before the first step, which comes late on a busy Mac.
            var places = [reader.page.minY]
            while reader.editor.isJumping, places.count < 1_000 {
                reader.finishEvent()
                places.append(reader.page.minY)
                rows.append(reader.controller.activeSymbolIndex)
                usleep(2_000)
            }
            reader.finishEvent()
            assertHeight(of: reader.symbols[index], in: reader)
            XCTAssertGreaterThan(places.count, 6)
            let distances = places.map { isBelow ? reader.page.minY - $0 : $0 - reader.page.minY }
            XCTAssertEqual(distances[0], reader.pageHeight / 3, accuracy: 1)
            XCTAssertTrue(zip(distances, distances.dropFirst()).allSatisfy { $1 <= $0 + 1 }, "\(distances)")
            XCTAssertEqual(Set(rows), [index])
        }
    }

    func testTheLastClickWins() throws {
        let reader = try open(Self.harbours(20), animated: true)
        for index in [15, 3, 9] {
            reader.click(index)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
        }
        reader.waitForJump()
        assertHeight(of: reader.symbols[9], in: reader)
        XCTAssertEqual(reader.controller.activeSymbolIndex, 9)
    }

    func testScrollingByHandStopsAJump() throws {
        let reader = try open(Self.harbours(20), animated: true)
        reader.click(15)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
        XCTAssertTrue(reader.editor.isJumping)
        let before = try XCTUnwrap(reader.height(of: reader.symbols[15]))
        reader.turnWheel(by: -40)
        XCTAssertFalse(reader.editor.isJumping)
        let stopped = try XCTUnwrap(reader.height(of: reader.symbols[15]))
        XCTAssertGreaterThan(stopped, 60)
        XCTAssertGreaterThan(stopped, before - 60)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertEqual(try XCTUnwrap(reader.height(of: reader.symbols[15])), stopped, accuracy: 0.5)
    }

    func testUndoDuringAJumpShowsTheUndoneChange() throws {
        for isTyped in [true, false] {
            let reader = try open(Self.harbours(20), animated: true)
            let start = NSRange(location: 3, length: 0)
            reader.editor.setSelection(start)
            if isTyped {
                reader.type("abc")
            } else {
                let place = try XCTUnwrap(UTF16Range(nsRange: start))
                reader.editor.applyMarkdownEdit(
                    MarkdownEditPlan(replacementRange: place, replacementText: "abc", newSelection: place),
                    actionName: "Test"
                )
                reader.finishEvent()
            }
            reader.click(15)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
            XCTAssertTrue(reader.editor.isJumping)
            reader.undo()
            reader.waitForJump()
            XCTAssertEqual(reader.lines.first?.number, 1, isTyped ? "typed" : "a step of its own")
        }
    }

    func testTheFindBarDoesNotStopAJump() throws {
        let reader = try open(Self.harbours(20), animated: true)
        reader.click(15)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
        reader.editor.find.open()
        reader.waitForJump()
        assertHeight(of: reader.symbols[15], in: reader)
    }

    // MARK: - The end of the text

    /// The last heading stands as high as it can, with the room below it.
    private func openAtTheEnd(_ mode: EditorChromeMode = .technicalIDE, _ file: URL? = nil) throws -> Reader {
        let reader = try file.map { try open($0, mode) } ?? open(Self.harbours(20), mode)
        reader.click(reader.symbols.count - 1)
        reader.finishEvent()
        reader.turnWheel(by: 500)
        assertHeight(of: reader.symbols.last!, in: reader, "at the very end")
        return reader
    }

    func testTheFindBarLeavesTheEndOfTheTextAlone() throws {
        for file in try documents() + [manyLines()] {
            let reader = try openAtTheEnd(.technicalIDE, file)
            func screenHeight() -> CGFloat? {
                reader.height(of: reader.symbols.last!).map { $0 + reader.editor.scrollView.contentView.frame.minY }
            }
            let line = reader.lines.last!
            func lastLine() -> CGFloat {
                (reader.lines.last?.top ?? .infinity) + reader.editor.scrollView.contentView.frame.minY
            }
            let before = lastLine()
            for withReplace in [false, true, false] {
                reader.editor.find.open(showingReplace: withReplace)
                reader.finishEvent()
                // The Replace bar can cover a last section of one line.
                if reader.editor.scrollView.contentView.frame.minY < before + line.bottom - line.top {
                    XCTAssertEqual(reader.lines.last?.number, line.number)
                    XCTAssertEqual(lastLine(), before, accuracy: reader.pixel, "\(file.lastPathComponent), open")
                }
                reader.editor.find.close()
                reader.finishEvent()
                XCTAssertEqual(lastLine(), before, accuracy: reader.pixel, "\(file.lastPathComponent), closed")
                XCTAssertEqual(try XCTUnwrap(screenHeight()), 24, accuracy: 1)
            }
        }
    }

    func testEndStopsAtTheEndOfTheTextFirst() throws {
        for file in try documents() + [manyLines()] {
            let reader = try open(file)
            for start in [CGFloat(0), 0.5] {
                reader.scroll(to: start)
                reader.pressEnd()
                let space = try XCTUnwrap(reader.spaceBelowText, file.lastPathComponent)
                XCTAssertEqual(space, 24, accuracy: 1, file.lastPathComponent)
                reader.pressEnd()
                assertHeight(of: reader.symbols.last!, in: reader, "\(file.lastPathComponent), second press:")
                reader.pressHome()
                XCTAssertEqual(reader.page.minY, 0)
            }
        }
    }

    func testAnotherWindowHeightLeavesTheEndOfTheTextAlone() throws {
        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
            for file in try documents() + [manyLines()] {
                let reader = try openAtTheEnd(mode, file)
                for height in stride(from: CGFloat(820), through: 1_100, by: 40) {
                    reader.window.setContentSize(NSSize(width: 1_280, height: height))
                    reader.finishEvent()
                    assertHeight(of: reader.symbols.last!, in: reader, "\(file.lastPathComponent), \(height) high:")
                }
                reader.window.setContentSize(NSSize(width: 1_280, height: 800))
                reader.finishEvent()
                assertHeight(of: reader.symbols.last!, in: reader, "\(file.lastPathComponent), as before:")
            }
        }
    }

    /// macOS shows scroll bars for good when somebody connects a mouse, and the text gets narrower.
    func testPermanentScrollBarsLeaveThePageAlone() throws {
        for file in try documents() {
            for fromEnd in [0, 3] {
                let reader = try open(file)
                let index = reader.symbols.count - 1 - fromEnd
                reader.editor.scrollView.scrollerStyle = .overlay
                reader.finishEvent()
                reader.click(index)
                reader.finishEvent()
                assertHeight(of: reader.symbols[index], in: reader, file.lastPathComponent)
                let width = reader.page.width
                for style in [NSScroller.Style.legacy, .overlay] {
                    reader.editor.scrollView.scrollerStyle = style
                    reader.finishEvent()
                    XCTAssertEqual(reader.page.width < width, style == .legacy)
                    assertHeight(of: reader.symbols[index], in: reader, "\(file.lastPathComponent), style \(style.rawValue)")
                }
            }
        }
    }

    func testEditingAtTheEndLeavesThePageAlone() throws {
        for file in try documents().dropFirst() + [manyLines()] {
            let reader = try openAtTheEnd(.technicalIDE, file)
            let heading = reader.symbols.last!
            let top = try XCTUnwrap(reader.height(of: heading))
            reader.editor.setSelection(NSRange(location: reader.textView.galleyTextStorage.length, length: 0))
            func assertStill(_ moment: String) {
                reader.finishEvent()
                // In a long document the guessed heights above are not whole, so the page can be off by a pixel.
                XCTAssertEqual(reader.height(of: heading) ?? .infinity, top, accuracy: reader.pixel, "\(file.lastPathComponent) \(moment)")
            }
            for word in ["a", "\n", "\n", "word ", "\n", String(repeating: "long ", count: 60)] {
                reader.type(word)
                assertStill("after typing \(word)")
            }
            for press in 1...8 {
                reader.textView.deleteWordBackward(nil)
                assertStill("after deletion \(press)")
            }
            reader.type("\n## New\n\n")
            reader.controller.refreshMetadataImmediately()
            assertStill("after a new heading")
            XCTAssertEqual(reader.symbols.last?.title, "New")
            reader.turnWheel(by: 2_000)
            reader.turnWheel(by: 2_000)
            assertHeight(of: reader.symbols.last!, in: reader)
        }
    }

    func testThereIsNoMoreRoomThanTheLastHeadingNeeds() throws {
        let fits = try open("# One\n\nText\n\n## Two\n\nText\n")
        fits.click(1)
        fits.finishEvent()
        fits.turnWheel(by: 200)
        XCTAssertEqual(fits.page.minY, 0)
        XCTAssertEqual(fits.textView.frame.height, fits.pageHeight)

        let long = try open(Self.harbours(4) + String(repeating: "A line about the sea.\n\n", count: 60))
        long.scroll(to: 1)
        long.turnWheel(by: 2_000)
        XCTAssertEqual(try XCTUnwrap(long.spaceBelowText), 24, accuracy: 1)

        let plain = try open(String(repeating: "A line about the sea.\n\n", count: 90))
        plain.scroll(to: 1)
        plain.turnWheel(by: 2_000)
        XCTAssertEqual(try XCTUnwrap(plain.spaceBelowText), 24, accuracy: 1)
    }

    private static func repositoryFile(_ path: String) -> URL {
        releaseSpec.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(path)
    }

    /// On the way to the last heading of these, TextKit first guesses it too low.
    func testTheRoomIsNoLargerAfterAJumpFromFarAway() throws {
        for path in ["CHANGELOG.md", "docs/v1.2/SPEC.md"] {
            for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
                let reader = try open(Self.repositoryFile(path), mode)
                let heading = reader.symbols.last!
                reader.click(reader.symbols.count - 1)
                reader.finishEvent()
                assertHeight(of: heading, in: reader, "\(path), \(mode), after the click:")
                for _ in 1...60 {
                    reader.turnWheel(by: 40)
                }
                assertHeight(of: heading, in: reader, "\(path), \(mode), after the wheel:")
            }
        }
    }

    /// The text above the end has no layout yet, and AppKit goes by a guess.
    func testCommandDownShowsTheLastLineOfALongDocument() throws {
        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
            let reader = try open(longSpecification(), mode)
            for command in [#selector(NSTextView.moveToEndOfDocument), #selector(NSTextView.moveToEndOfDocumentAndModifySelection)] {
                reader.textView.moveToBeginningOfDocument(nil)
                reader.finishEvent()
                reader.textView.doCommand(by: command)
                reader.finishEvent()
                let last = try XCTUnwrap(reader.lines.last)
                XCTAssertEqual(last.number, reader.lineCount, "\(mode), \(command)")
                XCTAssertLessThanOrEqual(last.bottom, reader.pageHeight, "\(mode), \(command)")
            }
        }
    }

    /// The room stays there after a visit to the last heading, and AppKit counted it as text.
    func testCommandDownStopsAtTheEndOfTheTextWithRoomBelowIt() throws {
        for file in try [Self.repositoryFile("CHANGELOG.md"), manyLines()] {
            for command in [#selector(NSTextView.moveToEndOfDocument), #selector(NSTextView.moveToEndOfDocumentAndModifySelection)] {
                let reader = try openAtTheEnd(.technicalIDE, file)
                reader.textView.doCommand(by: command)
                reader.finishEvent()
                assertHeight(of: reader.symbols.last!, in: reader, "\(command), the end was on the page:")
                reader.textView.moveToBeginningOfDocument(nil)
                reader.finishEvent()
                reader.textView.doCommand(by: command)
                reader.finishEvent()
                let space = try XCTUnwrap(reader.spaceBelowText, "\(command)")
                XCTAssertEqual(space, 24, accuracy: 1, "\(file.lastPathComponent), \(command)")
            }
        }
    }

    func testALastHeadingThatTurnsIntoTextLeavesThePageAlone() throws {
        for text in try [Self.harbours(20), Self.harbours(60), String(contentsOf: manyLines(), encoding: .utf8)] {
            let reader = try openAtTheEnd(.technicalIDE, write(text, as: "\(UUID().uuidString).md"))
            let heading = reader.symbols.last!
            let place = "\(text.utf8.count) bytes"
            reader.editor.setSelection(NSRange(location: heading.contentUTF16Range.lowerBound.rawValue, length: 0))
            reader.textView.deleteBackward(nil)
            reader.finishEvent()
            reader.finishOutline()
            XCTAssertNotEqual(reader.symbols.last?.title, heading.title, place)
            // The line itself is up to 10 pt lower than a heading.
            XCTAssertEqual(reader.height(of: heading) ?? .infinity, 24, accuracy: 11, "\(place), no heading any more")
            reader.type("x")
            reader.finishOutline()
            XCTAssertEqual(reader.height(of: heading) ?? .infinity, 24, accuracy: 11, "\(place), after a letter")

            // The room goes once the line is off the page.
            let first = try XCTUnwrap(reader.height(of: heading))
            reader.turnWheel(by: -100)
            XCTAssertEqual(try XCTUnwrap(reader.height(of: heading), place), first + 100, accuracy: 1, place)
            reader.turnWheel(by: 500)
            XCTAssertEqual(reader.height(of: heading) ?? .infinity, 24, accuracy: 11, place)
            reader.turnWheel(by: -2_000)
            reader.turnWheel(by: 4_000)
            reader.turnWheel(by: 4_000)
            // The heading before has room of its own when its section is shorter than the page.
            let end = [reader.height(of: reader.symbols.last!), reader.spaceBelowText].compactMap { $0 }
            XCTAssertTrue(end.contains { abs($0 - 24) <= 1 }, "\(place), \(end)")
        }
    }

    /// Without the last section there is no text where the page stands.
    func testDeletingTheLastSectionShowsTheEndOfTheText() throws {
        for (count, above) in [(20, 0), (60, 0), (20, 40), (60, 40)] {
            let reader = try openAtTheEnd(.technicalIDE, write(Self.harbours(count), as: "\(count)-\(above).md"))
            let start = reader.symbols.last!.utf16Range.lowerBound.rawValue - above
            reader.editor.setSelection(NSRange(location: start, length: reader.textView.galleyTextStorage.length - start))
            reader.textView.deleteBackward(nil)
            reader.finishEvent()
            reader.finishOutline()
            let lines = reader.lines
            XCTAssertLessThanOrEqual(try XCTUnwrap(lines.first).top, 0, "\(count), the page is empty at its top")
            XCTAssertGreaterThan(lines.count, 10, "\(count)")
            XCTAssertGreaterThan(reader.page.maxY, reader.textView.heightWithoutRoom - 1, "\(count), the end is on the page")
        }
    }

    // MARK: - The marked row

    func testTheEndOfTheDocumentMarksTheSectionOfTheCaret() throws {
        for file in try [Self.repositoryFile("README.md"), Self.repositoryFile("docs/v1.2/SPEC.md"), longSpecification()] {
            for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
                let reader = try open(file, mode)
                reader.textView.moveToEndOfDocument(nil)
                reader.finishEvent()
                XCTAssertEqual(reader.lines.last?.number, reader.lineCount, "\(file.lastPathComponent), \(mode)")
                XCTAssertEqual(
                    reader.controller.activeSymbolIndex,
                    reader.symbols.count - 1,
                    "\(file.lastPathComponent), \(mode)"
                )
            }
        }
    }

    private func assertTheMarkedRowFollowsTheText(in file: URL, _ mode: EditorChromeMode) throws {
        let reader = try open(file, mode)
        let name = "\(file.lastPathComponent), \(mode)"
        let outline = reader.outline
        var seen: [Int] = []
        var wrong: [String] = []
        for event in 1...1_000 {
            let before = reader.page.minY
            reader.turnWheel(by: 300)
            let lines = reader.lines
            let first = try XCTUnwrap(lines.first)
            let onPage = Dictionary(uniqueKeysWithValues: lines.map { ($0.number, $0.top) })
            let expected = reader.symbols.lastIndex { symbol in
                let line = symbol.line.oneBased
                return line < first.number || onPage[line].map { $0 <= 48 } == true
            }
            let row = reader.controller.activeSymbolIndex
            if row != expected {
                wrong.append("event \(event) marked \(row ?? -1) instead of \(expected ?? -1)")
            }
            if let row, seen.last != row {
                seen.append(row)
                XCTAssertEqual(outline.selectedRow, row, name)
                XCTAssertTrue(outline.visibleRect.contains(outline.rect(ofRow: row)), "\(name), row \(row)")
            }
            if reader.page.minY <= before, event > 3 {
                break
            }
        }
        XCTAssertEqual(wrong, [], name)
        XCTAssertEqual(seen, seen.sorted(), name)
        XCTAssertEqual(seen.last, reader.symbols.count - 1, name)
    }

    func testTheMarkedRowFollowsTheTextFromTopToBottom() throws {
        for file in try documents() {
            try assertTheMarkedRowFollowsTheText(in: file, .technicalIDE)
        }
    }

    func testTheMarkedRowOfTheFloatingOutlineFollowsTheText() throws {
        for file in try documents().prefix(2) {
            try assertTheMarkedRowFollowsTheText(in: file, .monospaceWriter)
        }
    }

    func testTheMarkedRowFollowsManyLines() throws {
        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
            try assertTheMarkedRowFollowsTheText(in: manyLines(), mode)
        }
    }

    func testNoRowIsMarkedAboveTheFirstHeading() throws {
        let reader = try open(String(repeating: "Before\n\n", count: 40) + Self.harbours(4))
        reader.click(2)
        reader.finishEvent()
        reader.turnWheel(by: -100_000)
        XCTAssertEqual(reader.page.minY, 0, accuracy: 0.5)
        XCTAssertNil(reader.controller.activeSymbolIndex)
        XCTAssertEqual(reader.outline.selectedRow, -1)
    }

    func testTheLastThingThatMovedDecidesTheMarkedRow() throws {
        let reader = try open(Self.harbours(20))
        XCTAssertEqual(reader.controller.activeSymbolIndex, 0)
        for _ in 0..<12 {
            reader.pressPageDown()
        }
        let below = try XCTUnwrap(reader.controller.activeSymbolIndex)
        XCTAssertGreaterThan(below, 2)
        reader.pressEnd()
        XCTAssertEqual(reader.controller.activeSymbolIndex, reader.symbols.lastIndex { (reader.height(of: $0) ?? .infinity) <= 48 }
            ?? reader.symbols.lastIndex { $0.line.oneBased < reader.lines[0].number })
        reader.pressHome()
        XCTAssertEqual(reader.controller.activeSymbolIndex, 0)
        reader.editor.setSelection(NSRange(location: reader.symbols[0].contentUTF16Range.upperBound.rawValue, length: 0))
        reader.pressEnd()
        reader.type("x")
        XCTAssertEqual(reader.controller.activeSymbolIndex, 0, "typing goes back to the caret")
        reader.click(6)
        reader.finishEvent()
        reader.turnWheel(by: 4_000)
        XCTAssertNotEqual(reader.controller.activeSymbolIndex, 6)
        reader.click(6)
        XCTAssertEqual(reader.controller.activeSymbolIndex, 6, "the caret was there already")
    }

    func testEscapeInFindMarksTheSectionThatItWasOpenedOn() throws {
        let reader = try open(Self.harbours(20))
        reader.click(3)
        reader.finishEvent()
        reader.turnWheel(by: 4_000)
        reader.finishEvent()
        let marked = try XCTUnwrap(reader.controller.activeSymbolIndex)
        XCTAssertGreaterThan(marked, 3)
        let find = reader.editor.find
        for query in [reader.symbols[15].title, "nowhere in this text"] {
            find.open()
            find.bar.query = query
            find.findBarQueryDidChange(find.bar)
            let deadline = Date(timeIntervalSinceNow: 5)
            repeat {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
            } while !find.isUpToDate && Date() < deadline
            find.close()
            reader.finishEvent()
            XCTAssertEqual(reader.controller.activeSymbolIndex, marked, query)
        }
    }

    func testTypingLeavesTheOutlineWhereTheReaderScrolledIt() throws {
        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
            let reader = try open(Self.manyHeadings, mode)
            reader.editor.setSelection(NSRange(location: reader.symbols[1].contentUTF16Range.upperBound.rawValue, length: 0))
            reader.finishEvent()
            let list = try XCTUnwrap(reader.outline.enclosingScrollView)
            list.contentView.scroll(to: NSPoint(x: 0, y: 400))
            for character in ["a", "b", " "] {
                reader.type(character)
                XCTAssertEqual(list.contentView.bounds.minY, 400, "\(mode)")
            }
            XCTAssertTrue(reader.symbols[1].title.hasSuffix("ab"))
            reader.textView.moveToEndOfDocument(nil)
            reader.finishEvent()
            XCTAssertTrue(reader.outline.visibleRect.contains(reader.outline.rect(ofRow: reader.symbols.count - 1)))
        }
    }

    /// As with "Show scroll bars: Always", or with a mouse.
    func testThePermanentScrollBarCoversNoPartOfTheOutline() throws {
        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
            let reader = try open(Self.manyHeadings, mode)
            let list = try XCTUnwrap(reader.outline.enclosingScrollView)
            list.scrollerStyle = .legacy
            for width in [CGFloat(1_280), 1_000] {
                reader.window.setContentSize(NSSize(width: width, height: 800))
                (reader.outline.delegate as? NSView)?.needsLayout = true
                reader.finishEvent()
                XCTAssertLessThan(list.contentSize.width, list.frame.width, "the scroll bar takes no room, \(mode)")
                XCTAssertEqual(reader.outline.rect(ofRow: 0).width, list.contentSize.width, "\(mode), \(width) wide")
            }
        }
    }

    func testTheFloatingOutlineOpensAtTheMarkedRow() throws {
        let reader = try open(Self.manyHeadings, .monospaceWriter)
        reader.controller.setOutlineVisible(false)
        reader.editor.setSelection(NSRange(location: reader.symbols[45].contentUTF16Range.lowerBound.rawValue, length: 0))
        reader.finishEvent()
        reader.controller.setOutlineVisible(true)
        reader.finishEvent()
        XCTAssertEqual(reader.outline.selectedRow, 45)
        XCTAssertTrue(reader.outline.visibleRect.contains(reader.outline.rect(ofRow: 45)))
    }

    func testAnotherFileShowsItsOwnMarkedRow() throws {
        let reader = try open(Self.manyHeadings)
        let other = try write(Self.harbours(50), as: "other.md")
        let list = try XCTUnwrap(reader.outline.enclosingScrollView)
        list.contentView.scroll(to: NSPoint(x: 0, y: 900))
        try reader.controller.openStandaloneFile(at: other, chromeMode: .technicalIDE)
        reader.finishEvent()
        XCTAssertEqual(reader.outline.selectedRow, 0)
        XCTAssertTrue(reader.outline.visibleRect.contains(reader.outline.rect(ofRow: 0)))
    }

    // MARK: - A change that Undo brings back

    func testAChangeOnThePageIsShownWithoutMovingIt() throws {
        let reader = try open(Self.harbours(20))
        reader.scroll(to: 0.4)
        let lines = reader.lines
        let before = reader.page.minY
        for line in [lines[1], lines[lines.count / 2], lines[lines.count - 2]] {
            let start = try XCTUnwrap(DocumentLineIndex(oneBased: line.number))
            let range = try XCTUnwrap(reader.editor.documentState.engine.bridge.lineUTF16Range(for: start))
            reader.editor.jump(to: NSRange(location: range.lowerBound.rawValue, length: 0), placing: .onPage)
            XCTAssertEqual(reader.page.minY, before, "line \(line.number)")
        }
        let far = reader.symbols.last!.utf16Range.lowerBound.rawValue
        reader.editor.jump(to: NSRange(location: 0, length: far), placing: .onPage)
        XCTAssertEqual(reader.page.minY, before, "a change around the page")
        reader.editor.jump(to: NSRange(location: reader.symbols[2].utf16Range.lowerBound.rawValue, length: 0), placing: .onPage)
        reader.finishEvent()
        let landed = try XCTUnwrap(reader.height(of: reader.symbols[2]))
        XCTAssertEqual(landed, reader.pageHeight / 2, accuracy: 30)
    }
}
