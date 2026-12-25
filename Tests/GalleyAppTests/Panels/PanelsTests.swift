import AppKit
import Foundation
import GalleyCore
import XCTest
@testable import GalleyApp

@MainActor
final class PanelsTests: XCTestCase {
    private struct CorpusQuery: Decodable, Sendable {
        struct RecentVisit: Decodable, Sendable {
            let path: String
            let visits: Int
            let hoursAgo: Double

            private enum CodingKeys: String, CodingKey {
                case path
                case visits
                case hoursAgo = "hours_ago"
            }
        }

        let query: String
        let expected: String
        let category: String
        let recent: [RecentVisit]?

        func makeFrecencyAndMetadata(
            now: TimeInterval
        ) -> (FrecencyTracker, [String: FrecencyVisitMetadata]) {
            var tracker = FrecencyTracker()
            var metadata: [String: FrecencyVisitMetadata] = [:]
            if let recents = recent {
                for item in recents {
                    let ts = now - item.hoursAgo * 3_600.0
                    tracker.recordVisits(path: item.path, count: item.visits, at: ts)
                    metadata[item.path] = FrecencyVisitMetadata(
                        visitCount: item.visits,
                        lastVisitedAt: ts
                    )
                }
            }
            return (tracker, metadata)
        }
    }

    private func makeTempDirectory(prefix: String = "galley-panels-tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeIsolatedPasteboard() -> NSPasteboard {
        let pb = NSPasteboard.withUniqueName()
        addTeardownBlock { @MainActor in
            pb.releaseGlobally()
        }
        return pb
    }

    private func makeWindowAndCoordinator(
        builtMenu: BuiltMainMenu = MainMenuBuilder.build(registry: .default),
        initialMode: EditorChromeMode = .technicalIDE,
        appearanceController: AppearanceController = .shared
    ) throws -> (
        controller: MainWindowController,
        coordinator: GalleyInputCoordinator,
        sessionFileURL: URL
    ) {
        TestApplication.start()
        let tempDir = try makeTempDirectory(prefix: "galley-panels-session")
        let sessionURL = tempDir.appendingPathComponent("session.json")
        let sessionStore = SessionStore(fileURL: sessionURL)
        let controller = MainWindowController(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
            initialMode: initialMode,
            autoWatchFiles: false,
            sessionStore: sessionStore,
            appearanceController: appearanceController
        )
        let coordinator = GalleyInputCoordinator(
            builtMainMenu: builtMenu,
            appearanceController: appearanceController
        )
        coordinator.attach(to: controller, installEventMonitor: false)
        controller.window?.orderBack(nil)

        addTeardownBlock { @MainActor in
            controller.panelCoordinator.dismissActivePanel(restoreFocus: false)
            coordinator.detach()
            controller.shutdownWorkspaces()
            controller.window?.orderOut(nil)
            controller.close()
        }
        return (controller, coordinator, sessionURL)
    }

    private func loadNavBenchmarkCorpus() throws -> (paths: [String], queries: [CorpusQuery]) {
        let fileManager = FileManager.default
        var candidateDir: URL?
        if let envDir = ProcessInfo.processInfo.environment["GALLEY_CORPUS_DIR"], !envDir.isEmpty {
            let url = URL(fileURLWithPath: envDir).appendingPathComponent("nav_benchmark")
            if fileManager.fileExists(atPath: url.appendingPathComponent("paths_35k.txt").path) {
                candidateDir = url
            }
        }
        if candidateDir == nil {
            var cursor = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            for _ in 0..<8 {
                let candidate = cursor.appendingPathComponent(".build/test-corpus/nav_benchmark")
                if fileManager.fileExists(atPath: candidate.appendingPathComponent("paths_35k.txt").path) {
                    candidateDir = candidate
                    break
                }
                let parent = cursor.deletingLastPathComponent()
                if parent.path == cursor.path {
                    break
                }
                cursor = parent
            }
        }

        let dir = try XCTUnwrap(
            candidateDir,
            "Missing .build/test-corpus/nav_benchmark; run `python3 scripts/generate-corpus.py`"
        )
        let pathsText = try String(
            contentsOf: dir.appendingPathComponent("paths_35k.txt"),
            encoding: .utf8
        )
        let paths = pathsText
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
        let queriesData = try Data(contentsOf: dir.appendingPathComponent("queries_labeled.json"))
        let queries = try JSONDecoder().decode([CorpusQuery].self, from: queriesData)
        return (paths, queries)
    }

    private func collectViewHierarchyStrings(
        in root: NSView,
        excludingSubtreeOf excludedView: NSView? = nil
    ) -> [String] {
        var strings: [String] = []
        func visit(_ view: NSView) {
            if let excludedView, view === excludedView {
                return
            }
            if let textField = view as? NSTextField {
                if !textField.stringValue.isEmpty {
                    strings.append(textField.stringValue)
                }
                if !textField.attributedStringValue.string.isEmpty {
                    strings.append(textField.attributedStringValue.string)
                }
            }
            if let pill = view as? PanelBadgePillView, !pill.displayText.isEmpty {
                strings.append(pill.displayText)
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
            if let help = view.accessibilityHelp(), !help.isEmpty {
                strings.append(help)
            }
            for child in view.subviews {
                visit(child)
            }
        }
        visit(root)
        return strings
    }

    private func collectViews<T: NSView>(
        ofType type: T.Type,
        in root: NSView,
        excludingSubtreeOf excludedView: NSView? = nil
    ) -> [T] {
        var matched: [T] = []
        func visit(_ view: NSView) {
            if let excludedView, view === excludedView {
                return
            }
            if let typed = view as? T {
                matched.append(typed)
            }
            for child in view.subviews {
                visit(child)
            }
        }
        visit(root)
        return matched
    }

    private func assertFullMenuParity(
        label: String,
        controller: MainWindowController,
        coordinator: GalleyInputCoordinator,
        expectedFocus: FocusContext,
        evaluatePaletteContext: Bool = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> CommandPaletteValidationSnapshot {
        let panelCoordinator = controller.panelCoordinator
        if evaluatePaletteContext {
            panelCoordinator.presentCommandPalette(evaluateCurrentActiveContext: true)
        } else {
            panelCoordinator.presentCommandPalette(evaluateCurrentActiveContext: false)
        }

        let palettePanel = panelCoordinator.commandPalettePanel
        let snapshot = palettePanel.validationSnapshot

        XCTAssertEqual(snapshot.focusContext, expectedFocus, "\(label): focusContext", file: file, line: line)
        XCTAssertEqual(snapshot.totalCount, CommandId.allCases.count, file: file, line: line)
        let expectedFooter = snapshot.enabledCount == 1 ? "1 command" : "\(snapshot.enabledCount) commands"
        XCTAssertEqual(
            palettePanel.footerStatusText,
            expectedFooter,
            file: file,
            line: line
        )

        if !evaluatePaletteContext {
            panelCoordinator.dismissActivePanel(restoreFocus: true)
        }

        let menuStates = panelCoordinator.validationEngine.validateMenuItems(
            coordinator.builtMainMenu,
            mainWindow: controller.window,
            paletteWindow: evaluatePaletteContext ? panelCoordinator.paletteWindow : nil,
            isPaletteActive: evaluatePaletteContext
        )

        for cmd in CommandId.allCases {
            let paletteEnabled = snapshot.isEnabled(cmd)
            let menuEnabled = menuStates[cmd]
            let responderEnabled = coordinator.validateCommandViaResponderChain(cmd)
            XCTAssertEqual(
                paletteEnabled,
                menuEnabled,
                "\(label): NSMenu parity mismatch for \(cmd.rawValue)",
                file: file,
                line: line
            )
            XCTAssertEqual(
                paletteEnabled,
                responderEnabled,
                "\(label): Responder parity mismatch for \(cmd.rawValue)",
                file: file,
                line: line
            )
        }

        if evaluatePaletteContext {
            panelCoordinator.dismissActivePanel(restoreFocus: true)
        }

        return snapshot
    }

    private func makeParityRepoFixture(
        prefix: String = "galley-parity-repo"
    ) throws -> (repoDir: URL, archURL: URL) {
        let tempDir = try makeTempDirectory(prefix: prefix)
        let repoDir = tempDir.appendingPathComponent("repo", isDirectory: true)
        let docsDir = repoDir.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        let archURL = docsDir.appendingPathComponent("arch.md")
        let markdown = """
        # Architecture

        ## Layout

        Body paragraph with **bold text** for selection parity checks and a [link](#layout).
        """
        try Data(markdown.utf8).write(to: archURL)
        return (repoDir, archURL)
    }

    private func triggerSyntheticConflict(
        on controller: MainWindowController,
        fileURL: URL,
        caretOffset: Int
    ) {
        let textView = controller.editorController.textView
        controller.editorController.setSelection(NSRange(location: caretOffset, length: 0))
        textView.insertText(
            " edit",
            replacementRange: NSRange(location: textView.galleyTextStorage.length, length: 0)
        )
        controller.editorController.setSelection(NSRange(location: caretOffset, length: 0))
        let diskText = "# Architecture\n\n## Layout\n\nExternal change.\n"
        let diskIdentity = FileIdentity(
            inode: 999_001,
            sha256: FileIdentity.sha256(of: Data(diskText.utf8))
        )
        controller.editorController.handleWatcherEvent(
            .documentReloaded(
                url: fileURL,
                outcome: .conflictDetected(
                    diskInode: diskIdentity.inode,
                    diskSHA256: diskIdentity.sha256,
                    diskText: diskText
                ),
                state: .conflict(
                    baseInode: 1,
                    diskInode: diskIdentity.inode,
                    diskSHA256: diskIdentity.sha256
                )
            )
        )
    }

    private func countCoreParityMatches(
        commands: [CommandId],
        snapshot: CommandPaletteValidationSnapshot,
        controller: MainWindowController,
        coordinator: GalleyInputCoordinator,
        isPaletteActive: Bool
    ) -> Int {
        if isPaletteActive {
            controller.panelCoordinator.presentCommandPalette(evaluateCurrentActiveContext: true)
        }
        defer {
            if isPaletteActive {
                controller.panelCoordinator.dismissActivePanel(restoreFocus: true)
            }
        }
        let menuStates = controller.panelCoordinator.validationEngine.validateMenuItems(
            coordinator.builtMainMenu,
            mainWindow: controller.window,
            paletteWindow: isPaletteActive ? controller.panelCoordinator.paletteWindow : nil,
            isPaletteActive: isPaletteActive
        )
        return commands.reduce(into: 0) { count, cmd in
            if snapshot.isEnabled(cmd) == menuStates[cmd] {
                count += 1
            }
        }
    }

    func test35CoreAndFull150MenuToPaletteParityAcrossAllFocusStates() throws {
        let (repoDir, archURL) = try makeParityRepoFixture()
        let (controller, coordinator, _) = try makeWindowAndCoordinator(initialMode: .technicalIDE)
        let window = try XCTUnwrap(controller.window)

        let sevenCoreCommands: [CommandId] = [
            .copyMarkdown,
            .copyRenderedRichText,
            .copyPathAndHeadingReference,
            .toggleOutline,
            .reloadFromDisk,
            .openQuickSwitcher,
            .openFile
        ]
        XCTAssertEqual(sevenCoreCommands.count, 7)

        var coreParityChecksPassed = 0

        let emptySnapshot = assertFullMenuParity(
            label: "EmptyWorkspace",
            controller: controller,
            coordinator: coordinator,
            expectedFocus: .emptyWorkspace
        )
        XCTAssertEqual(emptySnapshot.enabledCount, 7)
        XCTAssertFalse(controller.validateUserInterfaceItem(try XCTUnwrap(coordinator.builtMainMenu.menuItem(for: .toggleViewMode))))
        XCTAssertFalse(controller.validateUserInterfaceItem(try XCTUnwrap(coordinator.builtMainMenu.menuItem(for: .toggleOutline))))
        XCTAssertEqual(emptySnapshot.row(for: .openQuickSwitcher)?.disabledReason, "Disabled · empty workspace")
        coreParityChecksPassed += countCoreParityMatches(
            commands: sevenCoreCommands,
            snapshot: emptySnapshot,
            controller: controller,
            coordinator: coordinator,
            isPaletteActive: false
        )

        _ = try controller.openWorkspace(at: repoDir, initialFileURL: archURL)
        controller.workspaceCoordinator.waitForPendingWatcherStartups()
        let textView = controller.editorController.textView
        window.makeFirstResponder(textView)

        let bodyRange = (textView.galleyTextStorage.string as NSString).range(of: "**bold text**")
        XCTAssertNotEqual(bodyRange.location, NSNotFound)
        controller.editorController.setSelection(bodyRange)

        let editorSelectionSnapshot = assertFullMenuParity(
            label: "EditorWithSelection",
            controller: controller,
            coordinator: coordinator,
            expectedFocus: .editor
        )
        XCTAssertTrue(editorSelectionSnapshot.isEnabled(.copyMarkdown))
        XCTAssertTrue(editorSelectionSnapshot.isEnabled(.copyRenderedRichText))
        XCTAssertEqual(editorSelectionSnapshot.row(for: .copyPathAndHeadingReference)?.subtitle, "docs/arch.md#layout")
        XCTAssertEqual(editorSelectionSnapshot.row(for: .openQuickSwitcher)?.subtitle, "Fuzzy jump across 1 indexed repo path")
        XCTAssertEqual(editorSelectionSnapshot.row(for: .reloadFromDisk)?.disabledReason, "Disabled · no conflict")
        coreParityChecksPassed += countCoreParityMatches(
            commands: sevenCoreCommands,
            snapshot: editorSelectionSnapshot,
            controller: controller,
            coordinator: coordinator,
            isPaletteActive: false
        )

        XCTAssertEqual(editorSelectionSnapshot.row(for: .followLink)?.disabledReason, "Disabled · no link at caret")

        let linkRange = (textView.galleyTextStorage.string as NSString).range(of: "[link](#layout)")
        controller.editorController.setSelection(NSRange(location: linkRange.location + 2, length: 0))
        let editorLinkSnapshot = assertFullMenuParity(
            label: "EditorCaretInLink",
            controller: controller,
            coordinator: coordinator,
            expectedFocus: .editor
        )
        XCTAssertTrue(editorLinkSnapshot.isEnabled(.followLink))
        XCTAssertTrue(editorLinkSnapshot.isEnabled(.toggleBold))
        XCTAssertEqual(editorLinkSnapshot.row(for: .toggleBold)?.categoryDisplayName, "Editor")

        triggerSyntheticConflict(on: controller, fileURL: archURL, caretOffset: bodyRange.location)
        XCTAssertTrue(controller.hasDocumentConflict)

        let editorConflictSnapshot = assertFullMenuParity(
            label: "EditorNoSelectionConflict",
            controller: controller,
            coordinator: coordinator,
            expectedFocus: .editor
        )
        XCTAssertEqual(editorConflictSnapshot.row(for: .copyMarkdown)?.disabledReason, "Disabled · no selection")
        XCTAssertEqual(editorConflictSnapshot.row(for: .copyRenderedRichText)?.disabledReason, "Disabled · no selection")
        XCTAssertTrue(editorConflictSnapshot.isEnabled(.copyPathAndHeadingReference))
        XCTAssertEqual(editorConflictSnapshot.row(for: .reloadFromDisk)?.showChangedBadge, true)
        coreParityChecksPassed += countCoreParityMatches(
            commands: sevenCoreCommands,
            snapshot: editorConflictSnapshot,
            controller: controller,
            coordinator: coordinator,
            isPaletteActive: false
        )

        controller.editorController.keepMyEdits()

        controller.setOutlineVisible(true)
        window.makeFirstResponder(controller.documentSymbolsView.tableView)
        let outlineSnapshot = assertFullMenuParity(
            label: "Outline",
            controller: controller,
            coordinator: coordinator,
            expectedFocus: .outline
        )
        XCTAssertEqual(outlineSnapshot.row(for: .copyMarkdown)?.disabledReason, "Disabled · outline focus")
        XCTAssertEqual(outlineSnapshot.row(for: .toggleBold)?.disabledReason, "Disabled · outline focus")
        XCTAssertTrue(outlineSnapshot.isEnabled(.saveDocument))
        coreParityChecksPassed += countCoreParityMatches(
            commands: sevenCoreCommands,
            snapshot: outlineSnapshot,
            controller: controller,
            coordinator: coordinator,
            isPaletteActive: false
        )

        window.makeFirstResponder(textView)
        let paletteSnapshot = assertFullMenuParity(
            label: "Palette",
            controller: controller,
            coordinator: coordinator,
            expectedFocus: .palette,
            evaluatePaletteContext: true
        )
        XCTAssertEqual(paletteSnapshot.enabledCount, 2)
        XCTAssertEqual(
            Set(paletteSnapshot.items.filter(\.isEnabled).map(\.descriptor.id)),
            [.openFile, .openFolder]
        )
        XCTAssertEqual(paletteSnapshot.row(for: .toggleOutline)?.disabledReason, "Disabled · palette focus")
        coreParityChecksPassed += countCoreParityMatches(
            commands: sevenCoreCommands,
            snapshot: paletteSnapshot,
            controller: controller,
            coordinator: coordinator,
            isPaletteActive: true
        )

        window.makeFirstResponder(textView)
        textView.setMarkedText(
            "かんじ",
            selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        let imeSnapshot = assertFullMenuParity(
            label: "EditorIME",
            controller: controller,
            coordinator: coordinator,
            expectedFocus: .editor
        )
        XCTAssertEqual(imeSnapshot.row(for: .saveDocument)?.disabledReason, "Disabled · IME active")
        XCTAssertEqual(imeSnapshot.row(for: .toggleBold)?.disabledReason, "Disabled · IME active")
        textView.unmarkText()

        XCTAssertEqual(coreParityChecksPassed, 35)
        XCTAssertEqual(textView.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(textView.unsupportedAttributeAddedCount, 0)
    }

    func testCommandPaletteRowAccessibilityMetadataReflectsDisabledState() throws {
        let (repoDir, archURL) = try makeParityRepoFixture(prefix: "galley-palette-ax")
        let (controller, _, _) = try makeWindowAndCoordinator(initialMode: .technicalIDE)
        let window = try XCTUnwrap(controller.window)

        _ = try controller.openWorkspace(at: repoDir, initialFileURL: archURL)
        let textView = controller.editorController.textView
        window.makeFirstResponder(textView)
        controller.editorController.setSelection(NSRange(location: 0, length: 0))

        controller.panelCoordinator.presentCommandPalette()
        defer {
            controller.panelCoordinator.dismissActivePanel(restoreFocus: true)
        }
        let palette = controller.panelCoordinator.commandPalettePanel
        palette.tableView.layoutSubtreeIfNeeded()
        let copyIndex = try XCTUnwrap(
            palette.filteredRows.firstIndex(where: { $0.descriptor.id == .copyMarkdown })
        )
        let cell = try XCTUnwrap(palette.tableView.view(atColumn: 0, row: copyIndex, makeIfNecessary: true))
        XCTAssertEqual(cell.accessibilityIdentifier(), "galley.panel.commandPalette.row.copyMarkdown")
        XCTAssertEqual(cell.accessibilityTitle(), "Copy Markdown")
        XCTAssertEqual(cell.accessibilityValue() as? String, "Disabled · no selection")
        XCTAssertEqual(cell.isAccessibilityEnabled(), false)
    }

    func testShuttingDownClosesBothPanels() throws {
        let (controller, _, _) = try makeWindowAndCoordinator()
        let panels = controller.panelCoordinator
        for panel in [panels.quickSwitcherPanel.window, panels.commandPalettePanel.window] {
            expectation(forNotification: NSWindow.willCloseNotification, object: panel)
        }
        panels.presentCommandPalette()
        controller.shutdownWorkspaces()
        waitForExpectations(timeout: 1)
        XCTAssertFalse(panels.isPaletteActive)
    }

    func testQuickSwitcher35kCorpusTop3HighlightsAndUnicodeUTF16Mapping() throws {
        let (paths, queries) = try loadNavBenchmarkCorpus()
        XCTAssertEqual(paths.count, 35_000)
        XCTAssertEqual(queries.count, 80)

        let searchStore = WorkspaceFuzzySearchStore()
        let panel = QuickSwitcherPanel(searchStore: searchStore)
        panel.configureLayout(forParentFrame: NSRect(x: 0, y: 0, width: 1200, height: 760))
        let index = FuzzyIndex(paths: paths)
        let now: TimeInterval = 1_700_000_000.0

        var top3Hits = 0
        for item in queries {
            let (frecency, metadata) = item.makeFrecencyAndMetadata(now: now)
            panel.configureSearchSource(
                .directIndex(index: index, frecency: frecency, visitMetadata: metadata)
            )
            let snapshot = panel.updateQuery(item.query, now: now, limit: 20)
            XCTAssertEqual(snapshot.totalIndexedPaths, 35_000)
            XCTAssertTrue(panel.telemetryText.hasSuffix("· 35k"), "Unexpected telemetry: \(panel.telemetryText)")
            XCTAssertFalse(snapshot.rows.isEmpty, "No matches for query '\(item.query)'")

            if snapshot.rows.prefix(3).contains(where: { $0.relativePath == item.expected }) {
                top3Hits += 1
            }

            if let first = snapshot.rows.first {
                let fileRanges = first.fileNameUTF16HighlightRanges()
                let dirRanges = first.directoryUTF16HighlightRanges()
                let fileUTF16Len = first.fileName.utf16.count
                let dirUTF16Len = first.directoryDisplay.utf16.count
                for range in fileRanges {
                    XCTAssertGreaterThanOrEqual(range.location, 0)
                    XCTAssertGreaterThan(range.length, 0)
                    XCTAssertLessThanOrEqual(range.location + range.length, fileUTF16Len)
                }
                for range in dirRanges {
                    XCTAssertGreaterThanOrEqual(range.location, 0)
                    XCTAssertGreaterThan(range.length, 0)
                    XCTAssertLessThanOrEqual(range.location + range.length, dirUTF16Len)
                }
                if !item.query.isEmpty {
                    XCTAssertFalse(fileRanges.isEmpty && dirRanges.isEmpty)
                }
            }
        }

        let top3Rate = Double(top3Hits) * 100.0 / Double(queries.count)
        XCTAssertGreaterThanOrEqual(top3Rate, 85.0, "Top-3 rate \(top3Rate)% fell below 85%")

        let unicodePaths = [
            "docs/日本語/café_🚀_guide.md",
            "README.md"
        ]
        let unicodeIndex = FuzzyIndex(paths: unicodePaths)
        panel.configureSearchSource(.directIndex(index: unicodeIndex, frecency: FrecencyTracker(), visitMetadata: [:]))
        let unicodeSnapshot = panel.updateQuery("日🚀g", now: now, limit: 10)
        let row = try XCTUnwrap(unicodeSnapshot.rows.first)
        XCTAssertEqual(row.fileName, "café_🚀_guide.md")
        XCTAssertEqual(row.directoryDisplay, "docs/日本語/")

        let dirHighlights = row.directoryUTF16HighlightRanges()
        let fileHighlights = row.fileNameUTF16HighlightRanges()
        XCTAssertEqual(dirHighlights.count, 1)
        XCTAssertEqual((row.directoryDisplay as NSString).substring(with: dirHighlights[0]), "日")
        XCTAssertEqual(fileHighlights.count, 2)
        XCTAssertEqual((row.fileName as NSString).substring(with: fileHighlights[0]), "🚀")
        XCTAssertEqual(fileHighlights[0].length, 2, "Emoji must span complete UTF-16 surrogate pair")
        XCTAssertEqual((row.fileName as NSString).substring(with: fileHighlights[1]), "g")

        let rootSnapshot = panel.updateQuery("readme", now: now, limit: 10)
        let rootRow = try XCTUnwrap(rootSnapshot.rows.first)
        XCTAssertEqual(rootRow.relativePath, "README.md")
        XCTAssertEqual(rootRow.directoryDisplay, QuickSwitcherRowModel.repositoryRootDisplay)
        XCTAssertTrue(rootRow.directoryUTF16HighlightRanges().isEmpty)
        XCTAssertFalse(rootRow.fileNameUTF16HighlightRanges().isEmpty)
    }

    func testQuickSwitcherFrecencyPromotionSessionExclusionAndIndexCaching() throws {
        let tempDir = try makeTempDirectory(prefix: "galley-switcher-repo")
        let repoDir = tempDir.appendingPathComponent("repo", isDirectory: true)
        let docsDir = repoDir.appendingPathComponent("docs", isDirectory: true)
        let pkgEditorDir = repoDir.appendingPathComponent("packages/editor", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pkgEditorDir, withIntermediateDirectories: true)

        let rootReadme = repoDir.appendingPathComponent("README.md")
        let docsReadme = docsDir.appendingPathComponent("README.md")
        let pkgReadme = pkgEditorDir.appendingPathComponent("README.md")
        try Data("# Root README\n".utf8).write(to: rootReadme)
        try Data("# Docs README\n".utf8).write(to: docsReadme)
        try Data("# Editor README\n".utf8).write(to: pkgReadme)

        let (controller, _, sessionFileURL) = try makeWindowAndCoordinator(initialMode: .technicalIDE)
        let session = try controller.openWorkspace(at: repoDir, initialFileURL: rootReadme)
        controller.workspaceCoordinator.waitForPendingWatcherStartups()
        let panelCoordinator = controller.panelCoordinator
        let switcher = panelCoordinator.quickSwitcherPanel

        let t0: TimeInterval = 1_700_000_000.0
        panelCoordinator.presentQuickSwitcher(now: t0)
        XCTAssertTrue(panelCoordinator.isPaletteActive)
        XCTAssertTrue(panelCoordinator.searchStore.hasCachedIndex(for: session.id))

        let initialSnap = switcher.updateQuery("readme", now: t0)
        XCTAssertEqual(initialSnap.rows.count, 3)
        XCTAssertEqual(initialSnap.rows[0].relativePath, "README.md")
        XCTAssertEqual(initialSnap.rows[0].visitCount, 0)
        XCTAssertNil(initialSnap.rows[0].recencyLabelText(now: t0))
        let unvisitedCell0 = switcher.tableView.view(atColumn: 0, row: 0, makeIfNecessary: false)
        XCTAssertNil(unvisitedCell0?.accessibilityHelp())

        let pkgIndex = try XCTUnwrap(initialSnap.rows.firstIndex(where: { $0.relativePath == "packages/editor/README.md" }))
        for _ in 0..<pkgIndex {
            switcher.moveSelection(delta: 1)
        }
        XCTAssertEqual(switcher.selectedRowIndex, pkgIndex)
        XCTAssertTrue(switcher.activateSelectedRow())

        XCTAssertFalse(panelCoordinator.isPaletteActive)
        XCTAssertEqual(controller.activeRelativePath, "packages/editor/README.md")
        XCTAssertTrue(controller.window?.firstResponder === controller.editorController.textView)

        let t1 = t0 + 600.0
        panelCoordinator.presentQuickSwitcher(now: t1)
        let promotedSnap = switcher.updateQuery("readme", now: t1)
        XCTAssertEqual(promotedSnap.rows.first?.relativePath, "packages/editor/README.md")
        XCTAssertEqual(promotedSnap.rows.first?.visitCount, 1)
        XCTAssertEqual(promotedSnap.rows.first?.isFrecencyPromoted, true)
        XCTAssertEqual(
            promotedSnap.rows.first?.recencyLabelText(now: t1),
            "10m ago"
        )
        let cell0 = switcher.tableView.view(atColumn: 0, row: 0, makeIfNecessary: false)
        XCTAssertEqual(cell0?.accessibilityIdentifier(), "galley.panel.quickSwitcher.row.0")
        XCTAssertEqual(cell0?.accessibilityTitle(), "README.md")
        XCTAssertEqual(cell0?.accessibilityValue() as? String, "packages/editor/README.md")
        XCTAssertEqual(cell0?.accessibilityHelp(), "10m ago")
        let unvisitedRow1 = switcher.tableView.view(atColumn: 0, row: 1, makeIfNecessary: false)
        XCTAssertNil(unvisitedRow1?.accessibilityHelp())
        panelCoordinator.dismissActivePanel(restoreFocus: true)

        panelCoordinator.recordFileVisit(relativePath: "packages/editor/README.md", workspaceId: session.id, at: t0)
        panelCoordinator.recordFileVisit(relativePath: "packages/editor/README.md", workspaceId: session.id, at: t0)
        panelCoordinator.presentQuickSwitcher(now: t1)
        let multiVisitSnap = switcher.updateQuery("readme", now: t1)
        XCTAssertEqual(multiVisitSnap.rows.first?.visitCount, 3)
        XCTAssertEqual(multiVisitSnap.rows.first?.recencyLabelText(now: t1), "3× · 10m ago")
        let multiVisitCell0 = switcher.tableView.view(atColumn: 0, row: 0, makeIfNecessary: false)
        XCTAssertEqual(multiVisitCell0?.accessibilityHelp(), "3× · 10m ago")
        panelCoordinator.dismissActivePanel(restoreFocus: true)

        _ = try controller.saveSession()
        let rawSessionData = try Data(contentsOf: sessionFileURL)
        let rawSessionText = try String(contentsOf: sessionFileURL, encoding: .utf8)
        XCTAssertFalse(rawSessionText.lowercased().contains("frecency"))
        XCTAssertFalse(rawSessionText.lowercased().contains("visit"))
        let jsonObject = try XCTUnwrap(JSONSerialization.jsonObject(with: rawSessionData) as? [String: Any])
        XCTAssertNil(jsonObject["frecency"])
        XCTAssertNil(jsonObject["visitMetadata"])
        if let workspacesJSON = jsonObject["workspaces"] as? [[String: Any]] {
            for entry in workspacesJSON {
                XCTAssertNil(entry["frecency"])
                XCTAssertNil(entry["visitCount"])
                XCTAssertNil(entry["visits"])
            }
        }

        panelCoordinator.invalidateSearchIndex(for: session.id)
        XCTAssertFalse(panelCoordinator.searchStore.hasCachedIndex(for: session.id))
        XCTAssertEqual(
            panelCoordinator.searchStore.visitMetadata(for: session.id)["packages/editor/README.md"]?.visitCount,
            3
        )

        _ = try controller.closeWorkspace(id: session.id)
        XCTAssertFalse(panelCoordinator.searchStore.hasCachedIndex(for: session.id))
        XCTAssertTrue(panelCoordinator.searchStore.visitMetadata(for: session.id).isEmpty)
    }

    func testFocusRestorationTransientQueryClearingAndExclusiveSessionState() throws {
        let tempDir = try makeTempDirectory(prefix: "galley-focus-restore")
        let repoDir = tempDir.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let notesURL = repoDir.appendingPathComponent("notes.md")
        try Data("# Heading 1\n\nBody text.\n".utf8).write(to: notesURL)

        let (controller, coordinator, _) = try makeWindowAndCoordinator(initialMode: .technicalIDE)
        let window = try XCTUnwrap(controller.window)
        let panelCoordinator = controller.panelCoordinator

        window.makeFirstResponder(window)
        panelCoordinator.presentCommandPalette()
        XCTAssertTrue(panelCoordinator.isPaletteActive)
        panelCoordinator.commandPalettePanel.updateQuery("open")
        XCTAssertEqual(panelCoordinator.commandPalettePanel.searchField.stringValue, "open")
        panelCoordinator.commandPalettePanel.window.cancelOperation(nil)
        XCTAssertFalse(panelCoordinator.isPaletteActive)
        XCTAssertEqual(panelCoordinator.commandPalettePanel.searchField.stringValue, "")
        XCTAssertEqual(coordinator.currentFocusContext(), .emptyWorkspace)

        _ = try controller.openWorkspace(at: repoDir, initialFileURL: notesURL)
        let textView = controller.editorController.textView
        window.makeFirstResponder(textView)

        panelCoordinator.presentQuickSwitcher()
        panelCoordinator.quickSwitcherPanel.updateQuery("notes")
        XCTAssertEqual(panelCoordinator.quickSwitcherPanel.searchField.stringValue, "notes")
        panelCoordinator.quickSwitcherPanel.window.cancelOperation(nil)
        XCTAssertFalse(panelCoordinator.isPaletteActive)
        XCTAssertEqual(panelCoordinator.quickSwitcherPanel.searchField.stringValue, "")
        XCTAssertTrue(window.firstResponder === textView)

        controller.setOutlineVisible(true)
        let outlineTable = controller.documentSymbolsView.tableView
        window.makeFirstResponder(outlineTable)
        XCTAssertEqual(coordinator.currentFocusContext(), .outline)

        panelCoordinator.presentQuickSwitcher()
        XCTAssertEqual(panelCoordinator.sessionState.activeKind, .quickSwitcher)
        panelCoordinator.quickSwitcherPanel.updateQuery("n")

        panelCoordinator.presentCommandPalette()
        XCTAssertEqual(panelCoordinator.sessionState.activeKind, .commandPalette)
        XCTAssertFalse(panelCoordinator.quickSwitcherPanel.window.isVisible)
        XCTAssertEqual(panelCoordinator.quickSwitcherPanel.searchField.stringValue, "")
        XCTAssertEqual(panelCoordinator.commandPalettePanel.validationSnapshot.focusContext, .palette)

        panelCoordinator.dismissActivePanel(restoreFocus: true)
        XCTAssertFalse(panelCoordinator.isPaletteActive)
        XCTAssertTrue(window.firstResponder === outlineTable)
        XCTAssertEqual(coordinator.currentFocusContext(), .outline)
    }

    private func makeCommandExecutionFixture(
        prefix: String
    ) throws -> (
        controller: MainWindowController,
        window: NSWindow,
        textView: GalleyTextView,
        archURL: URL,
        pasteboard: NSPasteboard
    ) {
        let (repoDir, archURL) = try makeParityRepoFixture(prefix: prefix)
        let (controller, _, _) = try makeWindowAndCoordinator(initialMode: .technicalIDE)
        let window = try XCTUnwrap(controller.window)
        let pasteboard = makeIsolatedPasteboard()
        _ = try controller.openWorkspace(at: repoDir, initialFileURL: archURL)
        let textView = controller.editorController.textView
        textView.pasteboard = pasteboard
        window.makeFirstResponder(textView)
        let bodyOffset = (textView.galleyTextStorage.string as NSString).range(of: "Body").location
        controller.editorController.setSelection(NSRange(location: bodyOffset, length: 0))
        return (controller, window, textView, archURL, pasteboard)
    }

    func testCommandPaletteDisabledRowIsNoOpAndSkippedByArrowNavigation() throws {
        let (controller, _, _, _, pasteboard) = try makeCommandExecutionFixture(prefix: "galley-palette-disabled")
        let panelCoordinator = controller.panelCoordinator
        let palette = panelCoordinator.commandPalettePanel

        GalleyPasteboardWriter.writeMarkdown("UNCHANGED", to: pasteboard)
        panelCoordinator.presentCommandPalette()
        XCTAssertFalse(palette.activateCommand(.copyMarkdown))
        XCTAssertTrue(panelCoordinator.isPaletteActive)
        XCTAssertEqual(pasteboard.string(forType: .string), "UNCHANGED")

        let filtered = palette.updateQuery("copy")
        XCTAssertGreaterThanOrEqual(filtered.count, 3)
        XCTAssertEqual(filtered.first?.descriptor.id, .copyPathAndHeadingReference)
        XCTAssertEqual(filtered.first?.isEnabled, true)
        XCTAssertEqual(palette.selectedRowIndex, 0)
        palette.moveSelection(delta: 1)
        XCTAssertEqual(palette.selectedRowIndex, 0, "Down arrow must not select disabled Copy rows")
        panelCoordinator.dismissActivePanel(restoreFocus: true)
    }

    func testCommandPaletteExecutesCopyPathAndHeadingReference() throws {
        let (controller, window, textView, _, pasteboard) = try makeCommandExecutionFixture(prefix: "galley-palette-copy")
        let panelCoordinator = controller.panelCoordinator
        let palette = panelCoordinator.commandPalettePanel

        panelCoordinator.presentCommandPalette()
        _ = palette.updateQuery("copy")
        XCTAssertTrue(palette.activateSelectedRow())
        XCTAssertFalse(panelCoordinator.isPaletteActive)
        XCTAssertEqual(pasteboard.string(forType: .string), "docs/arch.md#layout")
        XCTAssertTrue(window.firstResponder === textView)
    }

    func testCommandPaletteExecutesToggleViewModeOutlineAndQuickSwitcher() throws {
        let (controller, window, textView, _, _) = try makeCommandExecutionFixture(prefix: "galley-palette-view")
        let panelCoordinator = controller.panelCoordinator
        let palette = panelCoordinator.commandPalettePanel

        XCTAssertEqual(controller.layoutState.mode, .technicalIDE)
        panelCoordinator.presentCommandPalette()
        XCTAssertTrue(palette.activateCommand(.toggleViewMode))
        XCTAssertFalse(panelCoordinator.isPaletteActive)
        XCTAssertEqual(controller.layoutState.mode, .monospaceWriter)
        XCTAssertTrue(window.firstResponder === textView)

        let outlineBefore = controller.layoutState.isOutlineVisibleForCurrentMode
        panelCoordinator.presentCommandPalette()
        XCTAssertTrue(palette.activateCommand(.toggleOutline))
        XCTAssertEqual(controller.layoutState.isOutlineVisibleForCurrentMode, !outlineBefore)

        panelCoordinator.presentCommandPalette()
        XCTAssertTrue(palette.activateCommand(.openQuickSwitcher))
        XCTAssertEqual(panelCoordinator.sessionState.activeKind, .quickSwitcher)
        panelCoordinator.dismissActivePanel(restoreFocus: true)
        XCTAssertEqual(textView.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(textView.unsupportedAttributeAddedCount, 0)
    }

    func testCommandPaletteExecutesSaveToDisk() throws {
        let (controller, _, textView, archURL, _) = try makeCommandExecutionFixture(prefix: "galley-palette-save")
        let panelCoordinator = controller.panelCoordinator
        let palette = panelCoordinator.commandPalettePanel

        textView.insertText(
            "Appended.\n",
            replacementRange: NSRange(location: textView.galleyTextStorage.length, length: 0)
        )
        XCTAssertTrue(controller.isDocumentDirty)
        panelCoordinator.presentCommandPalette()
        XCTAssertTrue(palette.activateCommand(.saveDocument))
        let saveExpectation = expectation(description: "Save completes via Command Palette")
        Task { @MainActor in
            for _ in 0..<60 {
                if !controller.isDocumentDirty {
                    saveExpectation.fulfill()
                    return
                }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
        }
        wait(for: [saveExpectation], timeout: 3.0)
        let savedOnDisk = try String(contentsOf: archURL, encoding: .utf8)
        XCTAssertTrue(savedOnDisk.contains("Appended."))
    }

    func testKeymapOverrideReflectionAndSearchFieldCJKIMEProtection() throws {
        let tempDir = try makeTempDirectory(prefix: "galley-panel-keymap")
        let keymapURL = tempDir.appendingPathComponent("keymap.json")
        let json = """
        {
          "openQuickSwitcher": "Cmd+U",
          "openCommandPalette": "Cmd+Shift+L",
          "toggleViewMode": "Cmd+Shift+K"
        }
        """
        try Data(json.utf8).write(to: keymapURL)

        let builtMenu = MainMenuBuilder.loadAndBuild(keymapURL: keymapURL)
        XCTAssertTrue(builtMenu.diagnostics.isEmpty)

        let (controller, _, _) = try makeWindowAndCoordinator(
            builtMenu: builtMenu,
            initialMode: .technicalIDE
        )
        _ = controller.openScratchDocument(text: "# Keymap Test\n", title: "Keymap", chromeMode: .technicalIDE)

        let panelCoordinator = controller.panelCoordinator
        panelCoordinator.presentQuickSwitcher()
        panelCoordinator.dismissActivePanel(restoreFocus: true)

        panelCoordinator.presentCommandPalette()
        let palette = panelCoordinator.commandPalettePanel
        XCTAssertEqual(palette.keycapLabels(for: .openCommandPalette), ["⇧", "⌘", "L"])
        XCTAssertEqual(palette.keycapLabels(for: .toggleViewMode), ["⇧", "⌘", "K"])
        XCTAssertEqual(palette.keycapLabels(for: .openQuickSwitcher), ["⌘", "U"])
        panelCoordinator.dismissActivePanel(restoreFocus: true)

        let searchField = PanelSearchTextField(
            placeholder: "Search...",
            font: NSFont.systemFont(ofSize: 15)
        )
        var moveUpCalls = 0
        var moveDownCalls = 0
        var commitCalls = 0
        var cancelCalls = 0
        searchField.onMoveUp = { moveUpCalls += 1 }
        searchField.onMoveDown = { moveDownCalls += 1 }
        searchField.onCommit = { commitCalls += 1 }
        searchField.onCancel = { cancelCalls += 1 }

        let fieldEditor = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        PanelSearchTextField.configureFieldEditor(fieldEditor)
        XCTAssertFalse(fieldEditor.isAutomaticQuoteSubstitutionEnabled)
        XCTAssertFalse(fieldEditor.isAutomaticDashSubstitutionEnabled)
        XCTAssertFalse(fieldEditor.isAutomaticTextReplacementEnabled)
        XCTAssertFalse(fieldEditor.isAutomaticSpellingCorrectionEnabled)
        XCTAssertFalse(fieldEditor.smartInsertDeleteEnabled)

        fieldEditor.setMarkedText(
            "かんじ",
            selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertTrue(fieldEditor.hasMarkedText())

        let guardedSelectors: [Selector] = [
            #selector(NSResponder.moveUp(_:)),
            #selector(NSResponder.moveDown(_:)),
            #selector(NSResponder.insertNewline(_:)),
            #selector(NSResponder.cancelOperation(_:))
        ]
        for selector in guardedSelectors {
            XCTAssertFalse(
                searchField.control(searchField, textView: fieldEditor, doCommandBy: selector),
                "Selector \(selector) must pass through untouched during active IME marked text"
            )
        }
        XCTAssertEqual(moveUpCalls, 0)
        XCTAssertEqual(moveDownCalls, 0)
        XCTAssertEqual(commitCalls, 0)
        XCTAssertEqual(cancelCalls, 0)

        fieldEditor.unmarkText()
        XCTAssertFalse(fieldEditor.hasMarkedText())
        for selector in guardedSelectors {
            XCTAssertTrue(
                searchField.control(searchField, textView: fieldEditor, doCommandBy: selector),
                "Selector \(selector) must be handled once IME marked text commits"
            )
        }
        XCTAssertEqual(moveUpCalls, 1)
        XCTAssertEqual(moveDownCalls, 1)
        XCTAssertEqual(commitCalls, 1)
        XCTAssertEqual(cancelCalls, 1)
    }

    func testWorkspaceLifecycleDismissalSnapshotCacheReuseAndDisabledReasons() throws {
        let tempDir = try makeTempDirectory(prefix: "galley-panels-lifecycle")
        let repoA = tempDir.appendingPathComponent("repoA", isDirectory: true)
        let repoB = tempDir.appendingPathComponent("repoB", isDirectory: true)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoB, withIntermediateDirectories: true)
        let fileA = repoA.appendingPathComponent("alpha.md")
        let fileB = repoB.appendingPathComponent("beta.md")
        try Data("# Alpha\n".utf8).write(to: fileA)
        try Data("# Beta\n".utf8).write(to: fileB)

        let (controller, _, _) = try makeWindowAndCoordinator(initialMode: .technicalIDE)
        let panelCoordinator = controller.panelCoordinator

        _ = controller.openScratchDocument(text: "# Scratch\n", title: "Scratch", chromeMode: .technicalIDE)
        panelCoordinator.presentCommandPalette()
        let scratchSnap = panelCoordinator.commandPalettePanel.validationSnapshot
        XCTAssertTrue(scratchSnap.isEnabled(.saveDocument))
        XCTAssertEqual(scratchSnap.row(for: .saveDocument)?.subtitle, "Choose where to save this document")
        XCTAssertFalse(scratchSnap.isEnabled(.nextWorkspace))
        XCTAssertEqual(scratchSnap.row(for: .nextWorkspace)?.disabledReason, "Disabled · requires 2 workspaces")
        panelCoordinator.dismissActivePanel(restoreFocus: true)

        let sessionA = try controller.openWorkspace(at: repoA, initialFileURL: fileA)
        let sessionB = try controller.openWorkspace(at: repoB, initialFileURL: fileB)
        controller.workspaceCoordinator.waitForPendingWatcherStartups()
        let snapshotB = try XCTUnwrap(controller.worktreeSnapshot)

        let index1 = panelCoordinator.searchStore.index(for: sessionB.id, snapshot: snapshotB)
        let index2 = panelCoordinator.searchStore.index(for: sessionB.id, snapshot: snapshotB)
        XCTAssertEqual(index1.count, index2.count)
        XCTAssertTrue(panelCoordinator.searchStore.hasCachedIndex(for: sessionB.id))

        panelCoordinator.presentQuickSwitcher()
        XCTAssertTrue(panelCoordinator.isPaletteActive)
        _ = try controller.selectWorkspace(id: sessionA.id)
        XCTAssertFalse(panelCoordinator.isPaletteActive)

        panelCoordinator.presentCommandPalette()
        let multiSnap = panelCoordinator.commandPalettePanel.validationSnapshot
        XCTAssertTrue(multiSnap.isEnabled(.previousWorkspace))
        XCTAssertTrue(multiSnap.isEnabled(.nextWorkspace))
        XCTAssertTrue(multiSnap.isEnabled(.selectWorkspace1))
        XCTAssertTrue(multiSnap.isEnabled(.selectWorkspace2))
        XCTAssertTrue(multiSnap.isEnabled(.selectWorkspace3))
        XCTAssertFalse(multiSnap.isEnabled(.selectWorkspace4))
        XCTAssertEqual(
            multiSnap.row(for: .selectWorkspace4)?.disabledReason,
            "Disabled · requires 4 workspaces"
        )
        panelCoordinator.dismissActivePanel(restoreFocus: true)
    }

    func testQuickSwitcherCopyCleanupRecencyLabelsAndMatchSummary() throws {
        let now: TimeInterval = 1_700_000_000.0
        let tenMinAgo = now - 600.0

        func makeRow(visitCount: Int, lastVisitedAt: TimeInterval?) -> QuickSwitcherRowModel {
            QuickSwitcherRowModel(
                pathIndex: 0,
                relativePath: "docs/guide.md",
                fileName: "guide.md",
                directoryDisplay: "docs/",
                score: 100,
                fuzzyScore: 100,
                frecencyScore: visitCount > 0 ? 10 : 0,
                highlightByteOffsets: [],
                basenameByteOffset: 5,
                visitCount: visitCount,
                lastVisitedAt: lastVisitedAt,
                rankPosition: 1
            )
        }

        XCTAssertNil(makeRow(visitCount: 0, lastVisitedAt: nil).recencyLabelText(now: now))
        XCTAssertEqual(makeRow(visitCount: 1, lastVisitedAt: tenMinAgo).recencyLabelText(now: now), "10m ago")
        XCTAssertEqual(makeRow(visitCount: 1, lastVisitedAt: nil).recencyLabelText(now: now), "1×")
        XCTAssertEqual(makeRow(visitCount: 3, lastVisitedAt: tenMinAgo).recencyLabelText(now: now), "3× · 10m ago")
        XCTAssertEqual(makeRow(visitCount: 3, lastVisitedAt: nil).recencyLabelText(now: now), "3×")

        let sampleRow = makeRow(visitCount: 0, lastVisitedAt: nil)
        XCTAssertEqual(
            QuickSwitcherQuerySnapshot(
                query: "",
                rows: [sampleRow],
                totalIndexedPaths: 35_000,
                elapsedMilliseconds: 0.4,
                usedParallelExecution: false,
                stage1SurvivorCount: 35_000
            ).matchSummaryText,
            ""
        )
        XCTAssertEqual(
            QuickSwitcherQuerySnapshot(
                query: "   ",
                rows: [sampleRow],
                totalIndexedPaths: 35_000,
                elapsedMilliseconds: 0.4,
                usedParallelExecution: false,
                stage1SurvivorCount: 35_000
            ).matchSummaryText,
            ""
        )
        XCTAssertEqual(
            QuickSwitcherQuerySnapshot(
                query: "missing",
                rows: [],
                totalIndexedPaths: 35_000,
                elapsedMilliseconds: 0.4,
                usedParallelExecution: true,
                stage1SurvivorCount: 0
            ).matchSummaryText,
            "0 matches"
        )
        XCTAssertEqual(
            QuickSwitcherQuerySnapshot(
                query: "guide",
                rows: [sampleRow],
                totalIndexedPaths: 35_000,
                elapsedMilliseconds: 0.4,
                usedParallelExecution: false,
                stage1SurvivorCount: 1
            ).matchSummaryText,
            "1 match"
        )
        XCTAssertEqual(
            QuickSwitcherQuerySnapshot(
                query: "md",
                rows: [sampleRow],
                totalIndexedPaths: 35_000,
                elapsedMilliseconds: 0.4,
                usedParallelExecution: true,
                stage1SurvivorCount: 1_240
            ).matchSummaryText,
            "1,240 matches"
        )

        var paths: [String] = []
        paths.reserveCapacity(35_000)
        paths.append("docs/unique_single_target.md")
        paths.append("docs/visited_once.md")
        paths.append("docs/visited_thrice.md")
        for i in 3..<35_000 {
            paths.append("packages/pkg\(i % 50)/file_\(i).md")
        }

        var frecency = FrecencyTracker()
        frecency.recordVisits(path: "docs/visited_once.md", count: 1, at: tenMinAgo)
        frecency.recordVisits(path: "docs/visited_thrice.md", count: 3, at: tenMinAgo)
        let metadata: [String: FrecencyVisitMetadata] = [
            "docs/visited_once.md": FrecencyVisitMetadata(visitCount: 1, lastVisitedAt: tenMinAgo),
            "docs/visited_thrice.md": FrecencyVisitMetadata(visitCount: 3, lastVisitedAt: tenMinAgo)
        ]

        let panel = QuickSwitcherPanel(searchStore: WorkspaceFuzzySearchStore())
        panel.configureLayout(forParentFrame: NSRect(x: 0, y: 0, width: 1200, height: 760))
        panel.configureSearchSource(
            .directIndex(index: FuzzyIndex(paths: paths), frecency: frecency, visitMetadata: metadata)
        )
        panel.window.orderBack(nil)
        defer {
            panel.window.orderOut(nil)
            panel.window.close()
        }

        let forbiddenStrings = [
            "TextKit 2",
            "Quick Switcher",
            "Command Palette",
            "Focus:",
            "RESPONDER-VALIDATED",
            "NSUserInterfaceValidations",
            "2-Stage DP",
            "4-Core DP",
            "Unvisited",
            "★ Exact · #1",
            "★ Match · #1",
            "Search and run responder-validated commands"
        ]

        _ = panel.updateQuery("", now: now)
        panel.window.displayIfNeeded()
        XCTAssertTrue(panel.telemetryText.hasSuffix("· 35k"), "Unexpected telemetry: \(panel.telemetryText)")
        XCTAssertEqual(panel.footerHintsText, "↑↓ Navigate   ↵ Open   ⎋ Dismiss")
        XCTAssertEqual(panel.footerMatchSummaryText, "")

        let contentView = try XCTUnwrap(panel.window.contentView)
        XCTAssertTrue(collectViews(ofType: PanelBadgePillView.self, in: contentView).isEmpty)
        let unfilteredStrings = collectViewHierarchyStrings(in: contentView)
        for forbidden in forbiddenStrings {
            XCTAssertFalse(
                unfilteredStrings.contains(where: { $0.contains(forbidden) }),
                "Forbidden string '\(forbidden)' in unfiltered Quick Switcher: \(unfilteredStrings)"
            )
        }

        let singleSnap = panel.updateQuery("unique_single_target", now: now)
        panel.window.displayIfNeeded()
        XCTAssertEqual(singleSnap.rows.count, 1)
        XCTAssertEqual(panel.footerMatchSummaryText, "1 match")

        let visitedSnap = panel.updateQuery("visited_", now: now)
        panel.window.displayIfNeeded()
        XCTAssertEqual(visitedSnap.rows.count, 2)
        XCTAssertEqual(panel.footerMatchSummaryText, "2 matches")
        let visitedLabels = Set(visitedSnap.rows.compactMap { $0.recencyLabelText(now: now) })
        XCTAssertEqual(visitedLabels, ["10m ago", "3× · 10m ago"])

        let manySnap = panel.updateQuery("file_", now: now)
        panel.window.displayIfNeeded()
        XCTAssertGreaterThan(manySnap.stage1SurvivorCount, 1_000)
        XCTAssertTrue(panel.footerMatchSummaryText.contains(","))
        XCTAssertTrue(panel.footerMatchSummaryText.hasSuffix(" matches"))

        let filteredStrings = collectViewHierarchyStrings(in: contentView)
        for forbidden in forbiddenStrings {
            XCTAssertFalse(
                filteredStrings.contains(where: { $0.contains(forbidden) }),
                "Forbidden string '\(forbidden)' in filtered Quick Switcher: \(filteredStrings)"
            )
        }

        let emptySnap = panel.updateQuery("zzzz_no_matching_path_ever", now: now)
        panel.window.displayIfNeeded()
        XCTAssertTrue(emptySnap.rows.isEmpty)
        XCTAssertEqual(panel.footerMatchSummaryText, "0 matches")
    }

    func testCommandPaletteCopyCleanupLayoutAndFooterCounts() throws {
        let (repoDir, archURL) = try makeParityRepoFixture(prefix: "galley-palette-cleanup")
        let (controller, _, _) = try makeWindowAndCoordinator(initialMode: .technicalIDE)
        let window = try XCTUnwrap(controller.window)

        _ = try controller.openWorkspace(at: repoDir, initialFileURL: archURL)
        window.makeFirstResponder(controller.editorController.textView)

        let panelCoordinator = controller.panelCoordinator
        panelCoordinator.presentCommandPalette()
        defer {
            panelCoordinator.dismissActivePanel(restoreFocus: true)
        }

        let palette = panelCoordinator.commandPalettePanel
        let snapshot = palette.validationSnapshot
        XCTAssertEqual(palette.footerHintsText, "↑↓ Navigate   ↵ Run   ⎋ Dismiss")
        XCTAssertEqual(
            snapshot.row(for: .openCommandPalette)?.subtitle,
            "Search and run commands"
        )
        XCTAssertEqual(
            palette.footerStatusText,
            snapshot.enabledCount == 1 ? "1 command" : "\(snapshot.enabledCount) commands"
        )

        let contentView = try XCTUnwrap(palette.window.contentView)
        for row in 0..<palette.tableView.numberOfRows {
            _ = palette.tableView.view(atColumn: 0, row: row, makeIfNecessary: true)
        }
        palette.window.layoutIfNeeded()
        palette.window.displayIfNeeded()

        XCTAssertTrue(
            collectViews(ofType: PanelBadgePillView.self, in: contentView, excludingSubtreeOf: palette.tableView).isEmpty
        )

        let allStrings = collectViewHierarchyStrings(in: contentView)
        let globalForbidden = [
            "TextKit 2",
            "⌘T Quick Switcher",
            "⇧⌘P Command Palette",
            "Focus:",
            "RESPONDER-VALIDATED",
            "NSUserInterfaceValidations",
            "2-Stage DP",
            "4-Core DP",
            "Unvisited",
            "★ Exact · #1",
            "★ Match · #1",
            "Search and run responder-validated commands",
            "Enabled"
        ]
        for forbidden in globalForbidden {
            XCTAssertFalse(
                allStrings.contains(where: { $0.contains(forbidden) }),
                "Forbidden string '\(forbidden)' in Command Palette: \(allStrings)"
            )
        }

        let chromeOnlyStrings = collectViewHierarchyStrings(in: contentView, excludingSubtreeOf: palette.tableView)
        for pillCopy in ["Quick Switcher", "Command Palette"] {
            XCTAssertFalse(
                chromeOnlyStrings.contains(where: { $0.contains(pillCopy) }),
                "Unexpected pill text '\(pillCopy)' in Command Palette chrome: \(chromeOnlyStrings)"
            )
        }

        let allViews = collectViews(ofType: NSView.self, in: contentView)
        XCTAssertFalse(
            allViews.contains(where: { $0.accessibilityIdentifier() == "galley.panel.commandPalette.focusBadge" })
        )
        let scrollView = try XCTUnwrap(palette.tableView.enclosingScrollView)
        XCTAssertEqual(scrollView.frame.minY, 63, accuracy: 0.5)

        let singleFiltered = palette.updateQuery("Open File")
        XCTAssertEqual(singleFiltered.filter(\.isEnabled).count, 1)
        XCTAssertEqual(palette.footerStatusText, "1 command")

        let multiFiltered = palette.updateQuery("Open")
        let multiEnabled = multiFiltered.filter(\.isEnabled).count
        XCTAssertGreaterThan(multiEnabled, 1)
        XCTAssertEqual(palette.footerStatusText, "\(multiEnabled) commands")

        let emptyFiltered = palette.updateQuery("zzzz_no_matching_command")
        XCTAssertTrue(emptyFiltered.isEmpty)
        XCTAssertEqual(palette.footerStatusText, "0 matches")
    }

    func testCommandPaletteExecutesAppearanceCommandsAndUpdatesMenuCheckmarks() throws {
        let defaults = try makeTestDefaults()

        var appliedAppearanceNames: [NSAppearance.Name?] = []
        let appearanceController = AppearanceController(userDefaults: defaults) { appearance in
            appliedAppearanceNames.append(appearance?.name)
        }

        let (controller, coordinator, _) = try makeWindowAndCoordinator(
            initialMode: .technicalIDE,
            appearanceController: appearanceController
        )
        let panelCoordinator = controller.panelCoordinator
        let palette = panelCoordinator.commandPalettePanel

        let systemItem = try XCTUnwrap(coordinator.builtMainMenu.menuItem(for: .setAppearanceSystem))
        let lightItem = try XCTUnwrap(coordinator.builtMainMenu.menuItem(for: .setAppearanceLight))
        let darkItem = try XCTUnwrap(coordinator.builtMainMenu.menuItem(for: .setAppearanceDark))

        panelCoordinator.presentCommandPalette()
        let filtered = palette.updateQuery("Appearance")
        XCTAssertEqual(
            Set(filtered.map(\.descriptor.id)),
            [.setAppearanceSystem, .setAppearanceLight, .setAppearanceDark]
        )
        XCTAssertTrue(filtered.allSatisfy(\.isEnabled))
        XCTAssertTrue(palette.activateCommand(.setAppearanceLight))
        XCTAssertFalse(panelCoordinator.isPaletteActive)
        XCTAssertEqual(appearanceController.preference, .light)
        XCTAssertEqual(appliedAppearanceNames.last, .some(.aqua))
        XCTAssertEqual(systemItem.state, .off)
        XCTAssertEqual(lightItem.state, .on)
        XCTAssertEqual(darkItem.state, .off)

        panelCoordinator.presentCommandPalette()
        XCTAssertTrue(palette.activateCommand(.setAppearanceDark))
        XCTAssertEqual(appearanceController.preference, .dark)
        XCTAssertEqual(appliedAppearanceNames.last, .some(.darkAqua))
        XCTAssertEqual(systemItem.state, .off)
        XCTAssertEqual(lightItem.state, .off)
        XCTAssertEqual(darkItem.state, .on)

        panelCoordinator.presentCommandPalette()
        XCTAssertTrue(palette.activateCommand(.setAppearanceSystem))
        XCTAssertEqual(appearanceController.preference, .system)
        XCTAssertEqual(appliedAppearanceNames.last, .some(nil))
        XCTAssertEqual(systemItem.state, .on)
        XCTAssertEqual(lightItem.state, .off)
        XCTAssertEqual(darkItem.state, .off)
    }
}
