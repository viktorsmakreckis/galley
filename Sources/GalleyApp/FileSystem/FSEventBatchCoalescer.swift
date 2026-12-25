import Foundation
import GalleyCore
import os

public struct CoalescedFSEventBatch: Sendable, Equatable {
    public let paths: [String]
    public let directorySubtreePaths: [String]
    public let requiresFullRescan: Bool

    public init(
        paths: [String],
        directorySubtreePaths: [String] = [],
        requiresFullRescan: Bool
    ) {
        self.paths = paths
        self.directorySubtreePaths = directorySubtreePaths
        self.requiresFullRescan = requiresFullRescan
    }
}

/// Pure single-flight coalescer state machine that delivers leading-edge batches immediately
/// and merges subsequent macOS `fseventsd` IPC burst chunks while a drain is in flight.
public struct FSEventCoalescerState: Sendable, Equatable {
    public enum DrainState: Sendable, Equatable {
        case idle
        case draining(
            pendingPaths: Set<String>,
            pendingDirectorySubtreePaths: Set<String>,
            requiresFullRescan: Bool
        )
    }

    public private(set) var drainState: DrainState

    public init(drainState: DrainState = .idle) {
        self.drainState = drainState
    }

    public mutating func enqueue(
        paths: [String],
        directorySubtreePaths: [String] = [],
        requiresFullRescan: Bool
    ) -> CoalescedFSEventBatch? {
        let filteredPaths = Self.filterPaths(paths)
        let filteredSubtreePaths = Self.filterPaths(directorySubtreePaths)

        guard !filteredPaths.isEmpty || !filteredSubtreePaths.isEmpty || requiresFullRescan else {
            return nil
        }

        switch drainState {
        case .idle:
            drainState = .draining(
                pendingPaths: [],
                pendingDirectorySubtreePaths: [],
                requiresFullRescan: false
            )
            return CoalescedFSEventBatch(
                paths: filteredPaths.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) },
                directorySubtreePaths: filteredSubtreePaths.sorted {
                    $0.utf8.lexicographicallyPrecedes($1.utf8)
                },
                requiresFullRescan: requiresFullRescan
            )

        case .draining(var pendingPaths, var pendingDirectorySubtreePaths, var pendingRescan):
            pendingPaths.formUnion(filteredPaths)
            pendingDirectorySubtreePaths.formUnion(filteredSubtreePaths)
            pendingRescan = pendingRescan || requiresFullRescan
            drainState = .draining(
                pendingPaths: pendingPaths,
                pendingDirectorySubtreePaths: pendingDirectorySubtreePaths,
                requiresFullRescan: pendingRescan
            )
            return nil
        }
    }

    public mutating func finishDrain() -> CoalescedFSEventBatch? {
        switch drainState {
        case .idle:
            return nil

        case .draining(let pendingPaths, let pendingDirectorySubtreePaths, let pendingRescan):
            if !pendingPaths.isEmpty || !pendingDirectorySubtreePaths.isEmpty || pendingRescan {
                drainState = .draining(
                    pendingPaths: [],
                    pendingDirectorySubtreePaths: [],
                    requiresFullRescan: false
                )
                return CoalescedFSEventBatch(
                    paths: pendingPaths.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) },
                    directorySubtreePaths: pendingDirectorySubtreePaths.sorted {
                        $0.utf8.lexicographicallyPrecedes($1.utf8)
                    },
                    requiresFullRescan: pendingRescan
                )
            }
            drainState = .idle
            return nil
        }
    }

    public mutating func reset() {
        drainState = .idle
    }

    private static func filterPaths(_ rawPaths: [String]) -> Set<String> {
        var filtered = Set<String>()
        filtered.reserveCapacity(rawPaths.count)

        for rawPath in rawPaths {
            guard !rawPath.isEmpty else {
                continue
            }
            let normalized = stripTrailingSlashes(rawPath)
            guard !normalized.isEmpty, !isGalleyTempPath(normalized) else {
                continue
            }
            filtered.insert(normalized)
        }
        return filtered
    }

    private static func stripTrailingSlashes(_ path: String) -> String {
        var result = path
        while result.utf8.count > 1 && result.utf8.last == 0x2F {
            result.removeLast()
        }
        return result
    }

    private static func isGalleyTempPath(_ path: String) -> Bool {
        let basename: Substring
        if let slash = path.lastIndex(of: "/") {
            basename = path[path.index(after: slash)...]
        } else {
            basename = path[...]
        }
        return AtomicFileWriter.isTemporaryFile(named: basename)
    }
}

public final class FSEventBatchCoalescer: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: FSEventCoalescerState())

    public init() {}

    public var currentState: FSEventCoalescerState {
        state.withLock { $0 }
    }

    public func enqueue(
        paths: [String],
        directorySubtreePaths: [String] = [],
        requiresFullRescan: Bool
    ) -> CoalescedFSEventBatch? {
        state.withLock {
            $0.enqueue(
                paths: paths,
                directorySubtreePaths: directorySubtreePaths,
                requiresFullRescan: requiresFullRescan
            )
        }
    }

    public func finishDrain() -> CoalescedFSEventBatch? {
        state.withLock { $0.finishDrain() }
    }

    public func reset() {
        state.withLock { $0.reset() }
    }
}
