import Foundation
import XCTest
@testable import GalleyCore

final class SearchTests: XCTestCase {
    func testEmptyIndexAndLimitEdgeCases() {
        let emptyIndex = FuzzyIndex(paths: [])
        XCTAssertTrue(emptyIndex.isEmpty)
        XCTAssertEqual(emptyIndex.count, 0)

        let ranker = FuzzyRanker()
        let emptyQueryResult = ranker.search(query: "", in: emptyIndex, limit: 10)
        XCTAssertTrue(emptyQueryResult.matches.isEmpty)
        XCTAssertEqual(emptyQueryResult.stats.totalCandidateCount, 0)
        XCTAssertEqual(emptyQueryResult.stats.stage1SurvivorCount, 0)
        XCTAssertFalse(emptyQueryResult.stats.usedParallelExecution)

        let nonEmptyQueryResult = ranker.search(query: "abc", in: emptyIndex, limit: 10)
        XCTAssertTrue(nonEmptyQueryResult.matches.isEmpty)
        XCTAssertEqual(nonEmptyQueryResult.stats.totalCandidateCount, 0)
        XCTAssertEqual(nonEmptyQueryResult.stats.bitmaskRejectedCount, 0)

        let index = FuzzyIndex(paths: ["b.md", "a.md", ""])
        XCTAssertEqual(index.count, 3)
        XCTAssertFalse(index.isEmpty)
        XCTAssertEqual(index.basenameByteOffset(at: 0), UTF8ByteOffset(0))
        XCTAssertEqual(index.basenameByteOffset(at: 2), UTF8ByteOffset(0))

        let zeroLimitEmpty = ranker.search(query: "", in: index, limit: 0)
        XCTAssertTrue(zeroLimitEmpty.matches.isEmpty)
        XCTAssertEqual(zeroLimitEmpty.stats.totalCandidateCount, 3)

        let zeroLimitQuery = ranker.search(query: "a", in: index, limit: 0)
        XCTAssertTrue(zeroLimitQuery.matches.isEmpty)
        XCTAssertEqual(zeroLimitQuery.stats.stage1SurvivorCount, 1)

        let overLimit = ranker.search(query: "", in: index, limit: 100)
        XCTAssertEqual(overLimit.matches.map(\.path), ["", "a.md", "b.md"])
        XCTAssertTrue(overLimit.matches.allSatisfy { $0.highlightByteOffsets.isEmpty && $0.fuzzyScore == 0 })

        let tooLongQuery = ranker.search(query: "very_long_query_string", in: index, limit: 10)
        XCTAssertTrue(tooLongQuery.matches.isEmpty)
        XCTAssertEqual(tooLongQuery.stats.stage1SurvivorCount, 0)
    }

    func testEmptyQueryFrecencyOrderingAndTieBreaks() {
        let paths = [
            "docs/zeta.md",
            "docs/alpha.md",
            "docs/beta.md",
            "docs/alpha.md",
            "README.md"
        ]
        let index = FuzzyIndex(paths: paths)
        let now: TimeInterval = 1_000_000.0
        var tracker = FrecencyTracker()
        tracker.recordVisits(path: "docs/zeta.md", count: 5, at: now - 3600.0)
        tracker.recordVisits(path: "docs/beta.md", count: 5, at: now - 72.0 * 3600.0)

        let ranker = FuzzyRanker()
        let result = ranker.search(query: "", in: index, frecency: tracker, now: now, limit: 5)
        XCTAssertEqual(result.matches.count, 5)
        XCTAssertEqual(result.matches[0].path, "docs/zeta.md")
        XCTAssertEqual(result.matches[1].path, "docs/beta.md")
        XCTAssertGreaterThan(result.matches[0].frecencyScore, result.matches[1].frecencyScore)
        XCTAssertEqual(result.matches[0].score, result.matches[0].frecencyScore, accuracy: 1e-12)
        XCTAssertEqual(result.matches[2].path, "README.md")
        XCTAssertEqual(result.matches[3].path, "docs/alpha.md")
        XCTAssertEqual(result.matches[3].pathIndex, 1)
        XCTAssertEqual(result.matches[4].path, "docs/alpha.md")
        XCTAssertEqual(result.matches[4].pathIndex, 3)

        for match in result.matches {
            XCTAssertEqual(match.fuzzyScore, 0)
            XCTAssertTrue(match.highlightByteOffsets.isEmpty)
        }
    }

    func testBitmaskPreFilterParityAgainstFullDP() {
        let paths = [
            "Package.swift",
            "README.md",
            "Sources/GalleyCore/Bridge/UTF8UTF16IndexBridge.swift",
            "Sources/GalleyCore/Search/FuzzyRanker.swift",
            "docs/architecture/textkit2-concealment.md",
            "scripts/verify_lossless_git.sh",
            "notes/special @+~#[test] (v1.2).txt",
            "notes/café/résumé_2026.md",
            "docs/日本語/概要ドキュメント.md",
            "notes/🎉_release-notes.md",
            "a/b/c/XMLHttpRequestParser.swift",
            "plain/file with spaces.md"
        ]
        let queries = [
            "u8u16ib",
            "FuzzyRanker",
            "tk2-con",
            "verify_lossless",
            "@+~#[",
            "(v1.2)",
            "café",
            "résumé",
            "概要",
            "🎉",
            "xmlhrp",
            "file spaces",
            "zzz_no_match",
            "éx",
            ".swift",
            "/",
            "S"
        ]

        let index = FuzzyIndex(paths: paths)
        let ranker = FuzzyRanker(concurrencyPolicy: .singleCore)

        for (i, path) in paths.enumerated() {
            let directMask = FuzzyIndex.asciiMask(for: path.utf8)
            XCTAssertEqual(index.asciiMask(at: i), directMask)
            let upperMask = FuzzyIndex.asciiMask(for: path.uppercased().utf8)
            if path.utf8.allSatisfy({ $0 < 0x80 }) {
                XCTAssertEqual(directMask, upperMask)
            }
        }
        XCTAssertNotEqual(FuzzyIndex.asciiMask(for: "café".utf8) & (UInt64(1) << 63), 0)
        XCTAssertEqual(FuzzyIndex.asciiMask(for: "cafe".utf8) & (UInt64(1) << 63), 0)

        for query in queries {
            let searchResult = ranker.search(query: query, in: index, limit: paths.count)
            var matchedBySearch: [Int: FuzzySearchMatch] = [:]
            for match in searchResult.matches {
                matchedBySearch[match.pathIndex] = match
            }

            var expectedMatches = 0
            for (pathIndex, path) in paths.enumerated() {
                let direct = ranker.scorePath(path, query: query)
                if let direct {
                    expectedMatches += 1
                    guard let indexed = matchedBySearch[pathIndex] else {
                        XCTFail("Bitmask/Stage 1 falsely rejected '\(path)' for query '\(query)'")
                        continue
                    }
                    XCTAssertEqual(indexed.fuzzyScore, direct.score)
                    XCTAssertEqual(indexed.highlightByteOffsets, direct.highlightByteOffsets)
                } else {
                    XCTAssertNil(
                        matchedBySearch[pathIndex],
                        "Search falsely matched '\(path)' for query '\(query)'"
                    )
                }
            }
            XCTAssertEqual(searchResult.stats.stage1SurvivorCount, expectedMatches)
        }
    }

    func testScoringTieBreaksAcrossBoundariesAndBasenames() {
        let ranker = FuzzyRanker(concurrencyPolicy: .singleCore)

        func topPath(query: String, candidates: [String]) -> String? {
            let index = FuzzyIndex(paths: candidates)
            return ranker.search(query: query, in: index, limit: 1).matches.first?.path
        }

        XCTAssertEqual(
            topPath(query: "foo", candidates: ["src/xfoobar.swift", "src/foo.swift"]),
            "src/foo.swift"
        )
        XCTAssertEqual(
            topPath(query: "ts", candidates: ["docs/artist.md", "docs/tree-sitter.md"]),
            "docs/tree-sitter.md"
        )
        XCTAssertEqual(
            topPath(query: "dgmp", candidates: ["Sources/dogmap.swift", "Sources/DualGrammarMarkdownParser.swift"]),
            "Sources/DualGrammarMarkdownParser.swift"
        )
        XCTAssertEqual(
            topPath(query: "u8", candidates: ["Sources/mu8x.swift", "Sources/UTF8Bridge.swift"]),
            "Sources/UTF8Bridge.swift"
        )
        XCTAssertEqual(
            topPath(query: "dualgram", candidates: ["Sources/D_u_a_l_G_r_a_m.swift", "Sources/DualGrammar.swift"]),
            "Sources/DualGrammar.swift"
        )
        XCTAssertEqual(
            topPath(query: "alpha", candidates: ["alpha/other_file.swift", "other/alpha.swift"]),
            "other/alpha.swift"
        )
        XCTAssertEqual(
            topPath(query: "README.md", candidates: ["packages/editor/README.md", "docs/README.md", "README.md"]),
            "README.md"
        )
        XCTAssertEqual(
            topPath(query: "GalleyTextView.swift", candidates: ["Sources/galleytextview.swift", "Sources/GalleyTextView.swift"]),
            "Sources/GalleyTextView.swift"
        )
        XCTAssertEqual(
            topPath(query: "xp", candidates: ["Sources/x_other_p.swift", "Sources/XMLParser.swift"]),
            "Sources/XMLParser.swift"
        )

        let emptyScore = ranker.scorePath("README.md", query: "")
        XCTAssertEqual(emptyScore?.score, 0)
        XCTAssertEqual(emptyScore?.highlightByteOffsets, [])
        XCTAssertNil(ranker.scorePath("abc", query: "abcd"))
        XCTAssertNil(ranker.scorePath("abc", query: "z"))

        let frecencyIndex = FuzzyIndex(paths: ["README.md", "packages/editor/README.md"])
        let now: TimeInterval = 1_000_000.0
        var frecency = FrecencyTracker()
        frecency.recordVisits(path: "packages/editor/README.md", count: 8, at: now - 1800.0)
        let boosted = ranker.search(query: "readme", in: frecencyIndex, frecency: frecency, now: now, limit: 2)
        XCTAssertEqual(boosted.matches.first?.path, "packages/editor/README.md")

        let noFrecencyWeights = FuzzyScoringWeights(frecencyWeight: 0.0)
        let noFrecencyRanker = FuzzyRanker(weights: noFrecencyWeights, concurrencyPolicy: .singleCore)
        let unboosted = noFrecencyRanker.search(query: "readme", in: frecencyIndex, frecency: frecency, now: now, limit: 2)
        XCTAssertEqual(unboosted.matches.first?.path, "README.md")
    }

    func testHighlightByteOffsetsBoundsAscendingAndExactByteMatch() {
        let ranker = FuzzyRanker(concurrencyPolicy: .singleCore)
        let cases: [(String, String)] = [
            ("Sources/GalleyCore/Bridge/UTF8UTF16IndexBridge.swift", "u8u16ib"),
            ("Sources/GalleyCore/Search/FuzzyRanker.swift", "FuzzyRanker.swift"),
            ("README.md", "r"),
            ("notes/café/résumé.md", "café/résumé"),
            ("docs/日本語/概要.md", "日本語/概要"),
            ("a/a/a/a.swift", "aa")
        ]

        for (path, query) in cases {
            let index = FuzzyIndex(paths: [path])
            let result = ranker.search(query: query, in: index, limit: 1)
            XCTAssertEqual(result.matches.count, 1, "Expected match for '\(query)' in '\(path)'")
            guard let match = result.matches.first else { continue }

            let pathBytes = Array(path.utf8)
            let queryBytes = Array(query.utf8)
            XCTAssertEqual(match.highlightByteOffsets.count, queryBytes.count)

            var previousOffset = -1
            for (qIdx, offset) in match.highlightByteOffsets.enumerated() {
                XCTAssertGreaterThan(offset.rawValue, previousOffset)
                XCTAssertGreaterThanOrEqual(offset.rawValue, 0)
                XCTAssertLessThan(offset.rawValue, pathBytes.count)
                XCTAssertEqual(
                    FuzzyIndex.asciiLower(pathBytes[offset.rawValue]),
                    FuzzyIndex.asciiLower(queryBytes[qIdx]),
                    "Byte mismatch at query index \(qIdx) for '\(query)' in '\(path)'"
                )
                previousOffset = offset.rawValue
            }
        }
    }

    func testFrecencyHalfLifeDecayOutOfOrderClampAndPruning() {
        XCTAssertEqual(FrecencyTracker.defaultHalfLifeSeconds, 72.0 * 3600.0, accuracy: 1e-12)

        let invalidZero = FrecencyTracker(halfLifeSeconds: 0)
        XCTAssertEqual(invalidZero.halfLifeSeconds, FrecencyTracker.defaultHalfLifeSeconds)
        let invalidNegative = FrecencyTracker(halfLifeSeconds: -100)
        XCTAssertEqual(invalidNegative.halfLifeSeconds, FrecencyTracker.defaultHalfLifeSeconds)
        let invalidNaN = FrecencyTracker(halfLifeSeconds: .nan)
        XCTAssertEqual(invalidNaN.halfLifeSeconds, FrecencyTracker.defaultHalfLifeSeconds)

        var tracker = FrecencyTracker()
        let t0: TimeInterval = 10_000.0
        let hour: TimeInterval = 3600.0

        tracker.recordVisit(path: "a.md", at: t0)
        XCTAssertEqual(tracker.score(for: "a.md", at: t0), 1.0, accuracy: 1e-12)
        XCTAssertEqual(tracker.score(for: "a.md", at: t0 + 36.0 * hour), Foundation.exp2(-0.5), accuracy: 1e-12)
        XCTAssertEqual(tracker.score(for: "a.md", at: t0 + 72.0 * hour), 0.5, accuracy: 1e-12)
        XCTAssertEqual(tracker.score(for: "a.md", at: t0 + 144.0 * hour), 0.25, accuracy: 1e-12)
        XCTAssertEqual(tracker.score(for: "a.md", at: t0 + 216.0 * hour), 0.125, accuracy: 1e-12)
        XCTAssertEqual(tracker.score(for: "a.md", at: t0 - 10.0 * hour), 1.0, accuracy: 1e-12)
        XCTAssertEqual(tracker.score(for: "missing.md", at: t0), 0.0, accuracy: 1e-12)

        var inOrder = FrecencyTracker()
        inOrder.recordVisit(path: "doc.md", at: t0, weight: 2.0)
        inOrder.recordVisit(path: "doc.md", at: t0 + 24.0 * hour, weight: 1.5)
        inOrder.recordVisit(path: "doc.md", at: t0 + 72.0 * hour, weight: 3.0)

        var outOfOrder = FrecencyTracker()
        outOfOrder.recordVisit(path: "doc.md", at: t0 + 72.0 * hour, weight: 3.0)
        outOfOrder.recordVisit(path: "doc.md", at: t0, weight: 2.0)
        outOfOrder.recordVisit(path: "doc.md", at: t0 + 24.0 * hour, weight: 1.5)

        let evalNow = t0 + 96.0 * hour
        let expected =
            2.0 * Foundation.exp2(-96.0 / 72.0)
            + 1.5 * Foundation.exp2(-72.0 / 72.0)
            + 3.0 * Foundation.exp2(-24.0 / 72.0)
        XCTAssertEqual(inOrder.score(for: "doc.md", at: evalNow), expected, accuracy: 1e-12)
        XCTAssertEqual(outOfOrder.score(for: "doc.md", at: evalNow), expected, accuracy: 1e-12)

        var batchTracker = FrecencyTracker()
        batchTracker.recordVisits(path: "batch.md", count: 5, at: t0)
        var loopTracker = FrecencyTracker()
        for _ in 0..<5 {
            loopTracker.recordVisit(path: "batch.md", at: t0)
        }
        XCTAssertEqual(batchTracker.score(for: "batch.md", at: t0 + 12.0 * hour), loopTracker.score(for: "batch.md", at: t0 + 12.0 * hour), accuracy: 1e-12)

        tracker.recordVisit(path: "bad.md", at: .nan, weight: 1.0)
        tracker.recordVisit(path: "bad.md", at: t0, weight: 0.0)
        tracker.recordVisit(path: "bad.md", at: t0, weight: -2.0)
        tracker.recordVisit(path: "bad.md", at: t0, weight: .infinity)
        tracker.recordVisits(path: "bad.md", count: 0, at: t0)
        tracker.recordVisits(path: "bad.md", count: -3, at: t0)
        XCTAssertEqual(tracker.count, 1)

        tracker.recordVisit(path: "fresh.md", at: t0 + 216.0 * hour, weight: 2.0)
        let decayed = tracker.decayedScores(at: t0 + 216.0 * hour)
        XCTAssertEqual(decayed["a.md"] ?? -1, 0.125, accuracy: 1e-12)
        XCTAssertEqual(decayed["fresh.md"] ?? -1, 2.0, accuracy: 1e-12)

        tracker.prune(below: 0.5, at: t0 + 216.0 * hour)
        XCTAssertEqual(tracker.count, 1)
        XCTAssertEqual(tracker.score(for: "a.md", at: t0 + 216.0 * hour), 0.0)
        XCTAssertEqual(tracker.score(for: "fresh.md", at: t0 + 216.0 * hour), 2.0, accuracy: 1e-12)

        tracker.remove(path: "fresh.md")
        XCTAssertTrue(tracker.isEmpty)

        tracker.recordVisit(path: "x.md", at: t0)
        tracker.removeAll()
        XCTAssertTrue(tracker.isEmpty)
    }

    func testSingleCoreVersusParallelOutputIdentityAcrossThresholds() {
        var paths: [String] = []
        paths.reserveCapacity(2_600)
        for i in 0..<2_600 {
            let group = i % 13
            if i < 500 {
                paths.append("Sources/LowMatch_\(group)/AlphaBeta_\(i).swift")
            } else if i < 2_000 {
                paths.append("Sources/ExactThreshold_\(group)/Item_\(i)_alpha.swift")
            } else {
                paths.append("Sources/AboveThreshold_\(group)/Node_\(i)_alpha.swift")
            }
        }
        let index = FuzzyIndex(paths: paths)
        let now: TimeInterval = 500_000.0
        var frecency = FrecencyTracker()
        frecency.recordVisits(path: paths[123], count: 4, at: now - 1800.0)
        frecency.recordVisits(path: paths[1_999], count: 9, at: now - 600.0)
        frecency.recordVisits(path: paths[2_450], count: 9, at: now - 600.0)

        let singleRanker = FuzzyRanker(concurrencyPolicy: .singleCore)
        let parallelRanker = FuzzyRanker(concurrencyPolicy: .parallel(workerCount: 4))
        let adaptiveRanker = FuzzyRanker(concurrencyPolicy: .adaptive(parallelThreshold: 2_000, workerCount: 4))

        let belowQuery = "alphabeta"
        let belowSingle = singleRanker.search(query: belowQuery, in: index, frecency: frecency, now: now, limit: 50)
        let belowParallel = parallelRanker.search(query: belowQuery, in: index, frecency: frecency, now: now, limit: 50)
        let belowAdaptive = adaptiveRanker.search(query: belowQuery, in: index, frecency: frecency, now: now, limit: 50)
        XCTAssertEqual(belowSingle.stats.stage1SurvivorCount, 500)
        XCTAssertFalse(belowAdaptive.stats.usedParallelExecution)
        XCTAssertTrue(belowParallel.stats.usedParallelExecution)
        XCTAssertEqual(belowSingle.matches, belowParallel.matches)
        XCTAssertEqual(belowSingle.matches, belowAdaptive.matches)

        let exactIndex = FuzzyIndex(paths: Array(paths.prefix(2_000)))
        let exactSingle = singleRanker.search(query: "alpha", in: exactIndex, frecency: frecency, now: now, limit: 50)
        let exactAdaptive = adaptiveRanker.search(query: "alpha", in: exactIndex, frecency: frecency, now: now, limit: 50)
        XCTAssertEqual(exactSingle.stats.stage1SurvivorCount, 2_000)
        XCTAssertTrue(exactAdaptive.stats.usedParallelExecution)
        XCTAssertEqual(exactSingle.matches, exactAdaptive.matches)

        let aboveSingle = singleRanker.search(query: "alpha", in: index, frecency: frecency, now: now, limit: 50)
        let aboveParallel = parallelRanker.search(query: "alpha", in: index, frecency: frecency, now: now, limit: 50)
        let aboveAdaptive = adaptiveRanker.search(query: "alpha", in: index, frecency: frecency, now: now, limit: 50)
        XCTAssertEqual(aboveSingle.stats.stage1SurvivorCount, 2_600)
        XCTAssertFalse(aboveSingle.stats.usedParallelExecution)
        XCTAssertTrue(aboveParallel.stats.usedParallelExecution)
        XCTAssertTrue(aboveAdaptive.stats.usedParallelExecution)
        XCTAssertEqual(aboveSingle.matches, aboveParallel.matches)
        XCTAssertEqual(aboveSingle.matches, aboveAdaptive.matches)
    }
}
