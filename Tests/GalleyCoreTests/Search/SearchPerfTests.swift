import Foundation
import XCTest
@testable import GalleyCore

final class SearchPerfTests: XCTestCase {
    private static func milliseconds(from duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000.0
            + Double(duration.components.attoseconds) / 1e15
    }

    func testIndexBuild35kPathsPerformance() throws {
        guard BenchRunner.isBenchmarkModeEnabled else {
            throw XCTSkip("Set GALLEY_BENCH=1 to run SearchPerfTests")
        }

        let (paths, _) = try NavBenchmarkCorpusLoader.load()
        XCTAssertEqual(paths.count, 35_000)

        let summary = BenchRunner.run(name: "FuzzyIndex.init(35k)", warmup: 1, trials: 5) {
            let index = FuzzyIndex(paths: paths)
            var checksum = BenchRunner.fnvOffsetBasis
            checksum = BenchRunner.combineChecksum(checksum, with: UInt64(index.count))
            checksum = BenchRunner.combineChecksum(checksum, with: index.asciiMask(at: 0))
            checksum = BenchRunner.combineChecksum(checksum, with: index.asciiMask(at: index.count / 2))
            checksum = BenchRunner.combineChecksum(checksum, with: index.asciiMask(at: index.count - 1))
            checksum = BenchRunner.combineChecksum(checksum, with: UInt64(index.basenameByteOffset(at: index.count - 1).rawValue))
            let errors = index.count == 35_000 ? 0 : 1
            return BenchTrialOutcome(workItems: index.count, checksum: checksum, errorCount: errors)
        }

        print(summary.formattedSummary)
        XCTAssertEqual(summary.errorCount, 0)
        XCTAssertLessThanOrEqual(summary.medianMilliseconds, 15.0)
        XCTAssertLessThanOrEqual(summary.p99Milliseconds, 15.0)
    }

    func testSearch80Queries35kPathsPerformance() throws {
        guard BenchRunner.isBenchmarkModeEnabled else {
            throw XCTSkip("Set GALLEY_BENCH=1 to run SearchPerfTests")
        }

        let (paths, queries) = try NavBenchmarkCorpusLoader.load()
        XCTAssertEqual(paths.count, 35_000)
        XCTAssertEqual(queries.count, 80)

        let index = FuzzyIndex(paths: paths)
        let adaptiveRanker = FuzzyRanker(concurrencyPolicy: .adaptive(parallelThreshold: 2_000, workerCount: 4))
        let singleCoreRanker = FuzzyRanker(concurrencyPolicy: .singleCore)
        let now: TimeInterval = 1_700_000_000.0

        let preparedQueries: [(query: String, expected: String, tracker: FrecencyTracker)] = queries.map { item in
            (item.query, item.expected, item.makeFrecencyTracker(now: now))
        }

        for entry in preparedQueries {
            _ = adaptiveRanker.search(query: entry.query, in: index, frecency: entry.tracker, now: now, limit: 20)
            _ = singleCoreRanker.search(query: entry.query, in: index, frecency: entry.tracker, now: now, limit: 20)
        }

        let trialCount = 5
        var adaptivePerQueryMs: [Double] = []
        adaptivePerQueryMs.reserveCapacity(trialCount * preparedQueries.count)
        var adaptiveBatchMs: [Double] = []
        adaptiveBatchMs.reserveCapacity(trialCount)

        var singlePerQueryMs: [Double] = []
        singlePerQueryMs.reserveCapacity(trialCount * preparedQueries.count)
        var singleBatchMs: [Double] = []
        singleBatchMs.reserveCapacity(trialCount)

        var totalErrors = 0
        var adaptiveChecksum = BenchRunner.fnvOffsetBasis
        var singleChecksum = BenchRunner.fnvOffsetBasis
        var singleCoreDispatches = 0
        var parallelDispatches = 0
        var top3HitsLastTrial = 0
        var top1HitsLastTrial = 0

        for _ in 0..<trialCount {
            let adaptiveStart = ContinuousClock.now
            var trialTop1 = 0
            var trialTop3 = 0

            for entry in preparedQueries {
                let queryStart = ContinuousClock.now
                let result = adaptiveRanker.search(
                    query: entry.query,
                    in: index,
                    frecency: entry.tracker,
                    now: now,
                    limit: 20
                )
                let elapsed = queryStart.duration(to: ContinuousClock.now)
                adaptivePerQueryMs.append(Self.milliseconds(from: elapsed))

                if result.stats.usedParallelExecution {
                    parallelDispatches += 1
                } else {
                    singleCoreDispatches += 1
                }

                if let first = result.matches.first {
                    adaptiveChecksum = BenchRunner.combineChecksum(adaptiveChecksum, with: UInt64(first.pathIndex))
                    adaptiveChecksum = BenchRunner.combineChecksum(adaptiveChecksum, with: UInt64(bitPattern: Int64(first.fuzzyScore)))
                    if first.path == entry.expected {
                        trialTop1 += 1
                    }
                } else {
                    totalErrors += 1
                }

                if result.matches.prefix(3).contains(where: { $0.path == entry.expected }) {
                    trialTop3 += 1
                }
            }

            let adaptiveElapsed = adaptiveStart.duration(to: ContinuousClock.now)
            adaptiveBatchMs.append(Self.milliseconds(from: adaptiveElapsed))
            top1HitsLastTrial = trialTop1
            top3HitsLastTrial = trialTop3

            let singleStart = ContinuousClock.now
            for entry in preparedQueries {
                let queryStart = ContinuousClock.now
                let result = singleCoreRanker.search(
                    query: entry.query,
                    in: index,
                    frecency: entry.tracker,
                    now: now,
                    limit: 20
                )
                let elapsed = queryStart.duration(to: ContinuousClock.now)
                singlePerQueryMs.append(Self.milliseconds(from: elapsed))

                if let first = result.matches.first {
                    singleChecksum = BenchRunner.combineChecksum(singleChecksum, with: UInt64(first.pathIndex))
                    singleChecksum = BenchRunner.combineChecksum(singleChecksum, with: UInt64(bitPattern: Int64(first.fuzzyScore)))
                } else {
                    totalErrors += 1
                }
            }
            let singleElapsed = singleStart.duration(to: ContinuousClock.now)
            singleBatchMs.append(Self.milliseconds(from: singleElapsed))
        }

        let perQuerySummary = BenchRunner.summarize(
            name: "FuzzyRanker.adaptive(80q x 35k per-query)",
            warmupCount: 1,
            samplesMilliseconds: adaptivePerQueryMs,
            errorCount: totalErrors,
            workItemCount: adaptivePerQueryMs.count,
            checksum: adaptiveChecksum
        )
        let batchSummary = BenchRunner.summarize(
            name: "FuzzyRanker.adaptive(80q batch total)",
            warmupCount: 1,
            samplesMilliseconds: adaptiveBatchMs,
            errorCount: totalErrors,
            workItemCount: trialCount * preparedQueries.count,
            checksum: adaptiveChecksum
        )
        let singlePerQuerySummary = BenchRunner.summarize(
            name: "FuzzyRanker.singleCore(80q x 35k per-query)",
            warmupCount: 1,
            samplesMilliseconds: singlePerQueryMs,
            errorCount: totalErrors,
            workItemCount: singlePerQueryMs.count,
            checksum: singleChecksum
        )
        let singleBatchSummary = BenchRunner.summarize(
            name: "FuzzyRanker.singleCore(80q batch total)",
            warmupCount: 1,
            samplesMilliseconds: singleBatchMs,
            errorCount: totalErrors,
            workItemCount: trialCount * preparedQueries.count,
            checksum: singleChecksum
        )
        let top1Rate = Double(top1HitsLastTrial) * 100.0 / Double(preparedQueries.count)
        let top3Rate = Double(top3HitsLastTrial) * 100.0 / Double(preparedQueries.count)

        print(perQuerySummary.formattedSummary)
        print(batchSummary.formattedSummary)
        print(singlePerQuerySummary.formattedSummary)
        print(singleBatchSummary.formattedSummary)
        print(
            String(
                format: "Dispatch stats | singleCore=%d parallel=%d | Top-1=%.1f%% (%d/%d) Top-3=%.1f%% (%d/%d)",
                singleCoreDispatches,
                parallelDispatches,
                top1Rate,
                top1HitsLastTrial,
                preparedQueries.count,
                top3Rate,
                top3HitsLastTrial,
                preparedQueries.count
            )
        )

        XCTAssertEqual(adaptiveChecksum, singleChecksum)
        XCTAssertEqual(perQuerySummary.errorCount, 0)
        XCTAssertGreaterThanOrEqual(top3Rate, 85.0)
        XCTAssertLessThanOrEqual(perQuerySummary.medianMilliseconds, 0.5)
        XCTAssertLessThanOrEqual(perQuerySummary.p99Milliseconds, 5.0)
    }
}
