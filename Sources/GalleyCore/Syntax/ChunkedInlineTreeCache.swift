import CTreeSitter
import CTreeSitterMarkdownInline

/// Describes a block-tree `inline` node and its 0-based relative included ranges
/// (excluding child nodes such as `block_continuation`).
public struct InlineNodeDescriptor: Sendable, Equatable, Hashable {
    public let byteRange: UTF8ByteRange
    public let startPoint: SyntaxPoint
    public let endPoint: SyntaxPoint
    public let relativeIncludedRanges: [SyntaxRange]

    public init(
        byteRange: UTF8ByteRange,
        startPoint: SyntaxPoint,
        endPoint: SyntaxPoint,
        relativeIncludedRanges: [SyntaxRange] = []
    ) {
        self.byteRange = byteRange
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.relativeIncludedRanges = relativeIncludedRanges
    }

    public var includedRanges: [TSRange] {
        relativeIncludedRanges.map(\.tsRange)
    }

    public static func from(blockInlineNode node: TSNode) -> InlineNodeDescriptor {
        let nodeStartByte = ts_node_start_byte(node)
        let nodeEndByte = ts_node_end_byte(node)
        let nodeStartPoint = ts_node_start_point(node)
        let nodeEndPoint = ts_node_end_point(node)

        let byteRange = UTF8ByteRange(
            lowerBound: UTF8ByteOffset(nodeStartByte),
            upperBound: UTF8ByteOffset(nodeEndByte)
        ) ?? UTF8ByteRange(emptyAt: UTF8ByteOffset(nodeStartByte))
        let startPoint = SyntaxPoint(nodeStartPoint)
        let endPoint = SyntaxPoint(nodeEndPoint)

        let namedChildCount = ts_node_named_child_count(node)
        guard namedChildCount > 0 else {
            return InlineNodeDescriptor(
                byteRange: byteRange,
                startPoint: startPoint,
                endPoint: endPoint,
                relativeIncludedRanges: []
            )
        }

        var ranges: [SyntaxRange] = []
        var sawExclusion = false
        var cursorByte = nodeStartByte
        var cursorPoint = nodeStartPoint

        for childIndex in 0..<namedChildCount {
            let child = ts_node_named_child(node, childIndex)
            guard SyntaxNode.isType(child, "block_continuation") else {
                continue
            }
            sawExclusion = true
            let childStartByte = ts_node_start_byte(child)
            let childEndByte = ts_node_end_byte(child)
            let childStartPoint = ts_node_start_point(child)
            let childEndPoint = ts_node_end_point(child)

            if childStartByte > cursorByte {
                let relStartByte = cursorByte - nodeStartByte
                let relEndByte = childStartByte - nodeStartByte
                let relRange = TSRange(
                    start_point: Self.pointSub(cursorPoint, origin: nodeStartPoint),
                    end_point: Self.pointSub(childStartPoint, origin: nodeStartPoint),
                    start_byte: relStartByte,
                    end_byte: relEndByte
                )
                if let syntaxRange = SyntaxRange(relRange) {
                    ranges.append(syntaxRange)
                }
            }

            if childEndByte > cursorByte {
                cursorByte = childEndByte
                cursorPoint = childEndPoint
            }
        }

        guard sawExclusion else {
            return InlineNodeDescriptor(
                byteRange: byteRange,
                startPoint: startPoint,
                endPoint: endPoint,
                relativeIncludedRanges: []
            )
        }

        if nodeEndByte > cursorByte {
            let relStartByte = cursorByte - nodeStartByte
            let relEndByte = nodeEndByte - nodeStartByte
            let relRange = TSRange(
                start_point: Self.pointSub(cursorPoint, origin: nodeStartPoint),
                end_point: Self.pointSub(nodeEndPoint, origin: nodeStartPoint),
                start_byte: relStartByte,
                end_byte: relEndByte
            )
            if let syntaxRange = SyntaxRange(relRange) {
                ranges.append(syntaxRange)
            }
        }

        if ranges.isEmpty {
            let emptyTS = TSRange(
                start_point: TSPoint(row: 0, column: 0),
                end_point: TSPoint(row: 0, column: 0),
                start_byte: 0,
                end_byte: 0
            )
            if let emptyRange = SyntaxRange(emptyTS) {
                ranges.append(emptyRange)
            }
        }

        return InlineNodeDescriptor(
            byteRange: byteRange,
            startPoint: startPoint,
            endPoint: endPoint,
            relativeIncludedRanges: ranges
        )
    }

    @inline(__always)
    private static func pointSub(_ point: TSPoint, origin: TSPoint) -> TSPoint {
        if point.row <= origin.row {
            let col = point.column >= origin.column ? (point.column - origin.column) : 0
            return TSPoint(row: 0, column: col)
        }
        return TSPoint(row: point.row - origin.row, column: point.column)
    }
}

public struct InlineCacheStats: Sendable, Equatable {
    public let hits: Int
    public let misses: Int
    public let cachedCount: Int

    public init(hits: Int, misses: Int, cachedCount: Int) {
        self.hits = hits
        self.misses = misses
        self.cachedCount = cachedCount
    }

    public var hitRate: Double {
        let total = hits + misses
        guard total > 0 else {
            return 0
        }
        return Double(hits) / Double(total)
    }
}

/// Per-inline-node 0-based `tree-sitter-markdown-inline` cache keyed by exact slice content
/// and relative included ranges, avoiding `ts_tree_edit` shifts on untouched blocks.
public final class ChunkedInlineTreeCache {
    private struct CacheKey: Hashable {
        let byteLength: Int
        let hash: RangeHash128
        let relativeIncludedRanges: [SyntaxRange]
    }

    private final class CacheEntry {
        let sourceBytes: [UInt8]
        let tree: ManagedTSTree
        var lastUsedEpoch: UInt64

        init(sourceBytes: [UInt8], tree: ManagedTSTree, lastUsedEpoch: UInt64) {
            self.sourceBytes = sourceBytes
            self.tree = tree
            self.lastUsedEpoch = lastUsedEpoch
        }
    }

    private let parser: ManagedTSParser
    private let highWaterMark: Int
    private let lowWaterMark: Int
    private var buckets: [CacheKey: [CacheEntry]] = [:]
    private var currentEpoch: UInt64 = 1

    public private(set) var hits: Int = 0
    public private(set) var misses: Int = 0
    public private(set) var cachedCount: Int = 0

    public init(maxEntries: Int = 4096) {
        guard let language = tree_sitter_markdown_inline() else {
            preconditionFailure("tree_sitter_markdown_inline returned nil")
        }
        self.parser = ManagedTSParser(language: language)
        self.highWaterMark = max(64, maxEntries)
        self.lowWaterMark = max(32, (self.highWaterMark * 3) / 4)
    }

    public var stats: InlineCacheStats {
        InlineCacheStats(hits: hits, misses: misses, cachedCount: cachedCount)
    }

    public func beginEpoch() {
        currentEpoch &+= 1
    }

    public func resetStats() {
        hits = 0
        misses = 0
    }

    public func clear() {
        buckets.removeAll(keepingCapacity: true)
        cachedCount = 0
        hits = 0
        misses = 0
        currentEpoch = 1
    }

    /// Returns a 0-based `ManagedTSTree` for `descriptor`, parsing and caching it on miss.
    public func tree(
        for descriptor: InlineNodeDescriptor,
        in buffer: UTF8GapBuffer
    ) -> ManagedTSTree? {
        guard let hash = buffer.hash128(in: descriptor.byteRange) else {
            return nil
        }
        let key = CacheKey(
            byteLength: descriptor.byteRange.length,
            hash: hash,
            relativeIncludedRanges: descriptor.relativeIncludedRanges
        )

        if let bucket = buckets[key] {
            for entry in bucket where buffer.equalsBytes(in: descriptor.byteRange, to: entry.sourceBytes) {
                entry.lastUsedEpoch = currentEpoch
                hits += 1
                return entry.tree
            }
        }

        guard let parsedTree = parser.parseSlice(
            buffer: buffer,
            range: descriptor.byteRange,
            includedRanges: descriptor.includedRanges
        ),
              let sourceBytes = buffer.bytes(in: descriptor.byteRange)
        else {
            return nil
        }

        let entry = CacheEntry(sourceBytes: sourceBytes, tree: parsedTree, lastUsedEpoch: currentEpoch)
        buckets[key, default: []].append(entry)
        misses += 1
        cachedCount += 1

        if cachedCount > highWaterMark {
            pruneToLowWaterMark()
        }

        return parsedTree
    }

    /// Runs `body` with the offset-shifted document-absolute root `TSNode` for `descriptor`.
    public func withRootNode<R>(
        for descriptor: InlineNodeDescriptor,
        in buffer: UTF8GapBuffer,
        _ body: (TSNode) throws -> R
    ) rethrows -> R? {
        guard let inlineTree = tree(for: descriptor, in: buffer) else {
            return nil
        }
        let root = inlineTree.rootNodeWithOffset(
            bytes: descriptor.byteRange.lowerBound,
            point: descriptor.startPoint
        )
        return try body(root)
    }

    private func pruneToLowWaterMark() {
        guard cachedCount > lowWaterMark else {
            return
        }

        var epochs: [UInt64] = []
        epochs.reserveCapacity(cachedCount)
        for bucket in buckets.values {
            for entry in bucket {
                epochs.append(entry.lastUsedEpoch)
            }
        }
        epochs.sort()
        let evictCount = cachedCount - lowWaterMark
        guard evictCount > 0, evictCount < epochs.count else {
            return
        }
        let cutoffEpoch = epochs[evictCount]

        var remainingToEvict = evictCount
        var keysToRemove: [CacheKey] = []

        for (key, var bucket) in buckets {
            if remainingToEvict <= 0 {
                break
            }
            var writeIdx = 0
            for readIdx in 0..<bucket.count {
                let entry = bucket[readIdx]
                if entry.lastUsedEpoch < cutoffEpoch && remainingToEvict > 0 {
                    cachedCount -= 1
                    remainingToEvict -= 1
                } else {
                    bucket[writeIdx] = entry
                    writeIdx += 1
                }
            }
            if writeIdx == 0 {
                keysToRemove.append(key)
            } else if writeIdx < bucket.count {
                bucket.removeLast(bucket.count - writeIdx)
                buckets[key] = bucket
            }
        }

        for key in keysToRemove {
            buckets.removeValue(forKey: key)
        }

        if remainingToEvict > 0 {
            var tieBreakRemovals: [CacheKey] = []
            for (key, var bucket) in buckets {
                if remainingToEvict <= 0 {
                    break
                }
                var writeIdx = 0
                for readIdx in 0..<bucket.count {
                    let entry = bucket[readIdx]
                    if entry.lastUsedEpoch == cutoffEpoch && remainingToEvict > 0 {
                        cachedCount -= 1
                        remainingToEvict -= 1
                    } else {
                        bucket[writeIdx] = entry
                        writeIdx += 1
                    }
                }
                if writeIdx == 0 {
                    tieBreakRemovals.append(key)
                } else if writeIdx < bucket.count {
                    bucket.removeLast(bucket.count - writeIdx)
                    buckets[key] = bucket
                }
            }
            for key in tieBreakRemovals {
                buckets.removeValue(forKey: key)
            }
        }
    }
}
