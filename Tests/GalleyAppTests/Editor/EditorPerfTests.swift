import AppKit
import Foundation
import QuartzCore
import XCTest
@testable import GalleyApp
@testable import GalleyCore

internal struct EditorBenchTrialOutcome: Sendable, Equatable {
    let workItems: Int
    let checksum: UInt64
    let errorCount: Int

    init(workItems: Int = 1, checksum: UInt64 = 0, errorCount: Int = 0) {
        self.workItems = workItems
        self.checksum = checksum
        self.errorCount = errorCount
    }
}

internal struct EditorBenchSummary: Sendable, Equatable {
    let name: String
    let warmupCount: Int
    let trialCount: Int
    let samplesMilliseconds: [Double]
    let minMilliseconds: Double
    let medianMilliseconds: Double
    let p95Milliseconds: Double
    let p99Milliseconds: Double
    let maxMilliseconds: Double
    let errorCount: Int
    let workItemCount: Int
    let checksum: UInt64

    var formattedSummary: String {
        String(
            format: "%@ | warmup=%d trials=%d min=%.3fms median=%.3fms p95=%.3fms p99=%.3fms max=%.3fms errors=%d items=%d checksum=0x%016llx",
            name,
            warmupCount,
            trialCount,
            minMilliseconds,
            medianMilliseconds,
            p95Milliseconds,
            p99Milliseconds,
            maxMilliseconds,
            errorCount,
            workItemCount,
            checksum
        )
    }
}

internal enum EditorBenchRunner {
    static let fnvOffsetBasis: UInt64 = 14_695_981_039_346_656_037
    static let fnvPrime: UInt64 = 1_099_511_628_211

    static var isBenchmarkModeEnabled: Bool {
        isTruthy(environment: ProcessInfo.processInfo.environment, key: "GALLEY_BENCH")
    }

    static var enforcesLatencyGates: Bool {
        enforcesLatencyGates(environment: ProcessInfo.processInfo.environment)
    }

    static func enforcesLatencyGates(environment: [String: String]) -> Bool {
        !isTruthy(environment: environment, key: "GALLEY_BENCH_SKIP_LATENCY_GATES")
    }

    private static func isTruthy(environment: [String: String], key: String) -> Bool {
        guard let raw = environment[key]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        else {
            return false
        }
        return raw == "1" || raw == "true" || raw == "yes"
    }

    static func combineChecksum(_ existing: UInt64, with value: UInt64) -> UInt64 {
        var hash = existing
        var remaining = value
        for _ in 0..<8 {
            hash ^= remaining & 0xFF
            hash = hash &* fnvPrime
            remaining >>= 8
        }
        return hash
    }

    static func percentile(_ sortedSamples: [Double], _ fraction: Double) -> Double {
        guard !sortedSamples.isEmpty else {
            return 0
        }
        let clamped = min(max(fraction, 0), 1)
        if sortedSamples.count == 1 {
            return sortedSamples[0]
        }
        let rank = clamped * Double(sortedSamples.count - 1)
        let lowerIndex = Int(rank.rounded(.down))
        let upperIndex = Int(rank.rounded(.up))
        if lowerIndex == upperIndex {
            return sortedSamples[lowerIndex]
        }
        let weight = rank - Double(lowerIndex)
        return sortedSamples[lowerIndex] + weight * (sortedSamples[upperIndex] - sortedSamples[lowerIndex])
    }

    static func summarize(
        name: String,
        warmupCount: Int,
        samplesMilliseconds: [Double],
        errorCount: Int,
        workItemCount: Int,
        checksum: UInt64
    ) -> EditorBenchSummary {
        let sorted = samplesMilliseconds.sorted()
        return EditorBenchSummary(
            name: name,
            warmupCount: warmupCount,
            trialCount: samplesMilliseconds.count,
            samplesMilliseconds: samplesMilliseconds,
            minMilliseconds: sorted.first ?? 0,
            medianMilliseconds: percentile(sorted, 0.50),
            p95Milliseconds: percentile(sorted, 0.95),
            p99Milliseconds: percentile(sorted, 0.99),
            maxMilliseconds: sorted.last ?? 0,
            errorCount: errorCount,
            workItemCount: workItemCount,
            checksum: checksum
        )
    }

    @MainActor
    static func run(
        name: String,
        warmup: Int = 1,
        trials: Int = 5,
        operation: () throws -> EditorBenchTrialOutcome
    ) -> EditorBenchSummary {
        let actualWarmup = max(0, warmup)
        let actualTrials = max(1, trials)

        for _ in 0..<actualWarmup {
            _ = try? operation()
        }

        var samples: [Double] = []
        samples.reserveCapacity(actualTrials)
        var totalErrors = 0
        var totalWorkItems = 0
        var combinedChecksum = fnvOffsetBasis

        for _ in 0..<actualTrials {
            let start = ContinuousClock.now
            do {
                let outcome = try operation()
                let elapsed = start.duration(to: ContinuousClock.now)
                samples.append(milliseconds(from: elapsed))
                totalErrors += max(0, outcome.errorCount)
                totalWorkItems += max(0, outcome.workItems)
                combinedChecksum = combineChecksum(combinedChecksum, with: outcome.checksum)
            } catch {
                let elapsed = start.duration(to: ContinuousClock.now)
                samples.append(milliseconds(from: elapsed))
                totalErrors += 1
            }
        }

        return summarize(
            name: name,
            warmupCount: actualWarmup,
            samplesMilliseconds: samples,
            errorCount: totalErrors,
            workItemCount: totalWorkItems,
            checksum: combinedChecksum
        )
    }

    static func milliseconds(from duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000.0
            + Double(duration.components.attoseconds) / 1e15
    }
}

@MainActor
final class EditorPerfTests: XCTestCase {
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
        let line25000Index: DocumentLineIndex

        init(chromeMode: EditorChromeMode = .monospaceWriter) throws {
            TestApplication.start()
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
                chromeMode: chromeMode
            )
            window.contentView = controller.scrollView
            window.orderBack(nil)
            window.makeFirstResponder(controller.textView)
            window.layoutIfNeeded()

            let corpusURL = EditorPerfTests.repoRootURL
                .appendingPathComponent(".build")
                .appendingPathComponent("test-corpus")
                .appendingPathComponent("markdown")
                .appendingPathComponent("hostile_50k.md")
            guard FileManager.default.fileExists(atPath: corpusURL.path) else {
                XCTFail("Missing \(corpusURL.path); run python3 scripts/generate-corpus.py")
                throw NSError(domain: "EditorPerfTests", code: 1)
            }
            try controller.loadFile(at: corpusURL)

            let targetLine = try XCTUnwrap(DocumentLineIndex(oneBased: 25_000))
            let lineUTF16 = try XCTUnwrap(controller.documentState.engine.bridge.lineUTF16Range(for: targetLine))
            let nsBacking = controller.textView.galleyTextStorage.string as NSString
            let lineText = nsBacking.substring(with: lineUTF16.nsRange)
            XCTAssertTrue(
                lineText.contains("Paragraph 2498.2"),
                "Expected line 25,000 to hold Paragraph 2498.2, got: \(lineText)"
            )

            self.window = window
            self.controller = controller
            self.line25000Index = targetLine

            scrollToLine25000AndWarmViewport()
        }

        func scrollToLine25000AndWarmViewport() {
            guard let lineUTF16 = controller.documentState.engine.bridge.lineUTF16Range(for: line25000Index) else {
                return
            }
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
        }

        var visibleViewportLines: Int {
            let theme = GalleyEditorTheme.theme(for: controller.documentState.chromeMode)
            let lineHeight = max(1.0, theme.bodyParagraphStyle.minimumLineHeight)
            return Int(ceil(controller.scrollView.contentSize.height / lineHeight))
        }

        func highlightCommonLetter() {
            controller.find.open()
            controller.find.bar.query = "e"
            controller.find.findBarQueryDidChange(controller.find.bar)
            window.makeFirstResponder(controller.textView)
            scrollToLine25000AndWarmViewport()
            let count = controller.layoutManagerDelegate.matchHighlights.ranges.count
            XCTAssertGreaterThan(count, 200_000)
            print("Find bar open on \(count) matches")
        }

        func tearDown() {
            window.contentView = nil
            window.orderOut(nil)
            window.close()
            // Core Animation frees the layers of a closed window about half a second later, which would show up as one
            // slow frame in the next test.
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
        }
    }

    func testHostile50kLine25000TypingPerformance() throws {
        try measureTyping()
    }

    func testHostile50kLine25000TypingWithMatchHighlightsPerformance() throws {
        try measureTyping(withMatchHighlights: true)
    }

    private func measureTyping(withMatchHighlights: Bool = false) throws {
        try XCTSkipUnless(
            EditorBenchRunner.isBenchmarkModeEnabled,
            "Set GALLEY_BENCH=1 to run Release TextKit 2 editor performance benchmarks"
        )

        let hosted = try HostedBenchEditor(chromeMode: .monospaceWriter)
        defer { hosted.tearDown() }
        if withMatchHighlights {
            hosted.highlightCommonLetter()
        }

        let controller = hosted.controller
        let textView = controller.textView
        let storage = textView.galleyTextStorage
        let window = hosted.window
        let targetLine = hosted.line25000Index

        let keystrokesPerTrial = 20
        let trialAlphabets: [[String]] = [
            ["a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o", "p", "q", "r", "s", "t"],
            ["u", "v", "w", "x", "y", "z", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "A", "B", "C", "D"],
            ["E", "F", "G", "H", "I", "J", "K", "L", "M", "N", "O", "P", "Q", "R", "S", "T", "U", "V", "W", "X"],
            ["0", "2", "4", "6", "8", "a", "c", "e", "g", "i", "k", "m", "o", "q", "s", "u", "w", "y", "Z", "Y"],
            ["1", "3", "5", "7", "9", "b", "d", "f", "h", "j", "l", "n", "p", "r", "t", "v", "x", "z", "Q", "W"],
            ["m", "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z", "a", "b", "c", "d", "e", "f"],
        ]

        var perKeystrokeTotalMs: [Double] = []
        var storageParseMs: [Double] = []
        var layoutViewportMs: [Double] = []
        var displayFlushMs: [Double] = []
        perKeystrokeTotalMs.reserveCapacity(5 * keystrokesPerTrial)
        storageParseMs.reserveCapacity(5 * keystrokesPerTrial)
        layoutViewportMs.reserveCapacity(5 * keystrokesPerTrial)
        displayFlushMs.reserveCapacity(5 * keystrokesPerTrial)

        var runNumber = 0
        var measuredDraws = 0

        let trialSummary = EditorBenchRunner.run(
            name: "GalleyEditor.hostile_50k.line25000.20_keystrokes",
            warmup: 1,
            trials: 5
        ) {
            let currentRun = runNumber
            let isMeasured = currentRun >= 1
            runNumber += 1

            let alphabet = trialAlphabets[currentRun % trialAlphabets.count]
            guard let lineRange = controller.documentState.engine.bridge.lineUTF16Range(for: targetLine) else {
                return EditorBenchTrialOutcome(workItems: 0, checksum: 0, errorCount: 1)
            }
            let anchorLoc = lineRange.lowerBound.rawValue + 18
            var insertedCount = 0
            var checksum = EditorBenchRunner.fnvOffsetBasis
            var errors = 0
            let drawsBefore = controller.layoutManagerDelegate.drawnFragmentCount

            for step in 0..<keystrokesPerTrial {
                let ch = alphabet[step % alphabet.count]
                let expectedLengthBefore = storage.length

                let t0 = ContinuousClock.now
                storage.beginEditing()
                if step < 15 {
                    let pos = anchorLoc + insertedCount
                    storage.replaceCharacters(in: NSRange(location: pos, length: 0), with: ch)
                    insertedCount += 1
                } else {
                    let pos = anchorLoc + (step - 15)
                    storage.replaceCharacters(in: NSRange(location: pos, length: 1), with: ch)
                }
                storage.endEditing()
                let t1 = ContinuousClock.now

                controller.layoutVisibleViewport()
                let t2 = ContinuousClock.now

                window.displayIfNeeded()
                CATransaction.flush()
                let t3 = ContinuousClock.now

                let totalMs = EditorBenchRunner.milliseconds(from: t0.duration(to: t3))
                let parseMs = EditorBenchRunner.milliseconds(from: t0.duration(to: t1))
                let layoutMs = EditorBenchRunner.milliseconds(from: t1.duration(to: t2))
                let flushMs = EditorBenchRunner.milliseconds(from: t2.duration(to: t3))

                if isMeasured {
                    perKeystrokeTotalMs.append(totalMs)
                    storageParseMs.append(parseMs)
                    layoutViewportMs.append(layoutMs)
                    displayFlushMs.append(flushMs)
                }

                let expectedLengthAfter = step < 15 ? (expectedLengthBefore + 1) : expectedLengthBefore
                if storage.length != expectedLengthAfter
                    || controller.documentState.engine.bridge.utf16CodeUnitCount != storage.length
                {
                    errors += 1
                }
                checksum = EditorBenchRunner.combineChecksum(checksum, with: UInt64(storage.length))
                checksum = EditorBenchRunner.combineChecksum(
                    checksum,
                    with: UInt64(controller.documentState.engine.buffer.byteCount)
                )
            }

            if isMeasured {
                measuredDraws += (controller.layoutManagerDelegate.drawnFragmentCount - drawsBefore)
            }

            if insertedCount > 0 {
                storage.beginEditing()
                storage.replaceCharacters(in: NSRange(location: anchorLoc, length: insertedCount), with: "")
                storage.endEditing()
                controller.layoutVisibleViewport()
                window.displayIfNeeded()
                CATransaction.flush()
            }

            return EditorBenchTrialOutcome(workItems: keystrokesPerTrial, checksum: checksum, errorCount: errors)
        }

        let perKeystrokeSummary = EditorBenchRunner.summarize(
            name: "GalleyEditor.hostile_50k.line25000.per_keystroke",
            warmupCount: keystrokesPerTrial,
            samplesMilliseconds: perKeystrokeTotalMs,
            errorCount: trialSummary.errorCount,
            workItemCount: perKeystrokeTotalMs.count,
            checksum: trialSummary.checksum
        )

        let parseSorted = storageParseMs.sorted()
        let layoutSorted = layoutViewportMs.sorted()
        let flushSorted = displayFlushMs.sorted()
        let diagnostics = controller.diagnosticsSnapshot()
        let emptyRenderingAttrs = textView.hasEmptyRenderingAttributes()

        print(trialSummary.formattedSummary)
        print(perKeystrokeSummary.formattedSummary)
        print(
            String(
                format: "Keystroke phase breakdown (p50 / p99 ms) | storage+parse=%.3f/%.3f layoutViewport=%.3f/%.3f display+flush=%.3f/%.3f | target8.33ms=%@ | draws=%d | tk1=%d unsupported=%d emptyRendering=%@",
                EditorBenchRunner.percentile(parseSorted, 0.50),
                EditorBenchRunner.percentile(parseSorted, 0.99),
                EditorBenchRunner.percentile(layoutSorted, 0.50),
                EditorBenchRunner.percentile(layoutSorted, 0.99),
                EditorBenchRunner.percentile(flushSorted, 0.50),
                EditorBenchRunner.percentile(flushSorted, 0.99),
                perKeystrokeSummary.p99Milliseconds <= 8.33 ? "MET" : "ABOVE_8.33ms_WITHIN_16ms_GATE",
                measuredDraws,
                diagnostics.willSwitchToNSLayoutManagerCount,
                diagnostics.unsupportedAttributeAddedCount,
                emptyRenderingAttrs ? "true" : "false"
            )
        )

        XCTAssertEqual(trialSummary.errorCount, 0)
        XCTAssertEqual(perKeystrokeSummary.errorCount, 0)
        XCTAssertEqual(perKeystrokeSummary.workItemCount, 100)
        XCTAssertGreaterThan(measuredDraws, 0, "Expected displayIfNeeded to draw frames during typing benchmark")
        XCTAssertEqual(diagnostics.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(diagnostics.unsupportedAttributeAddedCount, 0)
        XCTAssertTrue(emptyRenderingAttrs)
        if EditorBenchRunner.enforcesLatencyGates {
            XCTAssertLessThanOrEqual(perKeystrokeSummary.p99Milliseconds, 16.0)
        }
    }

    func testHostile50kLine25000ConcealTogglePerformance() throws {
        try XCTSkipUnless(
            EditorBenchRunner.isBenchmarkModeEnabled,
            "Set GALLEY_BENCH=1 to run Release TextKit 2 editor performance benchmarks"
        )

        let hosted = try HostedBenchEditor(chromeMode: .monospaceWriter)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        let window = hosted.window
        let targetLine = hosted.line25000Index

        let lineUTF16 = try XCTUnwrap(controller.documentState.engine.bridge.lineUTF16Range(for: targetLine))
        let nsBacking = controller.textView.galleyTextStorage.string as NSString
        let lineText = nsBacking.substring(with: lineUTF16.nsRange)
        let localBold = (lineText as NSString).range(of: "**TextKit 2**")
        XCTAssertNotEqual(localBold.location, NSNotFound)

        let outsideSelection = NSRange(location: lineUTF16.lowerBound.rawValue, length: 0)
        let insideSelection = NSRange(location: lineUTF16.lowerBound.rawValue + localBold.location + 4, length: 0)

        controller.setSelection(outsideSelection)
        controller.layoutVisibleViewport()
        window.displayIfNeeded()
        CATransaction.flush()
        XCTAssertTrue(controller.documentState.currentPlan.revealedDelimiterSpans.isEmpty)

        let togglesPerTrial = 20
        var perToggleMs: [Double] = []
        perToggleMs.reserveCapacity(5 * togglesPerTrial)

        var runNumber = 0
        var verifiedFlips = 0

        let trialSummary = EditorBenchRunner.run(
            name: "GalleyEditor.hostile_50k.line25000.20_toggles",
            warmup: 1,
            trials: 5
        ) {
            let currentRun = runNumber
            let isMeasured = currentRun >= 1
            runNumber += 1

            var checksum = EditorBenchRunner.fnvOffsetBasis
            var errors = 0

            for step in 0..<togglesPerTrial {
                let revealStep = (step % 2 == 0)
                let nextSelection = revealStep ? insideSelection : outsideSelection

                let start = ContinuousClock.now
                controller.setSelection(nextSelection)
                controller.layoutVisibleViewport()
                window.displayIfNeeded()
                CATransaction.flush()
                let elapsedMs = EditorBenchRunner.milliseconds(from: start.duration(to: ContinuousClock.now))

                let revealedCount = controller.documentState.currentPlan.revealedDelimiterSpans.count
                let concealedCount = controller.documentState.currentPlan.concealedSpans.count
                let expectedFlipOK = revealStep ? (revealedCount >= 2) : (revealedCount == 0)
                if expectedFlipOK {
                    if isMeasured {
                        verifiedFlips += 1
                    }
                } else {
                    errors += 1
                }

                if isMeasured {
                    perToggleMs.append(elapsedMs)
                }

                checksum = EditorBenchRunner.combineChecksum(checksum, with: UInt64(revealedCount))
                checksum = EditorBenchRunner.combineChecksum(checksum, with: UInt64(concealedCount))
            }

            return EditorBenchTrialOutcome(workItems: togglesPerTrial, checksum: checksum, errorCount: errors)
        }

        let perToggleSummary = EditorBenchRunner.summarize(
            name: "GalleyEditor.hostile_50k.line25000.per_toggle",
            warmupCount: togglesPerTrial,
            samplesMilliseconds: perToggleMs,
            errorCount: trialSummary.errorCount,
            workItemCount: perToggleMs.count,
            checksum: trialSummary.checksum
        )

        print(trialSummary.formattedSummary)
        print(perToggleSummary.formattedSummary)
        print(
            String(
                format: "Conceal toggle verification | verifiedFlips=%d/%d | tk1=%d unsupported=%d",
                verifiedFlips,
                5 * togglesPerTrial,
                controller.textView.willSwitchToNSLayoutManagerCount,
                controller.textView.unsupportedAttributeAddedCount
            )
        )

        XCTAssertEqual(trialSummary.errorCount, 0)
        XCTAssertEqual(perToggleSummary.workItemCount, 100)
        XCTAssertEqual(verifiedFlips, 100)
        XCTAssertEqual(controller.textView.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(controller.textView.unsupportedAttributeAddedCount, 0)
        XCTAssertTrue(controller.textView.hasEmptyRenderingAttributes())
        if EditorBenchRunner.enforcesLatencyGates {
            XCTAssertLessThanOrEqual(perToggleSummary.medianMilliseconds, 2.0)
        }
    }

    func testHostile50kViewportFragmentScopingAndScrollHitchPerformance() throws {
        try measureScrolling()
    }

    func testHostile50kScrollWithMatchHighlightsPerformance() throws {
        try measureScrolling(withMatchHighlights: true)
    }

    private func measureScrolling(withMatchHighlights: Bool = false) throws {
        try XCTSkipUnless(
            EditorBenchRunner.isBenchmarkModeEnabled,
            "Set GALLEY_BENCH=1 to run Release TextKit 2 editor performance benchmarks"
        )

        let hosted = try HostedBenchEditor(chromeMode: .monospaceWriter)
        defer { hosted.tearDown() }
        if withMatchHighlights {
            hosted.highlightCommonLetter()
        }

        let controller = hosted.controller
        let window = hosted.window
        let clipView = controller.scrollView.contentView
        let visibleLines = hosted.visibleViewportLines
        let fragmentCeiling = 3 * visibleLines

        let initialActiveFragments = controller.layoutManagerDelegate.activeLayoutFragmentCount
        let initialLiveFragments = controller.layoutManagerDelegate.liveFragmentCount
        print(
            String(
                format: "Viewport scoping at line 25,000 | visibleLines=%d ceiling=%d activeFragments=%d liveFragments=%d",
                visibleLines,
                fragmentCeiling,
                initialActiveFragments,
                initialLiveFragments
            )
        )
        XCTAssertGreaterThan(initialActiveFragments, 0)
        XCTAssertLessThanOrEqual(initialActiveFragments, fragmentCeiling)

        let baseScrollY = clipView.bounds.origin.y
        XCTAssertGreaterThan(baseScrollY, 10_000.0)

        let stepsPerTrial = 60
        let stepDeltaY: CGFloat = 48.0
        var perStepMs: [Double] = []
        perStepMs.reserveCapacity(5 * stepsPerTrial)

        var runNumber = 0
        var hitchCount = 0
        var maxActiveFragmentsAfterScroll = initialActiveFragments
        var maxLiveFragmentsAfterScroll = initialLiveFragments

        let trialSummary = EditorBenchRunner.run(
            name: "GalleyEditor.hostile_50k.line25000.60_scroll_steps",
            warmup: 1,
            trials: 5
        ) {
            let currentRun = runNumber
            let isMeasured = currentRun >= 1
            runNumber += 1

            clipView.scroll(to: NSPoint(x: 0, y: baseScrollY))
            controller.scrollView.reflectScrolledClipView(clipView)
            controller.layoutVisibleViewport()
            window.displayIfNeeded()
            CATransaction.flush()

            var checksum = EditorBenchRunner.fnvOffsetBasis
            var errors = 0
            let trialStartY = clipView.bounds.origin.y
            var currentY = trialStartY

            for step in 1...stepsPerTrial {
                let targetY = trialStartY + CGFloat(step) * stepDeltaY
                let start = ContinuousClock.now
                clipView.scroll(to: NSPoint(x: 0, y: targetY))
                controller.scrollView.reflectScrolledClipView(clipView)
                controller.layoutVisibleViewport()
                window.displayIfNeeded()
                CATransaction.flush()
                let elapsedMs = EditorBenchRunner.milliseconds(from: start.duration(to: ContinuousClock.now))

                let observedY = clipView.bounds.origin.y
                if observedY <= currentY {
                    errors += 1
                }
                currentY = observedY

                if isMeasured {
                    perStepMs.append(elapsedMs)
                    if elapsedMs > 16.67 {
                        hitchCount += 1
                    }
                }

                checksum = EditorBenchRunner.combineChecksum(checksum, with: UInt64(observedY.rounded()))
            }

            let activeAfter = controller.layoutManagerDelegate.activeLayoutFragmentCount
            let liveAfter = controller.layoutManagerDelegate.liveFragmentCount
            if isMeasured {
                maxActiveFragmentsAfterScroll = max(maxActiveFragmentsAfterScroll, activeAfter)
                maxLiveFragmentsAfterScroll = max(maxLiveFragmentsAfterScroll, liveAfter)
            }
            checksum = EditorBenchRunner.combineChecksum(checksum, with: UInt64(activeAfter))

            return EditorBenchTrialOutcome(workItems: stepsPerTrial, checksum: checksum, errorCount: errors)
        }

        let perStepSummary = EditorBenchRunner.summarize(
            name: "GalleyEditor.hostile_50k.line25000.per_scroll_step",
            warmupCount: stepsPerTrial,
            samplesMilliseconds: perStepMs,
            errorCount: trialSummary.errorCount,
            workItemCount: perStepMs.count,
            checksum: trialSummary.checksum
        )

        let finalActiveFragments = controller.layoutManagerDelegate.activeLayoutFragmentCount
        let finalLiveFragments = controller.layoutManagerDelegate.liveFragmentCount

        print(trialSummary.formattedSummary)
        print(perStepSummary.formattedSummary)
        print(
            String(
                format: "Scroll hitch & scoping summary | hitchesOver16.67ms=%d | visibleLines=%d ceiling=%d finalActive=%d maxActive=%d finalLive=%d maxLive=%d | tk1=%d unsupported=%d",
                hitchCount,
                visibleLines,
                fragmentCeiling,
                finalActiveFragments,
                maxActiveFragmentsAfterScroll,
                finalLiveFragments,
                maxLiveFragmentsAfterScroll,
                controller.textView.willSwitchToNSLayoutManagerCount,
                controller.textView.unsupportedAttributeAddedCount
            )
        )

        XCTAssertEqual(trialSummary.errorCount, 0)
        XCTAssertEqual(perStepSummary.workItemCount, 300)
        if EditorBenchRunner.enforcesLatencyGates {
            XCTAssertEqual(hitchCount, 0)
            XCTAssertLessThanOrEqual(perStepSummary.maxMilliseconds, 16.67)
        }
        XCTAssertGreaterThan(finalActiveFragments, 0)
        // Lines that were on screen stay laid out. Taking their layout away would move the text under the reader.
        let scrolledPages = CGFloat(stepsPerTrial) * stepDeltaY / clipView.bounds.height
        let scrolledLines = Int(ceil(scrolledPages * CGFloat(visibleLines)))
        XCTAssertLessThanOrEqual(finalActiveFragments, fragmentCeiling + scrolledLines)
        XCTAssertLessThanOrEqual(maxActiveFragmentsAfterScroll, fragmentCeiling + scrolledLines)
        XCTAssertEqual(controller.textView.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(controller.textView.unsupportedAttributeAddedCount, 0)
        XCTAssertTrue(controller.textView.hasEmptyRenderingAttributes())
    }

    func testHostile50kReplaceAllPerformance() throws {
        try XCTSkipUnless(
            EditorBenchRunner.isBenchmarkModeEnabled,
            "Set GALLEY_BENCH=1 to run Release TextKit 2 editor performance benchmarks"
        )
        let hosted = try HostedBenchEditor(chromeMode: .monospaceWriter)
        defer { hosted.tearDown() }
        let controller = hosted.controller
        let find = controller.find
        find.open(showingReplace: true)

        for (query, replacement) in [("with", "without"), ("e", "E")] {
            find.bar.query = query
            find.bar.replacementField.stringValue = replacement
            find.bar.caseButton.state = .on
            func refresh() {
                find.findBarQueryDidChange(find.bar)
                hosted.window.displayIfNeeded()
                CATransaction.flush()
            }
            func waitForAddresses() {
                while !find.isUpToDate {
                    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
                }
            }
            /// The second press answers the question about hidden matches.
            func replaceAll() {
                find.findBarReplaceAll(find.bar)
                if find.bar.question != nil {
                    find.findBarReplaceAll(find.bar)
                }
            }
            refresh()
            waitForAddresses()
            let original = controller.textView.galleyTextStorage.string
            let count = controller.layoutManagerDelegate.matchHighlights.ranges.count
            func run(_ name: String, prepare: () -> Void, _ body: @escaping () -> Void) {
                var samples: [Double] = []
                for trial in 0..<6 {
                    prepare()
                    let start = ContinuousClock.now
                    body()
                    controller.layoutVisibleViewport()
                    hosted.window.displayIfNeeded()
                    CATransaction.flush()
                    if trial > 0 {
                        samples.append(EditorBenchRunner.milliseconds(from: start.duration(to: .now)))
                    }
                }
                print(
                    EditorBenchRunner.summarize(
                        name: "Find.\(name).\(count)_matches",
                        warmupCount: 1,
                        samplesMilliseconds: samples,
                        errorCount: 0,
                        workItemCount: samples.count,
                        checksum: 0
                    ).formattedSummary
                )
            }
            let undoManager = try XCTUnwrap(controller.undoManager(for: controller.textView))
            func undoIfReplaced() {
                if undoManager.canUndo {
                    undoManager.undo()
                }
                refresh()
                waitForAddresses()
            }
            run("refresh", prepare: {}, refresh)
            run("replaceAll", prepare: undoIfReplaced, replaceAll)
            XCTAssertNotEqual(controller.textView.galleyTextStorage.string, original)
            undoIfReplaced()
            func replaceAgain() {
                waitForAddresses()
                replaceAll()
            }
            run("undoReplaceAll", prepare: replaceAgain) { undoManager.undo() }
            XCTAssertEqual(controller.textView.galleyTextStorage.string, original)
        }
    }
}
