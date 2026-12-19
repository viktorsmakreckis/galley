import AppKit
import Foundation
import GalleyCore
import QuartzCore
import XCTest
@testable import GalleyApp

@MainActor
final class BannerPerfTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @MainActor
    private final class HostedBenchEditor {
        let window: NSWindow
        let controller: GalleyEditorController
        let corpusURL: URL
        let originalText: String
        let originalMetadata: DocumentMetadata
        let line25000Index: DocumentLineIndex

        init(chromeMode: EditorChromeMode = .monospaceWriter) throws {
            _ = NSApplication.shared
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)

            let controller = GalleyEditorController(
                frame: window.contentLayoutRect,
                chromeMode: chromeMode,
                autoWatchOpenedFiles: false
            )
            window.contentView = controller.scrollView
            window.orderBack(nil)
            window.makeFirstResponder(controller.textView)
            window.layoutIfNeeded()

            let corpusURL = BannerPerfTests.repoRootURL
                .appendingPathComponent(".build")
                .appendingPathComponent("test-corpus")
                .appendingPathComponent("markdown")
                .appendingPathComponent("hostile_50k.md")
            guard FileManager.default.fileExists(atPath: corpusURL.path) else {
                XCTFail("Missing \(corpusURL.path); run python3 scripts/generate-corpus.py")
                throw NSError(domain: "BannerPerfTests", code: 1)
            }
            try controller.loadFile(at: corpusURL)

            let targetLine = try XCTUnwrap(DocumentLineIndex(oneBased: 25_000))
            let lineUTF16 = try XCTUnwrap(controller.documentState.engine.bridge.lineUTF16Range(for: targetLine))
            controller.textView.scrollRangeToVisible(lineUTF16.nsRange)
            window.layoutIfNeeded()
            controller.layoutVisibleViewport()
            window.displayIfNeeded()
            CATransaction.flush()

            controller.setSelection(NSRange(location: lineUTF16.lowerBound.rawValue, length: 0))
            window.layoutIfNeeded()
            controller.layoutVisibleViewport()
            window.displayIfNeeded()
            CATransaction.flush()

            self.window = window
            self.controller = controller
            self.corpusURL = corpusURL
            self.originalText = controller.textView.galleyTextStorage.string
            self.originalMetadata = controller.documentState.metadata
            self.line25000Index = targetLine
        }

        func tearDown() {
            controller.dismissConflictDiffSheet()
            controller.stopWatching()
            window.contentView = nil
            window.orderOut(nil)
            window.close()
        }
    }

    func testHostile50kLine25000CleanAutoReloadPerformance() throws {
        try XCTSkipUnless(
            EditorBenchRunner.isBenchmarkModeEnabled,
            "Set GALLEY_BENCH=1 to run Release banner performance benchmarks"
        )

        let hosted = try HostedBenchEditor(chromeMode: .monospaceWriter)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        let window = hosted.window
        let canonicalPath = CanonicalFilePath(url: hosted.corpusURL)
        let expectedScrollY = controller.scrollView.contentView.bounds.origin.y
        XCTAssertGreaterThan(expectedScrollY, 10_000)

        let variantA = hosted.originalText.replacingOccurrences(
            of: "Paragraph 2498.2",
            with: "Paragraph 2498.A",
            options: [],
            range: hosted.originalText.range(of: "Paragraph 2498.2")
        )
        let variantB = hosted.originalText.replacingOccurrences(
            of: "Paragraph 2498.2",
            with: "Paragraph 2498.B",
            options: [],
            range: hosted.originalText.range(of: "Paragraph 2498.2")
        )
        XCTAssertNotEqual(variantA, variantB)

        let snapshotA = DocumentSnapshot(
            url: hosted.corpusURL,
            canonicalPath: canonicalPath,
            text: variantA,
            metadata: hosted.originalMetadata,
            identity: FileIdentity(inode: 1001, sha256: FileIdentity.sha256(of: Data(variantA.utf8)))
        )
        let snapshotB = DocumentSnapshot(
            url: hosted.corpusURL,
            canonicalPath: canonicalPath,
            text: variantB,
            metadata: hosted.originalMetadata,
            identity: FileIdentity(inode: 1002, sha256: FileIdentity.sha256(of: Data(variantB.utf8)))
        )

        var stepIndex = 0
        let summary = EditorBenchRunner.run(
            name: "GalleyBanner.hostile_50k.line25000.clean_auto_reload",
            warmup: 1,
            trials: 5
        ) {
            let snapshot = (stepIndex % 2 == 0) ? snapshotA : snapshotB
            stepIndex += 1

            let scrollYBefore = controller.scrollView.contentView.bounds.origin.y
            controller.applyCleanAutoReload(snapshot)
            window.displayIfNeeded()
            CATransaction.flush()

            let scrollYAfter = controller.scrollView.contentView.bounds.origin.y
            var errors = 0
            if abs(scrollYAfter - scrollYBefore) > 0.01 {
                errors += 1
            }
            if abs(scrollYAfter - expectedScrollY) > 0.01 {
                errors += 1
            }
            if controller.textView.galleyTextStorage.length != snapshot.text.utf16.count {
                errors += 1
            }

            var checksum = EditorBenchRunner.fnvOffsetBasis
            checksum = EditorBenchRunner.combineChecksum(checksum, with: UInt64(scrollYAfter.rounded()))
            checksum = EditorBenchRunner.combineChecksum(checksum, with: UInt64(controller.textView.galleyTextStorage.length))
            return EditorBenchTrialOutcome(workItems: 1, checksum: checksum, errorCount: errors)
        }

        let diagnostics = controller.diagnosticsSnapshot()
        let emptyRenderingAttrs = controller.textView.hasEmptyRenderingAttributes()
        print(summary.formattedSummary)
        print(
            String(
                format: "Clean auto-reload invariants | scrollY=%.2f | activeFragments=%d liveFragments=%d | tk1=%d unsupported=%d emptyRendering=%@",
                controller.scrollView.contentView.bounds.origin.y,
                diagnostics.activeLayoutFragmentCount,
                controller.layoutManagerDelegate.liveFragmentCount,
                diagnostics.willSwitchToNSLayoutManagerCount,
                diagnostics.unsupportedAttributeAddedCount,
                emptyRenderingAttrs ? "true" : "false"
            )
        )

        XCTAssertEqual(summary.errorCount, 0)
        XCTAssertEqual(summary.workItemCount, 5)
        XCTAssertLessThanOrEqual(diagnostics.activeLayoutFragmentCount, 90)
        XCTAssertEqual(diagnostics.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(diagnostics.unsupportedAttributeAddedCount, 0)
        XCTAssertTrue(emptyRenderingAttrs)
    }

    func testHostile50kLine25000ConflictBannerShowLayoutPerformance() throws {
        try XCTSkipUnless(
            EditorBenchRunner.isBenchmarkModeEnabled,
            "Set GALLEY_BENCH=1 to run Release banner performance benchmarks"
        )

        let hosted = try HostedBenchEditor(chromeMode: .monospaceWriter)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        let window = hosted.window

        let lineUTF16 = try XCTUnwrap(controller.documentState.engine.bridge.lineUTF16Range(for: hosted.line25000Index))
        controller.textView.setSelectedRange(NSRange(location: lineUTF16.lowerBound.rawValue, length: 0))
        controller.textView.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        window.layoutIfNeeded()
        controller.layoutVisibleViewport()
        window.displayIfNeeded()
        CATransaction.flush()

        XCTAssertEqual(controller.bufferSyncState?.isDirty, true)
        XCTAssertTrue(window.firstResponder === controller.textView)

        let baselineClipWidth = controller.scrollView.contentView.frame.width
        let diskTextA = hosted.originalText + "\n<!-- external A -->\n"
        let diskTextB = hosted.originalText + "\n<!-- external B -->\n"
        let shaA = FileIdentity.sha256(of: Data(diskTextA.utf8))
        let shaB = FileIdentity.sha256(of: Data(diskTextB.utf8))

        var runIndex = 0
        var measuredSamples: [Double] = []
        var totalErrors = 0
        var combinedChecksum = EditorBenchRunner.fnvOffsetBasis

        for iteration in 0..<6 {
            let isMeasured = iteration >= 1
            let diskText = (runIndex % 2 == 0) ? diskTextA : diskTextB
            let diskSHA = (runIndex % 2 == 0) ? shaA : shaB
            let diskInode = UInt64(2000 + runIndex)
            runIndex += 1

            if controller.conflictBannerState.isVisible {
                controller.keepMyEdits()
                window.layoutIfNeeded()
                window.displayIfNeeded()
                CATransaction.flush()
            }
            XCTAssertTrue(controller.conflictBannerView.isHidden)

            let event = WorktreeWatcherEvent.documentReloaded(
                url: hosted.corpusURL,
                outcome: .conflictDetected(
                    diskInode: diskInode,
                    diskSHA256: diskSHA,
                    diskText: diskText
                ),
                state: .conflict(
                    baseInode: controller.bufferSyncState?.baseInode ?? 1,
                    diskInode: diskInode,
                    diskSHA256: diskSHA
                )
            )

            let start = ContinuousClock.now
            controller.handleWatcherEvent(event)
            window.layoutIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            let elapsedMs = EditorBenchRunner.milliseconds(from: start.duration(to: ContinuousClock.now))

            var errors = 0
            if controller.conflictBannerView.isHidden || !controller.conflictBannerState.isVisible {
                errors += 1
            }
            if window.firstResponder !== controller.textView {
                errors += 1
            }
            if abs(controller.scrollView.contentView.frame.width - baselineClipWidth) > 0.01 {
                errors += 1
            }

            if isMeasured {
                measuredSamples.append(elapsedMs)
                totalErrors += errors
                combinedChecksum = EditorBenchRunner.combineChecksum(
                    combinedChecksum,
                    with: UInt64(controller.conflictBannerView.frame.height.rounded())
                )
            }
        }

        let summary = EditorBenchRunner.summarize(
            name: "GalleyBanner.hostile_50k.line25000.conflict_banner_show_layout",
            warmupCount: 1,
            samplesMilliseconds: measuredSamples,
            errorCount: totalErrors,
            workItemCount: measuredSamples.count,
            checksum: combinedChecksum
        )

        let diagnostics = controller.diagnosticsSnapshot()
        let emptyRenderingAttrs = controller.textView.hasEmptyRenderingAttributes()
        print(summary.formattedSummary)
        print(
            String(
                format: "Conflict banner invariants | firstResponderIsEditor=%@ | bannerHeight=%.1f | tk1=%d unsupported=%d emptyRendering=%@",
                (window.firstResponder === controller.textView) ? "true" : "false",
                controller.conflictBannerView.frame.height,
                diagnostics.willSwitchToNSLayoutManagerCount,
                diagnostics.unsupportedAttributeAddedCount,
                emptyRenderingAttrs ? "true" : "false"
            )
        )

        XCTAssertEqual(summary.errorCount, 0)
        XCTAssertEqual(summary.workItemCount, 5)
        XCTAssertLessThanOrEqual(summary.p99Milliseconds, 8.33)
        XCTAssertTrue(window.firstResponder === controller.textView)
        XCTAssertEqual(diagnostics.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(diagnostics.unsupportedAttributeAddedCount, 0)
        XCTAssertTrue(emptyRenderingAttrs)
    }
}
