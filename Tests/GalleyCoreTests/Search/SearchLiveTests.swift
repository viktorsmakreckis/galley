import Foundation
import XCTest
@testable import GalleyCore

final class SearchLiveTests: XCTestCase {
    func testNavBenchmarkAccuracyHighlightsRejectionAndParallelParity() throws {
        let (paths, queries) = try NavBenchmarkCorpusLoader.load()
        XCTAssertEqual(paths.count, 35_000)
        XCTAssertEqual(queries.count, 80)

        let index = FuzzyIndex(paths: paths)
        let adaptiveRanker = FuzzyRanker(concurrencyPolicy: .adaptive(parallelThreshold: 2_000, workerCount: 4))
        let singleRanker = FuzzyRanker(concurrencyPolicy: .singleCore)
        let parallelRanker = FuzzyRanker(concurrencyPolicy: .parallel(workerCount: 4))
        let now: TimeInterval = 1_700_000_000.0

        var top1Hits = 0
        var top3Hits = 0
        var categoryCounts: [String: Int] = [:]
        var categoryTop1: [String: Int] = [:]
        var categoryTop3: [String: Int] = [:]
        var missedTop3: [String] = []

        var totalCandidatesAcrossQueries = 0
        var totalNonMatchingAcrossQueries = 0
        var totalStage1RejectedNonMatching = 0
        var totalStage1Survivors = 0
        var totalBitmaskRejected = 0
        var totalHighlightsChecked = 0

        for item in queries {
            let tracker = item.makeFrecencyTracker(now: now)
            let adaptiveResult = adaptiveRanker.search(
                query: item.query,
                in: index,
                frecency: tracker,
                now: now,
                limit: 20
            )
            let singleResult = singleRanker.search(
                query: item.query,
                in: index,
                frecency: tracker,
                now: now,
                limit: 20
            )
            let parallelResult = parallelRanker.search(
                query: item.query,
                in: index,
                frecency: tracker,
                now: now,
                limit: 20
            )

            XCTAssertEqual(
                singleResult.matches,
                parallelResult.matches,
                "Single-core vs 4-core mismatch for query '\(item.query)'"
            )
            XCTAssertEqual(
                singleResult.matches,
                adaptiveResult.matches,
                "Single-core vs adaptive mismatch for query '\(item.query)'"
            )

            categoryCounts[item.category, default: 0] += 1
            let topPaths = adaptiveResult.matches.prefix(3).map(\.path)
            if topPaths.first == item.expected {
                top1Hits += 1
                categoryTop1[item.category, default: 0] += 1
            }
            if topPaths.contains(item.expected) {
                top3Hits += 1
                categoryTop3[item.category, default: 0] += 1
            } else {
                missedTop3.append(
                    "[\(item.category)] '\(item.query)' expected '\(item.expected)' got \(topPaths)"
                )
            }

            let queryLower = Array(item.query.utf8).map(FuzzyIndex.asciiLower)
            for match in adaptiveResult.matches {
                let pathBytes = Array(match.path.utf8)
                XCTAssertEqual(
                    match.highlightByteOffsets.count,
                    queryLower.count,
                    "Highlight count mismatch for '\(item.query)' in '\(match.path)'"
                )
                var prev = -1
                for (qIdx, offset) in match.highlightByteOffsets.enumerated() {
                    XCTAssertGreaterThan(offset.rawValue, prev)
                    XCTAssertGreaterThanOrEqual(offset.rawValue, 0)
                    XCTAssertLessThan(offset.rawValue, pathBytes.count)
                    XCTAssertEqual(
                        FuzzyIndex.asciiLower(pathBytes[offset.rawValue]),
                        queryLower[qIdx]
                    )
                    prev = offset.rawValue
                    totalHighlightsChecked += 1
                }
            }

            let stats = adaptiveResult.stats
            let nonMatchingCount = stats.totalCandidateCount - stats.stage1SurvivorCount
            totalCandidatesAcrossQueries += stats.totalCandidateCount
            totalNonMatchingAcrossQueries += nonMatchingCount
            totalStage1RejectedNonMatching += nonMatchingCount
            totalStage1Survivors += stats.stage1SurvivorCount
            totalBitmaskRejected += stats.bitmaskRejectedCount
        }

        let top1Rate = Double(top1Hits) * 100.0 / Double(queries.count)
        let top3Rate = Double(top3Hits) * 100.0 / Double(queries.count)
        let stage1NonMatchingRejectionRate = Double(totalStage1RejectedNonMatching) * 100.0 / Double(totalNonMatchingAcrossQueries)
        let stage1TotalRejectionRate = Double(totalCandidatesAcrossQueries - totalStage1Survivors) * 100.0 / Double(totalCandidatesAcrossQueries)
        let bitmaskOnlyRejectionRate = Double(totalBitmaskRejected) * 100.0 / Double(totalNonMatchingAcrossQueries)
        let bitmaskTotalRejectionRate = Double(totalBitmaskRejected) * 100.0 / Double(totalCandidatesAcrossQueries)

        print(String(format: "SearchLiveTests | Top-1=%.1f%% (%d/%d) Top-3=%.1f%% (%d/%d) highlights=%d", top1Rate, top1Hits, queries.count, top3Rate, top3Hits, queries.count, totalHighlightsChecked))
        for category in categoryCounts.keys.sorted() {
            let total = categoryCounts[category] ?? 0
            let t1 = categoryTop1[category] ?? 0
            let t3 = categoryTop3[category] ?? 0
            print(String(format: "  category=%-14s Top-1=%d/%d (%.1f%%) Top-3=%d/%d (%.1f%%)", (category as NSString).utf8String!, t1, total, Double(t1) * 100.0 / Double(total), t3, total, Double(t3) * 100.0 / Double(total)))
        }
        print(String(format: "  Stage1 non-matching rejection=%.2f%% | Stage1 total rejection=%.2f%% | Bitmask-only non-matching=%.2f%% (total=%.2f%%)", stage1NonMatchingRejectionRate, stage1TotalRejectionRate, bitmaskOnlyRejectionRate, bitmaskTotalRejectionRate))
        if !missedTop3.isEmpty {
            for miss in missedTop3 {
                print("  MISS: \(miss)")
            }
        }

        XCTAssertGreaterThanOrEqual(top3Rate, 85.0, "Top-3 accuracy \(top3Rate)% fell below 85.0%")
        XCTAssertGreaterThanOrEqual(stage1NonMatchingRejectionRate, 90.0)
        XCTAssertGreaterThanOrEqual(stage1TotalRejectionRate, 90.0)
    }
}
