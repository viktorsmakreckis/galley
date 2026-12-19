import Foundation

public struct BenchTrialOutcome: Sendable, Equatable {
    public let workItems: Int
    public let checksum: UInt64
    public let errorCount: Int

    public init(workItems: Int = 1, checksum: UInt64 = 0, errorCount: Int = 0) {
        self.workItems = workItems
        self.checksum = checksum
        self.errorCount = errorCount
    }
}

public struct BenchSummary: Sendable, Equatable {
    public let name: String
    public let warmupCount: Int
    public let trialCount: Int
    public let samplesMilliseconds: [Double]
    public let minMilliseconds: Double
    public let medianMilliseconds: Double
    public let p95Milliseconds: Double
    public let p99Milliseconds: Double
    public let maxMilliseconds: Double
    public let errorCount: Int
    public let workItemCount: Int
    public let checksum: UInt64

    public var formattedSummary: String {
        String(
            format: "%@ | warmup=%d trials=%d min=%.3fms median=%.3fms p95=%.3fms p99=%.3fms max=%.3fms errors=%d items=%d checksum=0x%016llx",
            name,
            warmupCount,
            trialCount,
            minMilliseconds,
            medianMilliseconds,
            p95Milliseconds,
            p99Milliseconds,
            maxMilliseconds,
            errorCount,
            workItemCount,
            checksum
        )
    }
}

public enum BenchRunner {
    public static let fnvOffsetBasis: UInt64 = 14_695_981_039_346_656_037
    public static let fnvPrime: UInt64 = 1_099_511_628_211

    public static var isBenchmarkModeEnabled: Bool {
        isBenchmarkModeEnabled(environment: ProcessInfo.processInfo.environment)
    }

    public static func isBenchmarkModeEnabled(environment: [String: String]) -> Bool {
        guard let raw = environment["GALLEY_BENCH"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return false
        }
        return raw == "1" || raw == "true" || raw == "yes"
    }

    public static func fnv1a64(_ bytes: some Sequence<UInt8>) -> UInt64 {
        var hash = fnvOffsetBasis
        for byte in bytes {
            hash ^= UInt64(byte)
            hash = hash &* fnvPrime
        }
        return hash
    }

    public static func combineChecksum(_ existing: UInt64, with value: UInt64) -> UInt64 {
        var hash = existing
        var remaining = value
        for _ in 0..<8 {
            hash ^= remaining & 0xFF
            hash = hash &* fnvPrime
            remaining >>= 8
        }
        return hash
    }

    public static func percentile(_ sortedSamples: [Double], _ fraction: Double) -> Double {
        guard !sortedSamples.isEmpty else {
            return 0
        }
        let clamped = min(max(fraction, 0), 1)
        if sortedSamples.count == 1 {
            return sortedSamples[0]
        }
        let rank = clamped * Double(sortedSamples.count - 1)
        let lowerIndex = Int(rank.rounded(.down))
        let upperIndex = Int(rank.rounded(.up))
        if lowerIndex == upperIndex {
            return sortedSamples[lowerIndex]
        }
        let weight = rank - Double(lowerIndex)
        return sortedSamples[lowerIndex] + weight * (sortedSamples[upperIndex] - sortedSamples[lowerIndex])
    }

    public static func summarize(
        name: String,
        warmupCount: Int,
        samplesMilliseconds: [Double],
        errorCount: Int,
        workItemCount: Int,
        checksum: UInt64
    ) -> BenchSummary {
        let sorted = samplesMilliseconds.sorted()
        return BenchSummary(
            name: name,
            warmupCount: warmupCount,
            trialCount: samplesMilliseconds.count,
            samplesMilliseconds: samplesMilliseconds,
            minMilliseconds: sorted.first ?? 0,
            medianMilliseconds: percentile(sorted, 0.50),
            p95Milliseconds: percentile(sorted, 0.95),
            p99Milliseconds: percentile(sorted, 0.99),
            maxMilliseconds: sorted.last ?? 0,
            errorCount: errorCount,
            workItemCount: workItemCount,
            checksum: checksum
        )
    }

    public static func run(
        name: String,
        warmup: Int = 1,
        trials: Int = 5,
        operation: () throws -> BenchTrialOutcome
    ) -> BenchSummary {
        let actualWarmup = max(0, warmup)
        let actualTrials = max(1, trials)

        for _ in 0..<actualWarmup {
            _ = try? operation()
        }

        var samples: [Double] = []
        samples.reserveCapacity(actualTrials)
        var totalErrors = 0
        var totalWorkItems = 0
        var combinedChecksum = fnvOffsetBasis

        for _ in 0..<actualTrials {
            let start = ContinuousClock.now
            do {
                let outcome = try operation()
                let elapsed = start.duration(to: ContinuousClock.now)
                samples.append(milliseconds(from: elapsed))
                totalErrors += max(0, outcome.errorCount)
                totalWorkItems += max(0, outcome.workItems)
                combinedChecksum = combineChecksum(combinedChecksum, with: outcome.checksum)
            } catch {
                let elapsed = start.duration(to: ContinuousClock.now)
                samples.append(milliseconds(from: elapsed))
                totalErrors += 1
            }
        }

        return summarize(
            name: name,
            warmupCount: actualWarmup,
            samplesMilliseconds: samples,
            errorCount: totalErrors,
            workItemCount: totalWorkItems,
            checksum: combinedChecksum
        )
    }

    private static func milliseconds(from duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000.0
            + Double(duration.components.attoseconds) / 1e15
    }
}
