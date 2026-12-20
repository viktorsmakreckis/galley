import Foundation
import GalleyCore

@MainActor
public final class WorkspaceFuzzySearchStore {
    private struct CachedIndex {
        let rootPath: String
        let relativePaths: [String]
        let bufferAddress: UInt
        let index: FuzzyIndex

        init(rootPath: String, relativePaths: [String], index: FuzzyIndex) {
            self.rootPath = rootPath
            self.relativePaths = relativePaths
            self.bufferAddress = Self.storageAddress(of: relativePaths)
            self.index = index
        }

        func matches(_ snapshot: WorktreeSnapshot) -> Bool {
            guard rootPath == snapshot.rootPath,
                  relativePaths.count == snapshot.relativePaths.count
            else {
                return false
            }
            if relativePaths.isEmpty {
                return true
            }
            let incomingAddress = Self.storageAddress(of: snapshot.relativePaths)
            if bufferAddress != 0 && incomingAddress == bufferAddress {
                return true
            }
            return relativePaths == snapshot.relativePaths
        }

        private static func storageAddress(of paths: [String]) -> UInt {
            paths.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else {
                    return 0
                }
                return UInt(bitPattern: base)
            }
        }
    }

    private struct WorkspaceSearchState {
        var cachedIndex: CachedIndex?
        var frecency = FrecencyTracker()
        var visitMetadata: [String: FrecencyVisitMetadata] = [:]
    }

    public static let defaultResultLimit = 50

    public let ranker: FuzzyRanker
    private var statesByWorkspace: [WorkspaceID: WorkspaceSearchState] = [:]

    public init(
        ranker: FuzzyRanker = FuzzyRanker(
            concurrencyPolicy: .adaptive(parallelThreshold: 2_000, workerCount: 4)
        )
    ) {
        self.ranker = ranker
    }

    public func index(
        for workspaceId: WorkspaceID,
        snapshot: WorktreeSnapshot
    ) -> FuzzyIndex {
        if let existing = statesByWorkspace[workspaceId]?.cachedIndex,
           existing.matches(snapshot)
        {
            return existing.index
        }

        let built = FuzzyIndex(paths: snapshot.relativePaths)
        var state = statesByWorkspace[workspaceId] ?? WorkspaceSearchState()
        state.cachedIndex = CachedIndex(
            rootPath: snapshot.rootPath,
            relativePaths: snapshot.relativePaths,
            index: built
        )
        statesByWorkspace[workspaceId] = state
        return built
    }

    public func hasCachedIndex(for workspaceId: WorkspaceID) -> Bool {
        statesByWorkspace[workspaceId]?.cachedIndex != nil
    }

    public func recordVisit(
        path: String,
        workspaceId: WorkspaceID,
        at timestamp: TimeInterval = Date().timeIntervalSinceReferenceDate
    ) {
        guard !path.isEmpty, timestamp.isFinite else {
            return
        }
        var state = statesByWorkspace[workspaceId] ?? WorkspaceSearchState()
        state.frecency.recordVisit(path: path, at: timestamp)
        if var existing = state.visitMetadata[path] {
            existing.visitCount += 1
            existing.lastVisitedAt = max(existing.lastVisitedAt, timestamp)
            state.visitMetadata[path] = existing
        } else {
            state.visitMetadata[path] = FrecencyVisitMetadata(
                visitCount: 1,
                lastVisitedAt: timestamp
            )
        }
        statesByWorkspace[workspaceId] = state
    }

    public func frecencyTracker(for workspaceId: WorkspaceID) -> FrecencyTracker {
        statesByWorkspace[workspaceId]?.frecency ?? FrecencyTracker()
    }

    public func visitMetadata(for workspaceId: WorkspaceID) -> [String: FrecencyVisitMetadata] {
        statesByWorkspace[workspaceId]?.visitMetadata ?? [:]
    }

    public func indexedPathCount(
        for workspaceId: WorkspaceID?,
        snapshot: WorktreeSnapshot?
    ) -> Int {
        if let snapshot {
            return snapshot.relativePaths.count
        }
        if let workspaceId, let cached = statesByWorkspace[workspaceId]?.cachedIndex {
            return cached.index.count
        }
        return 0
    }

    public func search(
        query: String,
        workspaceId: WorkspaceID,
        snapshot: WorktreeSnapshot,
        now: TimeInterval = Date().timeIntervalSinceReferenceDate,
        limit: Int = WorkspaceFuzzySearchStore.defaultResultLimit
    ) -> QuickSwitcherQuerySnapshot {
        let fuzzyIndex = index(for: workspaceId, snapshot: snapshot)
        let state = statesByWorkspace[workspaceId]
        return search(
            query: query,
            in: fuzzyIndex,
            frecency: state?.frecency ?? FrecencyTracker(),
            visitMetadata: state?.visitMetadata ?? [:],
            now: now,
            limit: limit
        )
    }

    public func search(
        query: String,
        in index: FuzzyIndex,
        frecency: FrecencyTracker = FrecencyTracker(),
        visitMetadata: [String: FrecencyVisitMetadata] = [:],
        now: TimeInterval = Date().timeIntervalSinceReferenceDate,
        limit: Int = WorkspaceFuzzySearchStore.defaultResultLimit
    ) -> QuickSwitcherQuerySnapshot {
        let start = ContinuousClock.now
        let searchResult = GalleySignposts.shared.withInterval(.quickSwitcherRank) {
            ranker.search(
                query: query,
                in: index,
                frecency: frecency,
                now: now,
                limit: limit
            )
        }
        let elapsed = start.duration(to: ContinuousClock.now)
        let elapsedMilliseconds =
            Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1e15

        var rows: [QuickSwitcherRowModel] = []
        rows.reserveCapacity(searchResult.matches.count)

        for (offset, match) in searchResult.matches.enumerated() {
            let basenameByteOffset = Int(index.basenameByteOffset(at: match.pathIndex).rawValue)
            let fileName: String
            let directoryDisplay: String
            if basenameByteOffset == 0 {
                fileName = match.path
                directoryDisplay = QuickSwitcherRowModel.repositoryRootDisplay
            } else {
                let splitIndex = match.path.utf8.index(
                    match.path.utf8.startIndex,
                    offsetBy: basenameByteOffset
                )
                directoryDisplay = String(match.path[..<splitIndex])
                fileName = String(match.path[splitIndex...])
            }

            let meta = visitMetadata[match.path]
            rows.append(
                QuickSwitcherRowModel(
                    pathIndex: match.pathIndex,
                    relativePath: match.path,
                    fileName: fileName,
                    directoryDisplay: directoryDisplay,
                    score: match.score,
                    fuzzyScore: match.fuzzyScore,
                    frecencyScore: match.frecencyScore,
                    highlightByteOffsets: match.highlightByteOffsets,
                    basenameByteOffset: basenameByteOffset,
                    visitCount: meta?.visitCount ?? 0,
                    lastVisitedAt: meta?.lastVisitedAt,
                    rankPosition: offset + 1
                )
            )
        }

        return QuickSwitcherQuerySnapshot(
            query: query,
            rows: rows,
            totalIndexedPaths: index.count,
            elapsedMilliseconds: elapsedMilliseconds,
            usedParallelExecution: searchResult.stats.usedParallelExecution,
            stage1SurvivorCount: searchResult.stats.stage1SurvivorCount
        )
    }

    public func invalidate(workspaceId: WorkspaceID) {
        statesByWorkspace[workspaceId]?.cachedIndex = nil
    }

    public func remove(workspaceId: WorkspaceID) {
        statesByWorkspace.removeValue(forKey: workspaceId)
    }
}
