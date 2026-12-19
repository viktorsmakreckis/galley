import Foundation

public struct FrecencyTracker: Sendable, Equatable {
    public static let defaultHalfLifeSeconds: TimeInterval = 72.0 * 3600.0

    private struct VisitState: Sendable, Equatable {
        var decayedVisits: Double
        var lastTimestamp: TimeInterval
    }

    public let halfLifeSeconds: TimeInterval
    private var entries: [String: VisitState]

    public init(halfLifeSeconds: TimeInterval = FrecencyTracker.defaultHalfLifeSeconds) {
        if halfLifeSeconds.isFinite && halfLifeSeconds > 0 {
            self.halfLifeSeconds = halfLifeSeconds
        } else {
            self.halfLifeSeconds = Self.defaultHalfLifeSeconds
        }
        self.entries = [:]
    }

    public var count: Int {
        entries.count
    }

    public var isEmpty: Bool {
        entries.isEmpty
    }

    public mutating func recordVisit(
        path: String,
        at timestamp: TimeInterval,
        weight: Double = 1.0
    ) {
        guard timestamp.isFinite, weight.isFinite, weight > 0 else {
            return
        }
        if var existing = entries[path] {
            if timestamp >= existing.lastTimestamp {
                let elapsed = timestamp - existing.lastTimestamp
                let decayed = elapsed == 0
                    ? existing.decayedVisits
                    : existing.decayedVisits * Foundation.exp2(-elapsed / halfLifeSeconds)
                existing.decayedVisits = decayed + weight
                existing.lastTimestamp = timestamp
            } else {
                let delta = existing.lastTimestamp - timestamp
                existing.decayedVisits += weight * Foundation.exp2(-delta / halfLifeSeconds)
            }
            entries[path] = existing
        } else {
            entries[path] = VisitState(decayedVisits: weight, lastTimestamp: timestamp)
        }
    }

    public mutating func recordVisits(
        path: String,
        count: Int,
        at timestamp: TimeInterval
    ) {
        guard count > 0 else {
            return
        }
        recordVisit(path: path, at: timestamp, weight: Double(count))
    }

    public func score(for path: String, at now: TimeInterval) -> Double {
        guard now.isFinite, let entry = entries[path] else {
            return 0.0
        }
        let elapsed = max(0.0, now - entry.lastTimestamp)
        if elapsed == 0.0 {
            return entry.decayedVisits
        }
        return entry.decayedVisits * Foundation.exp2(-elapsed / halfLifeSeconds)
    }

    public func decayedScores(at now: TimeInterval) -> [String: Double] {
        guard now.isFinite, !entries.isEmpty else {
            return [:]
        }
        var result: [String: Double] = [:]
        result.reserveCapacity(entries.count)
        for (path, entry) in entries {
            let elapsed = max(0.0, now - entry.lastTimestamp)
            let decayed = elapsed == 0.0
                ? entry.decayedVisits
                : entry.decayedVisits * Foundation.exp2(-elapsed / halfLifeSeconds)
            if decayed > 0.0 {
                result[path] = decayed
            }
        }
        return result
    }

    public mutating func remove(path: String) {
        entries.removeValue(forKey: path)
    }

    public mutating func removeAll() {
        entries.removeAll()
    }

    public mutating func prune(below minScore: Double, at now: TimeInterval) {
        guard now.isFinite, minScore.isFinite else {
            return
        }
        entries = entries.filter { _, entry in
            let elapsed = max(0.0, now - entry.lastTimestamp)
            let decayed = elapsed == 0.0
                ? entry.decayedVisits
                : entry.decayedVisits * Foundation.exp2(-elapsed / halfLifeSeconds)
            return decayed >= minScore
        }
    }
}
