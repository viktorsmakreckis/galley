import AppKit
import Darwin
import Foundation
import GalleyCore
import XCTest
@testable import GalleyApp

@MainActor
final class BannerTests: XCTestCase {
    @MainActor
    private final class HostedEditor {
        let window: NSWindow
        let controller: GalleyEditorController

        init(
            documentIO: CoordinatedDocumentIO = CoordinatedDocumentIO(),
            autoWatchOpenedFiles: Bool = true,
            chromeMode: EditorChromeMode = .monospaceWriter
        ) {
            TestApplication.start()
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)

            let controller = GalleyEditorController(
                frame: window.contentLayoutRect,
                chromeMode: chromeMode,
                documentIO: documentIO,
                autoWatchOpenedFiles: autoWatchOpenedFiles
            )
            window.contentView = controller.scrollView
            window.orderBack(nil)
            window.makeFirstResponder(controller.textView)
            window.layoutIfNeeded()

            self.window = window
            self.controller = controller
        }

        func tearDown() {
            controller.dismissConflictDiffSheet()
            controller.stopWatching()
            window.contentView = nil
            window.orderOut(nil)
            window.close()
        }
    }

    private func waitUntil(
        timeout: TimeInterval = 5.0,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func makeCommandSKeyEvent(windowNumber: Int) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: windowNumber,
            context: nil,
            characters: "s",
            charactersIgnoringModifiers: "s",
            isARepeat: false,
            keyCode: 1
        )
    }

    private func assertTextKit2Invariants(
        _ controller: GalleyEditorController,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let diag = controller.diagnosticsSnapshot()
        XCTAssertEqual(diag.willSwitchToNSLayoutManagerCount, 0, file: file, line: line)
        XCTAssertEqual(diag.unsupportedAttributeAddedCount, 0, file: file, line: line)
        XCTAssertTrue(controller.textView.hasEmptyRenderingAttributes(), file: file, line: line)
    }

    func testDiskConflictDetailsRelativeSubtitleFormatting() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let details = DiskConflictDetails(
            fileURL: URL(fileURLWithPath: "/tmp/doc.md"),
            diskInode: 42,
            diskSHA256: Data([0xAA]),
            diskText: "# Disk\n",
            detectedAt: base
        )

        XCTAssertEqual(
            details.relativeSubtitle(relativeTo: base.addingTimeInterval(-3)),
            "Modified just now · unsaved edits kept"
        )
        XCTAssertEqual(
            details.relativeSubtitle(relativeTo: base.addingTimeInterval(1.9)),
            "Modified just now · unsaved edits kept"
        )
        XCTAssertEqual(
            details.relativeSubtitle(relativeTo: base.addingTimeInterval(2)),
            "Modified 2s ago · unsaved edits kept"
        )
        XCTAssertEqual(
            details.relativeSubtitle(relativeTo: base.addingTimeInterval(59)),
            "Modified 59s ago · unsaved edits kept"
        )
        XCTAssertEqual(
            details.relativeSubtitle(relativeTo: base.addingTimeInterval(60)),
            "Modified 1m ago · unsaved edits kept"
        )
        XCTAssertEqual(
            details.relativeSubtitle(relativeTo: base.addingTimeInterval(3599)),
            "Modified 59m ago · unsaved edits kept"
        )
        XCTAssertEqual(
            details.relativeSubtitle(relativeTo: base.addingTimeInterval(7200)),
            "Modified 2h ago · unsaved edits kept"
        )

        let hidden = ConflictBannerState.hidden
        XCTAssertFalse(hidden.isVisible)
        XCTAssertNil(hidden.details)

        let visible = ConflictBannerState.visible(details)
        XCTAssertTrue(visible.isVisible)
        XCTAssertEqual(visible.details, details)
    }

    func testUndoCleanTrackerTransitions() {
        var tracker = UndoCleanTracker()
        XCTAssertEqual(tracker.depth, 0)
        XCTAssertEqual(tracker.cleanDepth, 0)
        XCTAssertTrue(tracker.isAtCleanPoint)

        tracker.recordEditGroup()
        XCTAssertEqual(tracker.depth, 1)
        XCTAssertFalse(tracker.isAtCleanPoint)

        XCTAssertTrue(tracker.recordUndo())
        XCTAssertEqual(tracker.depth, 0)
        XCTAssertTrue(tracker.isAtCleanPoint)

        XCTAssertFalse(tracker.recordRedo())
        XCTAssertEqual(tracker.depth, 1)

        tracker.resetToClean()
        XCTAssertEqual(tracker.depth, 0)
        XCTAssertEqual(tracker.cleanDepth, 0)

        XCTAssertFalse(tracker.recordUndo())
        XCTAssertEqual(tracker.depth, -1)
        XCTAssertTrue(tracker.recordRedo())
        XCTAssertEqual(tracker.depth, 0)

        XCTAssertFalse(tracker.recordUndo())
        tracker.recordEditGroup()
        XCTAssertNil(tracker.cleanDepth)
        XCTAssertFalse(tracker.isAtCleanPoint)
        XCTAssertFalse(tracker.recordUndo())
    }

    func testConflictDiffRowsAndSummaryBuildFromBufferDiff() {
        let disk = "line 1\nline 2 disk\nline 3"
        let memory = "line 1\nline 2 memory\nline 3\nline 4 memory"
        let diff = BufferDiff.diff(diskText: disk, memoryText: memory)
        let summary = ConflictDiffSummary(diffResult: diff)
        let rows = ConflictDiffRow.buildRows(from: diff, diskLabel: "Disk", memoryLabel: "Buffer")

        XCTAssertEqual(summary.hunkCount, 1)
        XCTAssertEqual(summary.diskOnlyLines, 2)
        XCTAssertEqual(summary.memoryOnlyLines, 3)
        XCTAssertTrue(summary.summaryText.contains("1 hunk"))
        XCTAssertTrue(summary.summaryText.contains("-2 disk"))
        XCTAssertTrue(summary.summaryText.contains("+3 buffer"))

        XCTAssertEqual(rows.first, .fileHeader(diskLabel: "Disk", memoryLabel: "Buffer"))
        XCTAssertTrue(rows.contains(.hunkHeader(diff.hunks[0].header)))
        XCTAssertTrue(rows.contains(.noNewlineMarker))
        XCTAssertTrue(rows.contains { row in
            if case .line(let line) = row {
                return line.kind == .removed && line.text == "line 2 disk"
            }
            return false
        })
        XCTAssertTrue(rows.contains { row in
            if case .line(let line) = row {
                return line.kind == .added && line.text == "line 4 memory"
            }
            return false
        })
    }

    func testConflictBannerViewAccessibilityTimerAndFocusInvariant() {
        let banner = ConflictBannerView(frame: NSRect(x: 0, y: 0, width: 720, height: ConflictBannerView.preferredHeight))
        XCTAssertTrue(banner.isHidden)
        XCTAssertFalse(banner.isRefreshTimerActive)
        XCTAssertFalse(banner.acceptsFirstResponder)

        XCTAssertEqual(banner.accessibilityRole(), .group)
        XCTAssertEqual(banner.accessibilityIdentifier(), "galley.conflictBanner")
        XCTAssertEqual(banner.accessibilityLabel(), "File changed on disk")
        XCTAssertEqual(banner.titleLabel.accessibilityIdentifier(), "galley.conflictBanner.title")
        XCTAssertEqual(banner.subtitleLabel.accessibilityIdentifier(), "galley.conflictBanner.subtitle")

        XCTAssertEqual(banner.reloadButton.accessibilityIdentifier(), "galley.conflictBanner.reloadButton")
        XCTAssertEqual(banner.reloadButton.title, "Reload from Disk")
        XCTAssertTrue(banner.reloadButton.refusesFirstResponder)
        XCTAssertFalse(banner.reloadButton.acceptsFirstResponder)

        XCTAssertEqual(banner.keepButton.accessibilityIdentifier(), "galley.conflictBanner.keepButton")
        XCTAssertEqual(banner.keepButton.title, "Keep My Edits")
        XCTAssertTrue(banner.keepButton.refusesFirstResponder)
        XCTAssertFalse(banner.keepButton.acceptsFirstResponder)

        XCTAssertEqual(banner.viewDiffButton.accessibilityIdentifier(), "galley.conflictBanner.viewDiffButton")
        XCTAssertEqual(banner.viewDiffButton.title, "View Diff")
        XCTAssertTrue(banner.viewDiffButton.refusesFirstResponder)
        XCTAssertFalse(banner.viewDiffButton.acceptsFirstResponder)

        var receivedActions: [ConflictBannerAction] = []
        banner.onAction = { receivedActions.append($0) }

        let now = Date(timeIntervalSince1970: 1_700_000_010)
        let details = DiskConflictDetails(
            fileURL: URL(fileURLWithPath: "/tmp/sample.md"),
            diskInode: 100,
            diskSHA256: Data([0x01]),
            diskText: "updated",
            detectedAt: now.addingTimeInterval(-5)
        )
        banner.apply(state: .visible(details), now: now)
        banner.layoutSubtreeIfNeeded()

        XCTAssertFalse(banner.isHidden)
        XCTAssertTrue(banner.isRefreshTimerActive)
        XCTAssertEqual(banner.titleLabel.stringValue, "File changed on disk")
        XCTAssertEqual(banner.subtitleLabel.stringValue, "Modified 5s ago · unsaved edits kept")

        banner.reloadButton.performClick(nil)
        banner.keepButton.performClick(nil)
        banner.viewDiffButton.performClick(nil)
        XCTAssertEqual(receivedActions, [.reloadFromDisk, .keepMyEdits, .viewDiff])

        banner.apply(state: .hidden)
        XCTAssertTrue(banner.isHidden)
        XCTAssertFalse(banner.isRefreshTimerActive)
    }

    func testTheBarAboutADeletedFileFitsAnyWidthAndKeepsTheFocus() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("galley-bar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let name = "A rather long name for the notes of a meeting that never seems to end.md"
        let fileURL = folder.appendingPathComponent(name)
        try Data("text\n".utf8).write(to: fileURL)
        let editor = HostedEditor(autoWatchOpenedFiles: false)
        defer { editor.tearDown() }
        try editor.controller.loadFile(at: fileURL)
        let scrollView = try XCTUnwrap(editor.controller.scrollView as? GalleyEditorScrollView)
        let bar = scrollView.fileDeletedBannerView
        XCTAssertTrue(bar.isHidden)
        XCTAssertEqual(bar.accessibilityChildren()?.count, 0)

        editor.controller.fileWentMissing()
        for width in [320.0, 640, 1_400] {
            editor.window.setContentSize(NSSize(width: width, height: 500))
            scrollView.tile()
            bar.layoutSubtreeIfNeeded()
            XCTAssertEqual(bar.frame.width, scrollView.bounds.width)
            XCTAssertEqual(bar.frame.height, FileDeletedBannerView.preferredHeight)
            XCTAssertFalse(bar.frame.intersects(scrollView.contentView.frame), "the bar covers text at \(width)")
            let card = try XCTUnwrap(bar.titleLabel.superview)
            for view in [bar.titleLabel, bar.saveAgainButton, bar.closeButton] as [NSView] {
                XCTAssertTrue(card.bounds.contains(view.frame), "\(view) at \(width)")
            }
            XCTAssertFalse(bar.saveAgainButton.frame.intersects(bar.closeButton.frame))
            XCTAssertFalse(!bar.subtitleLabel.isHidden && bar.subtitleLabel.frame.intersects(bar.titleLabel.frame))
        }
        for label in [bar.titleLabel, bar.subtitleLabel] {
            let cut = label.cell?.expansionFrame(withFrame: label.bounds, in: label)
            XCTAssertEqual(cut, .zero, "cut off in a wide window: \(label.stringValue)")
        }
        XCTAssertTrue(editor.window.firstResponder === editor.controller.textView)
        XCTAssertEqual(bar.accessibilityLabel(), "“\(name)” was moved or deleted")
        XCTAssertEqual(bar.accessibilityChildren()?.count, 4)
        XCTAssertTrue(scrollView.accessibilityChildren()?.contains { $0 as? NSView === bar } == true)
        XCTAssertEqual(editor.controller.isDirty, true)

        editor.controller.fileCameBack()
        XCTAssertTrue(bar.isHidden)
        XCTAssertEqual(editor.controller.isDirty, false)
    }

    func testTheBarAboutANewerVersionFitsAnyWidthAndKeepsTheFocus() throws {
        let editor = HostedEditor(autoWatchOpenedFiles: false)
        defer { editor.tearDown() }
        editor.controller.loadDocument(text: "text\n")
        let scrollView = try XCTUnwrap(editor.controller.scrollView as? GalleyEditorScrollView)
        let bar = scrollView.newerVersionBannerView
        XCTAssertTrue(bar.isHidden)
        XCTAssertEqual(bar.accessibilityChildren()?.count, 0)

        bar.apply(.newerVersionNotShown)
        for width in [320.0, 640, 1_400] {
            editor.window.setContentSize(NSSize(width: width, height: 500))
            scrollView.tile()
            bar.layoutSubtreeIfNeeded()
            XCTAssertEqual(bar.frame.width, scrollView.bounds.width)
            XCTAssertFalse(bar.frame.intersects(scrollView.contentView.frame), "the bar covers text at \(width)")
            let card = try XCTUnwrap(bar.label.superview)
            for view in [bar.label] + bar.buttons as [NSView] {
                XCTAssertTrue(card.bounds.contains(view.frame), "\(view) at \(width)")
            }
            XCTAssertFalse(bar.label.frame.intersects(bar.buttons[0].frame))
        }
        XCTAssertEqual(bar.frame.height, ConflictBannerView.preferredHeight, "the text stands still when another bar follows")
        XCTAssertTrue(editor.window.firstResponder === editor.controller.textView)
        XCTAssertEqual(bar.accessibilityIdentifier(), "galley.newerVersionBanner")
        XCTAssertEqual(bar.accessibilityChildren()?.count, 2)
        XCTAssertTrue(scrollView.accessibilityChildren()?.contains { $0 as? NSView === bar } == true)
    }

    func testCleanAutoReloadPreservesTopLineAndClampsSelectionSafely() async throws {
        let dir = try FileSystemTestSupport.makeTempDirectory(prefix: "galley-banner-clean-reload")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("long_doc.md")
        let initialLines = (1...400).map { "Line \($0): **Markdown** content for clean auto-reload verification." }
        let initialText = initialLines.joined(separator: "\n") + "\n"
        try Data(initialText.utf8).write(to: fileURL)

        let hosted = HostedEditor(autoWatchOpenedFiles: true)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        try await controller.openFile(at: fileURL, watchRootURL: dir)
        hosted.window.title = fileURL.lastPathComponent

        let targetLine = try XCTUnwrap(DocumentLineIndex(oneBased: 220))
        let targetRange = try XCTUnwrap(controller.documentState.engine.bridge.lineUTF16Range(for: targetLine))
        controller.textView.scrollRangeToVisible(targetRange.nsRange)
        hosted.window.layoutIfNeeded()
        controller.layoutVisibleViewport()
        hosted.window.displayIfNeeded()

        let expectedPosition = controller.readingPosition
        XCTAssertGreaterThan(controller.verticalScrollOffset, 1_000)

        let expectedSelection = NSRange(location: targetRange.lowerBound.rawValue + 6, length: 4)
        controller.setSelection(expectedSelection)

        var updatedLines = initialLines
        updatedLines[9] = "Line 10: **External** update applied atomically on disk."
        let updatedText = updatedLines.joined(separator: "\n") + "\n"
        _ = try AtomicFileWriter.write(Data(updatedText.utf8), to: fileURL)

        let reloaded = await waitUntil(timeout: 5.0) {
            controller.textView.galleyTextStorage.string == updatedText
        }
        XCTAssertTrue(reloaded, "Clean buffer should auto-reload silently on external atomic replace")
        XCTAssertEqual(controller.conflictBannerState, .hidden)
        XCTAssertTrue(controller.conflictBannerView.isHidden)
        XCTAssertEqual(controller.bufferSyncState?.isDirty, false)
        XCTAssertFalse(hosted.window.isDocumentEdited)

        XCTAssertLessThanOrEqual(controller.drift(from: expectedPosition), 1)
        XCTAssertEqual(
            (updatedText as NSString).substring(from: controller.textView.selectedRange().location),
            (initialText as NSString).substring(from: expectedSelection.location),
            "the selection moves with its text"
        )
        XCTAssertEqual(controller.textView.selectedRange().length, expectedSelection.length)
        XCTAssertEqual(controller.textView.undoManager?.undoMenuItemTitle, "Undo Reload from Disk")
        assertTextKit2Invariants(controller)

        let emojiText = "Hi 😀"
        let emojiNSString = emojiText as NSString
        XCTAssertEqual(emojiNSString.length, 5)
        controller.setSelection(NSRange(location: 4, length: 10))
        _ = try AtomicFileWriter.write(Data(emojiText.utf8), to: fileURL)

        let shrunkReloaded = await waitUntil(timeout: 5.0) {
            controller.textView.galleyTextStorage.string == emojiText
        }
        XCTAssertTrue(shrunkReloaded)

        let clampedSelection = controller.textView.selectedRange()
        XCTAssertEqual(clampedSelection, NSRange(location: 3, length: 2))
        XCTAssertEqual(controller.scrollView.contentView.bounds.origin.y, 0, accuracy: 0.01)
        assertTextKit2Invariants(controller)
    }

    func testSelectionClampingNeverSplitsUTF16SurrogatePair() {
        let emoji = "Hi 😀" as NSString
        XCTAssertEqual(
            GalleyEditorController.clampedSafeUTF16Selection(NSRange(location: 4, length: 0), in: emoji),
            NSRange(location: 3, length: 0)
        )
        XCTAssertEqual(
            GalleyEditorController.clampedSafeUTF16Selection(NSRange(location: 0, length: 4), in: emoji),
            NSRange(location: 0, length: 3)
        )
        XCTAssertEqual(
            GalleyEditorController.clampedSafeUTF16Selection(NSRange(location: 99, length: 20), in: emoji),
            NSRange(location: 5, length: 0)
        )
        XCTAssertEqual(
            GalleyEditorController.clampedSafeUTF16Selection(NSRange(location: 4, length: 0), in: "" as NSString),
            NSRange(location: 0, length: 0)
        )
    }

    func testDirtyConflictKeepRepeatConflictReloadAndUndoToCleanLifecycle() async throws {
        let dir = try FileSystemTestSupport.makeTempDirectory(prefix: "galley-banner-lifecycle")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("notes.md")
        let initialText = "# Notes\n\nInitial paragraph.\n"
        try Data(initialText.utf8).write(to: fileURL)

        let hosted = HostedEditor(autoWatchOpenedFiles: true)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        try await controller.openFile(at: fileURL, watchRootURL: dir)
        hosted.window.title = fileURL.lastPathComponent

        XCTAssertEqual(controller.bufferSyncState?.isDirty, false)
        XCTAssertEqual(controller.conflictBannerState, .hidden)
        XCTAssertFalse(hosted.window.isDocumentEdited)
        XCTAssertEqual(hosted.window.title, "notes.md")

        controller.textView.setSelectedRange(NSRange(location: initialText.utf16.count, length: 0))
        controller.textView.insertText("Local draft line.\n", replacementRange: NSRange(location: NSNotFound, length: 0))

        XCTAssertEqual(controller.bufferSyncState?.isDirty, true)
        XCTAssertTrue(hosted.window.isDocumentEdited)
        XCTAssertEqual(hosted.window.title, "notes.md — Edited")
        XCTAssertEqual(controller.conflictBannerState, .hidden)

        let undoManager = try XCTUnwrap(controller.textView.undoManager)
        undoManager.undo()
        XCTAssertEqual(controller.textView.galleyTextStorage.string, initialText)
        XCTAssertEqual(controller.bufferSyncState?.isDirty, false)
        XCTAssertFalse(hosted.window.isDocumentEdited)
        XCTAssertEqual(hosted.window.title, "notes.md")

        undoManager.redo()
        let dirtyMemoryText = initialText + "Local draft line.\n"
        XCTAssertEqual(controller.textView.galleyTextStorage.string, dirtyMemoryText)
        XCTAssertEqual(controller.bufferSyncState?.isDirty, true)
        XCTAssertTrue(hosted.window.isDocumentEdited)
        XCTAssertEqual(hosted.window.title, "notes.md — Edited")

        let clipWidthBeforeBanner = controller.scrollView.contentView.frame.width

        let externalV1 = "# Notes\n\nExternal agent edit v1.\n"
        _ = try AtomicFileWriter.write(Data(externalV1.utf8), to: fileURL)

        let sawConflictV1 = await waitUntil(timeout: 5.0) {
            controller.conflictBannerState.isVisible
        }
        XCTAssertTrue(sawConflictV1)
        XCTAssertEqual(controller.bufferSyncState?.hasConflict, true)
        XCTAssertFalse(controller.conflictBannerView.isHidden)
        XCTAssertEqual(controller.conflictBannerState.details?.diskText, externalV1)
        XCTAssertEqual(controller.textView.galleyTextStorage.string, dirtyMemoryText)
        XCTAssertTrue(hosted.window.firstResponder === controller.textView)
        XCTAssertEqual(controller.scrollView.contentView.frame.width, clipWidthBeforeBanner, accuracy: 0.01)

        let visibleAXChildren = controller.scrollView.accessibilityChildren() ?? []
        XCTAssertTrue(visibleAXChildren.contains { ($0 as AnyObject) === controller.conflictBannerView })

        controller.conflictBannerView.keepButton.performClick(nil)
        XCTAssertEqual(controller.conflictBannerState, .hidden)
        XCTAssertTrue(controller.conflictBannerView.isHidden)
        let hiddenAXChildren = controller.scrollView.accessibilityChildren() ?? []
        XCTAssertFalse(hiddenAXChildren.contains { ($0 as AnyObject) === controller.conflictBannerView })
        XCTAssertEqual(controller.bufferSyncState?.isDirty, true)
        XCTAssertEqual(controller.bufferSyncState?.hasConflict, false)
        XCTAssertEqual(controller.textView.galleyTextStorage.string, dirtyMemoryText)
        XCTAssertTrue(hosted.window.isDocumentEdited)
        XCTAssertEqual(hosted.window.title, "notes.md — Edited")

        let externalV2 = "# Notes\n\nExternal agent edit v2.\n"
        _ = try AtomicFileWriter.write(Data(externalV2.utf8), to: fileURL)

        let sawConflictV2 = await waitUntil(timeout: 5.0) {
            controller.conflictBannerState.details?.diskText == externalV2
        }
        XCTAssertTrue(sawConflictV2)
        XCTAssertEqual(controller.textView.galleyTextStorage.string, dirtyMemoryText)

        controller.conflictBannerView.reloadButton.performClick(nil)
        let reloadedV2 = await waitUntil(timeout: 5.0) {
            controller.textView.galleyTextStorage.string == externalV2
                && controller.bufferSyncState?.isDirty == false
        }
        XCTAssertTrue(reloadedV2)
        XCTAssertEqual(controller.conflictBannerState, .hidden)
        XCTAssertTrue(controller.conflictBannerView.isHidden)
        XCTAssertFalse(hosted.window.isDocumentEdited)
        XCTAssertEqual(hosted.window.title, "notes.md")
        assertTextKit2Invariants(controller)
    }

    func testAutoReloadArrivingAfterMainActorTypingDowngradesToConflictWithoutOverwriting() async throws {
        let dir = try FileSystemTestSupport.makeTempDirectory(prefix: "galley-banner-race")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("race.md")
        try Data("Original\n".utf8).write(to: fileURL)

        let hosted = HostedEditor(autoWatchOpenedFiles: false)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        try await controller.openFile(at: fileURL, watchRootURL: nil)

        controller.textView.setSelectedRange(NSRange(location: 9, length: 0))
        controller.textView.insertText("Unsaved typing\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        let expectedMemory = "Original\nUnsaved typing\n"
        XCTAssertEqual(controller.bufferSyncState?.isDirty, true)

        let diskText = "Disk changed concurrently\n"
        let diskIdentity = FileIdentity(inode: 999_999, sha256: FileIdentity.sha256(of: Data(diskText.utf8)))
        let snapshot = DocumentSnapshot(
            url: fileURL,
            canonicalPath: CanonicalFilePath(url: fileURL),
            text: diskText,
            metadata: DocumentMetadata(),
            identity: diskIdentity
        )

        controller.handleWatcherEvent(
            .documentReloaded(
                url: fileURL,
                outcome: .autoReloaded(snapshot),
                state: .clean(inode: diskIdentity.inode, sha256: diskIdentity.sha256)
            )
        )

        XCTAssertEqual(controller.textView.galleyTextStorage.string, expectedMemory)
        XCTAssertEqual(controller.bufferSyncState?.hasConflict, true)
        XCTAssertEqual(controller.conflictBannerState.details?.diskText, diskText)
        XCTAssertFalse(controller.conflictBannerView.isHidden)
    }

    func testViewDiffSheetRendersExactHunksUpdatesLiveAndExecutesButtons() async throws {
        let dir = try FileSystemTestSupport.makeTempDirectory(prefix: "galley-banner-diff-sheet")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("guide.md")
        let baseText = "# Guide\n\nLine A\nLine B\nLine C\n"
        try Data(baseText.utf8).write(to: fileURL)

        let hosted = HostedEditor(autoWatchOpenedFiles: true)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        try await controller.openFile(at: fileURL, watchRootURL: dir)

        let storage = controller.textView.galleyTextStorage
        let lineBRange = (storage.string as NSString).range(of: "Line B")
        controller.textView.setSelectedRange(lineBRange)
        controller.textView.insertText("Line B (memory)", replacementRange: NSRange(location: NSNotFound, length: 0))
        let memoryText = controller.textView.galleyTextStorage.string
        XCTAssertTrue(memoryText.contains("Line B (memory)"))

        let diskV1 = "# Guide\n\nLine A\nLine B (disk v1)\nLine C\n"
        _ = try AtomicFileWriter.write(Data(diskV1.utf8), to: fileURL)

        let sawConflict = await waitUntil(timeout: 5.0) {
            controller.conflictBannerState.details?.diskText == diskV1
        }
        XCTAssertTrue(sawConflict)

        controller.conflictBannerView.viewDiffButton.performClick(nil)
        let sheet = try XCTUnwrap(controller.activeDiffSheet)
        XCTAssertEqual(sheet.sheetWindow.identifier?.rawValue, "galley.conflictDiffSheet")
        XCTAssertEqual(sheet.tableView.identifier?.rawValue, "galley.conflictDiffSheet.diffTable")
        XCTAssertEqual(sheet.summaryLabel.identifier?.rawValue, "galley.conflictDiffSheet.summary")
        XCTAssertEqual(sheet.closeButton.identifier?.rawValue, "galley.conflictDiffSheet.closeButton")
        XCTAssertEqual(sheet.keepButton.identifier?.rawValue, "galley.conflictDiffSheet.keepButton")
        XCTAssertEqual(sheet.reloadButton.identifier?.rawValue, "galley.conflictDiffSheet.reloadButton")

        let expectedDiff = BufferDiff.diff(diskText: diskV1, memoryText: memoryText)
        XCTAssertEqual(sheet.diffResult, expectedDiff)
        XCTAssertEqual(sheet.tableView.numberOfRows, sheet.rows.count)
        XCTAssertEqual(controller.textView.galleyTextStorage.string, memoryText)

        var renderedRowTexts: [String] = []
        for rowIndex in 0..<sheet.rows.count {
            let cell = try XCTUnwrap(
                sheet.tableView(sheet.tableView, viewFor: sheet.tableView.tableColumns.first, row: rowIndex) as? ConflictDiffRowCellView
            )
            XCTAssertEqual(cell.accessibilityValue() as? String, cell.stringValue)
            renderedRowTexts.append(cell.stringValue)
        }
        XCTAssertTrue(renderedRowTexts.contains(expectedDiff.hunks[0].header))
        XCTAssertTrue(renderedRowTexts.contains("-Line B (disk v1)"))
        XCTAssertTrue(renderedRowTexts.contains("+Line B (memory)"))

        let diskV2 = "# Guide\n\nLine A\nLine B (disk v2)\nLine C\n"
        _ = try AtomicFileWriter.write(Data(diskV2.utf8), to: fileURL)

        let updatedLive = await waitUntil(timeout: 5.0) {
            sheet.formattedUnifiedDiff.contains("-Line B (disk v2)")
        }
        XCTAssertTrue(updatedLive)
        XCTAssertEqual(controller.textView.galleyTextStorage.string, memoryText)

        sheet.closeButton.performClick(nil)
        XCTAssertNil(controller.activeDiffSheet)
        XCTAssertTrue(controller.conflictBannerState.isVisible)
        XCTAssertEqual(controller.textView.galleyTextStorage.string, memoryText)

        controller.presentConflictDiffSheet()
        let sheetForKeep = try XCTUnwrap(controller.activeDiffSheet)
        sheetForKeep.keepButton.performClick(nil)
        XCTAssertNil(controller.activeDiffSheet)
        XCTAssertEqual(controller.conflictBannerState, .hidden)
        XCTAssertEqual(controller.bufferSyncState?.isDirty, true)
        XCTAssertEqual(controller.bufferSyncState?.hasConflict, false)
        XCTAssertEqual(controller.textView.galleyTextStorage.string, memoryText)

        let diskV3 = "# Guide\n\nLine A\nLine B (disk v3)\nLine C\n"
        _ = try AtomicFileWriter.write(Data(diskV3.utf8), to: fileURL)
        let sawV3 = await waitUntil(timeout: 5.0) {
            controller.conflictBannerState.details?.diskText == diskV3
        }
        XCTAssertTrue(sawV3)

        controller.presentConflictDiffSheet()
        let sheetForReload = try XCTUnwrap(controller.activeDiffSheet)
        sheetForReload.reloadButton.performClick(nil)

        let reloadedV3 = await waitUntil(timeout: 5.0) {
            controller.textView.galleyTextStorage.string == diskV3
                && controller.bufferSyncState?.isDirty == false
        }
        XCTAssertTrue(reloadedV3)
        XCTAssertNil(controller.activeDiffSheet)
        XCTAssertEqual(controller.conflictBannerState, .hidden)
        assertTextKit2Invariants(controller)
    }

    func testBannerAppearanceNeverStealsFocusOrDropsKeystrokes() async throws {
        let dir = try FileSystemTestSupport.makeTempDirectory(prefix: "galley-banner-focus")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("stream.md")
        try Data("Start: ".utf8).write(to: fileURL)

        let hosted = HostedEditor(autoWatchOpenedFiles: true)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        try await controller.openFile(at: fileURL, watchRootURL: dir)
        hosted.window.makeFirstResponder(controller.textView)
        controller.textView.setSelectedRange(NSRange(location: 7, length: 0))

        for ch in "before " {
            controller.textView.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        XCTAssertTrue(hosted.window.firstResponder === controller.textView)

        _ = try AtomicFileWriter.write(Data("External disk version\n".utf8), to: fileURL)

        for ch in "during " {
            controller.textView.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0))
        }

        let bannerVisible = await waitUntil(timeout: 5.0) {
            controller.conflictBannerState.isVisible
        }
        XCTAssertTrue(bannerVisible)
        XCTAssertTrue(hosted.window.firstResponder === controller.textView)
        XCTAssertNil(hosted.window.attachedSheet)
        XCTAssertNil(NSApp.modalWindow)

        for ch in "after" {
            controller.textView.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0))
        }

        XCTAssertEqual(controller.textView.galleyTextStorage.string, "Start: before during after")
        XCTAssertTrue(hosted.window.firstResponder === controller.textView)
        assertTextKit2Invariants(controller)
    }

    func testCmdSSavePreservesHostileAttributesWithZeroEchoLoopsAndZeroMainThreadIOBlocks() async throws {
        let dir = try FileSystemTestSupport.makeTempDirectory(prefix: "galley-banner-cmd-s")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("hostile.md")
        let originalBytes = Data([0xEF, 0xBB, 0xBF]) + Data("# Title\r\nLine two\nFinal line without newline".utf8)
        try originalBytes.write(to: fileURL)
        XCTAssertEqual(Darwin.chmod(fileURL.path(percentEncoded: false), mode_t(0o640)), 0)

        let xattrName = "com.galley.test"
        let xattrValue = Data("preserve-me".utf8)
        let setResult = xattrValue.withUnsafeBytes { raw in
            Darwin.setxattr(fileURL.path(percentEncoded: false), xattrName, raw.baseAddress, raw.count, 0, 0)
        }
        XCTAssertEqual(setResult, 0)

        let documentIO = CoordinatedDocumentIO()
        let hosted = HostedEditor(documentIO: documentIO, autoWatchOpenedFiles: true)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        try await controller.openFile(at: fileURL, watchRootURL: dir)
        hosted.window.title = fileURL.lastPathComponent

        controller.textView.setSelectedRange(NSRange(location: 0, length: 0))
        controller.textView.setMarkedText(
            "かん",
            selectedRange: NSRange(location: 2, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertTrue(controller.textView.hasMarkedText())
        let blockedEvent = try XCTUnwrap(makeCommandSKeyEvent(windowNumber: hosted.window.windowNumber))
        XCTAssertFalse(controller.scrollView.performKeyEquivalent(with: blockedEvent))
        controller.textView.unmarkText()

        let backing = controller.textView.galleyTextStorage.string as NSString
        let markedRange = backing.range(of: "かん")
        if markedRange.location != NSNotFound {
            controller.textView.setSelectedRange(markedRange)
            controller.textView.insertText("", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        let titleRange = (controller.textView.galleyTextStorage.string as NSString).range(of: "Title")
        controller.textView.setSelectedRange(NSRange(location: NSMaxRange(titleRange), length: 0))
        controller.textView.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(controller.bufferSyncState?.isDirty, true)

        var syncTransitions: [BufferSyncState?] = []
        controller.onSyncStateChange = { syncTransitions.append($0) }

        let saveEvent = try XCTUnwrap(makeCommandSKeyEvent(windowNumber: hosted.window.windowNumber))
        XCTAssertTrue(controller.scrollView.performKeyEquivalent(with: saveEvent))

        let savedClean = await waitUntil(timeout: 5.0) {
            controller.bufferSyncState?.isDirty == false
        }
        XCTAssertTrue(savedClean)

        controller.flushOwnedWatcherForTesting()
        try await Task.sleep(for: .milliseconds(250))

        XCTAssertEqual(controller.conflictBannerState, .hidden)
        XCTAssertEqual(controller.bufferSyncState?.isDirty, false)
        XCTAssertEqual(syncTransitions.count, 1, "Self-save must not trigger spurious echo reload transitions")
        XCTAssertEqual(documentIO.mainThreadIOBlockCount, 0)

        let savedBytes = try Data(contentsOf: fileURL)
        let expectedBytes = Data([0xEF, 0xBB, 0xBF]) + Data("# Title!\r\nLine two\nFinal line without newline".utf8)
        XCTAssertEqual(savedBytes, expectedBytes)

        var st = stat()
        XCTAssertEqual(Darwin.lstat(fileURL.path(percentEncoded: false), &st), 0)
        XCTAssertEqual(UInt16(st.st_mode & 0o7777), 0o640)

        let size = Darwin.getxattr(fileURL.path(percentEncoded: false), xattrName, nil, 0, 0, XATTR_NOFOLLOW)
        XCTAssertEqual(size, xattrValue.count)
        var readBack = [UInt8](repeating: 0, count: max(0, size))
        let readCount = readBack.withUnsafeMutableBytes { raw in
            Darwin.getxattr(fileURL.path(percentEncoded: false), xattrName, raw.baseAddress, raw.count, 0, XATTR_NOFOLLOW)
        }
        XCTAssertEqual(readCount, xattrValue.count)
        XCTAssertEqual(Data(readBack), xattrValue)

        controller.textView.setSelectedRange(NSRange(location: controller.textView.galleyTextStorage.length, length: 0))
        controller.textView.insertText(" + local", replacementRange: NSRange(location: NSNotFound, length: 0))
        _ = try AtomicFileWriter.write(Data("# External overwrite\n".utf8), to: fileURL)

        let sawConflict = await waitUntil(timeout: 5.0) {
            controller.conflictBannerState.isVisible
        }
        XCTAssertTrue(sawConflict)
        controller.presentConflictDiffSheet()
        XCTAssertNotNil(controller.activeDiffSheet)

        var saveErrors: [any Error] = []
        controller.onSaveError = { saveErrors.append($0) }
        let conflictSaveEvent = try XCTUnwrap(makeCommandSKeyEvent(windowNumber: hosted.window.windowNumber))
        XCTAssertTrue(controller.scrollView.performKeyEquivalent(with: conflictSaveEvent))
        let wasRefused = await waitUntil(timeout: 5.0) { !saveErrors.isEmpty }
        XCTAssertTrue(wasRefused)
        XCTAssertEqual(saveErrors as? [GalleyEditorIOError], [.changedOnDisk(fileName: "hostile.md")])
        XCTAssertEqual(try Data(contentsOf: fileURL), Data("# External overwrite\n".utf8))
        XCTAssertTrue(controller.conflictBannerState.isVisible)
        XCTAssertEqual(controller.bufferSyncState?.isDirty, true)

        let diffSheet = try XCTUnwrap(controller.activeDiffSheet, "a refused save leaves the diff open")
        diffSheet.keepButton.performClick(nil)
        XCTAssertTrue(controller.scrollView.performKeyEquivalent(with: conflictSaveEvent))

        let resolvedClean = await waitUntil(timeout: 5.0) {
            controller.bufferSyncState?.isDirty == false && !controller.conflictBannerState.isVisible
        }
        XCTAssertTrue(resolvedClean)
        XCTAssertNil(controller.activeDiffSheet)
        XCTAssertEqual(documentIO.mainThreadIOBlockCount, 0)

        let finalBytes = try Data(contentsOf: fileURL)
        let expectedFinalBytes = Data([0xEF, 0xBB, 0xBF]) + Data("# Title!\r\nLine two\nFinal line without newline + local".utf8)
        XCTAssertEqual(finalBytes, expectedFinalBytes)
        assertTextKit2Invariants(controller)
    }

    func testConcurrentTypingDuringAsyncSaveKeepsBufferDirty() async throws {
        let dir = try FileSystemTestSupport.makeTempDirectory(prefix: "galley-banner-concurrent-save")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("concurrent.md")
        let blockerURL = dir.appendingPathComponent("blocker.md")
        try Data("# Start\n".utf8).write(to: fileURL)
        try Data("blocker\n".utf8).write(to: blockerURL)

        let documentIO = CoordinatedDocumentIO()
        let hosted = HostedEditor(documentIO: documentIO, autoWatchOpenedFiles: false)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        try await controller.openFile(at: fileURL, watchRootURL: nil)
        hosted.window.title = fileURL.lastPathComponent

        controller.textView.setSelectedRange(NSRange(location: 8, length: 0))
        controller.textView.insertText("Edit 1\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(controller.bufferSyncState?.isDirty, true)

        let largePayload = String(repeating: "0123456789abcdef\n", count: 80_000)
        let blockerTask = Task {
            try await documentIO.save(text: largePayload, metadata: DocumentMetadata(), to: blockerURL)
        }
        let saveTask = Task { @MainActor in
            try await controller.saveDocument()
        }

        await Task.yield()

        controller.textView.insertText("Edit 2 during save\n", replacementRange: NSRange(location: NSNotFound, length: 0))

        _ = try await blockerTask.value
        _ = try await saveTask.value

        XCTAssertEqual(controller.bufferSyncState?.isDirty, true)
        XCTAssertTrue(hosted.window.isDocumentEdited)
        XCTAssertEqual(hosted.window.title, "concurrent.md — Edited")
        XCTAssertEqual(controller.textView.galleyTextStorage.string, "# Start\nEdit 1\nEdit 2 during save\n")
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "# Start\nEdit 1\n")
        XCTAssertEqual(documentIO.mainThreadIOBlockCount, 0)
    }

    func testSyncLoadFileStartsBackgroundWatcherAndHandlesReloadAndConflict() async throws {
        let dir = try FileSystemTestSupport.makeTempDirectory(prefix: "galley-banner-sync-load")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("sync_loaded.md")
        try Data("# Sync Load\n\nBody.\n".utf8).write(to: fileURL)

        let documentIO = CoordinatedDocumentIO()
        let hosted = HostedEditor(documentIO: documentIO, autoWatchOpenedFiles: true)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        try controller.loadFile(at: fileURL)
        hosted.window.title = fileURL.lastPathComponent

        XCTAssertEqual(controller.currentFileURL, fileURL)
        XCTAssertEqual(controller.bufferSyncState?.isDirty, false)
        XCTAssertEqual(documentIO.syncState(for: fileURL)?.isDirty, false)

        try await Task.sleep(for: .milliseconds(150))

        let cleanExternal = "# Sync Load\n\nReloaded silently.\n"
        _ = try AtomicFileWriter.write(Data(cleanExternal.utf8), to: fileURL)

        let reloaded = await waitUntil(timeout: 5.0) {
            controller.textView.galleyTextStorage.string == cleanExternal
        }
        XCTAssertTrue(reloaded)
        XCTAssertEqual(controller.conflictBannerState, .hidden)

        controller.textView.setSelectedRange(NSRange(location: cleanExternal.utf16.count, length: 0))
        controller.textView.insertText("Unsaved line.\n", replacementRange: NSRange(location: NSNotFound, length: 0))

        let conflictExternal = "# Sync Load\n\nConflicting disk text.\n"
        _ = try AtomicFileWriter.write(Data(conflictExternal.utf8), to: fileURL)

        let sawConflict = await waitUntil(timeout: 5.0) {
            controller.conflictBannerState.details?.diskText == conflictExternal
        }
        XCTAssertTrue(sawConflict)
        XCTAssertEqual(controller.textView.galleyTextStorage.string, cleanExternal + "Unsaved line.\n")
        assertTextKit2Invariants(controller)
    }
}
