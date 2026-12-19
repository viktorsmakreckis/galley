import Foundation
@testable import GalleyCore

struct NavBenchmarkQuery: Decodable, Sendable {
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

    func makeFrecencyTracker(now: TimeInterval) -> FrecencyTracker {
        var tracker = FrecencyTracker()
        if let recents = recent {
            for item in recents {
                tracker.recordVisits(
                    path: item.path,
                    count: item.visits,
                    at: now - item.hoursAgo * 3600.0
                )
            }
        }
        return tracker
    }
}

enum NavBenchmarkCorpusError: Error, CustomStringConvertible {
    case missingCorpus(searchedRoot: String)

    var description: String {
        switch self {
        case .missingCorpus(let searchedRoot):
            return "Missing nav_benchmark corpus under \(searchedRoot). Run `python3 scripts/generate-corpus.py` first."
        }
    }
}

enum NavBenchmarkCorpusLoader {
    static func load() throws -> (paths: [String], queries: [NavBenchmarkQuery]) {
        let dir = try locateDirectory()
        let pathsText = try String(
            contentsOf: dir.appendingPathComponent("paths_35k.txt"),
            encoding: .utf8
        )
        let paths = pathsText
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
        let queriesData = try Data(contentsOf: dir.appendingPathComponent("queries_labeled.json"))
        let queries = try JSONDecoder().decode([NavBenchmarkQuery].self, from: queriesData)
        return (paths, queries)
    }

    private static func locateDirectory() throws -> URL {
        let fileManager = FileManager.default
        if let envDir = ProcessInfo.processInfo.environment["GALLEY_CORPUS_DIR"], !envDir.isEmpty {
            let candidate = URL(fileURLWithPath: envDir).appendingPathComponent("nav_benchmark")
            if fileManager.fileExists(atPath: candidate.appendingPathComponent("paths_35k.txt").path) {
                return candidate
            }
        }

        let searchStart = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        var cursor = searchStart
        for _ in 0..<8 {
            let candidate = cursor.appendingPathComponent(".build/test-corpus/nav_benchmark")
            if fileManager.fileExists(atPath: candidate.appendingPathComponent("paths_35k.txt").path) {
                return candidate
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path {
                break
            }
            cursor = parent
        }

        throw NavBenchmarkCorpusError.missingCorpus(searchedRoot: searchStart.path)
    }
}
