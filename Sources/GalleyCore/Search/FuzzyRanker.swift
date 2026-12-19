import Dispatch
import Foundation

public struct FuzzyScoringWeights: Sendable, Equatable {
    public let matchBase: Int32
    public let consecutiveBonus: Int32
    public let pathSeparatorBonus: Int32
    public let wordSeparatorBonus: Int32
    public let camelCaseBonus: Int32
    public let alphanumericBoundaryBonus: Int32
    public let basenameBonus: Int32
    public let exactBasenameBonus: Int32
    public let exactCaseBonus: Int32
    public let gapOpenPenalty: Int32
    public let gapExtendPenalty: Int32
    public let unmatchedPathLengthPenalty: Int32
    public let unmatchedBasenameLengthPenalty: Int32
    public let frecencyWeight: Double
    public let frecencyMaxBonus: Double

    public static let `default` = FuzzyScoringWeights()

    public init(
        matchBase: Int32 = 16,
        consecutiveBonus: Int32 = 22,
        pathSeparatorBonus: Int32 = 44,
        wordSeparatorBonus: Int32 = 24,
        camelCaseBonus: Int32 = 38,
        alphanumericBoundaryBonus: Int32 = 30,
        basenameBonus: Int32 = 20,
        exactBasenameBonus: Int32 = 100,
        exactCaseBonus: Int32 = 4,
        gapOpenPenalty: Int32 = 4,
        gapExtendPenalty: Int32 = 1,
        unmatchedPathLengthPenalty: Int32 = 1,
        unmatchedBasenameLengthPenalty: Int32 = 1,
        frecencyWeight: Double = 60.0,
        frecencyMaxBonus: Double = 300.0
    ) {
        self.matchBase = matchBase
        self.consecutiveBonus = consecutiveBonus
        self.pathSeparatorBonus = pathSeparatorBonus
        self.wordSeparatorBonus = wordSeparatorBonus
        self.camelCaseBonus = camelCaseBonus
        self.alphanumericBoundaryBonus = alphanumericBoundaryBonus
        self.basenameBonus = basenameBonus
        self.exactBasenameBonus = exactBasenameBonus
        self.exactCaseBonus = exactCaseBonus
        self.gapOpenPenalty = gapOpenPenalty
        self.gapExtendPenalty = gapExtendPenalty
        self.unmatchedPathLengthPenalty = unmatchedPathLengthPenalty
        self.unmatchedBasenameLengthPenalty = unmatchedBasenameLengthPenalty
        self.frecencyWeight = frecencyWeight
        self.frecencyMaxBonus = frecencyMaxBonus
    }
}

public struct FuzzySearchMatch: Sendable, Equatable {
    public let pathIndex: Int
    public let path: String
    public let score: Double
    public let fuzzyScore: Int32
    public let frecencyScore: Double
    public let highlightByteOffsets: [UTF8ByteOffset]

    public init(
        pathIndex: Int,
        path: String,
        score: Double,
        fuzzyScore: Int32,
        frecencyScore: Double,
        highlightByteOffsets: [UTF8ByteOffset]
    ) {
        self.pathIndex = pathIndex
        self.path = path
        self.score = score
        self.fuzzyScore = fuzzyScore
        self.frecencyScore = frecencyScore
        self.highlightByteOffsets = highlightByteOffsets
    }
}

public struct FuzzySearchStats: Sendable, Equatable {
    public let totalCandidateCount: Int
    public let bitmaskRejectedCount: Int
    public let stage1SurvivorCount: Int
    public let usedParallelExecution: Bool

    public init(
        totalCandidateCount: Int,
        bitmaskRejectedCount: Int,
        stage1SurvivorCount: Int,
        usedParallelExecution: Bool
    ) {
        self.totalCandidateCount = totalCandidateCount
        self.bitmaskRejectedCount = bitmaskRejectedCount
        self.stage1SurvivorCount = stage1SurvivorCount
        self.usedParallelExecution = usedParallelExecution
    }
}

public struct FuzzySearchResult: Sendable, Equatable {
    public let matches: [FuzzySearchMatch]
    public let stats: FuzzySearchStats

    public init(matches: [FuzzySearchMatch], stats: FuzzySearchStats) {
        self.matches = matches
        self.stats = stats
    }
}

public struct FuzzyRanker: Sendable {
    public enum ConcurrencyPolicy: Sendable, Equatable {
        case adaptive(parallelThreshold: Int = 2_000, workerCount: Int = 4)
        case singleCore
        case parallel(workerCount: Int = 4)
    }

    private struct Survivor: Sendable {
        let entryIndex: Int32
        let firstMatchRel: Int32
    }

    private struct ScoredCandidate: Sendable {
        let entryIndex: Int
        let totalScore: Double
        let fuzzyScore: Int32
        let frecencyScore: Double
        let pathByteLength: Int
    }

    private final class WorkerOutputs: @unchecked Sendable {
        private let storage: UnsafeMutablePointer<[ScoredCandidate]>
        let count: Int

        init(count: Int) {
            self.count = count
            self.storage = .allocate(capacity: count)
            for i in 0..<count {
                self.storage.advanced(by: i).initialize(to: [])
            }
        }

        func set(_ candidates: [ScoredCandidate], at index: Int) {
            storage[index] = candidates
        }

        func collect() -> [[ScoredCandidate]] {
            var result: [[ScoredCandidate]] = []
            result.reserveCapacity(count)
            for i in 0..<count {
                result.append(storage[i])
            }
            return result
        }

        deinit {
            storage.deinitialize(count: count)
            storage.deallocate()
        }
    }

    private static let negInf: Int32 = -1_000_000_000
    private static let negInfHalf: Int32 = -500_000_000

    public let weights: FuzzyScoringWeights
    public let concurrencyPolicy: ConcurrencyPolicy
    private let positionBonusLUT: [Int32]
    private let firstCharBonusLUT: [Int32]
    private let consecDeltaLUT: [Int32]

    public init(
        weights: FuzzyScoringWeights = .default,
        concurrencyPolicy: ConcurrencyPolicy = .adaptive()
    ) {
        self.weights = weights
        self.concurrencyPolicy = concurrencyPolicy
        self.positionBonusLUT = Self.buildPositionBonusLUT(weights: weights, firstCharMultiplier: 1)
        self.firstCharBonusLUT = Self.buildPositionBonusLUT(weights: weights, firstCharMultiplier: 2)
        self.consecDeltaLUT = Self.buildConsecDeltaLUT(weights: weights)
    }

    public func search(
        query: String,
        in index: FuzzyIndex,
        frecency: FrecencyTracker = FrecencyTracker(),
        now: TimeInterval = 0,
        limit: Int = 50
    ) -> FuzzySearchResult {
        let totalCount = index.count
        if totalCount == 0 {
            return FuzzySearchResult(
                matches: [],
                stats: FuzzySearchStats(
                    totalCandidateCount: 0,
                    bitmaskRejectedCount: 0,
                    stage1SurvivorCount: 0,
                    usedParallelExecution: false
                )
            )
        }

        let queryRaw = Array(query.utf8)
        let queryLen = queryRaw.count
        let decayedFrecency = frecency.decayedScores(at: now)

        if queryLen == 0 {
            return emptyQuerySearch(
                in: index,
                decayedFrecency: decayedFrecency,
                limit: limit
            )
        }

        var queryLower = [UInt8](repeating: 0, count: queryLen)
        var queryHasUpper = false
        for i in 0..<queryLen {
            let b = queryRaw[i]
            if FuzzyIndex.isASCIIUpper(b) {
                queryHasUpper = true
            }
            queryLower[i] = FuzzyIndex.asciiLower(b)
        }
        let queryMask = FuzzyIndex.asciiMask(for: queryLower)

        let (survivors, bitmaskRejectedCount) = runStage1(
            in: index,
            queryLower: queryLower,
            queryMask: queryMask
        )

        if survivors.isEmpty || limit <= 0 {
            return FuzzySearchResult(
                matches: [],
                stats: FuzzySearchStats(
                    totalCandidateCount: totalCount,
                    bitmaskRejectedCount: bitmaskRejectedCount,
                    stage1SurvivorCount: survivors.count,
                    usedParallelExecution: false
                )
            )
        }

        let effectiveExactCaseBonus: Int32 = queryHasUpper ? weights.exactCaseBonus : 0
        let workerCount = resolveWorkerCount(survivorCount: survivors.count)
        let usedParallel = workerCount > 1

        let topCandidates: [ScoredCandidate]
        if usedParallel {
            topCandidates = runStage2Parallel(
                survivors: survivors,
                workerCount: workerCount,
                index: index,
                queryRaw: queryRaw,
                queryLower: queryLower,
                decayedFrecency: decayedFrecency,
                effectiveExactCaseBonus: effectiveExactCaseBonus,
                limit: limit
            )
        } else {
            topCandidates = runStage2Range(
                survivors: survivors,
                range: 0..<survivors.count,
                index: index,
                queryRaw: queryRaw,
                queryLower: queryLower,
                decayedFrecency: decayedFrecency,
                effectiveExactCaseBonus: effectiveExactCaseBonus,
                limit: limit
            )
        }

        let matches = materializeMatches(
            candidates: topCandidates,
            index: index,
            queryRaw: queryRaw,
            queryLower: queryLower,
            effectiveExactCaseBonus: effectiveExactCaseBonus
        )

        return FuzzySearchResult(
            matches: matches,
            stats: FuzzySearchStats(
                totalCandidateCount: totalCount,
                bitmaskRejectedCount: bitmaskRejectedCount,
                stage1SurvivorCount: survivors.count,
                usedParallelExecution: usedParallel
            )
        )
    }

    public func scorePath(
        _ path: String,
        query: String
    ) -> (score: Int32, highlightByteOffsets: [UTF8ByteOffset])? {
        let queryRaw = Array(query.utf8)
        let queryLen = queryRaw.count
        if queryLen == 0 {
            return (0, [])
        }

        let buffers = FuzzyIndex.buildSinglePathBuffers(for: path)
        let pathLen = buffers.lower.count
        guard pathLen >= queryLen else {
            return nil
        }

        var queryLower = [UInt8](repeating: 0, count: queryLen)
        var queryHasUpper = false
        for i in 0..<queryLen {
            let b = queryRaw[i]
            if FuzzyIndex.isASCIIUpper(b) {
                queryHasUpper = true
            }
            queryLower[i] = FuzzyIndex.asciiLower(b)
        }
        let effectiveExactCaseBonus: Int32 = queryHasUpper ? weights.exactCaseBonus : 0

        return buffers.raw.withUnsafeBufferPointer { rawBuf in
            buffers.lower.withUnsafeBufferPointer { lowerBuf in
                buffers.flags.withUnsafeBufferPointer { flagsBuf in
                    queryRaw.withUnsafeBufferPointer { qRawBuf in
                        queryLower.withUnsafeBufferPointer { qLowerBuf in
                            positionBonusLUT.withUnsafeBufferPointer { bonusBuf in
                                firstCharBonusLUT.withUnsafeBufferPointer { firstBonusBuf in
                                    consecDeltaLUT.withUnsafeBufferPointer { consecBuf in
                                        Self.scoreAndTraceSinglePath(
                                            rawPtr: rawBuf.baseAddress!,
                                            lowerPtr: lowerBuf.baseAddress!,
                                            flagsPtr: flagsBuf.baseAddress!,
                                            pathLen: pathLen,
                                            basenameOffset: buffers.basenameOffset,
                                            queryRawPtr: qRawBuf.baseAddress!,
                                            queryLowerPtr: qLowerBuf.baseAddress!,
                                            queryLen: queryLen,
                                            bonusPtr: bonusBuf.baseAddress!,
                                            firstBonusPtr: firstBonusBuf.baseAddress!,
                                            consecDeltaPtr: consecBuf.baseAddress!,
                                            weights: weights,
                                            effectiveExactCaseBonus: effectiveExactCaseBonus
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func emptyQuerySearch(
        in index: FuzzyIndex,
        decayedFrecency: [String: Double],
        limit: Int
    ) -> FuzzySearchResult {
        let totalCount = index.count
        let stats = FuzzySearchStats(
            totalCandidateCount: totalCount,
            bitmaskRejectedCount: 0,
            stage1SurvivorCount: totalCount,
            usedParallelExecution: false
        )
        guard limit > 0 else {
            return FuzzySearchResult(matches: [], stats: stats)
        }

        let effectiveLimit = min(limit, totalCount)
        let paths = index.paths
        let hasFrecency = !decayedFrecency.isEmpty

        var heap: [ScoredCandidate] = []
        heap.reserveCapacity(effectiveLimit)

        for i in 0..<totalCount {
            let frecencyScore = hasFrecency ? (decayedFrecency[paths[i]] ?? 0.0) : 0.0
            let candidate = ScoredCandidate(
                entryIndex: i,
                totalScore: frecencyScore,
                fuzzyScore: 0,
                frecencyScore: frecencyScore,
                pathByteLength: Int(index.entries[i].byteLength)
            )
            Self.insertEmptyQueryTopK(
                candidate,
                into: &heap,
                limit: effectiveLimit,
                paths: paths
            )
        }

        heap.sort { lhs, rhs in
            Self.emptyQueryComesBefore(lhs, rhs, paths: paths)
        }

        var matches: [FuzzySearchMatch] = []
        matches.reserveCapacity(heap.count)
        for item in heap {
            matches.append(
                FuzzySearchMatch(
                    pathIndex: item.entryIndex,
                    path: paths[item.entryIndex],
                    score: item.totalScore,
                    fuzzyScore: 0,
                    frecencyScore: item.frecencyScore,
                    highlightByteOffsets: []
                )
            )
        }
        return FuzzySearchResult(matches: matches, stats: stats)
    }

    private func runStage1(
        in index: FuzzyIndex,
        queryLower: [UInt8],
        queryMask: UInt64
    ) -> ([Survivor], Int) {
        let entryCount = index.entries.count
        let queryLen = queryLower.count
        var survivors: [Survivor] = []
        survivors.reserveCapacity(min(entryCount, 1_024))
        var bitmaskRejected = 0

        index.asciiMasks.withUnsafeBufferPointer { masksBuf in
            index.entries.withUnsafeBufferPointer { entriesBuf in
                index.lowerBytes.withUnsafeBufferPointer { lowerBuf in
                    queryLower.withUnsafeBufferPointer { qBuf in
                        let masksPtr = masksBuf.baseAddress!
                        let entriesPtr = entriesBuf.baseAddress!
                        let qPtr = qBuf.baseAddress!
                        let q0 = qPtr[0]
                        guard let lowerBase = lowerBuf.baseAddress else {
                            for i in 0..<entryCount {
                                if (masksPtr[i] & queryMask) != queryMask {
                                    bitmaskRejected &+= 1
                                }
                            }
                            return
                        }

                        for i in 0..<entryCount {
                            if (masksPtr[i] & queryMask) != queryMask {
                                bitmaskRejected &+= 1
                                continue
                            }
                            let entry = entriesPtr[i]
                            let pathLen = Int(entry.byteLength)
                            if pathLen < queryLen {
                                continue
                            }
                            let pathPtr = lowerBase + Int(entry.byteStart)
                            let maxFirst = pathLen &- queryLen
                            var p = 0
                            while p <= maxFirst && pathPtr[p] != q0 {
                                p &+= 1
                            }
                            if p > maxFirst {
                                continue
                            }
                            let firstMatchRel = p
                            if queryLen == 1 {
                                survivors.append(
                                    Survivor(entryIndex: Int32(i), firstMatchRel: Int32(firstMatchRel))
                                )
                                continue
                            }
                            p &+= 1
                            var qi = 1
                            var qByte = qPtr[1]
                            while p < pathLen {
                                if pathPtr[p] == qByte {
                                    qi &+= 1
                                    if qi == queryLen {
                                        break
                                    }
                                    qByte = qPtr[qi]
                                }
                                p &+= 1
                            }
                            if qi == queryLen {
                                survivors.append(
                                    Survivor(entryIndex: Int32(i), firstMatchRel: Int32(firstMatchRel))
                                )
                            }
                        }
                    }
                }
            }
        }

        return (survivors, bitmaskRejected)
    }

    private func resolveWorkerCount(survivorCount: Int) -> Int {
        guard survivorCount > 0 else {
            return 1
        }
        switch concurrencyPolicy {
        case .singleCore:
            return 1
        case .parallel(let workerCount):
            return workerCount > 1 ? workerCount : 1
        case .adaptive(let threshold, let workerCount):
            if survivorCount >= threshold && workerCount > 1 {
                return workerCount
            }
            return 1
        }
    }

    private func runStage2Parallel(
        survivors: [Survivor],
        workerCount: Int,
        index: FuzzyIndex,
        queryRaw: [UInt8],
        queryLower: [UInt8],
        decayedFrecency: [String: Double],
        effectiveExactCaseBonus: Int32,
        limit: Int
    ) -> [ScoredCandidate] {
        let totalSurvivors = survivors.count
        let chunkSize = (totalSurvivors + workerCount - 1) / workerCount
        let outputs = WorkerOutputs(count: workerCount)
        let ranker = self

        DispatchQueue.concurrentPerform(iterations: workerCount) { workerIndex in
            let start = workerIndex * chunkSize
            guard start < totalSurvivors else {
                return
            }
            let end = min(start + chunkSize, totalSurvivors)
            let localTop = ranker.runStage2Range(
                survivors: survivors,
                range: start..<end,
                index: index,
                queryRaw: queryRaw,
                queryLower: queryLower,
                decayedFrecency: decayedFrecency,
                effectiveExactCaseBonus: effectiveExactCaseBonus,
                limit: limit
            )
            outputs.set(localTop, at: workerIndex)
        }

        let paths = index.paths
        var merged: [ScoredCandidate] = []
        merged.reserveCapacity(min(totalSurvivors, workerCount * limit))
        for workerList in outputs.collect() {
            for candidate in workerList {
                Self.insertScoredTopK(candidate, into: &merged, limit: limit, paths: paths)
            }
        }
        merged.sort { lhs, rhs in
            Self.scoredComesBefore(lhs, rhs, paths: paths)
        }
        return merged
    }

    private func runStage2Range(
        survivors: [Survivor],
        range: Range<Int>,
        index: FuzzyIndex,
        queryRaw: [UInt8],
        queryLower: [UInt8],
        decayedFrecency: [String: Double],
        effectiveExactCaseBonus: Int32,
        limit: Int
    ) -> [ScoredCandidate] {
        let queryLen = queryLower.count
        let maxPathLen = max(1, index.maxPathByteLength)
        let paths = index.paths
        let hasFrecency = !decayedFrecency.isEmpty
        let localWeights = weights

        var prevM = [Int32](repeating: Self.negInf, count: maxPathLen)
        var currM = [Int32](repeating: Self.negInf, count: maxPathLen)
        var firstAllowed = [Int32](repeating: 0, count: queryLen)
        var lastAllowed = [Int32](repeating: 0, count: queryLen)

        var heap: [ScoredCandidate] = []
        heap.reserveCapacity(min(limit, range.count))

        index.entries.withUnsafeBufferPointer { entriesBuf in
            index.rawBytes.withUnsafeBufferPointer { rawBuf in
                index.lowerBytes.withUnsafeBufferPointer { lowerBuf in
                    index.positionFlags.withUnsafeBufferPointer { flagsBuf in
                        queryRaw.withUnsafeBufferPointer { qRawBuf in
                            queryLower.withUnsafeBufferPointer { qLowerBuf in
                                positionBonusLUT.withUnsafeBufferPointer { bonusBuf in
                                    firstCharBonusLUT.withUnsafeBufferPointer { firstBonusBuf in
                                        consecDeltaLUT.withUnsafeBufferPointer { consecBuf in
                                            survivors.withUnsafeBufferPointer { survBuf in
                                                prevM.withUnsafeMutableBufferPointer { prevBuf in
                                                    currM.withUnsafeMutableBufferPointer { currBuf in
                                                        firstAllowed.withUnsafeMutableBufferPointer { firstBuf in
                                                            lastAllowed.withUnsafeMutableBufferPointer { lastBuf in
                                                                let entriesPtr = entriesBuf.baseAddress!
                                                                let rawBase = rawBuf.baseAddress!
                                                                let lowerBase = lowerBuf.baseAddress!
                                                                let flagsBase = flagsBuf.baseAddress!
                                                                let qRawPtr = qRawBuf.baseAddress!
                                                                let qLowerPtr = qLowerBuf.baseAddress!
                                                                let bonusPtr = bonusBuf.baseAddress!
                                                                let firstBonusPtr = firstBonusBuf.baseAddress!
                                                                let consecDeltaPtr = consecBuf.baseAddress!
                                                                let survPtr = survBuf.baseAddress!
                                                                let prevPtr = prevBuf.baseAddress!
                                                                let currPtr = currBuf.baseAddress!
                                                                let firstPtr = firstBuf.baseAddress!
                                                                let lastPtr = lastBuf.baseAddress!

                                                                for sIdx in range {
                                                                    let surv = survPtr[sIdx]
                                                                    let entryIdx = Int(surv.entryIndex)
                                                                    let entry = entriesPtr[entryIdx]
                                                                    let start = Int(entry.byteStart)
                                                                    let pathLen = Int(entry.byteLength)
                                                                    let basenameOffset = Int(entry.basenameRelativeOffset)

                                                                    let fuzzyScore = Self.scoreSinglePathFast(
                                                                        rawPtr: rawBase + start,
                                                                        lowerPtr: lowerBase + start,
                                                                        flagsPtr: flagsBase + start,
                                                                        pathLen: pathLen,
                                                                        basenameOffset: basenameOffset,
                                                                        firstMatchRel: Int(surv.firstMatchRel),
                                                                        queryRawPtr: qRawPtr,
                                                                        queryLowerPtr: qLowerPtr,
                                                                        queryLen: queryLen,
                                                                        bonusPtr: bonusPtr,
                                                                        firstBonusPtr: firstBonusPtr,
                                                                        consecDeltaPtr: consecDeltaPtr,
                                                                        weights: localWeights,
                                                                        effectiveExactCaseBonus: effectiveExactCaseBonus,
                                                                        prevM: prevPtr,
                                                                        currM: currPtr,
                                                                        firstAllowed: firstPtr,
                                                                        lastAllowed: lastPtr
                                                                    )

                                                                    let frecencyScore = hasFrecency
                                                                        ? (decayedFrecency[paths[entryIdx]] ?? 0.0)
                                                                        : 0.0
                                                                    let bonus = Self.frecencyBonus(
                                                                        for: frecencyScore,
                                                                        weights: localWeights
                                                                    )
                                                                    let totalScore = Double(fuzzyScore) + bonus

                                                                    let candidate = ScoredCandidate(
                                                                        entryIndex: entryIdx,
                                                                        totalScore: totalScore,
                                                                        fuzzyScore: fuzzyScore,
                                                                        frecencyScore: frecencyScore,
                                                                        pathByteLength: pathLen
                                                                    )
                                                                    Self.insertScoredTopK(
                                                                        candidate,
                                                                        into: &heap,
                                                                        limit: limit,
                                                                        paths: paths
                                                                    )
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        heap.sort { lhs, rhs in
            Self.scoredComesBefore(lhs, rhs, paths: paths)
        }
        return heap
    }

    private func materializeMatches(
        candidates: [ScoredCandidate],
        index: FuzzyIndex,
        queryRaw: [UInt8],
        queryLower: [UInt8],
        effectiveExactCaseBonus: Int32
    ) -> [FuzzySearchMatch] {
        guard !candidates.isEmpty else {
            return []
        }
        let queryLen = queryLower.count
        var matches: [FuzzySearchMatch] = []
        matches.reserveCapacity(candidates.count)

        index.entries.withUnsafeBufferPointer { entriesBuf in
            index.rawBytes.withUnsafeBufferPointer { rawBuf in
                index.lowerBytes.withUnsafeBufferPointer { lowerBuf in
                    index.positionFlags.withUnsafeBufferPointer { flagsBuf in
                        queryRaw.withUnsafeBufferPointer { qRawBuf in
                            queryLower.withUnsafeBufferPointer { qLowerBuf in
                                positionBonusLUT.withUnsafeBufferPointer { bonusBuf in
                                    firstCharBonusLUT.withUnsafeBufferPointer { firstBonusBuf in
                                        consecDeltaLUT.withUnsafeBufferPointer { consecBuf in
                                            let entriesPtr = entriesBuf.baseAddress!
                                            let rawBase = rawBuf.baseAddress!
                                            let lowerBase = lowerBuf.baseAddress!
                                            let flagsBase = flagsBuf.baseAddress!
                                            let qRawPtr = qRawBuf.baseAddress!
                                            let qLowerPtr = qLowerBuf.baseAddress!
                                            let bonusPtr = bonusBuf.baseAddress!
                                            let firstBonusPtr = firstBonusBuf.baseAddress!
                                            let consecDeltaPtr = consecBuf.baseAddress!

                                            for candidate in candidates {
                                                let entry = entriesPtr[candidate.entryIndex]
                                                let start = Int(entry.byteStart)
                                                let pathLen = Int(entry.byteLength)
                                                let basenameOffset = Int(entry.basenameRelativeOffset)

                                                let traced = Self.scoreAndTraceSinglePath(
                                                    rawPtr: rawBase + start,
                                                    lowerPtr: lowerBase + start,
                                                    flagsPtr: flagsBase + start,
                                                    pathLen: pathLen,
                                                    basenameOffset: basenameOffset,
                                                    queryRawPtr: qRawPtr,
                                                    queryLowerPtr: qLowerPtr,
                                                    queryLen: queryLen,
                                                    bonusPtr: bonusPtr,
                                                    firstBonusPtr: firstBonusPtr,
                                                    consecDeltaPtr: consecDeltaPtr,
                                                    weights: weights,
                                                    effectiveExactCaseBonus: effectiveExactCaseBonus
                                                )
                                                let highlights = traced?.highlightByteOffsets ?? []
                                                matches.append(
                                                    FuzzySearchMatch(
                                                        pathIndex: candidate.entryIndex,
                                                        path: index.paths[candidate.entryIndex],
                                                        score: candidate.totalScore,
                                                        fuzzyScore: candidate.fuzzyScore,
                                                        frecencyScore: candidate.frecencyScore,
                                                        highlightByteOffsets: highlights
                                                    )
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        return matches
    }

    @inline(__always)
    private static func scoreSinglePathFast(
        rawPtr: UnsafePointer<UInt8>,
        lowerPtr: UnsafePointer<UInt8>,
        flagsPtr: UnsafePointer<UInt8>,
        pathLen: Int,
        basenameOffset: Int,
        firstMatchRel: Int,
        queryRawPtr: UnsafePointer<UInt8>,
        queryLowerPtr: UnsafePointer<UInt8>,
        queryLen: Int,
        bonusPtr: UnsafePointer<Int32>,
        firstBonusPtr: UnsafePointer<Int32>,
        consecDeltaPtr: UnsafePointer<Int32>,
        weights: FuzzyScoringWeights,
        effectiveExactCaseBonus: Int32,
        prevM: UnsafeMutablePointer<Int32>,
        currM: UnsafeMutablePointer<Int32>,
        firstAllowed: UnsafeMutablePointer<Int32>,
        lastAllowed: UnsafeMutablePointer<Int32>
    ) -> Int32 {
        let matchBase = weights.matchBase
        let gapOpen = weights.gapOpenPenalty
        let gapExtend = weights.gapExtendPenalty

        if queryLen == 1 {
            let qByte = queryLowerPtr[0]
            let qRawByte = queryRawPtr[0]
            var best = negInf
            var p = firstMatchRel
            while p < pathLen {
                if lowerPtr[p] == qByte {
                    let caseBonus: Int32 = rawPtr[p] == qRawByte ? effectiveExactCaseBonus : 0
                    let score = matchBase &+ firstBonusPtr[Int(flagsPtr[p])] &+ caseBonus
                    if score > best {
                        best = score
                    }
                }
                p &+= 1
            }
            return applyEndAdjustments(
                bestDP: best,
                lowerPtr: lowerPtr,
                pathLen: pathLen,
                basenameOffset: basenameOffset,
                queryLowerPtr: queryLowerPtr,
                queryLen: 1,
                weights: weights
            )
        }

        firstAllowed[0] = Int32(firstMatchRel)
        var scanP = firstMatchRel &+ 1
        for q in 1..<queryLen {
            let qb = queryLowerPtr[q]
            while lowerPtr[scanP] != qb {
                scanP &+= 1
            }
            firstAllowed[q] = Int32(scanP)
            scanP &+= 1
        }

        scanP = pathLen &- 1
        for q in stride(from: queryLen &- 1, through: 0, by: -1) {
            let qb = queryLowerPtr[q]
            while lowerPtr[scanP] != qb {
                scanP &-= 1
            }
            lastAllowed[q] = Int32(scanP)
            scanP &-= 1
        }

        var prevPtr = prevM
        var currPtr = currM

        let q0 = queryLowerPtr[0]
        let q0Raw = queryRawPtr[0]
        var prevFirst = Int(firstAllowed[0])
        var prevLast = Int(lastAllowed[0])
        for p in prevFirst...prevLast {
            if lowerPtr[p] == q0 {
                let caseBonus: Int32 = rawPtr[p] == q0Raw ? effectiveExactCaseBonus : 0
                prevPtr[p] = matchBase &+ firstBonusPtr[Int(flagsPtr[p])] &+ caseBonus
            } else {
                prevPtr[p] = negInf
            }
        }

        for q in 1..<queryLen {
            let qByte = queryLowerPtr[q]
            let qRawByte = queryRawPtr[q]
            let currFirst = Int(firstAllowed[q])
            let currLast = Int(lastAllowed[q])

            var g = negInf
            var k = prevFirst &+ 1
            while k < currFirst {
                let pm = (k &- 1 <= prevLast) ? prevPtr[k &- 1] : negInf
                let openGap = pm > negInfHalf ? pm &- gapOpen : negInf
                let extGap = g > negInfHalf ? g &- gapExtend : negInf
                g = openGap >= extGap ? openGap : extGap
                k &+= 1
            }

            for p in currFirst...currLast {
                let pm = (p &- 1 <= prevLast) ? prevPtr[p &- 1] : negInf
                if lowerPtr[p] == qByte {
                    let flagIdx = Int(flagsPtr[p])
                    let consec = pm > negInfHalf ? pm &+ consecDeltaPtr[flagIdx] : negInf
                    let bestPrev = consec >= g ? consec : g
                    if bestPrev > negInfHalf {
                        let caseBonus: Int32 = rawPtr[p] == qRawByte ? effectiveExactCaseBonus : 0
                        currPtr[p] = bestPrev &+ matchBase &+ bonusPtr[flagIdx] &+ caseBonus
                    } else {
                        currPtr[p] = negInf
                    }
                } else {
                    currPtr[p] = negInf
                }
                let openGap = pm > negInfHalf ? pm &- gapOpen : negInf
                let extGap = g > negInfHalf ? g &- gapExtend : negInf
                g = openGap >= extGap ? openGap : extGap
            }

            let temp = prevPtr
            prevPtr = currPtr
            currPtr = temp
            prevFirst = currFirst
            prevLast = currLast
        }

        var bestDP = negInf
        for p in prevFirst...prevLast {
            let val = prevPtr[p]
            if val > bestDP {
                bestDP = val
            }
        }

        return applyEndAdjustments(
            bestDP: bestDP,
            lowerPtr: lowerPtr,
            pathLen: pathLen,
            basenameOffset: basenameOffset,
            queryLowerPtr: queryLowerPtr,
            queryLen: queryLen,
            weights: weights
        )
    }

    private static func scoreAndTraceSinglePath(
        rawPtr: UnsafePointer<UInt8>,
        lowerPtr: UnsafePointer<UInt8>,
        flagsPtr: UnsafePointer<UInt8>,
        pathLen: Int,
        basenameOffset: Int,
        queryRawPtr: UnsafePointer<UInt8>,
        queryLowerPtr: UnsafePointer<UInt8>,
        queryLen: Int,
        bonusPtr: UnsafePointer<Int32>,
        firstBonusPtr: UnsafePointer<Int32>,
        consecDeltaPtr: UnsafePointer<Int32>,
        weights: FuzzyScoringWeights,
        effectiveExactCaseBonus: Int32
    ) -> (score: Int32, highlightByteOffsets: [UTF8ByteOffset])? {
        guard queryLen > 0, pathLen >= queryLen else {
            return nil
        }

        var firstAllowed = [Int](repeating: 0, count: queryLen)
        var scanP = 0
        for q in 0..<queryLen {
            let qb = queryLowerPtr[q]
            while scanP < pathLen && lowerPtr[scanP] != qb {
                scanP &+= 1
            }
            if scanP >= pathLen {
                return nil
            }
            firstAllowed[q] = scanP
            scanP &+= 1
        }

        var lastAllowed = [Int](repeating: 0, count: queryLen)
        scanP = pathLen &- 1
        for q in stride(from: queryLen &- 1, through: 0, by: -1) {
            let qb = queryLowerPtr[q]
            while scanP >= 0 && lowerPtr[scanP] != qb {
                scanP &-= 1
            }
            if scanP < 0 {
                return nil
            }
            lastAllowed[q] = scanP
            scanP &-= 1
        }

        let matchBase = weights.matchBase
        let gapOpen = weights.gapOpenPenalty
        let gapExtend = weights.gapExtendPenalty

        if queryLen == 1 {
            let qByte = queryLowerPtr[0]
            let qRawByte = queryRawPtr[0]
            var best = negInf
            var bestPos = firstAllowed[0]
            for p in firstAllowed[0]...lastAllowed[0] {
                if lowerPtr[p] == qByte {
                    let caseBonus: Int32 = rawPtr[p] == qRawByte ? effectiveExactCaseBonus : 0
                    let score = matchBase &+ firstBonusPtr[Int(flagsPtr[p])] &+ caseBonus
                    if score > best {
                        best = score
                        bestPos = p
                    }
                }
            }
            let finalScore = applyEndAdjustments(
                bestDP: best,
                lowerPtr: lowerPtr,
                pathLen: pathLen,
                basenameOffset: basenameOffset,
                queryLowerPtr: queryLowerPtr,
                queryLen: 1,
                weights: weights
            )
            return (finalScore, [UTF8ByteOffset(UInt32(bestPos))])
        }

        var prevM = [Int32](repeating: negInf, count: pathLen)
        var currM = [Int32](repeating: negInf, count: pathLen)
        var prevMatchCol = [Int32](repeating: -1, count: queryLen * pathLen)

        let q0 = queryLowerPtr[0]
        let q0Raw = queryRawPtr[0]
        var prevFirst = firstAllowed[0]
        var prevLast = lastAllowed[0]
        for p in prevFirst...prevLast {
            if lowerPtr[p] == q0 {
                let caseBonus: Int32 = rawPtr[p] == q0Raw ? effectiveExactCaseBonus : 0
                prevM[p] = matchBase &+ firstBonusPtr[Int(flagsPtr[p])] &+ caseBonus
            } else {
                prevM[p] = negInf
            }
        }

        for q in 1..<queryLen {
            let qByte = queryLowerPtr[q]
            let qRawByte = queryRawPtr[q]
            let currFirst = firstAllowed[q]
            let currLast = lastAllowed[q]
            let rowBase = q * pathLen

            var g = negInf
            var gSrc: Int32 = -1
            var k = prevFirst &+ 1
            while k < currFirst {
                let pm = (k &- 1 <= prevLast) ? prevM[k &- 1] : negInf
                let openGap = pm > negInfHalf ? pm &- gapOpen : negInf
                let extGap = g > negInfHalf ? g &- gapExtend : negInf
                if openGap >= extGap {
                    g = openGap
                    gSrc = Int32(k &- 1)
                } else {
                    g = extGap
                }
                k &+= 1
            }

            for p in currFirst...currLast {
                let pm = (p &- 1 <= prevLast) ? prevM[p &- 1] : negInf
                if lowerPtr[p] == qByte {
                    let flagIdx = Int(flagsPtr[p])
                    let consec = pm > negInfHalf ? pm &+ consecDeltaPtr[flagIdx] : negInf
                    if consec >= g {
                        if consec > negInfHalf {
                            let caseBonus: Int32 = rawPtr[p] == qRawByte ? effectiveExactCaseBonus : 0
                            currM[p] = consec &+ matchBase &+ bonusPtr[flagIdx] &+ caseBonus
                            prevMatchCol[rowBase &+ p] = Int32(p &- 1)
                        } else {
                            currM[p] = negInf
                        }
                    } else {
                        if g > negInfHalf {
                            let caseBonus: Int32 = rawPtr[p] == qRawByte ? effectiveExactCaseBonus : 0
                            currM[p] = g &+ matchBase &+ bonusPtr[flagIdx] &+ caseBonus
                            prevMatchCol[rowBase &+ p] = gSrc
                        } else {
                            currM[p] = negInf
                        }
                    }
                } else {
                    currM[p] = negInf
                }

                let openGap = pm > negInfHalf ? pm &- gapOpen : negInf
                let extGap = g > negInfHalf ? g &- gapExtend : negInf
                if openGap >= extGap {
                    g = openGap
                    gSrc = Int32(p &- 1)
                } else {
                    g = extGap
                }
            }

            swap(&prevM, &currM)
            prevFirst = currFirst
            prevLast = currLast
        }

        var bestDP = negInf
        var bestPos = prevFirst
        for p in prevFirst...prevLast {
            let val = prevM[p]
            if val > bestDP {
                bestDP = val
                bestPos = p
            }
        }

        var offsets = [UTF8ByteOffset](repeating: .zero, count: queryLen)
        var currentPos = bestPos
        for q in stride(from: queryLen &- 1, through: 0, by: -1) {
            offsets[q] = UTF8ByteOffset(UInt32(currentPos))
            if q > 0 {
                currentPos = Int(prevMatchCol[q * pathLen &+ currentPos])
            }
        }

        let finalScore = applyEndAdjustments(
            bestDP: bestDP,
            lowerPtr: lowerPtr,
            pathLen: pathLen,
            basenameOffset: basenameOffset,
            queryLowerPtr: queryLowerPtr,
            queryLen: queryLen,
            weights: weights
        )
        return (finalScore, offsets)
    }

    @inline(__always)
    private static func applyEndAdjustments(
        bestDP: Int32,
        lowerPtr: UnsafePointer<UInt8>,
        pathLen: Int,
        basenameOffset: Int,
        queryLowerPtr: UnsafePointer<UInt8>,
        queryLen: Int,
        weights: FuzzyScoringWeights
    ) -> Int32 {
        var total = bestDP
        let basenameLen = pathLen &- basenameOffset
        if queryLen == basenameLen {
            var isExact = true
            var i = 0
            while i < queryLen {
                if lowerPtr[basenameOffset &+ i] != queryLowerPtr[i] {
                    isExact = false
                    break
                }
                i &+= 1
            }
            if isExact {
                total &+= weights.exactBasenameBonus
            }
        }
        let unmatchedPathBytes = max(0, pathLen &- queryLen)
        total &-= Int32((unmatchedPathBytes &* Int(weights.unmatchedPathLengthPenalty)) >> 2)
        let unmatchedBasenameBytes = max(0, basenameLen &- min(basenameLen, queryLen))
        total &-= Int32((unmatchedBasenameBytes &* Int(weights.unmatchedBasenameLengthPenalty)) >> 2)
        return total
    }

    @inline(__always)
    private static func frecencyBonus(
        for frecencyScore: Double,
        weights: FuzzyScoringWeights
    ) -> Double {
        guard frecencyScore > 0.0, weights.frecencyWeight > 0.0, weights.frecencyMaxBonus > 0.0 else {
            return 0.0
        }
        let raw = weights.frecencyWeight * Foundation.log2(1.0 + frecencyScore)
        return raw < weights.frecencyMaxBonus ? raw : weights.frecencyMaxBonus
    }

    private static func buildPositionBonusLUT(
        weights: FuzzyScoringWeights,
        firstCharMultiplier: Int32
    ) -> [Int32] {
        var table = [Int32](repeating: 0, count: 16)
        for flags in 0..<16 {
            let boundaryKind = UInt8(flags) & FuzzyIndex.boundaryKindMask
            let isBasename = (UInt8(flags) & FuzzyIndex.basenameFlagBit) != 0
            let boundaryBonus = boundaryBonusForKind(boundaryKind, weights: weights)
            let basenameStartExtra: Int32 = (isBasename && boundaryKind == FuzzyIndex.boundaryPathSeparator)
                ? weights.basenameBonus
                : 0
            table[flags] = (boundaryBonus &* firstCharMultiplier) &+ (isBasename ? weights.basenameBonus : 0) &+ basenameStartExtra
        }
        return table
    }

    private static func buildConsecDeltaLUT(weights: FuzzyScoringWeights) -> [Int32] {
        var table = [Int32](repeating: 0, count: 16)
        for flags in 0..<16 {
            let boundaryKind = UInt8(flags) & FuzzyIndex.boundaryKindMask
            let boundaryBonus = boundaryBonusForKind(boundaryKind, weights: weights)
            let delta = weights.consecutiveBonus &- boundaryBonus
            table[flags] = delta > 0 ? delta : 0
        }
        return table
    }

    private static func boundaryBonusForKind(
        _ boundaryKind: UInt8,
        weights: FuzzyScoringWeights
    ) -> Int32 {
        switch boundaryKind {
        case FuzzyIndex.boundaryPathSeparator:
            return weights.pathSeparatorBonus
        case FuzzyIndex.boundaryWordSeparator:
            return weights.wordSeparatorBonus
        case FuzzyIndex.boundaryCamelCase:
            return weights.camelCaseBonus
        case FuzzyIndex.boundaryAlphanumeric:
            return weights.alphanumericBoundaryBonus
        case FuzzyIndex.boundaryDotSeparator:
            return weights.wordSeparatorBonus >> 1
        default:
            return 0
        }
    }

    @inline(__always)
    private static func scoredComesBefore(
        _ lhs: ScoredCandidate,
        _ rhs: ScoredCandidate,
        paths: [String]
    ) -> Bool {
        if lhs.totalScore != rhs.totalScore {
            return lhs.totalScore > rhs.totalScore
        }
        if lhs.fuzzyScore != rhs.fuzzyScore {
            return lhs.fuzzyScore > rhs.fuzzyScore
        }
        if lhs.pathByteLength != rhs.pathByteLength {
            return lhs.pathByteLength < rhs.pathByteLength
        }
        let lhsPath = paths[lhs.entryIndex]
        let rhsPath = paths[rhs.entryIndex]
        if lhsPath != rhsPath {
            return lhsPath < rhsPath
        }
        return lhs.entryIndex < rhs.entryIndex
    }

    @inline(__always)
    private static func emptyQueryComesBefore(
        _ lhs: ScoredCandidate,
        _ rhs: ScoredCandidate,
        paths: [String]
    ) -> Bool {
        if lhs.totalScore != rhs.totalScore {
            return lhs.totalScore > rhs.totalScore
        }
        let lhsPath = paths[lhs.entryIndex]
        let rhsPath = paths[rhs.entryIndex]
        if lhsPath != rhsPath {
            return lhsPath < rhsPath
        }
        return lhs.entryIndex < rhs.entryIndex
    }

    @inline(__always)
    private static func insertScoredTopK(
        _ candidate: ScoredCandidate,
        into heap: inout [ScoredCandidate],
        limit: Int,
        paths: [String]
    ) {
        if heap.count < limit {
            heap.append(candidate)
            siftUp(&heap, from: heap.count - 1) { a, b in
                scoredComesBefore(b, a, paths: paths)
            }
            return
        }
        if candidate.totalScore < heap[0].totalScore {
            return
        }
        if scoredComesBefore(candidate, heap[0], paths: paths) {
            heap[0] = candidate
            siftDown(&heap, from: 0) { a, b in
                scoredComesBefore(b, a, paths: paths)
            }
        }
    }

    @inline(__always)
    private static func insertEmptyQueryTopK(
        _ candidate: ScoredCandidate,
        into heap: inout [ScoredCandidate],
        limit: Int,
        paths: [String]
    ) {
        if heap.count < limit {
            heap.append(candidate)
            siftUp(&heap, from: heap.count - 1) { a, b in
                emptyQueryComesBefore(b, a, paths: paths)
            }
            return
        }
        if candidate.totalScore < heap[0].totalScore {
            return
        }
        if emptyQueryComesBefore(candidate, heap[0], paths: paths) {
            heap[0] = candidate
            siftDown(&heap, from: 0) { a, b in
                emptyQueryComesBefore(b, a, paths: paths)
            }
        }
    }

    @inline(__always)
    private static func siftUp(
        _ heap: inout [ScoredCandidate],
        from startIndex: Int,
        isHigherPriorityInHeap: (ScoredCandidate, ScoredCandidate) -> Bool
    ) {
        var child = startIndex
        while child > 0 {
            let parent = (child - 1) >> 1
            if isHigherPriorityInHeap(heap[child], heap[parent]) {
                heap.swapAt(child, parent)
                child = parent
            } else {
                break
            }
        }
    }

    @inline(__always)
    private static func siftDown(
        _ heap: inout [ScoredCandidate],
        from startIndex: Int,
        isHigherPriorityInHeap: (ScoredCandidate, ScoredCandidate) -> Bool
    ) {
        let count = heap.count
        var parent = startIndex
        while true {
            let left = (parent << 1) + 1
            if left >= count {
                break
            }
            let right = left + 1
            var target = left
            if right < count && isHigherPriorityInHeap(heap[right], heap[left]) {
                target = right
            }
            if isHigherPriorityInHeap(heap[target], heap[parent]) {
                heap.swapAt(parent, target)
                parent = target
            } else {
                break
            }
        }
    }
}
