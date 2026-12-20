import AppKit
import Foundation
import GalleyCore
import QuartzCore
import XCTest
@testable import GalleyApp

@MainActor
final class WorkspaceTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func makeTempDirectory(prefix: String = "galley-workspace-tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeMarkdownDocument(workspaceNumber: Int, lineCount: Int = 360) -> String {
        var lines: [String] = []
        lines.reserveCapacity(lineCount)
        lines.append("# Workspace \(workspaceNumber) Overview")
        lines.append("")
        for line in 3...lineCount {
            if line % 40 == 0 {
                lines.append("## Workspace \(workspaceNumber) Section \(line / 40)")
            } else if line % 20 == 0 {
                lines.append("> Workspace \(workspaceNumber) note at line \(line) with *italic* text.")
            } else if line % 6 == 0 {
                lines.append("")
            } else {
                lines.append(
                    "Workspace \(workspaceNumber) line \(line) with **bold**, `code_\(workspaceNumber)`, and [link](https://example.com/\(workspaceNumber)/\(line))."
                )
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func makeWindowController(
        initialMode: EditorChromeMode = .technicalIDE,
        sessionStore: SessionStore? = nil,
        warmCapacity: Int = WarmWorkspaceCache.defaultWarmCapacity,
        autoWatchFiles: Bool = false
    ) throws -> MainWindowController {
        _ = NSApplication.shared
        let store: SessionStore
        if let sessionStore {
            store = sessionStore
        } else {
            let dir = try makeTempDirectory(prefix: "galley-session-store")
            store = SessionStore(fileURL: dir.appendingPathComponent("session.json"))
        }

        let controller = MainWindowController(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            initialMode: initialMode,
            autoWatchFiles: autoWatchFiles,
            sessionStore: store,
            warmCapacity: warmCapacity
        )
        controller.window?.orderBack(nil)
        addTeardownBlock {
            Task { @MainActor in
                controller.shutdownWorkspaces()
                controller.window?.orderOut(nil)
                controller.close()
            }
        }
        return controller
    }

    private func scrollToLine(
        _ oneBasedLine: Int,
        in controller: MainWindowController
    ) throws -> (scrollY: CGFloat, selection: NSRange) {
        let window = try XCTUnwrap(controller.window)
        let editor = controller.editorController
        let bridge = editor.documentState.engine.bridge
        let clampedLine = min(max(1, oneBasedLine), max(1, bridge.lineCount))
        let lineIdx = try XCTUnwrap(DocumentLineIndex(oneBased: clampedLine))
        let lineRange = try XCTUnwrap(bridge.lineUTF16Range(for: lineIdx))
        let caretLoc = min(lineRange.lowerBound.rawValue + 4, editor.textView.galleyTextStorage.length)
        let sel = NSRange(location: caretLoc, length: 0)

        editor.setSelection(sel)
        editor.textView.scrollRangeToVisible(sel)
        window.layoutIfNeeded()
        editor.layoutVisibleViewport()
        window.displayIfNeeded()
        CATransaction.flush()

        return (
            scrollY: editor.scrollView.contentView.bounds.origin.y,
            selection: editor.textView.selectedRange()
        )
    }

    private func synthesizeKeyEvent(
        characters: String,
        modifiers: NSEvent.ModifierFlags,
        windowNumber: Int
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: 0
            )
        )
    }

    func testLRUCapSixEvictsAndRehydratesWithExactScrollSelectionUndoAndZeroDiskRead() throws {
        let controller = try makeWindowController(warmCapacity: 6)
        let window = try XCTUnwrap(controller.window)

        var dirs: [URL] = []
        var originalTexts: [String] = []
        var expectedTokens: [String] = []
        var expectedScrollYs: [CGFloat] = []
        var expectedSelections: [NSRange] = []
        var workspaceIDs: [WorkspaceID] = []

        for index in 1...8 {
            let dir = try makeTempDirectory(prefix: "galley-ws-\(index)")
            let text = makeMarkdownDocument(workspaceNumber: index, lineCount: 360)
            let fileURL = dir.appendingPathComponent("README.md")
            try text.write(to: fileURL, atomically: true, encoding: .utf8)

            let session = try controller.openWorkspace(at: dir)
            let targetLine = 60 + index * 32
            let positioned = try scrollToLine(targetLine, in: controller)

            let token = "[WS\(index)_UNSAVED] "
            controller.editorController.textView.insertText(
                token,
                replacementRange: positioned.selection
            )
            controller.editorController.textView.breakUndoCoalescing()
            window.layoutIfNeeded()
            controller.editorController.layoutVisibleViewport()
            window.displayIfNeeded()

            let scrollY = controller.editorController.scrollView.contentView.bounds.origin.y
            let selection = controller.editorController.textView.selectedRange()
            XCTAssertGreaterThan(scrollY, 200.0, "Workspace \(index) should be scrolled")
            XCTAssertTrue(controller.isDocumentDirty, "Workspace \(index) should be dirty")

            dirs.append(dir)
            originalTexts.append(text)
            expectedTokens.append(token)
            expectedScrollYs.append(scrollY)
            expectedSelections.append(selection)
            workspaceIDs.append(session.id)
        }

        XCTAssertEqual(controller.workspaces.count, 8)
        XCTAssertEqual(controller.warmCacheStats.warmCount, 6)
        XCTAssertEqual(controller.warmCacheStats.warmCapacity, 6)
        XCTAssertEqual(controller.warmCacheStats.evictions, 2)
        XCTAssertEqual(controller.warmCacheStats.shellAllocations, 8)
        XCTAssertEqual(controller.warmCacheStats.shellRecycles, 0)

        XCTAssertTrue(controller.workspaces[0].isDehydrated)
        XCTAssertTrue(controller.workspaces[1].isDehydrated)
        XCTAssertEqual(controller.workspaces[0].dehydratedState?.detachedEditorController.textView.galleyTextStorage.length, 0)
        XCTAssertNil(controller.workspaces[0].dehydratedState?.detachedEditorController.scrollView.documentView)
        for idx in 2..<8 {
            XCTAssertTrue(controller.workspaces[idx].isWarm, "Workspace \(idx + 1) should be warm")
        }

        let rehydrateMetrics1 = try controller.selectWorkspace(id: workspaceIDs[0])
        window.layoutIfNeeded()
        controller.editorController.layoutVisibleViewport()
        window.displayIfNeeded()

        XCTAssertFalse(rehydrateMetrics1.wasWarmHit)
        XCTAssertTrue(rehydrateMetrics1.reusedPooledShell)
        XCTAssertEqual(rehydrateMetrics1.evictedWorkspaceId, workspaceIDs[2])
        XCTAssertTrue(controller.workspaces[0].isWarm)
        XCTAssertTrue(controller.workspaces[2].isDehydrated)
        XCTAssertEqual(controller.warmCacheStats.shellAllocations, 8)
        XCTAssertEqual(controller.warmCacheStats.shellRecycles, 1)

        let ws1Text = controller.editorController.textView.galleyTextStorage.string
        XCTAssertTrue(ws1Text.contains(expectedTokens[0]), "Unsaved edit must survive eviction from hot UTF8GapBuffer")
        XCTAssertEqual(
            controller.editorController.scrollView.contentView.bounds.origin.y,
            expectedScrollYs[0],
            accuracy: 0.5
        )
        XCTAssertEqual(controller.editorController.textView.selectedRange(), expectedSelections[0])
        XCTAssertTrue(controller.isDocumentDirty)
        XCTAssertEqual(controller.editorController.textView.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(controller.editorController.textView.unsupportedAttributeAddedCount, 0)
        XCTAssertTrue(controller.editorController.textView.hasEmptyRenderingAttributes())

        let ws1Undo = try XCTUnwrap(
            controller.editorController.undoManager(for: controller.editorController.textView)
        )
        XCTAssertTrue(ws1Undo.canUndo)
        ws1Undo.undo()
        XCTAssertEqual(controller.editorController.textView.galleyTextStorage.string, originalTexts[0])
        XCTAssertFalse(controller.isDocumentDirty, "Undoing rehydrated edit back to base should clear dirty flag")

        XCTAssertTrue(ws1Undo.canRedo)
        ws1Undo.redo()
        XCTAssertTrue(controller.editorController.textView.galleyTextStorage.string.contains(expectedTokens[0]))
        XCTAssertTrue(controller.isDocumentDirty)

        let rehydrateMetrics2 = try controller.selectWorkspace(id: workspaceIDs[1])
        XCTAssertFalse(rehydrateMetrics2.wasWarmHit)
        XCTAssertTrue(rehydrateMetrics2.reusedPooledShell)
        XCTAssertTrue(controller.editorController.textView.galleyTextStorage.string.contains(expectedTokens[1]))
        XCTAssertFalse(controller.editorController.textView.galleyTextStorage.string.contains(expectedTokens[0]))
        XCTAssertEqual(
            controller.editorController.scrollView.contentView.bounds.origin.y,
            expectedScrollYs[1],
            accuracy: 0.5
        )
        XCTAssertEqual(controller.editorController.textView.selectedRange(), expectedSelections[1])

        let warmMetrics1 = try controller.selectWorkspace(id: workspaceIDs[0])
        XCTAssertTrue(warmMetrics1.wasWarmHit)
        XCTAssertNil(warmMetrics1.evictedWorkspaceId)
        XCTAssertEqual(warmMetrics1.scrollDeltaPoints, 0, accuracy: 0.5)
        XCTAssertTrue(controller.editorController.textView.galleyTextStorage.string.contains(expectedTokens[0]))
    }

    func testReattachedPooledShellPreservesAllTextKit2InvariantsAndInteractiveEditing() throws {
        let controller = try makeWindowController(warmCapacity: 1)
        let window = try XCTUnwrap(controller.window)

        let dir1 = try makeTempDirectory(prefix: "galley-pool-1")
        let dir2 = try makeTempDirectory(prefix: "galley-pool-2")
        let text1 = "# First\n\nParagraph with **bold text** and `inline` plus [link](https://example.com).\n"
        let text2 = "# Second\n\nAnother line with **strong** and *italic* markers.\n"
        try text1.write(to: dir1.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try text2.write(to: dir2.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        let ws1 = try controller.openWorkspace(at: dir1)
        let ws2 = try controller.openWorkspace(at: dir2)

        XCTAssertEqual(controller.warmCacheStats.shellAllocations, 2)
        XCTAssertEqual(controller.warmCacheStats.evictions, 1)
        XCTAssertEqual(ws1.dehydratedState?.detachedEditorController.textView.galleyTextStorage.length, 0)
        XCTAssertNil(ws1.dehydratedState?.detachedEditorController.scrollView.documentView)

        for cycle in 1...5 {
            let target = (cycle % 2 == 1) ? ws1 : ws2
            let metrics = try controller.selectWorkspace(id: target.id)
            XCTAssertFalse(metrics.wasWarmHit)
            XCTAssertTrue(metrics.reusedPooledShell)

            let editor = controller.editorController
            let textView = editor.textView
            window.layoutIfNeeded()
            editor.layoutVisibleViewport()
            window.displayIfNeeded()

            XCTAssertTrue(textView.textLayoutManager === textView.galleyTextLayoutManager)
            XCTAssertTrue(textView.textContentStorage === textView.galleyContentStorage)
            XCTAssertEqual(
                textView.galleyTextStorage.length,
                editor.documentState.engine.bridge.utf16CodeUnitCount
            )
            XCTAssertEqual(textView.willSwitchToNSLayoutManagerCount, 0)
            XCTAssertEqual(textView.unsupportedAttributeAddedCount, 0)
            XCTAssertTrue(textView.hasEmptyRenderingAttributes())

            editor.setSelection(NSRange(location: 0, length: 0))
            editor.layoutVisibleViewport()
            let boldSpan = try XCTUnwrap(
                editor.documentState.currentPlan.concealedSpans.first(where: { $0.kind == .strongEmphasis })
            )
            let collapsedWidth = editor.concealedWidth(for: boldSpan.range.nsRange)
            XCTAssertLessThanOrEqual(collapsedWidth, 0.05)

            let insideBold = boldSpan.ownerNodeRange.lowerBound.rawValue + boldSpan.ownerNodeRange.length / 2
            editor.setSelection(NSRange(location: insideBold, length: 0))
            editor.layoutVisibleViewport()
            let revealedWidth = editor.concealedWidth(for: boldSpan.range.nsRange)
            XCTAssertGreaterThan(revealedWidth, 1.0)

            let beforeEdit = textView.galleyTextStorage.string
            textView.insertText("CYCLE\(cycle) ", replacementRange: NSRange(location: 0, length: 0))
            XCTAssertTrue(textView.galleyTextStorage.string.hasPrefix("CYCLE\(cycle) "))
            XCTAssertEqual(textView.willSwitchToNSLayoutManagerCount, 0)
            XCTAssertEqual(textView.unsupportedAttributeAddedCount, 0)
            XCTAssertTrue(textView.hasEmptyRenderingAttributes())

            let undoManager = try XCTUnwrap(editor.undoManager(for: textView))
            undoManager.undo()
            XCTAssertEqual(textView.galleyTextStorage.string, beforeEdit)
        }

        XCTAssertEqual(controller.warmCacheStats.shellAllocations, 2)
        XCTAssertGreaterThanOrEqual(controller.warmCacheStats.shellRecycles, 5)

        let recyclesBeforeClose = controller.warmCacheStats.shellRecycles
        _ = try controller.closeWorkspace(id: ws2.id)
        XCTAssertEqual(controller.warmCacheStats.pooledShellCount, 1)

        let dir3 = try makeTempDirectory(prefix: "galley-pool-3")
        try "# Third\n\nReuses closed shell with **bold**.\n"
            .write(to: dir3.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        _ = try controller.openWorkspace(at: dir3)
        XCTAssertEqual(controller.warmCacheStats.shellAllocations, 2, "New workspace must reuse closed shell from pool")
        XCTAssertEqual(controller.warmCacheStats.pooledShellCount, 0)
        XCTAssertEqual(controller.warmCacheStats.shellRecycles, recyclesBeforeClose + 1)
        XCTAssertEqual(controller.editorController.textView.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(controller.editorController.textView.unsupportedAttributeAddedCount, 0)
        XCTAssertTrue(controller.editorController.textView.hasEmptyRenderingAttributes())
    }

    func testMultiStepUndoAndRedoAcrossEvictionRehydration() throws {
        let controller = try makeWindowController(warmCapacity: 1)

        let dir1 = try makeTempDirectory(prefix: "galley-undo-1")
        let dir2 = try makeTempDirectory(prefix: "galley-undo-2")
        let baseText = "# Base\n\nOriginal line.\n"
        try baseText.write(to: dir1.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "# Other\n".write(to: dir2.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        let ws1 = try controller.openWorkspace(at: dir1)
        let textView = controller.editorController.textView
        let undoManager = try XCTUnwrap(controller.editorController.undoManager(for: textView))

        undoManager.groupsByEvent = false

        undoManager.beginUndoGrouping()
        textView.insertText("ONE ", replacementRange: NSRange(location: 8, length: 0))
        undoManager.endUndoGrouping()

        undoManager.beginUndoGrouping()
        textView.insertText("TWO ", replacementRange: NSRange(location: 12, length: 0))
        undoManager.endUndoGrouping()

        undoManager.beginUndoGrouping()
        textView.insertText("THREE ", replacementRange: NSRange(location: 16, length: 0))
        undoManager.endUndoGrouping()

        XCTAssertEqual(textView.galleyTextStorage.string, "# Base\n\nONE TWO THREE Original line.\n")

        undoManager.undo()
        XCTAssertEqual(textView.galleyTextStorage.string, "# Base\n\nONE TWO Original line.\n")
        XCTAssertTrue(undoManager.canUndo)
        XCTAssertTrue(undoManager.canRedo)
        undoManager.groupsByEvent = true

        _ = try controller.openWorkspace(at: dir2)
        XCTAssertTrue(ws1.isDehydrated)

        _ = try controller.selectWorkspace(id: ws1.id)
        XCTAssertTrue(ws1.isWarm)

        let rehydratedView = controller.editorController.textView
        let rehydratedUndo = try XCTUnwrap(controller.editorController.undoManager(for: rehydratedView))
        XCTAssertEqual(rehydratedView.galleyTextStorage.string, "# Base\n\nONE TWO Original line.\n")
        XCTAssertTrue(controller.isDocumentDirty)
        XCTAssertTrue(rehydratedUndo.canUndo)
        XCTAssertTrue(rehydratedUndo.canRedo)

        rehydratedUndo.redo()
        XCTAssertEqual(rehydratedView.galleyTextStorage.string, "# Base\n\nONE TWO THREE Original line.\n")
        XCTAssertFalse(rehydratedUndo.canRedo)

        rehydratedUndo.undo()
        XCTAssertEqual(rehydratedView.galleyTextStorage.string, "# Base\n\nONE TWO Original line.\n")
        XCTAssertTrue(controller.isDocumentDirty)

        rehydratedUndo.undo()
        XCTAssertEqual(rehydratedView.galleyTextStorage.string, "# Base\n\nONE Original line.\n")
        XCTAssertTrue(controller.isDocumentDirty)

        rehydratedUndo.undo()
        XCTAssertEqual(rehydratedView.galleyTextStorage.string, baseText)
        XCTAssertFalse(controller.isDocumentDirty)

        rehydratedUndo.redo()
        rehydratedUndo.redo()
        XCTAssertEqual(rehydratedView.galleyTextStorage.string, "# Base\n\nONE TWO Original line.\n")
        XCTAssertTrue(controller.isDocumentDirty)
    }

    func testEvictionAndRehydrationPreservesConflictBannerAndDiffState() throws {
        let controller = try makeWindowController(warmCapacity: 1)

        let dir1 = try makeTempDirectory(prefix: "galley-conflict-1")
        let dir2 = try makeTempDirectory(prefix: "galley-conflict-2")
        let file1 = dir1.appendingPathComponent("README.md")
        try "# Local\n\nBody.\n".write(to: file1, atomically: true, encoding: .utf8)
        try "# Other\n".write(to: dir2.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        let ws1 = try controller.openWorkspace(at: dir1)
        controller.editorController.textView.insertText(
            "Local edit ",
            replacementRange: NSRange(location: 9, length: 0)
        )
        let externalDiskText = "# External Disk Change\n\nBody.\n"
        controller.editorController.handleWatcherEvent(
            .documentReloaded(
                url: file1,
                outcome: .conflictDetected(
                    diskInode: 4242,
                    diskSHA256: Data([0xDE, 0xAD]),
                    diskText: externalDiskText
                ),
                state: .conflict(
                    baseInode: 1,
                    diskInode: 4242,
                    diskSHA256: Data([0xDE, 0xAD])
                )
            )
        )
        XCTAssertTrue(controller.hasDocumentConflict)
        XCTAssertFalse(controller.editorController.conflictBannerView.isHidden)

        _ = try controller.openWorkspace(at: dir2)
        XCTAssertTrue(ws1.isDehydrated)

        _ = try controller.selectWorkspace(id: ws1.id)
        XCTAssertTrue(controller.hasDocumentConflict)
        XCTAssertFalse(controller.editorController.conflictBannerView.isHidden)
        XCTAssertEqual(controller.editorController.conflictBannerState.details?.diskText, externalDiskText)
        XCTAssertTrue(controller.editorController.textView.galleyTextStorage.string.contains("Local edit "))

        controller.editorController.keepMyEdits()
        XCTAssertFalse(controller.hasDocumentConflict)
        XCTAssertTrue(controller.isDocumentDirty)
        XCTAssertTrue(controller.editorController.conflictBannerView.isHidden)
    }

    func testEvictionDoesNotClobberSharedDocumentIORegistration() throws {
        let controller = try makeWindowController(warmCapacity: 2)

        let dir = try makeTempDirectory(prefix: "galley-shared-io")
        let readmeURL = dir.appendingPathComponent("README.md")
        try "# Shared\n".write(to: readmeURL, atomically: true, encoding: .utf8)

        let otherDir = try makeTempDirectory(prefix: "galley-shared-io-other")
        try "# Other\n".write(to: otherDir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        let dirWorkspace = try controller.openWorkspace(at: dir)
        let fileWorkspace = try controller.openStandaloneFile(at: readmeURL)
        XCTAssertEqual(controller.workspaces.count, 2)
        XCTAssertNotNil(controller.workspaceCoordinator.documentIO.syncState(for: readmeURL))

        _ = try controller.openWorkspace(at: otherDir)
        XCTAssertTrue(dirWorkspace.isDehydrated)
        XCTAssertTrue(fileWorkspace.isWarm)

        XCTAssertNotNil(controller.workspaceCoordinator.documentIO.syncState(for: readmeURL))
    }

    func testWorkspaceKeyboardShortcutsResponderActionsAndValidationGating() throws {
        let controller = try makeWindowController(warmCapacity: 6)
        let window = try XCTUnwrap(controller.window)

        let select1Item = NSMenuItem(title: "1", action: #selector(MainWindowController.selectWorkspace1(_:)), keyEquivalent: "1")
        let select2Item = NSMenuItem(title: "2", action: #selector(MainWindowController.selectWorkspace2(_:)), keyEquivalent: "2")
        let select3Item = NSMenuItem(title: "3", action: #selector(MainWindowController.selectWorkspace3(_:)), keyEquivalent: "3")
        let select9Item = NSMenuItem(title: "9", action: #selector(MainWindowController.selectWorkspace9(_:)), keyEquivalent: "9")
        let prevItem = NSMenuItem(title: "Prev", action: #selector(MainWindowController.previousWorkspace(_:)), keyEquivalent: "[")
        let nextItem = NSMenuItem(title: "Next", action: #selector(MainWindowController.nextWorkspace(_:)), keyEquivalent: "]")
        let closeItem = NSMenuItem(title: "Close", action: #selector(MainWindowController.closeWorkspace(_:)), keyEquivalent: "w")

        XCTAssertFalse(controller.validateUserInterfaceItem(select1Item))
        XCTAssertFalse(controller.validateUserInterfaceItem(prevItem))
        XCTAssertFalse(controller.validateUserInterfaceItem(nextItem))
        XCTAssertFalse(controller.validateUserInterfaceItem(closeItem))

        let dir1 = try makeTempDirectory(prefix: "galley-keys-1")
        try "# One\n".write(to: dir1.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let ws1 = try controller.openWorkspace(at: dir1)

        XCTAssertTrue(controller.validateUserInterfaceItem(select1Item))
        XCTAssertFalse(controller.validateUserInterfaceItem(select2Item))
        XCTAssertFalse(controller.validateUserInterfaceItem(prevItem))
        XCTAssertFalse(controller.validateUserInterfaceItem(nextItem))
        XCTAssertTrue(controller.validateUserInterfaceItem(closeItem))

        let dir2 = try makeTempDirectory(prefix: "galley-keys-2")
        try "# Two\n".write(to: dir2.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let ws2 = try controller.openWorkspace(at: dir2)

        let dir3 = try makeTempDirectory(prefix: "galley-keys-3")
        try "# Three\n".write(to: dir3.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let ws3 = try controller.openWorkspace(at: dir3)

        XCTAssertTrue(controller.validateUserInterfaceItem(select1Item))
        XCTAssertTrue(controller.validateUserInterfaceItem(select2Item))
        XCTAssertTrue(controller.validateUserInterfaceItem(select3Item))
        XCTAssertFalse(controller.validateUserInterfaceItem(select9Item))
        XCTAssertTrue(controller.validateUserInterfaceItem(prevItem))
        XCTAssertTrue(controller.validateUserInterfaceItem(nextItem))
        XCTAssertTrue(controller.validateUserInterfaceItem(closeItem))

        controller.selectWorkspace1(nil)
        XCTAssertEqual(controller.activeWorkspaceId, ws1.id)
        controller.selectWorkspace3(nil)
        XCTAssertEqual(controller.activeWorkspaceId, ws3.id)
        controller.nextWorkspace(nil)
        XCTAssertEqual(controller.activeWorkspaceId, ws1.id)
        controller.previousWorkspace(nil)
        XCTAssertEqual(controller.activeWorkspaceId, ws3.id)

        let cmd2 = try synthesizeKeyEvent(characters: "2", modifiers: [.command], windowNumber: window.windowNumber)
        XCTAssertTrue(controller.chromeRootView.performKeyEquivalent(with: cmd2))
        XCTAssertEqual(controller.activeWorkspaceId, ws2.id)

        let cmdShiftOpenBracket = try synthesizeKeyEvent(
            characters: "[",
            modifiers: [.command, .shift],
            windowNumber: window.windowNumber
        )
        XCTAssertTrue(controller.chromeRootView.performKeyEquivalent(with: cmdShiftOpenBracket))
        XCTAssertEqual(controller.activeWorkspaceId, ws1.id)

        let cmdShiftCloseBrace = try synthesizeKeyEvent(
            characters: "}",
            modifiers: [.command, .shift],
            windowNumber: window.windowNumber
        )
        XCTAssertTrue(controller.chromeRootView.performKeyEquivalent(with: cmdShiftCloseBrace))
        XCTAssertEqual(controller.activeWorkspaceId, ws2.id)

        let cmd9 = try synthesizeKeyEvent(characters: "9", modifiers: [.command], windowNumber: window.windowNumber)
        XCTAssertFalse(controller.chromeRootView.performKeyEquivalent(with: cmd9))

        let cmdW = try synthesizeKeyEvent(characters: "w", modifiers: [.command], windowNumber: window.windowNumber)
        XCTAssertTrue(controller.chromeRootView.performKeyEquivalent(with: cmdW))
        XCTAssertEqual(controller.workspaces.count, 2)
        XCTAssertEqual(controller.activeWorkspaceId, ws3.id)

        XCTAssertTrue(controller.chromeRootView.performKeyEquivalent(with: cmdW))
        XCTAssertEqual(controller.workspaces.count, 1)
        XCTAssertEqual(controller.activeWorkspaceId, ws1.id)

        XCTAssertTrue(controller.chromeRootView.performKeyEquivalent(with: cmdW))
        XCTAssertEqual(controller.workspaces.count, 0)
        XCTAssertNil(controller.activeWorkspaceId)
        XCTAssertFalse(controller.validateUserInterfaceItem(closeItem))
        XCTAssertFalse(controller.chromeRootView.performKeyEquivalent(with: cmdW))
    }

    func testStandaloneFilesCoexistWithDirectoryWorkspacesAndIdempotentReopenDeduplicates() throws {
        let controller = try makeWindowController(warmCapacity: 6)

        let dirA = try makeTempDirectory(prefix: "galley-coexist-a")
        try "# Dir A\n".write(to: dirA.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        let standaloneDir = try makeTempDirectory(prefix: "galley-coexist-standalone")
        let standaloneFile = standaloneDir.appendingPathComponent("notes.md")
        try "# Standalone Notes\n".write(to: standaloneFile, atomically: true, encoding: .utf8)

        let dirC = try makeTempDirectory(prefix: "galley-coexist-c")
        try "# Dir C\n".write(to: dirC.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        let wsA = try controller.openWorkspace(at: dirA)
        XCTAssertEqual(controller.layoutState.mode, .technicalIDE)

        let wsB = try controller.openStandaloneFile(at: standaloneFile)
        XCTAssertEqual(controller.layoutState.mode, .monospaceWriter)

        let wsC = try controller.openWorkspace(at: dirC)
        XCTAssertEqual(controller.layoutState.mode, .technicalIDE)
        XCTAssertEqual(controller.workspaces.count, 3)

        let reopenedA = try controller.openWorkspace(at: dirA)
        XCTAssertEqual(reopenedA.id, wsA.id)
        XCTAssertEqual(controller.workspaces.count, 3)
        XCTAssertEqual(controller.activeWorkspaceId, wsA.id)
        XCTAssertEqual(controller.layoutState.mode, .technicalIDE)

        let reopenedB = try controller.openStandaloneFile(at: standaloneFile)
        XCTAssertEqual(reopenedB.id, wsB.id)
        XCTAssertEqual(controller.workspaces.count, 3)
        XCTAssertEqual(controller.activeWorkspaceId, wsB.id)
        XCTAssertEqual(controller.layoutState.mode, .monospaceWriter)

        _ = try controller.selectWorkspace(id: wsC.id)
        XCTAssertEqual(controller.layoutState.mode, .technicalIDE)
    }

    func testSessionStorePersistenceFilteringLazyRestoreAndUntouchedScrollPreservation() throws {
        let sessionDir = try makeTempDirectory(prefix: "galley-session-persist")
        let sessionFileURL = sessionDir.appendingPathComponent("session.json")
        let store = SessionStore(fileURL: sessionFileURL)

        let controller1 = try makeWindowController(sessionStore: store, warmCapacity: 2)

        let dirA = try makeTempDirectory(prefix: "galley-sess-a")
        let fileA = dirA.appendingPathComponent("README.md")
        try makeMarkdownDocument(workspaceNumber: 1, lineCount: 360)
            .write(to: fileA, atomically: true, encoding: .utf8)

        let standaloneDir = try makeTempDirectory(prefix: "galley-sess-b")
        let fileB = standaloneDir.appendingPathComponent("essay.md")
        try makeMarkdownDocument(workspaceNumber: 2, lineCount: 360)
            .write(to: fileB, atomically: true, encoding: .utf8)

        let dirD = try makeTempDirectory(prefix: "galley-sess-d")
        let fileD = dirD.appendingPathComponent("README.md")
        try makeMarkdownDocument(workspaceNumber: 4, lineCount: 360)
            .write(to: fileD, atomically: true, encoding: .utf8)

        let wsA = try controller1.openWorkspace(at: dirA)
        let scrollA = try scrollToLine(180, in: controller1).scrollY

        let wsB = try controller1.openStandaloneFile(at: fileB)
        let scrollB = try scrollToLine(210, in: controller1).scrollY
        controller1.setOutlineVisible(true)
        XCTAssertFalse(controller1.floatingOutlinePopoverView.isHidden)

        _ = controller1.openScratchDocument(text: "# Ephemeral Scratch\n")

        let wsD = try controller1.openWorkspace(at: dirD)
        let scrollD = try scrollToLine(240, in: controller1).scrollY

        _ = try controller1.selectWorkspace(id: wsB.id)
        controller1.setOutlineVisible(true)
        XCTAssertFalse(controller1.floatingOutlinePopoverView.isHidden)

        let savedSnapshot = try controller1.saveSession()
        XCTAssertEqual(savedSnapshot.workspaces.count, 3, "Scratch workspace must be excluded from persistence")
        XCTAssertEqual(savedSnapshot.workspaces.map(\.id), [wsA.id, wsB.id, wsD.id])
        XCTAssertEqual(savedSnapshot.activeWorkspaceId, wsB.id)

        let rawData = try Data(contentsOf: sessionFileURL)
        let jsonObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: rawData) as? [String: Any]
        )
        XCTAssertEqual(Set(jsonObject.keys), Set(["workspaces", "activeWorkspaceId"]))

        let controller2 = try makeWindowController(sessionStore: store, warmCapacity: 6)
        let restoreOutcome = try controller2.restoreSession()

        XCTAssertEqual(restoreOutcome.source, .loadedFile)
        XCTAssertEqual(restoreOutcome.restoredWorkspaceIDs, [wsA.id, wsB.id, wsD.id])
        XCTAssertEqual(restoreOutcome.activeWorkspaceId, wsB.id)
        XCTAssertTrue(restoreOutcome.skippedMissingPaths.isEmpty)

        XCTAssertTrue(controller2.workspaces[0].isPendingRestore)
        XCTAssertTrue(controller2.workspaces[1].isWarm)
        XCTAssertTrue(controller2.workspaces[2].isPendingRestore)

        XCTAssertTrue(controller2.floatingOutlinePopoverView.isHidden)
        XCTAssertTrue(controller2.editorController.conflictBannerView.isHidden)
        XCTAssertNil(controller2.editorController.activeDiffSheet)
        XCTAssertEqual(
            controller2.editorController.scrollView.contentView.bounds.origin.y,
            scrollB,
            accuracy: 0.5
        )

        let resaved = try controller2.saveSession()
        XCTAssertEqual(resaved.workspaces[0].activeFile?.verticalScrollOffset ?? -1, Double(scrollA), accuracy: 0.5)
        XCTAssertEqual(resaved.workspaces[2].activeFile?.verticalScrollOffset ?? -1, Double(scrollD), accuracy: 0.5)

        _ = try controller2.selectWorkspace(id: wsA.id)
        XCTAssertTrue(controller2.workspaces[0].isWarm)
        XCTAssertEqual(
            controller2.editorController.scrollView.contentView.bounds.origin.y,
            scrollA,
            accuracy: 0.5
        )

        _ = try controller2.selectWorkspace(id: wsD.id)
        XCTAssertTrue(controller2.workspaces[2].isWarm)
        XCTAssertEqual(
            controller2.editorController.scrollView.contentView.bounds.origin.y,
            scrollD,
            accuracy: 0.5
        )

        try FileManager.default.removeItem(at: dirD)
        let controller3 = try makeWindowController(sessionStore: store, warmCapacity: 6)
        let partialOutcome = try controller3.restoreSession()
        XCTAssertEqual(partialOutcome.restoredWorkspaceIDs, [wsA.id, wsB.id])
        XCTAssertEqual(partialOutcome.skippedMissingPaths.count, 1)
    }

    func testDeepLineScrollRestorationOnHostile50kBothRehydrationAndRelaunch() throws {
        let corpusURL = Self.repoRootURL
            .appendingPathComponent(".build")
            .appendingPathComponent("test-corpus")
            .appendingPathComponent("markdown")
            .appendingPathComponent("hostile_50k.md")
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: corpusURL.path),
            "Missing \(corpusURL.path); run python3 scripts/generate-corpus.py"
        )

        let sessionDir = try makeTempDirectory(prefix: "galley-50k-session")
        let store = SessionStore(fileURL: sessionDir.appendingPathComponent("session.json"))

        let dir1 = try makeTempDirectory(prefix: "galley-50k-ws1")
        let file1 = dir1.appendingPathComponent("hostile_50k.md")
        try FileManager.default.copyItem(at: corpusURL, to: file1)

        let dir2 = try makeTempDirectory(prefix: "galley-50k-ws2")
        try "# Small\n".write(to: dir2.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        let controller1 = try makeWindowController(sessionStore: store, warmCapacity: 1)
        let ws1 = try controller1.openWorkspace(at: dir1, initialFileURL: file1)
        let positioned = try scrollToLine(40_000, in: controller1)
        XCTAssertGreaterThan(positioned.scrollY, 20_000.0)

        _ = try controller1.openWorkspace(at: dir2)
        XCTAssertTrue(ws1.isDehydrated)

        let rehydrateMetrics = try controller1.selectWorkspace(id: ws1.id)
        XCTAssertEqual(
            controller1.editorController.scrollView.contentView.bounds.origin.y,
            positioned.scrollY,
            accuracy: 0.5
        )
        XCTAssertLessThanOrEqual(rehydrateMetrics.scrollDeltaPoints, 0.5)
        XCTAssertEqual(controller1.editorController.textView.selectedRange(), positioned.selection)

        _ = try controller1.saveSession()
        let controller2 = try makeWindowController(sessionStore: store, warmCapacity: 6)
        let restored = try controller2.restoreSession()
        XCTAssertEqual(restored.activeWorkspaceId, ws1.id)

        let window2 = try XCTUnwrap(controller2.window)
        window2.layoutIfNeeded()
        controller2.editorController.layoutVisibleViewport()
        window2.displayIfNeeded()
        CATransaction.flush()

        XCTAssertEqual(
            controller2.editorController.scrollView.contentView.bounds.origin.y,
            positioned.scrollY,
            accuracy: 0.5
        )
        XCTAssertEqual(controller2.editorController.textView.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(controller2.editorController.textView.unsupportedAttributeAddedCount, 0)
    }

    func testProcessResourceSnapshotCapturesValidFootprintAndFDCount() {
        let snapshot = ProcessResourceSnapshot.capture()
        XCTAssertGreaterThan(snapshot.physFootprintBytes, 0)
        XCTAssertGreaterThan(snapshot.physFootprintMiB, 0)
        XCTAssertGreaterThan(snapshot.openFileDescriptorCount, 0)
    }

    func testLaunchConfigurationParsesWorkspaceAndSessionFlags() {
        let config = LaunchConfiguration.parse(arguments: [
            "GalleyApp",
            "--session-file", "/tmp/galley-session.json",
            "--restore-session",
            "--workspace-live-probe",
            "--workspace-relaunch-probe", "/tmp/expected.json",
            "--write-relaunch-expectation", "/tmp/out.json"
        ])
        XCTAssertEqual(config.sessionFilePath, "/tmp/galley-session.json")
        XCTAssertTrue(config.restoreSession)
        XCTAssertTrue(config.workspaceLiveProbe)
        XCTAssertEqual(config.workspaceRelaunchProbePath, "/tmp/expected.json")
        XCTAssertEqual(config.writeRelaunchExpectationPath, "/tmp/out.json")
    }

    func testExternalDiskChangeWhileDehydratedDefersEvaluationUntilRehydration() async throws {
        let controller = try makeWindowController(warmCapacity: 1, autoWatchFiles: true)

        let dir1 = try makeTempDirectory(prefix: "galley-dehyd-ext-1")
        let file1 = dir1.appendingPathComponent("README.md")
        try "# Original Disk Content\n".write(to: file1, atomically: true, encoding: .utf8)

        let dir2 = try makeTempDirectory(prefix: "galley-dehyd-ext-2")
        try "# Second Workspace\n".write(to: dir2.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        let ws1 = try controller.openWorkspace(at: dir1)
        controller.workspaceCoordinator.waitForPendingWatcherStartups()

        _ = try controller.openWorkspace(at: dir2)
        XCTAssertTrue(ws1.isDehydrated)
        XCTAssertEqual(ws1.dehydratedState?.detachedEditorController.textView.galleyTextStorage.length, 0)

        let updatedDiskText = "# Updated While Dehydrated\n\nNew line.\n"
        try updatedDiskText.write(to: file1, atomically: true, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(450))

        XCTAssertTrue(ws1.isDehydrated)
        XCTAssertEqual(ws1.dehydratedState?.detachedEditorController.textView.galleyTextStorage.length, 0)
        XCTAssertEqual(ws1.dehydratedState?.needsExternalReloadEvaluation, true)

        _ = try controller.selectWorkspace(id: ws1.id)
        for _ in 0..<20 {
            if controller.editorController.textView.galleyTextStorage.string == updatedDiskText {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(controller.editorController.textView.galleyTextStorage.string, updatedDiskText)
        XCTAssertFalse(controller.isDocumentDirty)
    }

    func testRestoreSessionMountsRecycledEditorAndGutterIntoWindowHierarchy() throws {
        let sessionDir = try makeTempDirectory(prefix: "galley-restore-mount-session")
        let store = SessionStore(fileURL: sessionDir.appendingPathComponent("session.json"))

        let workspaceDir = try makeTempDirectory(prefix: "galley-restore-mount-ws")
        let readmeURL = workspaceDir.appendingPathComponent("README.md")
        try "# Restored\n\nBody with **bold** and `code`.\n".write(
            to: readmeURL,
            atomically: true,
            encoding: .utf8
        )

        let controller1 = try makeWindowController(sessionStore: store)
        let opened = try controller1.openWorkspace(at: workspaceDir)
        _ = try controller1.saveSession()

        let controller2 = try makeWindowController(sessionStore: store)
        let window2 = try XCTUnwrap(controller2.window)
        let outcome = try controller2.restoreSession()

        XCTAssertEqual(outcome.activeWorkspaceId, opened.id)
        XCTAssertNotNil(controller2.editorController.scrollView.superview)
        XCTAssertTrue(controller2.editorController.textView.window === window2)
        XCTAssertNotNil(controller2.lineNumberGutterView.superview)
    }

    func testCloseLastWorkspaceAndReopenMountsRecycledEditorAndGutter() throws {
        let controller = try makeWindowController()
        let window = try XCTUnwrap(controller.window)

        let dir1 = try makeTempDirectory(prefix: "galley-close-last-1")
        try "# First\n\nBody.\n".write(
            to: dir1.appendingPathComponent("README.md"),
            atomically: true,
            encoding: .utf8
        )
        let dir2 = try makeTempDirectory(prefix: "galley-close-last-2")
        try "# Second\n\nBody.\n".write(
            to: dir2.appendingPathComponent("README.md"),
            atomically: true,
            encoding: .utf8
        )

        _ = try controller.openWorkspace(at: dir1)
        _ = try controller.closeActiveWorkspace()

        XCTAssertTrue(controller.workspaces.isEmpty)
        XCTAssertNotNil(controller.editorController.scrollView.superview)
        XCTAssertTrue(controller.editorController.textView.window === window)
        XCTAssertNotNil(controller.lineNumberGutterView.superview)

        _ = try controller.openWorkspace(at: dir2)

        XCTAssertEqual(controller.workspaces.count, 1)
        XCTAssertNotNil(controller.editorController.scrollView.superview)
        XCTAssertTrue(controller.editorController.textView.window === window)
        XCTAssertNotNil(controller.lineNumberGutterView.superview)
    }
}
