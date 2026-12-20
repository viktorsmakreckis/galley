import AppKit
import Foundation
import GalleyCore
import XCTest
@testable import GalleyApp

@MainActor
final class PanelsPerfTests: XCTestCase {
    private struct CorpusQuery: Decodable, Sendable {
        struct RecentVisit: Decodable, Sendable {
            let path: String
            let visits: Int
            let hoursAgo: Double

            private enum CodingKeys: String, CodingKey {
                case path
                case visits
                case hoursAgo = "hours_ago"
            }
        }

        let query: String
        let expected: String
        let category: String
        let recent: [RecentVisit]?

        func makeFrecencyAndMetadata(
            now: TimeInterval
        ) -> (FrecencyTracker, [String: FrecencyVisitMetadata]) {
            var tracker = FrecencyTracker()
            var metadata: [String: FrecencyVisitMetadata] = [:]
            if let recents = recent {
                for item in recents {
                    let ts = now - item.hoursAgo * 3_600.0
                    tracker.recordVisits(path: item.path, count: item.visits, at: ts)
                    metadata[item.path] = FrecencyVisitMetadata(
                        visitCount: item.visits,
                        lastVisitedAt: ts
                    )
                }
            }
            return (tracker, metadata)
        }
    }

    private func loadNavBenchmarkCorpus() throws -> (paths: [String], queries: [CorpusQuery]) {
        let fileManager = FileManager.default
        var candidateDir: URL?
        if let envDir = ProcessInfo.processInfo.environment["GALLEY_CORPUS_DIR"], !envDir.isEmpty {
            let url = URL(fileURLWithPath: envDir).appendingPathComponent("nav_benchmark")
            if fileManager.fileExists(atPath: url.appendingPathComponent("paths_35k.txt").path) {
                candidateDir = url
            }
        }
        if candidateDir == nil {
            var cursor = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            for _ in 0..<8 {
                let candidate = cursor.appendingPathComponent(".build/test-corpus/nav_benchmark")
                if fileManager.fileExists(atPath: candidate.appendingPathComponent("paths_35k.txt").path) {
                    candidateDir = candidate
                    break
                }
                let parent = cursor.deletingLastPathComponent()
                if parent.path == cursor.path {
                    break
                }
                cursor = parent
            }
        }

        let dir = try XCTUnwrap(
            candidateDir,
            "Missing .build/test-corpus/nav_benchmark; run `python3 scripts/generate-corpus.py`"
        )
        let pathsText = try String(
            contentsOf: dir.appendingPathComponent("paths_35k.txt"),
            encoding: .utf8
        )
        let paths = pathsText
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
        let queriesData = try Data(contentsOf: dir.appendingPathComponent("queries_labeled.json"))
        let queries = try JSONDecoder().decode([CorpusQuery].self, from: queriesData)
        return (paths, queries)
    }

    func testQuickSwitcher35kEndToEndQueryToRankedTablePerformance() throws {
        guard EditorBenchRunner.isBenchmarkModeEnabled else {
            throw XCTSkip("Set GALLEY_BENCH=1 to run PanelsPerfTests")
        }

        _ = NSApplication.shared
        let (paths, queries) = try loadNavBenchmarkCorpus()
        XCTAssertEqual(paths.count, 35_000)
        XCTAssertEqual(queries.count, 80)

        let searchStore = WorkspaceFuzzySearchStore()
        let panel = QuickSwitcherPanel(searchStore: searchStore)
        panel.configureLayout(forParentFrame: NSRect(x: 0, y: 0, width: 1200, height: 760))
        panel.window.orderBack(nil)
        defer {
            panel.window.orderOut(nil)
            panel.window.close()
        }

        let index = FuzzyIndex(paths: paths)
        let now: TimeInterval = 1_700_000_000.0
        let prepared: [(query: String, expected: String, frecency: FrecencyTracker, metadata: [String: FrecencyVisitMetadata])] = queries.map { item in
            let (tracker, meta) = item.makeFrecencyAndMetadata(now: now)
            return (item.query, item.expected, tracker, meta)
        }

        for entry in prepared {
            panel.configureSearchSource(
                .directIndex(index: index, frecency: entry.frecency, visitMetadata: entry.metadata)
            )
            _ = panel.updateQuery(entry.query, now: now, limit: 20)
        }

        let trialCount = 5
        var totalSamplesMs: [Double] = []
        totalSamplesMs.reserveCapacity(trialCount * prepared.count)
        var searchPhaseMs: [Double] = []
        searchPhaseMs.reserveCapacity(trialCount * prepared.count)
        var tablePhaseMs: [Double] = []
        tablePhaseMs.reserveCapacity(trialCount * prepared.count)

        var errorCount = 0
        var checksum = EditorBenchRunner.fnvOffsetBasis
        var top1HitsLastTrial = 0
        var top3HitsLastTrial = 0

        for _ in 0..<trialCount {
            var trialTop1 = 0
            var trialTop3 = 0

            for entry in prepared {
                panel.configureSearchSource(
                    .directIndex(index: index, frecency: entry.frecency, visitMetadata: entry.metadata)
                )
                let start = ContinuousClock.now
                let snapshot = panel.updateQuery(entry.query, now: now, limit: 20)
                let elapsed = start.duration(to: ContinuousClock.now)

                totalSamplesMs.append(EditorBenchRunner.milliseconds(from: elapsed))
                searchPhaseMs.append(panel.lastQueryPhaseTimings.searchMilliseconds)
                tablePhaseMs.append(panel.lastQueryPhaseTimings.tableReloadAndLayoutMilliseconds)

                if let first = snapshot.rows.first {
                    checksum = EditorBenchRunner.combineChecksum(checksum, with: UInt64(first.pathIndex))
                    checksum = EditorBenchRunner.combineChecksum(checksum, with: UInt64(bitPattern: Int64(first.fuzzyScore)))
                    if first.relativePath == entry.expected {
                        trialTop1 += 1
                    }
                    if panel.tableView.numberOfRows != snapshot.rows.count {
                        errorCount += 1
                    }
                    if let cell0 = panel.tableView.view(atColumn: 0, row: 0, makeIfNecessary: false) {
                        if cell0.accessibilityTitle() != first.fileName {
                            errorCount += 1
                        }
                    } else {
                        errorCount += 1
                    }
                } else {
                    errorCount += 1
                }

                if snapshot.rows.prefix(3).contains(where: { $0.relativePath == entry.expected }) {
                    trialTop3 += 1
                }
            }

            top1HitsLastTrial = trialTop1
            top3HitsLastTrial = trialTop3
        }

        let totalSummary = EditorBenchRunner.summarize(
            name: "QuickSwitcherPanel.updateQuery(80q x 35k)",
            warmupCount: 1,
            samplesMilliseconds: totalSamplesMs,
            errorCount: errorCount,
            workItemCount: totalSamplesMs.count,
            checksum: checksum
        )
        let searchSummary = EditorBenchRunner.summarize(
            name: "QuickSwitcherPanel.phase.search(80q x 35k)",
            warmupCount: 1,
            samplesMilliseconds: searchPhaseMs,
            errorCount: errorCount,
            workItemCount: searchPhaseMs.count,
            checksum: checksum
        )
        let tableSummary = EditorBenchRunner.summarize(
            name: "QuickSwitcherPanel.phase.tableReloadAndLayout(80q x 35k)",
            warmupCount: 1,
            samplesMilliseconds: tablePhaseMs,
            errorCount: errorCount,
            workItemCount: tablePhaseMs.count,
            checksum: checksum
        )
        let top1Rate = Double(top1HitsLastTrial) * 100.0 / Double(prepared.count)
        let top3Rate = Double(top3HitsLastTrial) * 100.0 / Double(prepared.count)

        print(totalSummary.formattedSummary)
        print(searchSummary.formattedSummary)
        print(tableSummary.formattedSummary)
        print(
            String(
                format: "QuickSwitcher accuracy | Top-1=%.1f%% (%d/%d) Top-3=%.1f%% (%d/%d)",
                top1Rate,
                top1HitsLastTrial,
                prepared.count,
                top3Rate,
                top3HitsLastTrial,
                prepared.count
            )
        )

        XCTAssertEqual(totalSummary.errorCount, 0)
        XCTAssertGreaterThanOrEqual(top3Rate, 85.0)
        if EditorBenchRunner.enforcesLatencyGates {
            XCTAssertLessThanOrEqual(totalSummary.medianMilliseconds, 2.0)
            XCTAssertLessThanOrEqual(totalSummary.p99Milliseconds, 10.0)
        }
    }
}
