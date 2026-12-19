import Foundation
import XCTest
@testable import GalleyCore

final class WorktreePerfTests: XCTestCase {
    func testGitTortureFullWalkPerformance() throws {
        guard BenchRunner.isBenchmarkModeEnabled else {
            throw XCTSkip("Set GALLEY_BENCH=1 to run WorktreePerfTests.")
        }

        let corpus = try locateGitTortureCorpus()
        let oracleData = try Data(contentsOf: corpus.oracleURL)
        let oracle = try JSONDecoder().decode([String: Bool].self, from: oracleData)
        let sortedOracle = oracle.sorted { $0.key < $1.key }
        XCTAssertEqual(sortedOracle.count, 35)

        let repoPath = corpus.repoURL.path

        let summary = BenchRunner.run(name: "WorktreeWalker.git_torture", warmup: 1, trials: 5) {
            let snapshot = try WorktreeWalker.walk(rootPath: repoPath)

            var errors = 0
            for (path, expectedIgnored) in sortedOracle {
                if snapshot.ignoreMatcher.isIgnored(relativePath: path) != expectedIgnored {
                    errors += 1
                }
            }
            if snapshot.skippedCyclicSymlinks.count != 2 {
                errors += 1
            }

            var checksum = BenchRunner.fnvOffsetBasis
            for path in snapshot.relativePaths {
                checksum = BenchRunner.combineChecksum(checksum, with: BenchRunner.fnv1a64(path.utf8))
            }

            return BenchTrialOutcome(
                workItems: snapshot.relativePaths.count,
                checksum: checksum,
                errorCount: errors
            )
        }

        let trialsList = summary.samplesMilliseconds
            .map { String(format: "%.3fms", $0) }
            .joined(separator: ", ")
        print(summary.formattedSummary)
        print("WorktreeWalker.git_torture trials: [\(trialsList)]")

        XCTAssertEqual(summary.errorCount, 0)
        XCTAssertGreaterThan(summary.workItemCount, 0)
        XCTAssertLessThanOrEqual(
            summary.medianMilliseconds,
            35.0,
            "Median Worktree walk \(summary.medianMilliseconds)ms exceeded 35.0ms budget"
        )
        XCTAssertLessThanOrEqual(
            summary.p99Milliseconds,
            55.0,
            "p99 Worktree walk \(summary.p99Milliseconds)ms exceeded 55.0ms budget"
        )
    }

    private func locateGitTortureCorpus() throws -> (repoURL: URL, oracleURL: URL) {
        var current = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let fm = FileManager.default

        while current.path != "/" {
            if fm.fileExists(atPath: current.appendingPathComponent("Package.swift").path) {
                let corpusRoot = current.appendingPathComponent(".build/test-corpus", isDirectory: true)
                let repoURL = corpusRoot.appendingPathComponent("git_torture", isDirectory: true)
                let oracleURL = corpusRoot.appendingPathComponent("git_ignore_oracle.json", isDirectory: false)
                guard fm.fileExists(atPath: repoURL.path), fm.fileExists(atPath: oracleURL.path) else {
                    XCTFail("Missing git_torture corpus at \(corpusRoot.path). Run: python3 scripts/generate-corpus.py")
                    throw CorpusMissingError(path: corpusRoot.path)
                }
                return (repoURL, oracleURL)
            }
            current.deleteLastPathComponent()
        }

        XCTFail("Unable to locate Package.swift from \(#filePath)")
        throw CorpusMissingError(path: #filePath)
    }

    private struct CorpusMissingError: Error {
        let path: String
    }
}
