import XCTest

final class BenchRunnerTests: XCTestCase {
    func testWarmupRunsExcludedAndMeasuredStatsRecorded() {
        var invocations = 0
        let summary = BenchRunner.run(name: "warmup-check", warmup: 2, trials: 5) {
            invocations += 1
            if invocations <= 2 {
                return BenchTrialOutcome(workItems: 999, checksum: 0xDEAD, errorCount: 5)
            }
            return BenchTrialOutcome(workItems: 10, checksum: UInt64(invocations), errorCount: 0)
        }

        XCTAssertEqual(invocations, 7)
        XCTAssertEqual(summary.warmupCount, 2)
        XCTAssertEqual(summary.trialCount, 5)
        XCTAssertEqual(summary.samplesMilliseconds.count, 5)
        XCTAssertEqual(summary.workItemCount, 50)
        XCTAssertEqual(summary.errorCount, 0)
        XCTAssertLessThanOrEqual(summary.minMilliseconds, summary.medianMilliseconds)
        XCTAssertLessThanOrEqual(summary.medianMilliseconds, summary.p95Milliseconds)
        XCTAssertLessThanOrEqual(summary.p95Milliseconds, summary.p99Milliseconds)
        XCTAssertLessThanOrEqual(summary.p99Milliseconds, summary.maxMilliseconds)
        XCTAssertTrue(summary.formattedSummary.contains("warmup-check"))
        XCTAssertTrue(summary.formattedSummary.contains("trials=5"))
        XCTAssertTrue(summary.formattedSummary.contains("errors=0"))
        XCTAssertTrue(summary.formattedSummary.contains("items=50"))
    }

    func testCountsBothReturnedAndThrownErrors() {
        struct TrialFailure: Error {}
        var step = 0
        let summary = BenchRunner.run(name: "error-check", warmup: 1, trials: 4) {
            step += 1
            if step == 1 {
                throw TrialFailure()
            }
            if step == 2 {
                return BenchTrialOutcome(workItems: 4, checksum: 1, errorCount: 2)
            }
            if step == 3 {
                throw TrialFailure()
            }
            return BenchTrialOutcome(workItems: 4, checksum: 2, errorCount: 0)
        }

        XCTAssertEqual(summary.trialCount, 4)
        XCTAssertEqual(summary.errorCount, 3)
        XCTAssertEqual(summary.workItemCount, 12)
    }

    func testPercentileAndSummaryStatistics() {
        let summary = BenchRunner.summarize(
            name: "exact-stats",
            warmupCount: 1,
            samplesMilliseconds: [50.0, 10.0, 40.0, 20.0, 30.0],
            errorCount: 0,
            workItemCount: 5,
            checksum: 0x1234
        )

        XCTAssertEqual(summary.minMilliseconds, 10.0, accuracy: 1e-9)
        XCTAssertEqual(summary.medianMilliseconds, 30.0, accuracy: 1e-9)
        XCTAssertEqual(summary.p95Milliseconds, 48.0, accuracy: 1e-9)
        XCTAssertEqual(summary.p99Milliseconds, 49.6, accuracy: 1e-9)
        XCTAssertEqual(summary.maxMilliseconds, 50.0, accuracy: 1e-9)

        XCTAssertEqual(BenchRunner.percentile([10.0, 20.0, 30.0, 40.0], 0.5), 25.0, accuracy: 1e-9)
        XCTAssertEqual(BenchRunner.percentile([7.5], 0.99), 7.5, accuracy: 1e-9)
        XCTAssertEqual(BenchRunner.percentile([], 0.5), 0.0, accuracy: 1e-9)
    }

    func testChecksumDeterminismAndSensitivity() {
        let hashA = BenchRunner.fnv1a64("galley-markdown".utf8)
        let hashA2 = BenchRunner.fnv1a64("galley-markdown".utf8)
        let hashB = BenchRunner.fnv1a64("galley-markdowN".utf8)
        XCTAssertEqual(hashA, hashA2)
        XCTAssertNotEqual(hashA, hashB)

        let combined1 = BenchRunner.combineChecksum(BenchRunner.fnvOffsetBasis, with: hashA)
        let combined2 = BenchRunner.combineChecksum(BenchRunner.fnvOffsetBasis, with: hashB)
        XCTAssertNotEqual(combined1, combined2)
    }

    func testBenchmarkModeEnvironmentParsing() {
        XCTAssertFalse(BenchRunner.isBenchmarkModeEnabled(environment: [:]))
        XCTAssertFalse(BenchRunner.isBenchmarkModeEnabled(environment: ["GALLEY_BENCH": "0"]))
        XCTAssertFalse(BenchRunner.isBenchmarkModeEnabled(environment: ["GALLEY_BENCH": "false"]))
        XCTAssertTrue(BenchRunner.isBenchmarkModeEnabled(environment: ["GALLEY_BENCH": "1"]))
        XCTAssertTrue(BenchRunner.isBenchmarkModeEnabled(environment: ["GALLEY_BENCH": "true"]))
        XCTAssertTrue(BenchRunner.isBenchmarkModeEnabled(environment: ["GALLEY_BENCH": "YES"]))
    }
}
