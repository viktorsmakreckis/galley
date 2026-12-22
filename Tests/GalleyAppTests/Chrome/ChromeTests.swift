import AppKit
import Foundation
import QuartzCore
import XCTest
@testable import GalleyApp
@testable import GalleyCore

final class ChromeModelTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-chrome-model-tests-\(UUID().uuidString)", isDirectory: true)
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

    func testWorktreeSidebarFilterExcludesBinariesAndKeepsEditableTextFiles() {
        XCTAssertTrue(WorktreeSidebarFilter.isDisplayableFile(name: "README.md"))
        XCTAssertTrue(WorktreeSidebarFilter.isDisplayableFile(name: ".gitignore"))
        XCTAssertTrue(WorktreeSidebarFilter.isDisplayableFile(name: "notes.txt"))
        XCTAssertTrue(WorktreeSidebarFilter.isDisplayableFile(name: "Package.swift"))
        XCTAssertTrue(WorktreeSidebarFilter.isDisplayableFile(name: "Info.plist"))
        XCTAssertTrue(WorktreeSidebarFilter.isDisplayableFile(name: "Makefile"))

        XCTAssertFalse(WorktreeSidebarFilter.isDisplayableFile(name: "AppIcon.icns"))
        XCTAssertFalse(WorktreeSidebarFilter.isDisplayableFile(name: "ui_chrome_ide.png"))
        XCTAssertFalse(WorktreeSidebarFilter.isDisplayableFile(name: "archive.zip"))
        XCTAssertFalse(WorktreeSidebarFilter.isDisplayableFile(name: ".DS_Store"))
        XCTAssertFalse(WorktreeSidebarFilter.isDisplayableFile(name: "font.woff2"))
    }

    func testLaunchConfigurationParsesChromeFlags() {
        let config = LaunchConfiguration.parse(arguments: [
            "GalleyApp",
            "--open", "/tmp/workspace",
            "--open-file", "docs/readme.md",
            "--show-outline",
            "--chrome-live-probe",
            "--mode", "ide"
        ])
        XCTAssertEqual(config.openFilePath, "/tmp/workspace")
        XCTAssertEqual(config.initialFilePath, "docs/readme.md")
        XCTAssertTrue(config.showOutline)
        XCTAssertTrue(config.chromeLiveProbe)
        XCTAssertEqual(config.chromeMode, .technicalIDE)
    }

    func testLaunchConfigurationParsesAppearanceFlags() {
        let lightConfig = LaunchConfiguration.parse(arguments: [
            "GalleyApp",
            "--appearance", "light",
            "--appearance-live-probe",
            "--appearance-screenshots", "/tmp/galley-shots"
        ])
        XCTAssertEqual(lightConfig.appearancePreference, .light)
        XCTAssertTrue(lightConfig.appearanceLiveProbe)
        XCTAssertEqual(lightConfig.appearanceScreenshotsDir, "/tmp/galley-shots")

        let darkConfig = LaunchConfiguration.parse(arguments: ["GalleyApp", "--appearance", "DARK"])
        XCTAssertEqual(darkConfig.appearancePreference, .dark)

        let systemConfig = LaunchConfiguration.parse(arguments: ["GalleyApp", "--appearance", "system"])
        XCTAssertEqual(systemConfig.appearancePreference, .system)

        let invalidConfig = LaunchConfiguration.parse(arguments: ["GalleyApp", "--appearance", "sepia"])
        XCTAssertNil(invalidConfig.appearancePreference)
    }
}

@MainActor
final class ChromeTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-chrome-ui-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeWindowController(
        initialMode: EditorChromeMode = .monospaceWriter
    ) -> MainWindowController {
        _ = NSApplication.shared
        let controller = MainWindowController(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            initialMode: initialMode,
            autoWatchFiles: false
        )
        controller.window?.orderBack(nil)
        addTeardownBlock {
            Task { @MainActor in
                controller.stopWatching()
                controller.window?.orderOut(nil)
                controller.close()
            }
        }
        return controller
    }

    private func makeLongMarkdownDocument(lineCount: Int = 420) -> String {
        var lines: [String] = []
        lines.reserveCapacity(lineCount)
        lines.append("# Galley Overview")
        lines.append("")
        for index in 3...lineCount {
            if index % 40 == 0 {
                lines.append("## Section \(index / 40)")
            } else if index % 20 == 0 {
                lines.append("### Subsection \(index)")
            } else if index % 10 == 0 {
                lines.append("> Blockquote note on line \(index) with *italic* text.")
            } else if index % 5 == 0 {
                lines.append("")
            } else {
                lines.append("Paragraph line \(index) with **bold text**, `inline_code`, and [link](https://example.com/\(index)).")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    func testStartupModeSelectionForFolderVsStandaloneFile() throws {
        let workspaceDir = try makeTempDirectory()
        let readmeURL = workspaceDir.appendingPathComponent("README.md")
        try "# Workspace Readme\n\nBody paragraph.\n".write(to: readmeURL, atomically: true, encoding: .utf8)

        let controller = makeWindowController(initialMode: .monospaceWriter)
        let folderTarget = StartupTarget.resolve(path: workspaceDir.path)
        try controller.openStartupTarget(folderTarget)
        controller.window?.layoutIfNeeded()

        XCTAssertEqual(controller.layoutState.mode, .technicalIDE)
        XCTAssertEqual(controller.editorController.documentState.chromeMode, .technicalIDE)
        XCTAssertFalse(controller.chromeRootView.sidebarContainerView.isHidden)
        XCTAssertFalse(controller.statusStripView.isHidden)
        XCTAssertFalse(controller.lineNumberGutterView.isHidden)
        XCTAssertTrue(controller.floatingOutlinePopoverView.isHidden)
        XCTAssertEqual(controller.breadcrumbBar.modeBadgeTitle, "Technical IDE")
        XCTAssertEqual(controller.activeFileURL?.lastPathComponent, "README.md")

        let fileTarget = StartupTarget.resolve(path: readmeURL.path)
        try controller.openStartupTarget(fileTarget)
        controller.window?.layoutIfNeeded()

        XCTAssertEqual(controller.layoutState.mode, .monospaceWriter)
        XCTAssertEqual(controller.editorController.documentState.chromeMode, .monospaceWriter)
        XCTAssertTrue(controller.chromeRootView.sidebarContainerView.isHidden)
        XCTAssertTrue(controller.statusStripView.isHidden)
        XCTAssertTrue(controller.lineNumberGutterView.isHidden)
        XCTAssertTrue(controller.floatingOutlinePopoverView.isHidden)
        XCTAssertEqual(controller.breadcrumbBar.modeBadgeTitle, "Monospace Writer")
        XCTAssertLessThanOrEqual(
            controller.editorController.scrollView.frame.width,
            EditorStageView.monospaceColumnMaxWidth + 0.5
        )
    }

    func testStatusStripDisplaysEncodingsLineEndingsCursorWordCountAndDirtyState() throws {
        let dir = try makeTempDirectory()
        let controller = makeWindowController(initialMode: .technicalIDE)

        let bomCRLFData = Data([0xEF, 0xBB, 0xBF]) + Data("# Title\r\nOne two three\r\n".utf8)
        let crlfFile = dir.appendingPathComponent("crlf_bom.md")
        try bomCRLFData.write(to: crlfFile)

        try controller.openStandaloneFile(at: crlfFile, chromeMode: .technicalIDE)
        XCTAssertEqual(controller.statusStripView.model.encodingDisplay, "UTF-8 BOM")
        XCTAssertEqual(controller.statusStripView.model.lineEndingDisplay, "CRLF")
        XCTAssertEqual(controller.statusStripView.model.syntaxModeDisplay, "Markdown")
        XCTAssertEqual(controller.statusStripView.model.wordCount, 5)
        XCTAssertEqual(controller.statusStripView.model.formattedCursor, "Ln 1, Col 1")
        XCTAssertEqual(controller.statusStripView.model.formattedDirtyIndicator, "")

        let line2Loc = (controller.editorController.textView.galleyTextStorage.string as NSString)
            .range(of: "two").location
        controller.editorController.setSelection(NSRange(location: line2Loc, length: 0))
        XCTAssertEqual(controller.statusStripView.model.cursor, CursorCoordinates(line: 2, column: 5))
        XCTAssertEqual(controller.statusStripView.model.formattedCursor, "Ln 2, Col 5")

        controller.editorController.textView.insertText(
            "four ",
            replacementRange: NSRange(location: line2Loc, length: 0)
        )
        XCTAssertTrue(controller.isDocumentDirty)
        XCTAssertEqual(controller.statusStripView.model.wordCount, 6)
        XCTAssertEqual(controller.statusStripView.model.formattedDirtyIndicator, "Modified")
        XCTAssertTrue(controller.breadcrumbBar.isDirtyIndicatorVisible)
        XCTAssertEqual(controller.window?.isDocumentEdited, true)

        controller.editorController.undoManager(for: controller.editorController.textView)?.undo()
        XCTAssertFalse(controller.isDocumentDirty)
        XCTAssertEqual(controller.statusStripView.model.wordCount, 5)
        XCTAssertEqual(controller.statusStripView.model.formattedDirtyIndicator, "")
        XCTAssertFalse(controller.breadcrumbBar.isDirtyIndicatorVisible)

        let mixedFile = dir.appendingPathComponent("mixed.md")
        try Data("line1\nline2\r\nline3\n".utf8).write(to: mixedFile)
        try controller.openStandaloneFile(at: mixedFile, chromeMode: .technicalIDE)
        XCTAssertEqual(controller.statusStripView.model.encodingDisplay, "UTF-8")
        XCTAssertEqual(controller.statusStripView.model.lineEndingDisplay, "Mixed")
    }

    func testTitlebarDirtyIndicatorShowsInBothChromeModes() throws {
        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("draft.md")
        try "# Draft\n\nInitial prose.\n".write(to: file, atomically: true, encoding: .utf8)

        let controller = makeWindowController(initialMode: .technicalIDE)
        try controller.openStandaloneFile(at: file, chromeMode: .technicalIDE)
        XCTAssertFalse(controller.breadcrumbBar.isDirtyIndicatorVisible)
        XCTAssertEqual(controller.window?.isDocumentEdited, false)

        controller.editorController.textView.insertText("Edited ", replacementRange: NSRange(location: 9, length: 0))
        XCTAssertTrue(controller.breadcrumbBar.isDirtyIndicatorVisible)
        XCTAssertEqual(controller.window?.isDocumentEdited, true)
        XCTAssertEqual(controller.window?.title, "draft.md — Edited")

        controller.toggleViewMode(nil)
        XCTAssertEqual(controller.layoutState.mode, .monospaceWriter)
        XCTAssertTrue(controller.breadcrumbBar.isDirtyIndicatorVisible)
        XCTAssertEqual(controller.breadcrumbBar.monoTitleDisplayText, "draft.md")
        XCTAssertEqual(controller.window?.isDocumentEdited, true)
        XCTAssertEqual(controller.window?.title, "draft.md — Edited")

        controller.toggleViewMode(nil)
        XCTAssertEqual(controller.layoutState.mode, .technicalIDE)
        XCTAssertTrue(controller.breadcrumbBar.isDirtyIndicatorVisible)
        XCTAssertEqual(controller.window?.isDocumentEdited, true)
    }

    func testSidebarRespectsGitIgnoreAndOpensSelectedFiles() throws {
        let workspace = try makeTempDirectory()
        try "ignored.md\nbuild/\n".write(
            to: workspace.appendingPathComponent(".gitignore"),
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("docs"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("build"),
            withIntermediateDirectories: true
        )
        try "# Root Readme\n".write(
            to: workspace.appendingPathComponent("README.md"),
            atomically: true,
            encoding: .utf8
        )
        try "# Architecture Guide\n\n## Layout\n".write(
            to: workspace.appendingPathComponent("docs/guide.md"),
            atomically: true,
            encoding: .utf8
        )
        try "# Ignored\n".write(
            to: workspace.appendingPathComponent("ignored.md"),
            atomically: true,
            encoding: .utf8
        )
        try "# Build Artifact\n".write(
            to: workspace.appendingPathComponent("build/out.md"),
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("Resources"),
            withIntermediateDirectories: true
        )
        try Data([0x00, 0x01, 0x02]).write(to: workspace.appendingPathComponent("Resources/AppIcon.icns"))
        try "<plist/>\n".write(
            to: workspace.appendingPathComponent("Resources/Info.plist"),
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("docs/evidence"),
            withIntermediateDirectories: true
        )
        try Data([0x89, 0x50, 0x4E, 0x47]).write(
            to: workspace.appendingPathComponent("docs/evidence/preview.png")
        )

        let controller = makeWindowController(initialMode: .monospaceWriter)
        try controller.openWorkspace(at: workspace)
        controller.window?.layoutIfNeeded()

        XCTAssertEqual(controller.layoutState.mode, .technicalIDE)
        XCTAssertEqual(controller.activeRelativePath, "README.md")
        XCTAssertTrue(controller.worktreeSidebarView.containsDisplayedRelativePath("README.md"))
        XCTAssertTrue(controller.worktreeSidebarView.containsDisplayedRelativePath("docs/guide.md"))
        XCTAssertTrue(controller.worktreeSidebarView.containsDisplayedRelativePath("Resources/Info.plist"))
        XCTAssertFalse(controller.worktreeSidebarView.containsDisplayedRelativePath("Resources/AppIcon.icns"))
        XCTAssertFalse(controller.worktreeSidebarView.containsDisplayedRelativePath("docs/evidence/preview.png"))
        XCTAssertFalse(controller.worktreeSidebarView.containsDisplayedRelativePath("docs/evidence"))
        XCTAssertFalse(controller.worktreeSidebarView.containsDisplayedRelativePath("ignored.md"))
        XCTAssertFalse(controller.worktreeSidebarView.containsDisplayedRelativePath("build/out.md"))

        XCTAssertTrue(controller.worktreeSidebarView.activateItem(atRelativePath: "docs/guide.md"))
        XCTAssertEqual(controller.activeRelativePath, "docs/guide.md")
        XCTAssertEqual(
            controller.breadcrumbBar.model.segments,
            [workspace.lastPathComponent, "docs", "guide.md"]
        )
        XCTAssertEqual(controller.symbols.map(\.title), ["Architecture Guide", "Layout"])
    }

    func testOutlineHeadingJumpAndToggleInBothModes() throws {
        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("outline.md")
        let content = makeLongMarkdownDocument(lineCount: 160)
        try content.write(to: file, atomically: true, encoding: .utf8)

        let controller = makeWindowController(initialMode: .technicalIDE)
        try controller.openStandaloneFile(at: file, chromeMode: .technicalIDE)
        controller.window?.layoutIfNeeded()

        XCTAssertGreaterThanOrEqual(controller.symbols.count, 5)
        XCTAssertFalse(controller.documentSymbolsView.isHidden)
        XCTAssertTrue(controller.floatingOutlinePopoverView.isHidden)

        controller.toggleOutline(nil)
        XCTAssertTrue(controller.documentSymbolsView.isHidden)
        XCTAssertFalse(controller.worktreeSidebarView.isHidden)
        controller.toggleOutline(nil)
        XCTAssertFalse(controller.documentSymbolsView.isHidden)

        let fourthSymbol = controller.symbols[3]
        XCTAssertTrue(controller.documentSymbolsView.activateSymbol(at: 3))
        XCTAssertEqual(controller.cursorCoordinates.line, fourthSymbol.line.oneBased)
        XCTAssertEqual(controller.activeSymbolIndex, 3)
        XCTAssertTrue(controller.window?.firstResponder === controller.editorController.textView)

        controller.toggleViewMode(nil)
        XCTAssertEqual(controller.layoutState.mode, .monospaceWriter)
        XCTAssertTrue(controller.floatingOutlinePopoverView.isHidden)

        controller.toggleOutline(nil)
        XCTAssertFalse(controller.floatingOutlinePopoverView.isHidden)
        XCTAssertEqual(controller.floatingOutlinePopoverView.material, .hudWindow)
        XCTAssertEqual(controller.floatingOutlinePopoverView.blendingMode, .withinWindow)
        XCTAssertTrue(controller.floatingOutlinePopoverView.footerDisplayText.contains("headings"))
        XCTAssertTrue(controller.floatingOutlinePopoverView.footerDisplayText.contains("160 lines"))
        XCTAssertTrue(controller.floatingOutlinePopoverView.footerDisplayText.contains("LF"))
        XCTAssertEqual(controller.floatingOutlinePopoverView.subviews.first?.isFlipped, true)

        let lastIndex = controller.symbols.count - 1
        let lastSymbol = controller.symbols[lastIndex]
        XCTAssertTrue(controller.floatingOutlinePopoverView.activateSymbol(at: lastIndex))
        XCTAssertEqual(controller.cursorCoordinates.line, lastSymbol.line.oneBased)
        XCTAssertEqual(controller.activeSymbolIndex, lastIndex)
        XCTAssertTrue(controller.window?.firstResponder === controller.editorController.textView)

        controller.floatingOutlinePopoverView.cancelOperation(nil)
        XCTAssertTrue(controller.floatingOutlinePopoverView.isHidden)
    }

    func testTwentyModeTogglesPreserveExactScrollSelectionDirtyUndoAndTextKit2Invariants() throws {
        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("long_doc.md")
        let original = makeLongMarkdownDocument(lineCount: 420)
        try original.write(to: file, atomically: true, encoding: .utf8)

        let controller = makeWindowController(initialMode: .technicalIDE)
        try controller.openStandaloneFile(at: file, chromeMode: .technicalIDE)
        guard let window = controller.window else {
            XCTFail("Missing window")
            return
        }
        window.makeFirstResponder(controller.editorController.textView)
        window.layoutIfNeeded()
        controller.editorController.layoutVisibleViewport()
        window.displayIfNeeded()

        let editor = controller.editorController
        let textView = editor.textView
        let clipView = editor.scrollView.contentView
        let initialScrollView = editor.scrollView
        let initialSuperview = initialScrollView.superview
        XCTAssertNotNil(initialSuperview)

        let line200 = try XCTUnwrap(DocumentLineIndex(oneBased: 200))
        let line200Range = try XCTUnwrap(editor.documentState.engine.bridge.lineUTF16Range(for: line200))
        let editLoc = line200Range.lowerBound.rawValue + 10
        editor.setSelection(NSRange(location: editLoc, length: 0))
        textView.scrollRangeToVisible(NSRange(location: editLoc, length: 0))
        window.layoutIfNeeded()
        editor.layoutVisibleViewport()
        window.displayIfNeeded()

        textView.insertText("UNSAVED_TOKEN ", replacementRange: NSRange(location: editLoc, length: 0))
        window.layoutIfNeeded()
        editor.layoutVisibleViewport()
        window.displayIfNeeded()

        let expectedScrollY = clipView.bounds.origin.y
        let expectedSelection = textView.selectedRange()
        XCTAssertGreaterThan(expectedScrollY, 500.0)
        XCTAssertTrue(controller.isDocumentDirty)

        for step in 1...20 {
            let expectedMode: EditorChromeMode = (step % 2 == 1) ? .monospaceWriter : .technicalIDE
            controller.toggleViewMode(nil)
            window.layoutIfNeeded()
            window.displayIfNeeded()

            XCTAssertEqual(controller.layoutState.mode, expectedMode, "Step \(step) mode mismatch")
            XCTAssertTrue(editor.scrollView === initialScrollView, "Step \(step) replaced scrollView")
            XCTAssertTrue(editor.scrollView.superview === initialSuperview, "Step \(step) detached scrollView")
            XCTAssertEqual(
                clipView.bounds.origin.y,
                expectedScrollY,
                accuracy: 0.001,
                "Step \(step) drifted scrollY"
            )
            XCTAssertEqual(textView.selectedRange(), expectedSelection, "Step \(step) altered selection")
            XCTAssertTrue(controller.isDocumentDirty, "Step \(step) lost dirty state")
            XCTAssertTrue(controller.breadcrumbBar.isDirtyIndicatorVisible, "Step \(step) hid titlebar dirty dot")
            XCTAssertTrue(window.isDocumentEdited, "Step \(step) cleared window.isDocumentEdited")
            XCTAssertTrue(window.firstResponder === textView, "Step \(step) lost editor focus")
        }

        let diagnostics = editor.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(diagnostics.unsupportedAttributeAddedCount, 0)
        XCTAssertTrue(textView.hasEmptyRenderingAttributes())

        let undoManager = try XCTUnwrap(editor.undoManager(for: textView))
        XCTAssertTrue(undoManager.canUndo)
        undoManager.undo()
        XCTAssertEqual(textView.galleyTextStorage.string, original)
        XCTAssertFalse(controller.isDocumentDirty)
        XCTAssertFalse(controller.breadcrumbBar.isDirtyIndicatorVisible)
    }

    func testLineNumberGutterStaysBelowConflictBannerAndIsNonInteractive() throws {
        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("conflict_gutter.md")
        try "# Heading\n\nLine three\n\n#### Deep heading\n".write(to: file, atomically: true, encoding: .utf8)

        let controller = makeWindowController(initialMode: .technicalIDE)
        try controller.openStandaloneFile(at: file, chromeMode: .technicalIDE)
        controller.window?.layoutIfNeeded()
        controller.editorController.layoutVisibleViewport()
        controller.window?.displayIfNeeded()

        XCTAssertNil(controller.lineNumberGutterView.hitTest(NSPoint(x: 20, y: 20)))
        XCTAssertEqual(controller.lineNumberGutterView.frame.minY, 0, accuracy: 0.5)

        controller.editorController.textView.insertText("Edit ", replacementRange: NSRange(location: 11, length: 0))
        controller.editorController.handleWatcherEvent(
            .documentReloaded(
                url: file,
                outcome: .conflictDetected(
                    diskInode: 9999,
                    diskSHA256: Data([0xAA]),
                    diskText: "# External\n"
                ),
                state: .conflict(
                    baseInode: 1,
                    diskInode: 9999,
                    diskSHA256: Data([0xAA])
                )
            )
        )
        controller.window?.layoutIfNeeded()

        let bannerHeight = controller.editorController.conflictBannerView.frame.height
        XCTAssertGreaterThan(bannerHeight, 20)
        XCTAssertGreaterThanOrEqual(
            controller.lineNumberGutterView.frame.minY,
            bannerHeight - 0.5
        )
        XCTAssertEqual(controller.statusStripView.model.formattedDirtyIndicator, "Conflict")

        controller.editorController.keepMyEdits()
        controller.window?.layoutIfNeeded()
        XCTAssertEqual(controller.lineNumberGutterView.frame.minY, 0, accuracy: 0.5)
    }

    func testUserInterfaceValidationMatchesWindowControllerCommands() throws {
        let controller = makeWindowController(initialMode: .technicalIDE)
        controller.openScratchDocument(text: "# Scratch\n")

        let toggleModeItem = NSMenuItem(
            title: "Toggle View Mode",
            action: #selector(MainWindowController.toggleViewMode(_:)),
            keyEquivalent: "M"
        )
        let toggleOutlineItem = NSMenuItem(
            title: "Toggle Outline",
            action: #selector(MainWindowController.toggleOutline(_:)),
            keyEquivalent: "\\"
        )
        let saveItem = NSMenuItem(
            title: "Save",
            action: #selector(MainWindowController.saveDocument(_:)),
            keyEquivalent: "s"
        )

        XCTAssertTrue(controller.validateUserInterfaceItem(toggleModeItem))
        XCTAssertTrue(controller.validateUserInterfaceItem(toggleOutlineItem))
        XCTAssertTrue(controller.validateUserInterfaceItem(saveItem))
        let textView = controller.editorController.textView
        textView.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(controller.validateUserInterfaceItem(saveItem))
        textView.insertText("か", replacementRange: NSRange(location: NSNotFound, length: 0))

        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("backed.md")
        try "# Backed\n".write(to: file, atomically: true, encoding: .utf8)
        try controller.openStandaloneFile(at: file, chromeMode: .technicalIDE)
        XCTAssertTrue(controller.validateUserInterfaceItem(saveItem))
    }

    func testTrafficLightsAlignVerticallyWithTitlebarInBothModes() throws {
        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("PLAN.md")
        try "# Plan\n\nBody.\n".write(to: file, atomically: true, encoding: .utf8)

        let controller = makeWindowController(initialMode: .technicalIDE)
        try controller.openWorkspace(at: dir)
        let window = try XCTUnwrap(controller.window)
        window.layoutIfNeeded()

        let ideClose = try XCTUnwrap(window.standardWindowButton(.closeButton))
        let ideCloseInBar = controller.breadcrumbBar.convert(ideClose.bounds, from: ideClose)
        XCTAssertEqual(
            controller.breadcrumbBar.activeTitleFrame.midY,
            ideCloseInBar.midY,
            accuracy: 1.0
        )
        XCTAssertEqual(
            controller.breadcrumbBar.modeBadgeButton.frame.midY,
            ideCloseInBar.midY,
            accuracy: 1.0
        )

        controller.toggleViewMode(nil)
        window.layoutIfNeeded()

        let monoClose = try XCTUnwrap(window.standardWindowButton(.closeButton))
        let monoCloseInBar = controller.breadcrumbBar.convert(monoClose.bounds, from: monoClose)
        XCTAssertEqual(
            controller.breadcrumbBar.activeTitleFrame.midY,
            monoCloseInBar.midY,
            accuracy: 1.0
        )
        XCTAssertEqual(
            controller.breadcrumbBar.modeBadgeButton.frame.midY,
            monoCloseInBar.midY,
            accuracy: 1.0
        )
    }

    private func collectViewHierarchyStrings(in root: NSView) -> [String] {
        var strings: [String] = []
        func visit(_ view: NSView) {
            if let textField = view as? NSTextField {
                if !textField.stringValue.isEmpty {
                    strings.append(textField.stringValue)
                }
                if !textField.attributedStringValue.string.isEmpty {
                    strings.append(textField.attributedStringValue.string)
                }
            }
            if let button = view as? NSButton, !button.title.isEmpty {
                strings.append(button.title)
            }
            if let label = view.accessibilityLabel(), !label.isEmpty {
                strings.append(label)
            }
            if let title = view.accessibilityTitle(), !title.isEmpty {
                strings.append(title)
            }
            if let value = view.accessibilityValue() as? String, !value.isEmpty {
                strings.append(value)
            }
            for child in view.subviews {
                visit(child)
            }
        }
        visit(root)
        return strings
    }

    func testFloatingOutlineHeightCapAndOverlapBehaviorAcrossWindowSizes() throws {
        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("many_headings.md")
        let content = makeLongMarkdownDocument(lineCount: 600)
        try content.write(to: file, atomically: true, encoding: .utf8)

        let controller = makeWindowController(initialMode: .monospaceWriter)
        try controller.openStandaloneFile(at: file, chromeMode: .monospaceWriter)
        let window = try XCTUnwrap(controller.window)
        // Re-apply the wide width after orderBack(nil): headless CI runners use a
        // 1024x768 virtual display where orderBack clamps the initial 1280x800
        // window to 1024pt wide (where the 268pt popover intentionally overlaps
        // the 900pt prose column). setContentSize preserves the 1280pt width.
        window.setContentSize(NSSize(width: 1280, height: 800))
        window.layoutIfNeeded()
        XCTAssertEqual(controller.chromeRootView.bounds.width, 1280, accuracy: 0.5)

        let widthBeforePopover = controller.editorController.scrollView.frame.width
        controller.setOutlineVisible(true)
        window.layoutIfNeeded()

        XCTAssertEqual(
            controller.editorController.scrollView.frame.width,
            widthBeforePopover,
            accuracy: 0.5
        )
        XCTAssertFalse(controller.chromeRootView.isFloatingPopoverOverlappingProse)
        XCTAssertLessThanOrEqual(
            controller.floatingOutlinePopoverView.frame.height,
            window.contentLayoutRect.height * 0.50 + 20.0
        )
        XCTAssertTrue(controller.floatingOutlinePopoverView.activateSymbol(at: 2))
        XCTAssertFalse(controller.floatingOutlinePopoverView.isHidden)

        window.setContentSize(NSSize(width: 820, height: 600))
        controller.setOutlineVisible(true)
        window.layoutIfNeeded()

        XCTAssertTrue(controller.chromeRootView.isFloatingPopoverOverlappingProse)
        XCTAssertLessThanOrEqual(
            controller.floatingOutlinePopoverView.frame.height,
            600.0 * 0.50
        )
        XCTAssertTrue(controller.floatingOutlinePopoverView.activateSymbol(at: 4))
        XCTAssertTrue(controller.floatingOutlinePopoverView.isHidden)
    }

    func testBreadcrumbBarOmitsEngineBadgeWhilePreservingModeBreadcrumbsAndDirtyDot() throws {
        let workspace = try makeTempDirectory()
        let docsDir = workspace.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        let guideURL = docsDir.appendingPathComponent("guide.md")
        try "# Guide\n\nBody.\n".write(to: guideURL, atomically: true, encoding: .utf8)

        let controller = makeWindowController(initialMode: .technicalIDE)
        try controller.openWorkspace(at: workspace, initialFileURL: guideURL)
        controller.window?.layoutIfNeeded()

        let bar = controller.breadcrumbBar
        XCTAssertEqual(bar.modeBadgeTitle, "Technical IDE")
        XCTAssertTrue(bar.breadcrumbDisplayText.contains("docs"))
        XCTAssertTrue(bar.breadcrumbDisplayText.contains("guide.md"))
        XCTAssertFalse(bar.isDirtyIndicatorVisible)

        let ideStrings = collectViewHierarchyStrings(in: bar)
        XCTAssertFalse(
            ideStrings.contains(where: { $0.contains("TextKit 2") }),
            "Unexpected engine badge text in breadcrumb bar: \(ideStrings)"
        )
        XCTAssertEqual(bar.modeBadgeButton.frame.maxX, bar.bounds.width - 14, accuracy: 0.5)
        let nonTextSubviews = bar.subviews.filter { !($0 is NSTextField) && $0 !== bar.modeBadgeButton }
        XCTAssertEqual(nonTextSubviews.count, 1)
        XCTAssertEqual(nonTextSubviews[0].frame.height, 1, accuracy: 0.5)

        controller.editorController.textView.insertText("Edit ", replacementRange: NSRange(location: 9, length: 0))
        controller.window?.layoutIfNeeded()
        XCTAssertTrue(bar.isDirtyIndicatorVisible)

        controller.toggleViewMode(nil)
        controller.window?.layoutIfNeeded()
        XCTAssertEqual(bar.modeBadgeTitle, "Monospace Writer")
        XCTAssertEqual(bar.monoTitleDisplayText, "guide.md")
        XCTAssertTrue(bar.isDirtyIndicatorVisible)
        let monoStrings = collectViewHierarchyStrings(in: bar)
        XCTAssertFalse(monoStrings.contains(where: { $0.contains("TextKit 2") }))
    }

    func testFloatingOutlineHeaderShowsOnlyOnThisPageWithoutShortcutKeycaps() throws {
        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("outline_clean.md")
        try "# First\n\n## Second\n\nBody.\n".write(to: file, atomically: true, encoding: .utf8)

        let controller = makeWindowController(initialMode: .monospaceWriter)
        try controller.openStandaloneFile(at: file, chromeMode: .monospaceWriter)
        controller.setOutlineVisible(true)
        controller.window?.layoutIfNeeded()

        let popover = controller.floatingOutlinePopoverView
        let popoverStrings = collectViewHierarchyStrings(in: popover)
        XCTAssertTrue(popoverStrings.contains("ON THIS PAGE"))
        for forbidden in ["⌘", "⇧", "\\"] {
            XCTAssertFalse(
                popoverStrings.contains(where: { $0.contains(forbidden) }),
                "Unexpected shortcut keycap token '\(forbidden)' in popover: \(popoverStrings)"
            )
        }

        let container = try XCTUnwrap(popover.subviews.first)
        let headerBandViews = container.subviews.filter { $0.frame.minY < 40 && $0.frame.height > 1 }
        XCTAssertEqual(headerBandViews.count, 1)
        let headerField = try XCTUnwrap(headerBandViews.first as? NSTextField)
        XCTAssertEqual(headerField.stringValue, "ON THIS PAGE")
        XCTAssertEqual(headerField.frame.minX, 14, accuracy: 0.5)
        XCTAssertEqual(headerField.frame.width, popover.bounds.width - 28, accuracy: 0.5)
    }

    private func srgbComponents(of cgColor: CGColor?) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)? {
        guard let cgColor,
              let color = NSColor(cgColor: cgColor)?.usingColorSpace(.sRGB)
        else {
            return nil
        }
        return (color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent)
    }

    private func assertCGColorsEqual(
        _ actual: CGColor?,
        _ expected: CGColor?,
        accuracy: CGFloat = 0.015,
        _ message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let lhs = srgbComponents(of: actual), let rhs = srgbComponents(of: expected) else {
            XCTFail("Missing sRGB color components: \(message)", file: file, line: line)
            return
        }
        XCTAssertEqual(lhs.r, rhs.r, accuracy: accuracy, "\(message) (red)", file: file, line: line)
        XCTAssertEqual(lhs.g, rhs.g, accuracy: accuracy, "\(message) (green)", file: file, line: line)
        XCTAssertEqual(lhs.b, rhs.b, accuracy: accuracy, "\(message) (blue)", file: file, line: line)
        XCTAssertEqual(lhs.a, rhs.a, accuracy: accuracy, "\(message) (alpha)", file: file, line: line)
    }

    private func assertCGColorsDiffer(
        _ lhsColor: CGColor?,
        _ rhsColor: CGColor?,
        _ message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let lhs = srgbComponents(of: lhsColor), let rhs = srgbComponents(of: rhsColor) else {
            XCTFail("Missing sRGB color components: \(message)", file: file, line: line)
            return
        }
        let maxDelta = max(
            abs(lhs.r - rhs.r),
            abs(lhs.g - rhs.g),
            abs(lhs.b - rhs.b),
            abs(lhs.a - rhs.a)
        )
        XCTAssertGreaterThan(maxDelta, 0.02, "Expected distinct Light/Dark colors: \(message)", file: file, line: line)
    }

    private func wcagContrastRatio(foreground: NSColor, background: NSColor, appearance: NSAppearance) -> Double {
        func linearize(_ channel: CGFloat) -> Double {
            let c = Double(channel)
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        func luminance(_ color: NSColor) -> Double {
            let srgb = color.resolvedColor(for: appearance)
            return 0.2126 * linearize(srgb.redComponent)
                + 0.7152 * linearize(srgb.greenComponent)
                + 0.0722 * linearize(srgb.blueComponent)
        }
        let l1 = luminance(foreground)
        let l2 = luminance(background)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    func testAppearanceControllerPersistenceRoundTripAndNSAppearanceMapping() throws {
        let suiteName = "com.galley.tests.chrome.appearance.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }

        XCTAssertNil(AppearanceController.nsAppearance(for: .system))
        XCTAssertEqual(AppearanceController.nsAppearance(for: .light)?.name, .aqua)
        XCTAssertEqual(AppearanceController.nsAppearance(for: .dark)?.name, .darkAqua)

        var appliedHistory: [NSAppearance.Name?] = []
        var observedChanges: [AppearancePreference] = []

        let initial = AppearanceController(userDefaults: defaults) { appearance in
            appliedHistory.append(appearance?.name)
        }
        initial.onPreferenceChange = { observedChanges.append($0) }
        XCTAssertEqual(initial.preference, .system)

        initial.applyCurrentPreference()
        XCTAssertEqual(appliedHistory, [nil])

        initial.setPreference(.light)
        XCTAssertEqual(initial.preference, .light)
        XCTAssertEqual(defaults.string(forKey: AppearanceController.userDefaultsKey), "light")
        XCTAssertEqual(appliedHistory.last, .some(.aqua))

        let reloadedLight = AppearanceController(userDefaults: defaults) { _ in }
        XCTAssertEqual(reloadedLight.preference, .light)

        initial.setPreference(.dark)
        initial.setPreference(.dark)
        XCTAssertEqual(initial.preference, .dark)
        XCTAssertEqual(defaults.string(forKey: AppearanceController.userDefaultsKey), "dark")
        XCTAssertEqual(appliedHistory.last, .some(.darkAqua))
        XCTAssertEqual(observedChanges, [.light, .dark, .dark])

        let reloadedDark = AppearanceController(userDefaults: defaults) { _ in }
        XCTAssertEqual(reloadedDark.preference, .dark)

        initial.setPreference(.system, persist: false, apply: false)
        XCTAssertEqual(initial.preference, .system)
        XCTAssertEqual(defaults.string(forKey: AppearanceController.userDefaultsKey), "dark")

        defaults.set("invalid_value", forKey: AppearanceController.userDefaultsKey)
        let fallbackController = AppearanceController(userDefaults: defaults) { _ in }
        XCTAssertEqual(fallbackController.preference, .system)
    }

    func testAdaptivePalettesResolveDistinctLightAndDarkColorsWithContrast() throws {
        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))

        let chromeTokens: [(String, NSColor)] = [
            ("canvasBackground", ChromePalette.canvasBackground),
            ("chromeSurface", ChromePalette.chromeSurface),
            ("statusStripBackground", ChromePalette.statusStripBackground),
            ("divider", ChromePalette.divider),
            ("selectionRowFill", ChromePalette.selectionRowFill),
            ("popoverTintOverlay", ChromePalette.popoverTintOverlay),
            ("popoverBorder", ChromePalette.popoverBorder),
            ("popoverShadow", ChromePalette.popoverShadow),
            ("modePillFill", ChromePalette.modePillFill),
            ("primaryText", ChromePalette.primaryText)
        ]
        for (name, color) in chromeTokens {
            assertCGColorsDiffer(
                color.resolvedCGColor(for: light),
                color.resolvedCGColor(for: dark),
                "ChromePalette.\(name)"
            )
        }

        let panelTokens: [(String, NSColor)] = [
            ("sheetTintOverlay", PanelPalette.sheetTintOverlay),
            ("sheetBorder", PanelPalette.sheetBorder),
            ("selectedCardFill", PanelPalette.selectedCardFill),
            ("frecencySelectedCardFill", PanelPalette.frecencySelectedCardFill),
            ("disabledCardFill", PanelPalette.disabledCardFill),
            ("amberPillFill", PanelPalette.amberPillFill)
        ]
        for (name, color) in panelTokens {
            assertCGColorsDiffer(
                color.resolvedCGColor(for: light),
                color.resolvedCGColor(for: dark),
                "PanelPalette.\(name)"
            )
        }

        let bannerTokens: [(String, NSColor)] = [
            ("canvasBackground", BannerPalette.canvasBackground),
            ("cardFill", BannerPalette.cardFill),
            ("cardBorder", BannerPalette.cardBorder),
            ("primaryFill", BannerPalette.primaryFill),
            ("secondaryFill", BannerPalette.secondaryFill),
            ("diffRemovedBackground", BannerPalette.diffRemovedBackground),
            ("diffAddedBackground", BannerPalette.diffAddedBackground)
        ]
        for (name, color) in bannerTokens {
            assertCGColorsDiffer(
                color.resolvedCGColor(for: light),
                color.resolvedCGColor(for: dark),
                "BannerPalette.\(name)"
            )
        }

        let theme = GalleyEditorTheme.technicalIDE
        for (name, color) in [
            ("canvasColor", theme.canvasColor),
            ("proseColor", theme.proseColor),
            ("headingColor", theme.headingColor),
            ("blockquoteBarColor", theme.blockquoteBarColor),
            ("inlineCodeColor", theme.inlineCodeColor),
            ("inlineCodeBackgroundColor", theme.inlineCodeBackgroundColor),
            ("linkColor", theme.linkColor),
            ("fencedCodeBackgroundColor", theme.fencedCodeBackgroundColor),
            ("selectionBackgroundColor", theme.selectionBackgroundColor)
        ] {
            assertCGColorsDiffer(
                color.resolvedCGColor(for: light),
                color.resolvedCGColor(for: dark),
                "GalleyEditorTheme.\(name)"
            )
        }

        assertCGColorsEqual(
            ChromePalette.canvasBackground.resolvedCGColor(for: dark),
            ChromePalette.hexColor(0x16181D).cgColor,
            "Preserved dark canvasBackground"
        )
        assertCGColorsEqual(
            ChromePalette.chromeSurface.resolvedCGColor(for: dark),
            ChromePalette.hexColor(0x1B1F27).cgColor,
            "Preserved dark chromeSurface"
        )
        assertCGColorsEqual(
            theme.proseColor.resolvedCGColor(for: dark),
            ChromePalette.hexColor(0xE6EDF3).cgColor,
            "Preserved dark proseColor"
        )
        assertCGColorsEqual(
            BannerPalette.cardFill.resolvedCGColor(for: dark),
            ChromePalette.hexColor(0x2A2012).cgColor,
            "Preserved dark BannerPalette.cardFill"
        )

        for appearance in [light, dark] {
            XCTAssertGreaterThanOrEqual(
                wcagContrastRatio(
                    foreground: theme.proseColor,
                    background: theme.canvasColor,
                    appearance: appearance
                ),
                10.0,
                "Editor prose contrast in \(appearance.name.rawValue)"
            )
            XCTAssertGreaterThanOrEqual(
                wcagContrastRatio(
                    foreground: ChromePalette.primaryText,
                    background: ChromePalette.chromeSurface,
                    appearance: appearance
                ),
                10.0,
                "Chrome primary text contrast in \(appearance.name.rawValue)"
            )
            XCTAssertGreaterThanOrEqual(
                wcagContrastRatio(
                    foreground: BannerPalette.titleAmber,
                    background: BannerPalette.cardFill,
                    appearance: appearance
                ),
                4.5,
                "Conflict banner title contrast in \(appearance.name.rawValue)"
            )
        }
    }

    func testTenLiveLightDarkSwitchesRefreshAllLayersAndPreserveTextKit2Invariants() throws {
        let previousAppAppearance = NSApplication.shared.appearance
        addTeardownBlock {
            Task { @MainActor in
                NSApplication.shared.appearance = previousAppAppearance
            }
        }

        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("appearance_live.md")
        let content = makeLongMarkdownDocument(lineCount: 240)
        try content.write(to: file, atomically: true, encoding: .utf8)

        let controller = makeWindowController(initialMode: .technicalIDE)
        try controller.openWorkspace(at: dir, initialFileURL: file, chromeMode: .technicalIDE)
        let window = try XCTUnwrap(controller.window)
        let editor = controller.editorController
        let textView = editor.textView

        XCTAssertNil(window.appearance, "MainWindowController must inherit NSApp.appearance")

        let line120 = try XCTUnwrap(DocumentLineIndex(oneBased: 120))
        let line120Range = try XCTUnwrap(editor.documentState.engine.bridge.lineUTF16Range(for: line120))
        editor.setSelection(NSRange(location: line120Range.lowerBound.rawValue, length: 0))
        textView.scrollRangeToVisible(line120Range.nsRange)
        window.layoutIfNeeded()
        editor.layoutVisibleViewport()
        window.displayIfNeeded()
        CATransaction.flush()

        let baselineScrollY = editor.scrollView.contentView.bounds.origin.y
        XCTAssertGreaterThan(baselineScrollY, 200.0)

        let diskConflictText = "# Conflict on disk\n\nUpdated externally.\n"
        let conflictIdentity = FileIdentity(
            inode: 555_123,
            sha256: FileIdentity.sha256(of: Data(diskConflictText.utf8))
        )
        editor.handleWatcherEvent(
            .documentReloaded(
                url: file,
                outcome: .conflictDetected(
                    diskInode: conflictIdentity.inode,
                    diskSHA256: conflictIdentity.sha256,
                    diskText: diskConflictText
                ),
                state: .conflict(
                    baseInode: 1,
                    diskInode: conflictIdentity.inode,
                    diskSHA256: conflictIdentity.sha256
                )
            )
        )
        editor.presentConflictDiffSheet()
        let diffSheet = try XCTUnwrap(editor.activeDiffSheet)
        XCTAssertNil(diffSheet.sheetWindow.appearance, "ConflictDiffSheet must inherit NSApp.appearance")

        let quickSwitcherBackdrop = try XCTUnwrap(
            controller.panelCoordinator.quickSwitcherPanel.window.contentView as? PanelBackdropView
        )
        let commandPaletteBackdrop = try XCTUnwrap(
            controller.panelCoordinator.commandPalettePanel.window.contentView as? PanelBackdropView
        )
        XCTAssertNil(controller.panelCoordinator.quickSwitcherPanel.window.appearance)
        XCTAssertNil(quickSwitcherBackdrop.appearance)
        XCTAssertNil(controller.panelCoordinator.commandPalettePanel.window.appearance)
        XCTAssertNil(commandPaletteBackdrop.appearance)

        let lightAppearance = try XCTUnwrap(NSAppearance(named: .aqua))
        let darkAppearance = try XCTUnwrap(NSAppearance(named: .darkAqua))

        NSApplication.shared.appearance = darkAppearance
        window.layoutIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        let scrollAfterConflict = editor.scrollView.contentView.bounds.origin.y

        var recordedLightRootColor: CGColor?
        var recordedDarkRootColor: CGColor?

        for step in 0..<10 {
            let target = (step % 2 == 0) ? lightAppearance : darkAppearance
            NSApplication.shared.appearance = target
            window.layoutIfNeeded()
            window.displayIfNeeded()
            diffSheet.sheetWindow.layoutIfNeeded()
            diffSheet.sheetWindow.displayIfNeeded()
            controller.panelCoordinator.quickSwitcherPanel.window.layoutIfNeeded()
            controller.panelCoordinator.commandPalettePanel.window.layoutIfNeeded()
            CATransaction.flush()

            assertCGColorsEqual(
                controller.chromeRootView.layer?.backgroundColor,
                ChromePalette.canvasBackground.resolvedCGColor(for: target),
                "Step \(step) ChromeRootView"
            )
            assertCGColorsEqual(
                controller.breadcrumbBar.layer?.backgroundColor,
                ChromePalette.chromeSurface.resolvedCGColor(for: target),
                "Step \(step) PathBreadcrumbBar"
            )
            assertCGColorsEqual(
                controller.statusStripView.layer?.backgroundColor,
                ChromePalette.statusStripBackground.resolvedCGColor(for: target),
                "Step \(step) StatusStripView"
            )
            assertCGColorsEqual(
                controller.worktreeSidebarView.layer?.backgroundColor,
                ChromePalette.chromeSurface.resolvedCGColor(for: target),
                "Step \(step) WorktreeSidebarView"
            )
            assertCGColorsEqual(
                controller.documentSymbolsView.layer?.backgroundColor,
                ChromePalette.chromeSurface.resolvedCGColor(for: target),
                "Step \(step) DocumentSymbolsView"
            )
            assertCGColorsEqual(
                controller.floatingOutlinePopoverView.contentBackgroundLayerColor,
                ChromePalette.popoverTintOverlay.resolvedCGColor(for: target),
                "Step \(step) FloatingOutlinePopoverView"
            )
            assertCGColorsEqual(
                editor.conflictBannerView.cardBackgroundLayerColor,
                BannerPalette.cardFill.resolvedCGColor(for: target),
                "Step \(step) ConflictBannerView cardFill"
            )
            assertCGColorsEqual(
                editor.conflictBannerView.cardBorderLayerColor,
                BannerPalette.cardBorder.resolvedCGColor(for: target),
                "Step \(step) ConflictBannerView cardBorder"
            )
            assertCGColorsEqual(
                diffSheet.rootBackgroundLayerColor,
                BannerPalette.canvasBackground.resolvedCGColor(for: target),
                "Step \(step) ConflictDiffSheet root"
            )
            assertCGColorsEqual(
                diffSheet.headerBackgroundLayerColor,
                BannerPalette.sheetHeaderBackground.resolvedCGColor(for: target),
                "Step \(step) ConflictDiffSheet header"
            )
            assertCGColorsEqual(
                quickSwitcherBackdrop.contentContainerView.layer?.backgroundColor,
                PanelPalette.sheetTintOverlay.resolvedCGColor(for: target),
                "Step \(step) QuickSwitcher PanelBackdropView"
            )
            assertCGColorsEqual(
                commandPaletteBackdrop.contentContainerView.layer?.backgroundColor,
                PanelPalette.sheetTintOverlay.resolvedCGColor(for: target),
                "Step \(step) CommandPalette PanelBackdropView"
            )

            if step % 2 == 0 {
                recordedLightRootColor = controller.chromeRootView.layer?.backgroundColor
            } else {
                recordedDarkRootColor = controller.chromeRootView.layer?.backgroundColor
            }

            if let axAttr = textView.accessibilityAttributedString(for: NSRange(location: 0, length: 5)),
               let rawColor = axAttr.attribute(.accessibilityForegroundColor, at: 0, effectiveRange: nil)
            {
                let fgCGColor = rawColor as! CGColor
                assertCGColorsEqual(
                    fgCGColor,
                    GalleyEditorTheme.technicalIDE.proseColor.resolvedCGColor(for: target),
                    "Step \(step) AX proseColor"
                )
            }

            XCTAssertEqual(
                editor.scrollView.contentView.bounds.origin.y,
                scrollAfterConflict,
                accuracy: 0.001,
                "Step \(step) scroll jump on appearance switch"
            )
        }

        assertCGColorsDiffer(recordedLightRootColor, recordedDarkRootColor, "Light vs Dark ChromeRootView")
        editor.dismissConflictDiffSheet()
        editor.keepMyEdits()

        let diagnostics = editor.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(diagnostics.unsupportedAttributeAddedCount, 0)
        XCTAssertTrue(textView.hasEmptyRenderingAttributes())
    }
}
