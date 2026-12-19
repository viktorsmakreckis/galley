import AppKit
import Foundation
import XCTest
@testable import GalleyApp
@testable import GalleyCore

final class ChromeModelTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-chrome-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func testStartupTargetResolvesWorkspaceFileAndScratchModes() throws {
        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("notes.md")
        try "# Notes\n".write(to: file, atomically: true, encoding: .utf8)

        let dirTarget = StartupTarget.resolve(path: dir.path)
        XCTAssertEqual(dirTarget, .workspace(directoryURL: dir.standardizedFileURL, initialFileURL: nil))
        XCTAssertEqual(dirTarget.defaultChromeMode, .technicalIDE)

        let dirWithInitial = StartupTarget.resolve(path: dir.path, explicitInitialFile: "notes.md")
        XCTAssertEqual(
            dirWithInitial,
            .workspace(directoryURL: dir.standardizedFileURL, initialFileURL: file.standardizedFileURL)
        )
        XCTAssertEqual(dirWithInitial.defaultChromeMode, .technicalIDE)

        let fileTarget = StartupTarget.resolve(path: file.path)
        XCTAssertEqual(fileTarget, .standaloneFile(fileURL: file.standardizedFileURL))
        XCTAssertEqual(fileTarget.defaultChromeMode, .monospaceWriter)

        let scratchTarget = StartupTarget.resolve(path: nil)
        XCTAssertEqual(scratchTarget, .scratchDocument)
        XCTAssertEqual(scratchTarget.defaultChromeMode, .monospaceWriter)
    }

    func testSelectInitialFilePrefersTopLevelReadmeThenMarkdownThenFirstFile() throws {
        let dir = try makeTempDirectory()
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("docs"),
            withIntermediateDirectories: true
        )
        try "alpha\n".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "# Doc\n".write(to: dir.appendingPathComponent("docs/guide.md"), atomically: true, encoding: .utf8)
        try "# Readme\n".write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        let snapshotWithReadme = try WorktreeWalker.walk(rootURL: dir)
        let selectedReadme = StartupTarget.selectInitialFile(in: snapshotWithReadme)
        XCTAssertEqual(selectedReadme?.lastPathComponent, "README.md")

        try FileManager.default.removeItem(at: dir.appendingPathComponent("README.md"))
        let snapshotWithMarkdown = try WorktreeWalker.walk(rootURL: dir)
        let selectedMarkdown = StartupTarget.selectInitialFile(in: snapshotWithMarkdown)
        XCTAssertEqual(selectedMarkdown?.lastPathComponent, "guide.md")

        try FileManager.default.removeItem(at: dir.appendingPathComponent("docs/guide.md"))
        let snapshotFallback = try WorktreeWalker.walk(rootURL: dir)
        let selectedFallback = StartupTarget.selectInitialFile(in: snapshotFallback)
        XCTAssertEqual(selectedFallback?.lastPathComponent, "a.txt")
    }

    func testChromeLayoutStateVisibilityDerivationAndIndependentOutlineToggles() {
        var state = ChromeLayoutState(mode: .technicalIDE)
        XCTAssertEqual(
            state.visibility,
            ChromeVisibility(
                showsBreadcrumbBar: true,
                showsMinimalTitlebar: false,
                showsSidebar: true,
                showsSidebarOutline: true,
                showsLineNumberGutter: true,
                showsStatusStrip: true,
                showsFloatingOutlinePopover: false
            )
        )

        state.toggleOutline()
        XCTAssertFalse(state.visibility.showsSidebarOutline)
        XCTAssertFalse(state.visibility.showsFloatingOutlinePopover)

        state.toggleMode()
        XCTAssertEqual(state.mode, .monospaceWriter)
        XCTAssertEqual(
            state.visibility,
            ChromeVisibility(
                showsBreadcrumbBar: false,
                showsMinimalTitlebar: true,
                showsSidebar: false,
                showsSidebarOutline: false,
                showsLineNumberGutter: false,
                showsStatusStrip: false,
                showsFloatingOutlinePopover: false
            )
        )

        state.toggleOutline()
        XCTAssertTrue(state.visibility.showsFloatingOutlinePopover)

        state.toggleMode()
        XCTAssertEqual(state.mode, .technicalIDE)
        XCTAssertFalse(state.visibility.showsFloatingOutlinePopover)
        XCTAssertFalse(state.visibility.showsSidebarOutline)
    }

    func testCursorCoordinatesAcrossASCIIAndMultibyteLines() {
        let text = "# Title\nCafé 👩‍👩‍👧‍👦 end\nThird"
        let bridge = UTF8UTF16Bridge(text)

        XCTAssertEqual(CursorCoordinates.compute(utf16Offset: 0, bridge: bridge), CursorCoordinates(line: 1, column: 1))
        XCTAssertEqual(CursorCoordinates.compute(utf16Offset: 7, bridge: bridge), CursorCoordinates(line: 1, column: 8))
        XCTAssertEqual(CursorCoordinates.compute(utf16Offset: 8, bridge: bridge), CursorCoordinates(line: 2, column: 1))
        let line3Start = (text as NSString).range(of: "Third").location
        XCTAssertEqual(
            CursorCoordinates.compute(utf16Offset: line3Start + 2, bridge: bridge),
            CursorCoordinates(line: 3, column: 3)
        )
        XCTAssertEqual(
            CursorCoordinates.compute(utf16Offset: 9999, bridge: bridge),
            CursorCoordinates(line: 3, column: 6)
        )
    }

    func testWordCounterMatchesStringAndHandlesGapBoundary() {
        XCTAssertEqual(WordCounter.countWords(in: ""), 0)
        XCTAssertEqual(WordCounter.countWords(in: "   \n\t\r\n  "), 0)
        XCTAssertEqual(WordCounter.countWords(in: "Galley"), 1)
        XCTAssertEqual(WordCounter.countWords(in: "Galley keeps\tplain-text\r\nMarkdown  clean."), 5)

        var gapBuffer = UTF8GapBuffer("Hello world from Galley")
        let mid = UTF8ByteRange(location: UTF8ByteOffset(exact: 8)!, length: 0)!
        XCTAssertTrue(gapBuffer.replaceBytes(in: mid, withUTF8Of: "XYZ"))
        XCTAssertEqual(WordCounter.countWords(in: gapBuffer), 4)
        XCTAssertEqual(WordCounter.countWords(in: gapBuffer), WordCounter.countWords(in: gapBuffer.fullString()))
    }

    func testStatusStripModelFormattingAcrossEncodingsLineEndingsAndDirtyStates() throws {
        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("notes.md")

        let utf8BomCRLF = StatusStripModel.make(
            metadata: DocumentMetadata(encoding: .utf8, hasUTF8BOM: true, lineEndingProfile: .crlf),
            fileURL: file,
            cursor: CursorCoordinates(line: 14, column: 28),
            wordCount: 412,
            isDirty: false,
            hasConflict: false,
            workspaceName: "galley-workspace",
            gitBranch: "main"
        )
        XCTAssertEqual(utf8BomCRLF.encodingDisplay, "UTF-8 BOM")
        XCTAssertEqual(utf8BomCRLF.lineEndingDisplay, "CRLF")
        XCTAssertEqual(utf8BomCRLF.syntaxModeDisplay, "Markdown")
        XCTAssertEqual(utf8BomCRLF.formattedCursor, "Ln 14, Col 28")
        XCTAssertEqual(utf8BomCRLF.formattedWordCount, "412 words")
        XCTAssertEqual(utf8BomCRLF.formattedDirtyIndicator, "")
        XCTAssertEqual(utf8BomCRLF.formattedRightSummary, "UTF-8 BOM · CRLF · Markdown · Ln 14, Col 28 · 412 words")
        XCTAssertEqual(utf8BomCRLF.formattedLeftSummary, "main · galley-workspace")

        let mixedDirty = StatusStripModel.make(
            metadata: DocumentMetadata(
                encoding: .utf16LittleEndian,
                hasUTF8BOM: false,
                lineEndingProfile: .mixed([.lf, .crlf])
            ),
            fileURL: file,
            cursor: CursorCoordinates(line: 1, column: 1),
            wordCount: 1,
            isDirty: true,
            hasConflict: false,
            workspaceName: nil,
            gitBranch: nil
        )
        XCTAssertEqual(mixedDirty.encodingDisplay, "UTF-16 LE")
        XCTAssertEqual(mixedDirty.lineEndingDisplay, "Mixed")
        XCTAssertEqual(mixedDirty.formattedWordCount, "1 word")
        XCTAssertEqual(mixedDirty.formattedDirtyIndicator, "Modified")
        XCTAssertEqual(mixedDirty.formattedLeftSummary, "Modified · notes.md")

        let latin1CRConflict = StatusStripModel.make(
            metadata: DocumentMetadata(encoding: .isoLatin1, hasUTF8BOM: false, lineEndingProfile: .cr),
            fileURL: dir.appendingPathComponent("code.swift"),
            cursor: CursorCoordinates(line: 5, column: 2),
            wordCount: 0,
            isDirty: true,
            hasConflict: true,
            workspaceName: "galley",
            gitBranch: "feat/chrome"
        )
        XCTAssertEqual(latin1CRConflict.encodingDisplay, "ISO Latin 1")
        XCTAssertEqual(latin1CRConflict.lineEndingDisplay, "CR")
        XCTAssertEqual(latin1CRConflict.syntaxModeDisplay, "Swift")
        XCTAssertEqual(latin1CRConflict.formattedDirtyIndicator, "Conflict")
        XCTAssertEqual(latin1CRConflict.formattedLeftSummary, "Conflict · feat/chrome · galley")
    }

    func testStatusStripReadsGitBranchFromDirectoryAndWorktreePointer() throws {
        let repo = try makeTempDirectory()
        let dotGit = repo.appendingPathComponent(".git", isDirectory: true)
        try FileManager.default.createDirectory(at: dotGit, withIntermediateDirectories: true)
        try "ref: refs/heads/main\n".write(
            to: dotGit.appendingPathComponent("HEAD"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertEqual(StatusStripModel.readGitBranch(workspaceRootURL: repo), "main")

        let worktree = try makeTempDirectory()
        let realGitDir = try makeTempDirectory()
        try "ref: refs/heads/pr-12-chrome-modes\n".write(
            to: realGitDir.appendingPathComponent("HEAD"),
            atomically: true,
            encoding: .utf8
        )
        try "gitdir: \(realGitDir.path)\n".write(
            to: worktree.appendingPathComponent(".git"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertEqual(StatusStripModel.readGitBranch(workspaceRootURL: worktree), "pr-12-chrome-modes")

        try "cb0d3fe38aeaf59bc85161f819132b3b2591b092\n".write(
            to: realGitDir.appendingPathComponent("HEAD"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertEqual(StatusStripModel.readGitBranch(workspaceRootURL: worktree), "cb0d3fe")
    }

    func testBreadcrumbModelAndOutlinePopoverBinarySearch() throws {
        let workspace = try makeTempDirectory()
        let nestedDir = workspace.appendingPathComponent("docs/architecture", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let file = nestedDir.appendingPathComponent("showcase_sample.md")
        try "# Heading\n".write(to: file, atomically: true, encoding: .utf8)

        let crumb = BreadcrumbModel.make(
            workspaceRootURL: workspace,
            activeFileURL: file,
            isDirty: true,
            chromeMode: .technicalIDE
        )
        XCTAssertEqual(crumb.segments, [workspace.lastPathComponent, "docs", "architecture", "showcase_sample.md"])
        XCTAssertEqual(crumb.fileName, "showcase_sample.md")
        XCTAssertEqual(crumb.windowTitle, "showcase_sample.md — Edited")

        let md = "Preamble\n\n# First\n\nBody\n\n## Second\n\n### Third\n"
        let engine = DualGrammarEngine(md, stabilize: true)
        let symbols = DocumentSymbolExtractor.extract(from: engine)
        XCTAssertEqual(symbols.count, 3)

        XCTAssertNil(OutlinePopoverModel.activeIndex(forLine: 0, in: symbols))
        XCTAssertNil(OutlinePopoverModel.activeIndex(forLine: 1, in: symbols))
        XCTAssertEqual(OutlinePopoverModel.activeIndex(forLine: 2, in: symbols), 0)
        XCTAssertEqual(OutlinePopoverModel.activeIndex(forLine: 5, in: symbols), 0)
        XCTAssertEqual(OutlinePopoverModel.activeIndex(forLine: 6, in: symbols), 1)
        XCTAssertEqual(OutlinePopoverModel.activeIndex(forLine: 8, in: symbols), 2)
        XCTAssertEqual(OutlinePopoverModel.activeIndex(forLine: 50, in: symbols), 2)

        let popover = OutlinePopoverModel(
            symbols: symbols,
            activeSymbolIndex: 1,
            lineCount: 21,
            lineEndingDisplay: "LF"
        )
        XCTAssertEqual(popover.footerText, "3 headings · 21 lines · LF")
    }
}
