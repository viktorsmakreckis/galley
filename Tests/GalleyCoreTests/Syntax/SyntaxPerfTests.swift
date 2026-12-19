import CTreeSitter
import Foundation
import XCTest
@testable import GalleyCore

final class SyntaxPerfTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func loadHostile50kBytes() throws -> [UInt8] {
        let corpusURL = Self.repoRootURL
            .appendingPathComponent(".build")
            .appendingPathComponent("test-corpus")
            .appendingPathComponent("markdown")
            .appendingPathComponent("hostile_50k.md")
        guard FileManager.default.fileExists(atPath: corpusURL.path) else {
            XCTFail("Missing \(corpusURL.path); run python3 scripts/generate-corpus.py")
            return []
        }
        return Array(try Data(contentsOf: corpusURL))
    }

    private func viewportRange(aroundLine centerLine: Int, radius: Int, bridge: UTF8UTF16Bridge) throws -> UTF8ByteRange {
        let lowLine = max(0, centerLine - radius)
        let highLine = min(bridge.lineCount - 1, centerLine + radius)
        let lowRange = try XCTUnwrap(bridge.lineUTF8Range(for: try XCTUnwrap(DocumentLineIndex(exact: lowLine))))
        let highRange = try XCTUnwrap(bridge.lineUTF8Range(for: try XCTUnwrap(DocumentLineIndex(exact: highLine))))
        return try XCTUnwrap(UTF8ByteRange(lowerBound: lowRange.lowerBound, upperBound: highRange.upperBound))
    }

    func testHostile50kSteadyStateMidDocumentEditsPerformance() throws {
        try XCTSkipUnless(
            BenchRunner.isBenchmarkModeEnabled,
            "Set GALLEY_BENCH=1 to run Release syntax performance benchmarks"
        )

        let bytes = try loadHostile50kBytes()
        XCTAssertGreaterThan(bytes.count, 3_000_000)

        let engine = DualGrammarEngine(utf8Bytes: bytes, stabilize: true)
        XCTAssertGreaterThanOrEqual(engine.bridge.lineCount, 50_000)

        let targetLineIndex = try XCTUnwrap(DocumentLineIndex(oneBased: 25_000))
        let initialLineRange = try XCTUnwrap(engine.bridge.lineUTF8Range(for: targetLineIndex))
        let initialLineText = try XCTUnwrap(engine.buffer.string(in: initialLineRange))
        XCTAssertTrue(initialLineText.contains("Paragraph 2498.2"), "Expected rich paragraph at line 25,000, got: \(initialLineText)")

        let initialViewport = try viewportRange(aroundLine: targetLineIndex.rawValue, radius: 50, bridge: engine.bridge)

        for descriptor in engine.inlineDescriptors(in: initialViewport) {
            _ = engine.withInlineRoot(for: descriptor) { SyntaxNode.type(of: $0) }
        }
        engine.resetInlineCacheStats()

        let editsPerTrial = 100
        let trialAlphabet: [[UInt8]] = [
            Array("0123456789abcdef".utf8),
            Array("ghijklmnopqrstuv".utf8),
            Array("wxyzABCDEFGHIJKL".utf8),
            Array("MNOPQRSTUVWXYZ_!".utf8),
            Array("abcdefghij012345".utf8),
            Array("pqrstuvwxy6789@#".utf8),
        ]

        var recordedPerEditMs: [Double] = []
        var recordedBufferBridgeMs: [Double] = []
        var recordedBlockParseMs: [Double] = []
        var recordedInlineMs: [Double] = []
        recordedPerEditMs.reserveCapacity(5 * editsPerTrial)
        recordedBufferBridgeMs.reserveCapacity(5 * editsPerTrial)
        recordedBlockParseMs.reserveCapacity(5 * editsPerTrial)
        recordedInlineMs.reserveCapacity(5 * editsPerTrial)

        var runNumber = 0
        var measuredHitsBefore = 0
        var measuredMissesBefore = 0

        let trialSummary = BenchRunner.run(
            name: "DualGrammarEngine.hostile_50k.steady_state_100_edits",
            warmup: 1,
            trials: 5
        ) {
            let currentRun = runNumber
            let isMeasuredTrial = currentRun >= 1
            if currentRun == 1 {
                engine.resetInlineCacheStats()
                measuredHitsBefore = engine.inlineCacheStats.hits
                measuredMissesBefore = engine.inlineCacheStats.misses
            }
            runNumber += 1

            let alphabet = trialAlphabet[currentRun % trialAlphabet.count]
            let lineRange = engine.bridge.lineUTF8Range(for: targetLineIndex)!
            let anchorOffset = lineRange.lowerBound.advanced(by: 20)!
            var insertedCount = 0
            var checksum = BenchRunner.fnvOffsetBasis
            var errors = 0

            for step in 0..<editsPerTrial {
                let viewport = try viewportRange(aroundLine: targetLineIndex.rawValue, radius: 50, bridge: engine.bridge)
                let editStart = ContinuousClock.now
                let measured: (result: EngineEditResult, timings: EngineEditPhaseTimings)?
                if step < 80 {
                    let pos = anchorOffset.advanced(by: insertedCount)!
                    let insertRange = UTF8ByteRange(emptyAt: pos)
                    let byte = alphabet[step % alphabet.count]
                    measured = engine.applyEditMeasured(utf8Range: insertRange, replacementUTF8: [byte], viewport: viewport)
                    if measured != nil {
                        insertedCount += 1
                    }
                } else {
                    let replaceIndex = step - 80
                    let pos = anchorOffset.advanced(by: replaceIndex)!
                    let replaceRange = UTF8ByteRange(location: pos, length: 1)!
                    let byte = alphabet[(step + 7) % alphabet.count]
                    measured = engine.applyEditMeasured(utf8Range: replaceRange, replacementUTF8: [byte], viewport: viewport)
                }
                let editElapsedMs = Self.milliseconds(from: editStart.duration(to: ContinuousClock.now))

                if let measured {
                    if isMeasuredTrial {
                        recordedPerEditMs.append(editElapsedMs)
                        recordedBufferBridgeMs.append(measured.timings.bufferAndBridgeMilliseconds)
                        recordedBlockParseMs.append(measured.timings.blockParseMilliseconds)
                        recordedInlineMs.append(measured.timings.inlineMaterializeMilliseconds)
                    }
                    checksum = BenchRunner.combineChecksum(checksum, with: UInt64(engine.buffer.byteCount))
                    checksum = BenchRunner.combineChecksum(checksum, with: UInt64(measured.result.materializedInlineCount))
                } else {
                    errors += 1
                }
            }

            if insertedCount > 0,
               let restoreRange = UTF8ByteRange(location: anchorOffset, length: insertedCount)
            {
                _ = engine.applyEdit(utf8Range: restoreRange, replacementUTF8: [], viewport: nil)
            }

            return BenchTrialOutcome(workItems: editsPerTrial, checksum: checksum, errorCount: errors)
        }

        let statsAfter = engine.inlineCacheStats
        let measuredHits = statsAfter.hits - measuredHitsBefore
        let measuredMisses = statsAfter.misses - measuredMissesBefore
        let hitRate = Double(measuredHits) / Double(max(1, measuredHits + measuredMisses))

        let perEditSummary = BenchRunner.summarize(
            name: "DualGrammarEngine.hostile_50k.per_edit",
            warmupCount: editsPerTrial,
            samplesMilliseconds: recordedPerEditMs,
            errorCount: trialSummary.errorCount,
            workItemCount: recordedPerEditMs.count,
            checksum: trialSummary.checksum
        )
        let bridgeSorted = recordedBufferBridgeMs.sorted()
        let blockSorted = recordedBlockParseMs.sorted()
        let inlineSorted = recordedInlineMs.sorted()

        print(trialSummary.formattedSummary)
        print(perEditSummary.formattedSummary)
        print(
            String(
                format: "Phase breakdown (p50 / p99 ms) | gap+bridge=%.4f/%.4f blockParse=%.4f/%.4f inlineCache=%.4f/%.4f | cache hits=%d misses=%d hitRate=%.2f%% cached=%d",
                BenchRunner.percentile(bridgeSorted, 0.50),
                BenchRunner.percentile(bridgeSorted, 0.99),
                BenchRunner.percentile(blockSorted, 0.50),
                BenchRunner.percentile(blockSorted, 0.99),
                BenchRunner.percentile(inlineSorted, 0.50),
                BenchRunner.percentile(inlineSorted, 0.99),
                measuredHits,
                measuredMisses,
                hitRate * 100.0,
                statsAfter.cachedCount
            )
        )

        XCTAssertEqual(trialSummary.errorCount, 0)
        XCTAssertEqual(perEditSummary.workItemCount, 500)
        XCTAssertGreaterThanOrEqual(measuredMisses, 490, "Expected edited inline paragraph to miss cache and reparse on fresh keystrokes")
        XCTAssertGreaterThan(measuredHits, 15_000, "Expected untouched viewport inline nodes to hit cache")
        XCTAssertLessThanOrEqual(perEditSummary.medianMilliseconds, 2.5)
        XCTAssertLessThanOrEqual(perEditSummary.p99Milliseconds, 8.33)

        let verifyLine = try XCTUnwrap(engine.bridge.lineUTF8Range(for: targetLineIndex))
        let verifyViewport = try viewportRange(aroundLine: targetLineIndex.rawValue, radius: 20, bridge: engine.bridge)
        XCTAssertNotNil(
            engine.applyEdit(
                utf8Range: UTF8ByteRange(emptyAt: verifyLine.lowerBound),
                replacementUTF8: Array("**verified** ".utf8),
                viewport: verifyViewport
            )
        )
        let currentBytes = try XCTUnwrap(engine.buffer.bytes(in: engine.buffer.fullRange))
        let cold = DualGrammarEngine(utf8Bytes: currentBytes, stabilize: false)
        XCTAssertEqual(engine.blockSExpression(), cold.blockSExpression())

        let incViewportInlines = engine.inlineDescriptors(in: verifyViewport)
        let coldViewportInlines = cold.inlineDescriptors(in: verifyViewport)
        XCTAssertEqual(incViewportInlines, coldViewportInlines)
        for descriptor in incViewportInlines {
            let incSExp = engine.withInlineRoot(for: descriptor) { SyntaxNode.sExpression(of: $0) }
            let coldSExp = cold.withInlineRoot(for: descriptor) { SyntaxNode.sExpression(of: $0) }
            XCTAssertEqual(incSExp, coldSExp)
        }
    }

    func testHostile50kFirstPostStabilizationKeystrokePerformance() throws {
        try XCTSkipUnless(
            BenchRunner.isBenchmarkModeEnabled,
            "Set GALLEY_BENCH=1 to run Release syntax performance benchmarks"
        )

        let bytes = try loadHostile50kBytes()
        let targetLine = try XCTUnwrap(DocumentLineIndex(oneBased: 25_000))

        let unstabilized = DualGrammarEngine(utf8Bytes: bytes, stabilize: false)
        let unstabLine = try XCTUnwrap(unstabilized.bridge.lineUTF8Range(for: targetLine))
        let unstabViewport = try viewportRange(aroundLine: targetLine.rawValue, radius: 50, bridge: unstabilized.bridge)
        let unstabStart = ContinuousClock.now
        let unstabResult = unstabilized.applyEditMeasured(
            utf8Range: UTF8ByteRange(emptyAt: unstabLine.lowerBound.advanced(by: 10)!),
            replacementUTF8: [UInt8(ascii: "X")],
            viewport: unstabViewport
        )
        let unstabMs = Self.milliseconds(from: unstabStart.duration(to: ContinuousClock.now))
        XCTAssertNotNil(unstabResult)
        print(
            String(
                format: "Diagnostic unstabilized first keystroke at line 25,000: total=%.3fms (blockParse=%.3fms inline=%.3fms)",
                unstabMs,
                unstabResult?.timings.blockParseMilliseconds ?? -1,
                unstabResult?.timings.inlineMaterializeMilliseconds ?? -1
            )
        )

        let warmupCount = 1
        let trialCount = 5
        let totalRuns = warmupCount + trialCount
        var stabilizationDurations: [Double] = []
        var firstKeystrokeSamples: [Double] = []
        var blockParseSamples: [Double] = []
        var inlineSamples: [Double] = []
        var totalErrors = 0
        var totalWorkItems = 0
        var combinedChecksum = BenchRunner.fnvOffsetBasis

        for runIndex in 0..<totalRuns {
            let engine = DualGrammarEngine(utf8Bytes: bytes, stabilize: false)
            let stabStart = ContinuousClock.now
            engine.stabilizeBlockTree()
            let stabMs = Self.milliseconds(from: stabStart.duration(to: ContinuousClock.now))
            stabilizationDurations.append(stabMs)

            let vp = try viewportRange(aroundLine: targetLine.rawValue, radius: 50, bridge: engine.bridge)
            for desc in engine.inlineDescriptors(in: vp) {
                _ = engine.withInlineRoot(for: desc) { SyntaxNode.type(of: $0) }
            }

            let lineRange = try XCTUnwrap(engine.bridge.lineUTF8Range(for: targetLine))
            let editPoint = try XCTUnwrap(lineRange.lowerBound.advanced(by: 10))
            let editStart = ContinuousClock.now
            let measured = engine.applyEditMeasured(
                utf8Range: UTF8ByteRange(emptyAt: editPoint),
                replacementUTF8: [UInt8(ascii: "X")],
                viewport: vp
            )
            let elapsedMs = Self.milliseconds(from: editStart.duration(to: ContinuousClock.now))

            guard runIndex >= warmupCount else {
                continue
            }
            firstKeystrokeSamples.append(elapsedMs)
            totalWorkItems += 1
            if let measured {
                blockParseSamples.append(measured.timings.blockParseMilliseconds)
                inlineSamples.append(measured.timings.inlineMaterializeMilliseconds)
                var trialChecksum = BenchRunner.fnvOffsetBasis
                trialChecksum = BenchRunner.combineChecksum(trialChecksum, with: UInt64(engine.buffer.byteCount))
                trialChecksum = BenchRunner.combineChecksum(
                    trialChecksum,
                    with: UInt64(measured.result.materializedInlineCount)
                )
                combinedChecksum = BenchRunner.combineChecksum(combinedChecksum, with: trialChecksum)
            } else {
                totalErrors += 1
            }
        }

        let summary = BenchRunner.summarize(
            name: "DualGrammarEngine.hostile_50k.first_post_stabilization_keystroke",
            warmupCount: warmupCount,
            samplesMilliseconds: firstKeystrokeSamples,
            errorCount: totalErrors,
            workItemCount: totalWorkItems,
            checksum: combinedChecksum
        )

        print(summary.formattedSummary)
        print(
            String(
                format: "Stabilize pass median=%.3fms | First keystroke blockParse median=%.3fms max=%.3fms | inline median=%.3fms",
                BenchRunner.percentile(stabilizationDurations.sorted(), 0.50),
                BenchRunner.percentile(blockParseSamples.sorted(), 0.50),
                blockParseSamples.max() ?? 0,
                BenchRunner.percentile(inlineSamples.sorted(), 0.50)
            )
        )

        XCTAssertEqual(summary.errorCount, 0)
        XCTAssertLessThanOrEqual(summary.medianMilliseconds, 15.0)
        XCTAssertLessThanOrEqual(summary.maxMilliseconds, 15.0)
    }

    private static func milliseconds(from duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000.0
            + Double(duration.components.attoseconds) / 1e15
    }
}
