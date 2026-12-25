import Foundation
import XCTest
@testable import GalleyCore

final class ConcealmentPerfTests: XCTestCase {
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

    private func buildCaretSweep(
        plan: ConcealmentPlan,
        count: Int
    ) throws -> [UTF16Range] {
        let vpStart = plan.viewportUTF16Range.lowerBound.rawValue
        let vpEnd = plan.viewportUTF16Range.upperBound.rawValue
        var candidates: [Int] = []
        candidates.reserveCapacity(count)

        let spanTargetCount = max(1, count - 40)
        if !plan.concealedSpans.isEmpty {
            let step = max(1, plan.concealedSpans.count / max(1, spanTargetCount / 3))
            var idx = 0
            while idx < plan.concealedSpans.count && candidates.count < spanTargetCount {
                let span = plan.concealedSpans[idx]
                candidates.append(span.range.lowerBound.rawValue)
                candidates.append((span.ownerNodeRange.lowerBound.rawValue + span.ownerNodeRange.upperBound.rawValue) / 2)
                if span.range.lowerBound.rawValue > vpStart {
                    candidates.append(span.range.lowerBound.rawValue - 1)
                }
                idx += step
            }
        }

        for marker in plan.hangingMarkers {
            candidates.append(marker.prefixRange.upperBound.rawValue)
        }
        for fence in plan.fencedCodeBlocks {
            candidates.append(fence.openingDelimiterRange.lowerBound.rawValue)
            if let content = fence.contentRange {
                candidates.append(content.lowerBound.rawValue)
            }
        }

        let strideStep = max(1, (vpEnd - vpStart) / max(1, count))
        var offset = vpStart
        while candidates.count < count && offset <= vpEnd {
            candidates.append(offset)
            offset += strideStep
        }

        var unique: [UTF16Range] = []
        unique.reserveCapacity(count)
        var seen: Set<Int> = []
        for raw in candidates {
            let clamped = min(max(raw, vpStart), vpEnd)
            if seen.insert(clamped).inserted, let typed = UTF16CodeUnitOffset(exact: clamped) {
                unique.append(UTF16Range(emptyAt: typed))
                if unique.count == count {
                    break
                }
            }
        }

        var fillOffset = vpStart
        while unique.count < count && fillOffset <= vpEnd {
            if seen.insert(fillOffset).inserted, let typed = UTF16CodeUnitOffset(exact: fillOffset) {
                unique.append(UTF16Range(emptyAt: typed))
            }
            fillOffset += 1
        }
        return unique
    }

    func testHostile50kViewport200CaretMovesPerformance() throws {
        try XCTSkipUnless(
            BenchRunner.isBenchmarkModeEnabled,
            "Set GALLEY_BENCH=1 to run Release concealment performance benchmarks"
        )

        let bytes = try loadHostile50kBytes()
        XCTAssertGreaterThan(bytes.count, 3_000_000)

        let engine = DualGrammarEngine(utf8Bytes: bytes, stabilize: true)
        XCTAssertGreaterThanOrEqual(engine.bridge.lineCount, 50_000)

        let startLine = try XCTUnwrap(DocumentLineIndex(exact: 24_950))
        let endLine = try XCTUnwrap(DocumentLineIndex(exact: 25_049))
        let lineRange = startLine...endLine

        let references = LinkReferenceDefinitionIndex(engine: engine)
        let prewarm = ConcealmentPlan.build(
            engine: engine,
            references: references,
            lineRange: lineRange,
            selection: nil,
            chromeMode: .technicalIDE
        )
        XCTAssertGreaterThan(prewarm.concealedSpans.count, 50)
        XCTAssertGreaterThan(prewarm.hangingMarkers.count, 10)
        XCTAssertGreaterThan(prewarm.fencedCodeBlocks.count, 0)

        let carets = try buildCaretSweep(plan: prewarm, count: 200)
        XCTAssertEqual(carets.count, 200)

        try runModeBenchmark(
            name: "ConcealmentPlan.hostile_50k.100_lines.technicalIDE",
            engine: engine,
            references: references,
            lineRange: lineRange,
            carets: carets,
            chromeMode: .technicalIDE
        )

        try runModeBenchmark(
            name: "ConcealmentPlan.hostile_50k.100_lines.monospaceWriter",
            engine: engine,
            references: references,
            lineRange: lineRange,
            carets: carets,
            chromeMode: .monospaceWriter
        )
    }

    private func runModeBenchmark(
        name: String,
        engine: DualGrammarEngine,
        references: LinkReferenceDefinitionIndex,
        lineRange: ClosedRange<DocumentLineIndex>,
        carets: [UTF16Range],
        chromeMode: EditorChromeMode
    ) throws {
        let movesPerTrial = carets.count
        var recordedPerMoveMs: [Double] = []
        recordedPerMoveMs.reserveCapacity(5 * movesPerTrial)

        var runNumber = 0
        var measuredHitsBefore = 0
        var measuredMissesBefore = 0
        var minConcealedCount = Int.max
        var maxConcealedCount = 0
        var maxRevealedCount = 0
        var totalOmittedUnits = 0
        var lastHangingCount = 0

        let trialSummary = BenchRunner.run(
            name: "\(name).200_moves",
            warmup: 1,
            trials: 5
        ) {
            let currentRun = runNumber
            let isMeasured = currentRun >= 1
            if currentRun == 1 {
                engine.resetInlineCacheStats()
                measuredHitsBefore = engine.inlineCacheStats.hits
                measuredMissesBefore = engine.inlineCacheStats.misses
            }
            runNumber += 1

            var checksum = BenchRunner.fnvOffsetBasis
            var errors = 0

            for selection in carets {
                let start = ContinuousClock.now
                let plan = ConcealmentPlan.build(
                    engine: engine,
                    references: references,
                    lineRange: lineRange,
                    selection: selection,
                    chromeMode: chromeMode
                )
                let elapsedMs = Self.milliseconds(from: start.duration(to: ContinuousClock.now))

                if isMeasured {
                    recordedPerMoveMs.append(elapsedMs)
                    minConcealedCount = min(minConcealedCount, plan.concealedSpans.count)
                    maxConcealedCount = max(maxConcealedCount, plan.concealedSpans.count)
                    maxRevealedCount = max(maxRevealedCount, plan.revealedDelimiterSpans.count)
                    totalOmittedUnits += (plan.viewportUTF16Range.length - plan.strippedProse.proseUTF16Length)
                    lastHangingCount = plan.hangingMarkers.count
                }

                if plan.strippedProse.proseUTF16Length > plan.viewportUTF16Range.length {
                    errors += 1
                }
                checksum = BenchRunner.combineChecksum(checksum, with: UInt64(plan.concealedSpans.count))
                checksum = BenchRunner.combineChecksum(checksum, with: UInt64(plan.revealedDelimiterSpans.count))
                checksum = BenchRunner.combineChecksum(checksum, with: UInt64(plan.strippedProse.proseUTF16Length))
                checksum = BenchRunner.combineChecksum(checksum, with: UInt64(plan.hangingMarkers.count))
            }

            return BenchTrialOutcome(workItems: movesPerTrial, checksum: checksum, errorCount: errors)
        }

        let statsAfter = engine.inlineCacheStats
        let measuredHits = statsAfter.hits - measuredHitsBefore
        let measuredMisses = statsAfter.misses - measuredMissesBefore
        let hitRate = Double(measuredHits) / Double(max(1, measuredHits + measuredMisses))

        let perMoveSummary = BenchRunner.summarize(
            name: "\(name).per_move",
            warmupCount: movesPerTrial,
            samplesMilliseconds: recordedPerMoveMs,
            errorCount: trialSummary.errorCount,
            workItemCount: recordedPerMoveMs.count,
            checksum: trialSummary.checksum
        )

        print(trialSummary.formattedSummary)
        print(perMoveSummary.formattedSummary)
        print(
            String(
                format: "%@ | inlineCache hits=%d misses=%d hitRate=%.2f%% | concealed=%d..%d maxRevealed=%d hanging=%d avgOmittedUTF16=%.1f",
                name,
                measuredHits,
                measuredMisses,
                hitRate * 100.0,
                minConcealedCount,
                maxConcealedCount,
                maxRevealedCount,
                lastHangingCount,
                Double(totalOmittedUnits) / Double(max(1, recordedPerMoveMs.count))
            )
        )

        XCTAssertEqual(trialSummary.errorCount, 0)
        XCTAssertEqual(perMoveSummary.errorCount, 0)
        XCTAssertEqual(perMoveSummary.workItemCount, 1_000)
        XCTAssertEqual(measuredMisses, 0, "Pre-warmed viewport inline cache should have zero misses on caret moves")
        XCTAssertGreaterThan(measuredHits, 25_000)
        XCTAssertLessThan(minConcealedCount, maxConcealedCount, "Caret sweep must trigger active reveals and collapses")
        XCTAssertGreaterThan(maxRevealedCount, 0)
        XCTAssertGreaterThan(lastHangingCount, 0)
        XCTAssertGreaterThan(totalOmittedUnits, 0)
        XCTAssertLessThanOrEqual(perMoveSummary.medianMilliseconds, 0.25)
        XCTAssertLessThanOrEqual(perMoveSummary.p99Milliseconds, 1.0)

        var mapSamples: [Double] = []
        var walkSamples: [Double] = []
        var finalizeSamples: [Double] = []
        mapSamples.reserveCapacity(carets.count)
        walkSamples.reserveCapacity(carets.count)
        finalizeSamples.reserveCapacity(carets.count)

        for selection in carets {
            let measured = ConcealmentPlan.buildMeasured(
                engine: engine,
                references: references,
                lineRange: lineRange,
                selection: selection,
                chromeMode: chromeMode
            )
            mapSamples.append(measured.timings.viewportMapMilliseconds)
            walkSamples.append(measured.timings.syntaxWalkMilliseconds)
            finalizeSamples.append(measured.timings.finalizeAndProseMilliseconds)
        }
        mapSamples.sort()
        walkSamples.sort()
        finalizeSamples.sort()
        print(
            String(
                format: "%@ diagnostic phase breakdown (p50 / p99 ms) | utf16Map=%.4f/%.4f syntaxWalk=%.4f/%.4f finalize+prose=%.4f/%.4f",
                name,
                BenchRunner.percentile(mapSamples, 0.50),
                BenchRunner.percentile(mapSamples, 0.99),
                BenchRunner.percentile(walkSamples, 0.50),
                BenchRunner.percentile(walkSamples, 0.99),
                BenchRunner.percentile(finalizeSamples, 0.50),
                BenchRunner.percentile(finalizeSamples, 0.99)
            )
        )
    }

    private static func milliseconds(from duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000.0
            + Double(duration.components.attoseconds) / 1e15
    }
}
