import AppKit
import Foundation
import QuartzCore
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
final class ChromePerfTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func makeHostedHostile50kWindow(
        initialMode: EditorChromeMode
    ) throws -> (controller: MainWindowController, line25000Index: DocumentLineIndex) {
        _ = NSApplication.shared
        let corpusURL = Self.repoRootURL
            .appendingPathComponent(".build")
            .appendingPathComponent("test-corpus")
            .appendingPathComponent("markdown")
            .appendingPathComponent("hostile_50k.md")
        guard FileManager.default.fileExists(atPath: corpusURL.path) else {
            XCTFail("Missing \(corpusURL.path); run python3 scripts/generate-corpus.py")
            throw NSError(domain: "ChromePerfTests", code: 1)
        }

        let controller = MainWindowController(
            contentRect: MainWindowController.defaultWindowRect,
            initialMode: initialMode,
            autoWatchFiles: false
        )
        controller.window?.orderBack(nil)
        try controller.openStandaloneFile(at: corpusURL, chromeMode: initialMode)

        let editor = controller.editorController
        let targetLine = try XCTUnwrap(DocumentLineIndex(oneBased: 25_000))
        let lineUTF16 = try XCTUnwrap(editor.documentState.engine.bridge.lineUTF16Range(for: targetLine))
        let lineText = (editor.textView.galleyTextStorage.string as NSString).substring(with: lineUTF16.nsRange)
        XCTAssertTrue(
            lineText.contains("Paragraph 2498.2"),
            "Expected line 25,000 to hold Paragraph 2498.2, got: \(lineText)"
        )

        editor.textView.scrollRangeToVisible(lineUTF16.nsRange)
        controller.window?.layoutIfNeeded()
        editor.layoutVisibleViewport()
        controller.window?.displayIfNeeded()
        CATransaction.flush()

        editor.setSelection(NSRange(location: lineUTF16.lowerBound.rawValue, length: 0))
        controller.window?.layoutIfNeeded()
        editor.layoutVisibleViewport()
        controller.window?.displayIfNeeded()
        CATransaction.flush()

        return (controller, targetLine)
    }

    func testHostile50kLine25000ModeTogglePerformance() throws {
        try XCTSkipUnless(
            EditorBenchRunner.isBenchmarkModeEnabled,
            "Set GALLEY_BENCH=1 to run Release Chrome performance benchmarks"
        )

        let (controller, _) = try makeHostedHostile50kWindow(initialMode: .technicalIDE)
        defer {
            controller.stopWatching()
            controller.window?.orderOut(nil)
            controller.close()
        }

        let window = try XCTUnwrap(controller.window)
        let editor = controller.editorController
        let textView = editor.textView
        let clipView = editor.scrollView.contentView
        let initialSuperview = editor.scrollView.superview
        let baselineScrollY = clipView.bounds.origin.y
        let baselineSelection = textView.selectedRange()
        XCTAssertGreaterThan(baselineScrollY, 10_000.0)

        let togglesPerTrial = 10
        var perToggleTotalMs: [Double] = []
        var displayFlushMs: [Double] = []
        var applyLayoutSamples: [Double] = []
        var editorSetModeSamples: [Double] = []
        var restoreScrollSamples: [Double] = []
        var syncModelsSamples: [Double] = []
        var commitSamples: [Double] = []
        var ideToMonoSamples: [Double] = []
        var monoToIDESamples: [Double] = []
        perToggleTotalMs.reserveCapacity(5 * togglesPerTrial)
        displayFlushMs.reserveCapacity(5 * togglesPerTrial)

        var runNumber = 0
        var maxObservedScrollDelta: CGFloat = 0

        let trialSummary = EditorBenchRunner.run(
            name: "Chrome.hostile_50k.line25000.10_mode_toggles",
            warmup: 1,
            trials: 5
        ) {
            let isMeasured = runNumber >= 1
            runNumber += 1

            var checksum = EditorBenchRunner.fnvOffsetBasis
            var errors = 0

            for _ in 0..<togglesPerTrial {
                let expectedMode = controller.layoutState.mode.toggled

                let t0 = ContinuousClock.now
                controller.toggleViewMode(nil)
                let t1 = ContinuousClock.now

                window.layoutIfNeeded()
                window.displayIfNeeded()
                CATransaction.flush()
                let t2 = ContinuousClock.now

                let totalMs = EditorBenchRunner.milliseconds(from: t0.duration(to: t2))
                let flushMs = EditorBenchRunner.milliseconds(from: t1.duration(to: t2))

                let observedScrollY = clipView.bounds.origin.y
                let scrollDelta = abs(observedScrollY - baselineScrollY)
                if isMeasured {
                    perToggleTotalMs.append(totalMs)
                    displayFlushMs.append(flushMs)
                    let phases = controller.lastModeToggleTimings
                    applyLayoutSamples.append(phases.applyLayoutMs)
                    editorSetModeSamples.append(phases.editorSetModeMs)
                    restoreScrollSamples.append(phases.restoreScrollMs)
                    syncModelsSamples.append(phases.syncModelsMs)
                    commitSamples.append(phases.commitMs)
                    if expectedMode == .monospaceWriter {
                        ideToMonoSamples.append(totalMs)
                    } else {
                        monoToIDESamples.append(totalMs)
                    }
                    maxObservedScrollDelta = max(maxObservedScrollDelta, scrollDelta)
                }

                if controller.layoutState.mode != expectedMode
                    || editor.documentState.chromeMode != expectedMode
                    || editor.scrollView.superview !== initialSuperview
                    || scrollDelta > 0.001
                    || textView.selectedRange() != baselineSelection
                {
                    errors += 1
                }

                checksum = EditorBenchRunner.combineChecksum(
                    checksum,
                    with: UInt64(expectedMode == .technicalIDE ? 1 : 2)
                )
                checksum = EditorBenchRunner.combineChecksum(
                    checksum,
                    with: UInt64(observedScrollY.rounded())
                )
            }

            return EditorBenchTrialOutcome(workItems: togglesPerTrial, checksum: checksum, errorCount: errors)
        }

        let perToggleSummary = EditorBenchRunner.summarize(
            name: "Chrome.hostile_50k.line25000.per_mode_toggle",
            warmupCount: togglesPerTrial,
            samplesMilliseconds: perToggleTotalMs,
            errorCount: trialSummary.errorCount,
            workItemCount: perToggleTotalMs.count,
            checksum: trialSummary.checksum
        )

        let flushSorted = displayFlushMs.sorted()
        let applySorted = applyLayoutSamples.sorted()
        let editorSorted = editorSetModeSamples.sorted()
        let restoreSorted = restoreScrollSamples.sorted()
        let syncSorted = syncModelsSamples.sorted()
        let commitSorted = commitSamples.sorted()
        let ideToMonoSorted = ideToMonoSamples.sorted()
        let monoToIDESorted = monoToIDESamples.sorted()
        let diagnostics = editor.diagnosticsSnapshot()

        print(trialSummary.formattedSummary)
        print(perToggleSummary.formattedSummary)
        print(
            String(
                format: "Mode toggle phase breakdown (p50 / p99 ms) | applyLayout=%.3f/%.3f editorSetMode=%.3f/%.3f restoreScroll=%.3f/%.3f syncModels=%.3f/%.3f commit=%.3f/%.3f display+flush=%.3f/%.3f | IDE->Mono=%.3f/%.3f Mono->IDE=%.3f/%.3f | maxScrollDelta=%.4fpt | target8.33ms=%@ | tk1=%d unsupported=%d emptyRendering=%@",
                EditorBenchRunner.percentile(applySorted, 0.50),
                EditorBenchRunner.percentile(applySorted, 0.99),
                EditorBenchRunner.percentile(editorSorted, 0.50),
                EditorBenchRunner.percentile(editorSorted, 0.99),
                EditorBenchRunner.percentile(restoreSorted, 0.50),
                EditorBenchRunner.percentile(restoreSorted, 0.99),
                EditorBenchRunner.percentile(syncSorted, 0.50),
                EditorBenchRunner.percentile(syncSorted, 0.99),
                EditorBenchRunner.percentile(commitSorted, 0.50),
                EditorBenchRunner.percentile(commitSorted, 0.99),
                EditorBenchRunner.percentile(flushSorted, 0.50),
                EditorBenchRunner.percentile(flushSorted, 0.99),
                EditorBenchRunner.percentile(ideToMonoSorted, 0.50),
                EditorBenchRunner.percentile(ideToMonoSorted, 0.99),
                EditorBenchRunner.percentile(monoToIDESorted, 0.50),
                EditorBenchRunner.percentile(monoToIDESorted, 0.99),
                maxObservedScrollDelta,
                perToggleSummary.p99Milliseconds <= 8.33 ? "MET" : "ABOVE_8.33ms_WITHIN_16ms_GATE",
                diagnostics.willSwitchToNSLayoutManagerCount,
                diagnostics.unsupportedAttributeAddedCount,
                textView.hasEmptyRenderingAttributes() ? "true" : "false"
            )
        )

        XCTAssertEqual(trialSummary.errorCount, 0)
        XCTAssertEqual(perToggleSummary.errorCount, 0)
        XCTAssertEqual(perToggleSummary.workItemCount, 50)
        XCTAssertLessThanOrEqual(maxObservedScrollDelta, 0.001)
        XCTAssertEqual(diagnostics.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(diagnostics.unsupportedAttributeAddedCount, 0)
        XCTAssertTrue(textView.hasEmptyRenderingAttributes())
        XCTAssertLessThanOrEqual(perToggleSummary.p99Milliseconds, 16.0)
    }

    func testHostile50kLine25000ChromeHostedTypingPerformance() throws {
        try XCTSkipUnless(
            EditorBenchRunner.isBenchmarkModeEnabled,
            "Set GALLEY_BENCH=1 to run Release Chrome performance benchmarks"
        )

        let (controller, targetLine) = try makeHostedHostile50kWindow(initialMode: .technicalIDE)
        defer {
            controller.stopWatching()
            controller.window?.orderOut(nil)
            controller.close()
        }

        let window = try XCTUnwrap(controller.window)
        let editor = controller.editorController
        let textView = editor.textView
        let storage = textView.galleyTextStorage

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
            name: "Chrome.hostile_50k.line25000.technicalIDE.20_keystrokes",
            warmup: 1,
            trials: 5
        ) {
            let currentRun = runNumber
            let isMeasured = currentRun >= 1
            runNumber += 1

            let alphabet = trialAlphabets[currentRun % trialAlphabets.count]
            guard let lineRange = editor.documentState.engine.bridge.lineUTF16Range(for: targetLine) else {
                return EditorBenchTrialOutcome(workItems: 0, checksum: 0, errorCount: 1)
            }
            let anchorLoc = lineRange.lowerBound.rawValue + 18
            var insertedCount = 0
            var checksum = EditorBenchRunner.fnvOffsetBasis
            var errors = 0
            let drawsBefore = editor.layoutManagerDelegate.drawnFragmentCount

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

                editor.layoutVisibleViewport()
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
                    || editor.documentState.engine.bridge.utf16CodeUnitCount != storage.length
                {
                    errors += 1
                }
                checksum = EditorBenchRunner.combineChecksum(checksum, with: UInt64(storage.length))
                checksum = EditorBenchRunner.combineChecksum(
                    checksum,
                    with: UInt64(editor.documentState.engine.buffer.byteCount)
                )
            }

            if isMeasured {
                measuredDraws += (editor.layoutManagerDelegate.drawnFragmentCount - drawsBefore)
            }

            if insertedCount > 0 {
                storage.beginEditing()
                storage.replaceCharacters(in: NSRange(location: anchorLoc, length: insertedCount), with: "")
                storage.endEditing()
                editor.layoutVisibleViewport()
                window.displayIfNeeded()
                CATransaction.flush()
            }

            return EditorBenchTrialOutcome(workItems: keystrokesPerTrial, checksum: checksum, errorCount: errors)
        }

        let perKeystrokeSummary = EditorBenchRunner.summarize(
            name: "Chrome.hostile_50k.line25000.technicalIDE.per_keystroke",
            warmupCount: keystrokesPerTrial,
            samplesMilliseconds: perKeystrokeTotalMs,
            errorCount: trialSummary.errorCount,
            workItemCount: perKeystrokeTotalMs.count,
            checksum: trialSummary.checksum
        )

        let parseSorted = storageParseMs.sorted()
        let layoutSorted = layoutViewportMs.sorted()
        let flushSorted = displayFlushMs.sorted()
        let diagnostics = editor.diagnosticsSnapshot()

        print(trialSummary.formattedSummary)
        print(perKeystrokeSummary.formattedSummary)
        print(
            String(
                format: "Chrome-hosted keystroke phase breakdown (p50 / p99 ms) | storage+parse=%.3f/%.3f layoutViewport=%.3f/%.3f display+flush=%.3f/%.3f | target8.33ms=%@ | draws=%d | gutterFragments=%d | tk1=%d unsupported=%d",
                EditorBenchRunner.percentile(parseSorted, 0.50),
                EditorBenchRunner.percentile(parseSorted, 0.99),
                EditorBenchRunner.percentile(layoutSorted, 0.50),
                EditorBenchRunner.percentile(layoutSorted, 0.99),
                EditorBenchRunner.percentile(flushSorted, 0.50),
                EditorBenchRunner.percentile(flushSorted, 0.99),
                perKeystrokeSummary.p99Milliseconds <= 8.33 ? "MET" : "ABOVE_8.33ms_WITHIN_16ms_GATE",
                measuredDraws,
                controller.lineNumberGutterView.lastEnumeratedFragmentCount,
                diagnostics.willSwitchToNSLayoutManagerCount,
                diagnostics.unsupportedAttributeAddedCount
            )
        )

        XCTAssertEqual(trialSummary.errorCount, 0)
        XCTAssertEqual(perKeystrokeSummary.errorCount, 0)
        XCTAssertEqual(perKeystrokeSummary.workItemCount, 100)
        XCTAssertGreaterThan(measuredDraws, 0)
        XCTAssertEqual(diagnostics.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(diagnostics.unsupportedAttributeAddedCount, 0)
        XCTAssertTrue(textView.hasEmptyRenderingAttributes())
        XCTAssertLessThanOrEqual(perKeystrokeSummary.p99Milliseconds, 16.0)
    }

    func testHostile50kLine25000AppearanceSwitchPerformance() throws {
        try XCTSkipUnless(
            EditorBenchRunner.isBenchmarkModeEnabled,
            "Set GALLEY_BENCH=1 to run Release Chrome performance benchmarks"
        )

        let previousAppearance = NSApplication.shared.appearance
        defer {
            NSApplication.shared.appearance = previousAppearance
        }

        let lightAppearance = try XCTUnwrap(NSAppearance(named: .aqua))
        let darkAppearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        NSApplication.shared.appearance = darkAppearance

        let (controller, _) = try makeHostedHostile50kWindow(initialMode: .technicalIDE)
        defer {
            controller.stopWatching()
            controller.window?.orderOut(nil)
            controller.close()
        }

        let window = try XCTUnwrap(controller.window)
        let editor = controller.editorController
        let textView = editor.textView
        let clipView = editor.scrollView.contentView
        let baselineScrollY = clipView.bounds.origin.y
        let baselineSelection = textView.selectedRange()
        XCTAssertGreaterThan(baselineScrollY, 10_000.0)

        let switchesPerTrial = 10
        var perSwitchTotalMs: [Double] = []
        var applyAppearanceMs: [Double] = []
        var windowLayoutMs: [Double] = []
        var windowDisplayMs: [Double] = []
        var caFlushMs: [Double] = []
        var applyThemeMs: [Double] = []
        var markDisplayMs: [Double] = []
        var darkToLightMs: [Double] = []
        var lightToDarkMs: [Double] = []
        perSwitchTotalMs.reserveCapacity(5 * switchesPerTrial)
        applyAppearanceMs.reserveCapacity(5 * switchesPerTrial)
        windowLayoutMs.reserveCapacity(5 * switchesPerTrial)
        windowDisplayMs.reserveCapacity(5 * switchesPerTrial)
        caFlushMs.reserveCapacity(5 * switchesPerTrial)

        let expectedLightCanvas = ChromePalette.canvasBackground.resolvedColor(for: lightAppearance)
        let expectedDarkCanvas = ChromePalette.canvasBackground.resolvedColor(for: darkAppearance)

        var runNumber = 0
        var maxObservedScrollDelta: CGFloat = 0

        let trialSummary = EditorBenchRunner.run(
            name: "Chrome.hostile_50k.line25000.10_appearance_switches",
            warmup: 1,
            trials: 5
        ) {
            let isMeasured = runNumber >= 1
            runNumber += 1

            var checksum = EditorBenchRunner.fnvOffsetBasis
            var errors = 0

            for step in 0..<switchesPerTrial {
                autoreleasepool {
                    let toLight = (step % 2 == 0)
                    let targetAppearance = toLight ? lightAppearance : darkAppearance
                    let expectedCanvas = toLight ? expectedLightCanvas : expectedDarkCanvas

                    let t0 = ContinuousClock.now
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    NSApplication.shared.appearance = targetAppearance
                    CATransaction.commit()
                    let t1 = ContinuousClock.now

                    window.layoutIfNeeded()
                    let t2 = ContinuousClock.now
                    window.displayIfNeeded()
                    let t3 = ContinuousClock.now
                    CATransaction.flush()
                    let t4 = ContinuousClock.now

                    let totalMs = EditorBenchRunner.milliseconds(from: t0.duration(to: t4))
                    let applyMs = EditorBenchRunner.milliseconds(from: t0.duration(to: t1))
                    let wLayoutMs = EditorBenchRunner.milliseconds(from: t1.duration(to: t2))
                    let wDisplayMs = EditorBenchRunner.milliseconds(from: t2.duration(to: t3))
                    let flushMs = EditorBenchRunner.milliseconds(from: t3.duration(to: t4))

                    let observedScrollY = clipView.bounds.origin.y
                    let scrollDelta = abs(observedScrollY - baselineScrollY)

                    if isMeasured {
                        perSwitchTotalMs.append(totalMs)
                        applyAppearanceMs.append(applyMs)
                        windowLayoutMs.append(wLayoutMs)
                        windowDisplayMs.append(wDisplayMs)
                        caFlushMs.append(flushMs)
                        let refresh = editor.lastAppearanceRefreshTimings
                        applyThemeMs.append(refresh.applyThemeMs)
                        markDisplayMs.append(refresh.markDisplayMs)
                        if toLight {
                            darkToLightMs.append(totalMs)
                        } else {
                            lightToDarkMs.append(totalMs)
                        }
                        maxObservedScrollDelta = max(maxObservedScrollDelta, scrollDelta)
                    }

                    var colorMatches = false
                    if let bgCG = controller.chromeRootView.layer?.backgroundColor,
                       let bgNS = NSColor(cgColor: bgCG)?.usingColorSpace(.sRGB)
                    {
                        colorMatches = abs(bgNS.redComponent - expectedCanvas.redComponent) <= 0.015
                            && abs(bgNS.greenComponent - expectedCanvas.greenComponent) <= 0.015
                            && abs(bgNS.blueComponent - expectedCanvas.blueComponent) <= 0.015
                    }

                    if !colorMatches
                        || scrollDelta > 0.001
                        || textView.selectedRange() != baselineSelection
                        || !textView.hasEmptyRenderingAttributes()
                    {
                        errors += 1
                    }

                    checksum = EditorBenchRunner.combineChecksum(checksum, with: UInt64(toLight ? 1 : 2))
                    checksum = EditorBenchRunner.combineChecksum(checksum, with: UInt64(observedScrollY.rounded()))
                }
            }

            return EditorBenchTrialOutcome(workItems: switchesPerTrial, checksum: checksum, errorCount: errors)
        }

        let perSwitchSummary = EditorBenchRunner.summarize(
            name: "Chrome.hostile_50k.line25000.per_appearance_switch",
            warmupCount: switchesPerTrial,
            samplesMilliseconds: perSwitchTotalMs,
            errorCount: trialSummary.errorCount,
            workItemCount: perSwitchTotalMs.count,
            checksum: trialSummary.checksum
        )

        let applySorted = applyAppearanceMs.sorted()
        let wLayoutSorted = windowLayoutMs.sorted()
        let wDisplaySorted = windowDisplayMs.sorted()
        let caFlushSorted = caFlushMs.sorted()
        let themeSorted = applyThemeMs.sorted()
        let markDisplaySorted = markDisplayMs.sorted()
        let darkToLightSorted = darkToLightMs.sorted()
        let lightToDarkSorted = lightToDarkMs.sorted()
        let diagnostics = editor.diagnosticsSnapshot()

        print(trialSummary.formattedSummary)
        print(perSwitchSummary.formattedSummary)
        print(
            String(
                format: "Appearance switch breakdown (p50 / p99 ms) | applyAppearance=%.3f/%.3f winLayout=%.3f/%.3f winDisplay=%.3f/%.3f caFlush=%.3f/%.3f | editor[theme=%.3f/%.3f markDisplay=%.3f/%.3f] | Dark->Light=%.3f/%.3f Light->Dark=%.3f/%.3f | activeFragments=%d maxScrollDelta=%.4fpt | tk1=%d unsupported=%d emptyRendering=%@",
                EditorBenchRunner.percentile(applySorted, 0.50),
                EditorBenchRunner.percentile(applySorted, 0.99),
                EditorBenchRunner.percentile(wLayoutSorted, 0.50),
                EditorBenchRunner.percentile(wLayoutSorted, 0.99),
                EditorBenchRunner.percentile(wDisplaySorted, 0.50),
                EditorBenchRunner.percentile(wDisplaySorted, 0.99),
                EditorBenchRunner.percentile(caFlushSorted, 0.50),
                EditorBenchRunner.percentile(caFlushSorted, 0.99),
                EditorBenchRunner.percentile(themeSorted, 0.50),
                EditorBenchRunner.percentile(themeSorted, 0.99),
                EditorBenchRunner.percentile(markDisplaySorted, 0.50),
                EditorBenchRunner.percentile(markDisplaySorted, 0.99),
                EditorBenchRunner.percentile(darkToLightSorted, 0.50),
                EditorBenchRunner.percentile(darkToLightSorted, 0.99),
                EditorBenchRunner.percentile(lightToDarkSorted, 0.50),
                EditorBenchRunner.percentile(lightToDarkSorted, 0.99),
                diagnostics.activeLayoutFragmentCount,
                maxObservedScrollDelta,
                diagnostics.willSwitchToNSLayoutManagerCount,
                diagnostics.unsupportedAttributeAddedCount,
                textView.hasEmptyRenderingAttributes() ? "true" : "false"
            )
        )

        XCTAssertEqual(trialSummary.errorCount, 0)
        XCTAssertEqual(perSwitchSummary.errorCount, 0)
        XCTAssertEqual(perSwitchSummary.workItemCount, 50)
        XCTAssertLessThanOrEqual(maxObservedScrollDelta, 0.001)
        XCTAssertEqual(diagnostics.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(diagnostics.unsupportedAttributeAddedCount, 0)
        XCTAssertTrue(textView.hasEmptyRenderingAttributes())
        XCTAssertLessThanOrEqual(perSwitchSummary.p99Milliseconds, 16.0)
    }
}
