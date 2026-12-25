import CTreeSitter
import CTreeSitterMarkdown

public struct EngineEditResult: Sendable, Equatable {
    public let bridgeEdit: BridgeEditResult
    public let changedBlockRanges: [SyntaxRange]
    public let materializedInlineCount: Int

    public init(
        bridgeEdit: BridgeEditResult,
        changedBlockRanges: [SyntaxRange],
        materializedInlineCount: Int
    ) {
        self.bridgeEdit = bridgeEdit
        self.changedBlockRanges = changedBlockRanges
        self.materializedInlineCount = materializedInlineCount
    }
}

public struct EngineEditPhaseTimings: Sendable, Equatable {
    public let bufferAndBridgeMilliseconds: Double
    public let blockParseMilliseconds: Double
    public let inlineMaterializeMilliseconds: Double

    public init(
        bufferAndBridgeMilliseconds: Double,
        blockParseMilliseconds: Double,
        inlineMaterializeMilliseconds: Double
    ) {
        self.bufferAndBridgeMilliseconds = bufferAndBridgeMilliseconds
        self.blockParseMilliseconds = blockParseMilliseconds
        self.inlineMaterializeMilliseconds = inlineMaterializeMilliseconds
    }
}

public final class DualGrammarEngine {
    private static let defaultEagerInlineLimit = 64

    public private(set) var buffer: UTF8GapBuffer
    public private(set) var bridge: UTF8UTF16Bridge

    private let blockParser: ManagedTSParser
    private var blockTree: ManagedTSTree
    private let inlineCache: ChunkedInlineTreeCache
    private var isStabilized: Bool = false

    public init(utf8Bytes: [UInt8], stabilize: Bool = true, maxInlineCacheEntries: Int = 4096) {
        guard let blockLanguage = tree_sitter_markdown() else {
            preconditionFailure("tree_sitter_markdown returned nil")
        }
        self.buffer = UTF8GapBuffer(utf8Bytes: utf8Bytes)
        self.bridge = UTF8UTF16Bridge(utf8Bytes: utf8Bytes)
        self.blockParser = ManagedTSParser(language: blockLanguage)
        self.inlineCache = ChunkedInlineTreeCache(maxEntries: maxInlineCacheEntries)
        guard let initialTree = blockParser.parse(buffer: buffer, oldTree: nil) else {
            preconditionFailure("Initial block parse failed")
        }
        self.blockTree = initialTree
        if stabilize {
            stabilizeBlockTree()
        }
    }

    public convenience init(_ text: String, stabilize: Bool = true, maxInlineCacheEntries: Int = 4096) {
        self.init(utf8Bytes: Array(text.utf8), stabilize: stabilize, maxInlineCacheEntries: maxInlineCacheEntries)
    }

    /// Performs cold block parse and zero-edit stabilization off the caller's actor.
    public nonisolated static func openAndStabilize(
        utf8Bytes: [UInt8],
        maxInlineCacheEntries: Int = 4096
    ) async -> sending DualGrammarEngine {
        await Task.yield()
        return DualGrammarEngine(
            utf8Bytes: utf8Bytes,
            stabilize: true,
            maxInlineCacheEntries: maxInlineCacheEntries
        )
    }

    /// Performs cold block parse and zero-edit stabilization off the caller's actor.
    public nonisolated static func openAndStabilize(
        _ text: String,
        maxInlineCacheEntries: Int = 4096
    ) async -> sending DualGrammarEngine {
        await openAndStabilize(
            utf8Bytes: Array(text.utf8),
            maxInlineCacheEntries: maxInlineCacheEntries
        )
    }

    /// Runs a zero-edit incremental pass on `blockTree` after cold parse so fragile `_section2`
    /// subtrees stabilize before interactive typing.
    public func stabilizeBlockTree() {
        let zeroEdit = TSInputEdit(
            start_byte: 0,
            old_end_byte: 0,
            new_end_byte: 0,
            start_point: TSPoint(row: 0, column: 0),
            old_end_point: TSPoint(row: 0, column: 0),
            new_end_point: TSPoint(row: 0, column: 0)
        )
        blockTree.edit(zeroEdit)
        if let stabilized = blockParser.parse(buffer: buffer, oldTree: blockTree) {
            blockTree = stabilized
            isStabilized = true
        }
    }

    public var hasStabilizedBlockTree: Bool {
        isStabilized
    }

    public var inlineCacheStats: InlineCacheStats {
        inlineCache.stats
    }

    public func resetInlineCacheStats() {
        inlineCache.resetStats()
    }

    /// Byte range of leading YAML (`minus_metadata`) or TOML (`plus_metadata`) frontmatter, if any.
    ///
    /// Upstream `tree-sitter-markdown` enables `EXTENSION_MINUS_METADATA` (`Sources/CTreeSitterMarkdown/src/scanner.c`),
    /// which treats a leading `---\n...\n---\n` block as YAML frontmatter instead of a thematic break
    /// and Setext heading (CommonMark 0.31.2 Example 96).
    public var frontmatterRange: UTF8ByteRange? {
        let root = blockTree.rootNode()
        guard ts_node_named_child_count(root) > 0 else {
            return nil
        }
        let first = ts_node_named_child(root, 0)
        if SyntaxNode.isType(first, "minus_metadata") || SyntaxNode.isType(first, "plus_metadata") {
            return SyntaxNode.byteRange(of: first)
        }
        return nil
    }

    @discardableResult
    public func applyEdit(
        utf8Range: UTF8ByteRange,
        replacementUTF8: [UInt8],
        viewport: UTF8ByteRange? = nil
    ) -> EngineEditResult? {
        applyEditMeasured(utf8Range: utf8Range, replacementUTF8: replacementUTF8, viewport: viewport)?.result
    }

    @discardableResult
    public func applyEdit(
        utf16Range: UTF16Range,
        replacement: String,
        viewport: UTF8ByteRange? = nil
    ) -> EngineEditResult? {
        guard let byteRange = bridge.utf8Range(for: utf16Range, in: buffer) else {
            return nil
        }
        return applyEdit(utf8Range: byteRange, replacementUTF8: Array(replacement.utf8), viewport: viewport)
    }

    public func applyEditMeasured(
        utf8Range: UTF8ByteRange,
        replacementUTF8: [UInt8],
        viewport: UTF8ByteRange? = nil
    ) -> (result: EngineEditResult, timings: EngineEditPhaseTimings)? {
        guard utf8Range.upperBound.rawValue <= buffer.byteCount else {
            return nil
        }

        let t0 = ContinuousClock.now
        guard buffer.replaceBytes(in: utf8Range, with: replacementUTF8),
              let bridgeEdit = bridge.applyEdit(utf8Range: utf8Range, replacementUTF8: replacementUTF8, in: buffer)
        else {
            return nil
        }
        let t1 = ContinuousClock.now

        blockTree.edit(bridgeEdit.tsInputEdit)
        guard let newBlockTree = blockParser.parse(buffer: buffer, oldTree: blockTree) else {
            return nil
        }
        let changedRanges = blockTree.changedRanges(comparedTo: newBlockTree)
        blockTree = newBlockTree
        let t2 = ContinuousClock.now

        inlineCache.beginEpoch()
        let materializedCount = materializeInlineNodes(
            viewport: viewport,
            changedRanges: changedRanges,
            editedRange: bridgeEdit.newByteRange
        )
        let t3 = ContinuousClock.now

        let result = EngineEditResult(
            bridgeEdit: bridgeEdit,
            changedBlockRanges: changedRanges,
            materializedInlineCount: materializedCount
        )
        let timings = EngineEditPhaseTimings(
            bufferAndBridgeMilliseconds: Self.milliseconds(from: t0.duration(to: t1)),
            blockParseMilliseconds: Self.milliseconds(from: t1.duration(to: t2)),
            inlineMaterializeMilliseconds: Self.milliseconds(from: t2.duration(to: t3))
        )
        return (result, timings)
    }

    /// Returns all block `inline` descriptors intersecting `byteRange`, using cursor byte-seeking
    /// with the upstream linear fallback so cost scales with `byteRange` rather than document length.
    public func inlineDescriptors(in byteRange: UTF8ByteRange) -> [InlineNodeDescriptor] {
        guard !buffer.isEmpty else {
            return []
        }
        let clampedStart = min(byteRange.lowerBound.rawValue, buffer.byteCount)
        let clampedEnd = min(byteRange.upperBound.rawValue, buffer.byteCount)
        guard let lower = UTF8ByteOffset(exact: clampedStart),
              let upper = UTF8ByteOffset(exact: clampedEnd),
              let clampedRange = UTF8ByteRange(lowerBound: lower, upperBound: upper)
        else {
            return []
        }

        var descriptors: [InlineNodeDescriptor] = []
        SyntaxNode.forEachDescendant(of: blockTree.rootNode(), in: clampedRange) { node in
            if SyntaxNode.isType(node, "inline") {
                descriptors.append(InlineNodeDescriptor.from(blockInlineNode: node))
                return false
            }
            return true
        }
        return descriptors
    }

    public func allInlineDescriptors() -> [InlineNodeDescriptor] {
        guard !buffer.isEmpty else {
            return []
        }
        var descriptors: [InlineNodeDescriptor] = []
        SyntaxNode.forEachDescendant(of: blockTree.rootNode(), in: nil) { node in
            if SyntaxNode.isType(node, "inline") {
                descriptors.append(InlineNodeDescriptor.from(blockInlineNode: node))
                return false
            }
            return true
        }
        return descriptors
    }

    public func blockSExpression() -> String {
        blockTree.sExpression()
    }

    public func allInlineSExpressions() -> [(descriptor: InlineNodeDescriptor, sExpression: String)] {
        let descriptors = allInlineDescriptors()
        var results: [(descriptor: InlineNodeDescriptor, sExpression: String)] = []
        results.reserveCapacity(descriptors.count)
        for descriptor in descriptors {
            let sexp = withInlineRoot(for: descriptor) { root in
                SyntaxNode.sExpression(of: root)
            } ?? ""
            results.append((descriptor, sexp))
        }
        return results
    }

    public func withBlockTree<R>(_ body: (ManagedTSTree) throws -> R) rethrows -> R {
        try body(blockTree)
    }

    /// The block tree that this text would have with a letter at each of `offsets`, which ascend. Every node is where it
    /// is in the text without them.
    func blockTree(withLettersAt offsets: [UTF8ByteOffset]) -> ManagedTSTree? {
        var text = buffer
        let edited = blockTree.copy()
        var edits: [TSInputEdit] = []
        for offset in offsets.reversed() {
            guard let point = bridge.point(for: offset)?.tsPoint,
                  let range = UTF8ByteRange(location: offset, length: 0),
                  text.replaceBytes(in: range, with: [UInt8(ascii: "x")])
            else {
                return nil
            }
            let start = UInt32(clamping: offset.rawValue)
            let edit = TSInputEdit(
                start_byte: start,
                old_end_byte: start,
                new_end_byte: start + 1,
                start_point: point,
                old_end_point: point,
                new_end_point: TSPoint(row: point.row, column: point.column + 1)
            )
            edited.edit(edit)
            edits.append(edit)
        }
        guard let tree = blockParser.parse(buffer: text, oldTree: edited) else {
            return nil
        }
        for var edit in edits.reversed() {
            swap(&edit.old_end_byte, &edit.new_end_byte)
            swap(&edit.old_end_point, &edit.new_end_point)
            tree.edit(edit)
        }
        return tree
    }

    /// Invokes `body` with the offset-shifted document-absolute root `TSNode` of the inline tree
    /// for `descriptor`, keeping the backing `ManagedTSTree` alive for the scope of `body`.
    public func withInlineRoot<R>(
        for descriptor: InlineNodeDescriptor,
        _ body: (TSNode) throws -> R
    ) rethrows -> R? {
        try inlineCache.withRootNode(for: descriptor, in: buffer, body)
    }

    private func materializeInlineNodes(
        viewport: UTF8ByteRange?,
        changedRanges: [SyntaxRange],
        editedRange: UTF8ByteRange
    ) -> Int {
        if let viewport {
            let descriptors = inlineDescriptors(in: viewport)
            for descriptor in descriptors {
                _ = inlineCache.tree(for: descriptor, in: buffer)
            }
            return descriptors.count
        }

        var materialized = 0
        var seenStarts: Set<Int> = []

        func materializeRange(_ range: UTF8ByteRange) {
            guard materialized < Self.defaultEagerInlineLimit else {
                return
            }
            let descriptors = inlineDescriptors(in: range)
            for descriptor in descriptors {
                guard materialized < Self.defaultEagerInlineLimit else {
                    break
                }
                if seenStarts.insert(descriptor.byteRange.lowerBound.rawValue).inserted {
                    _ = inlineCache.tree(for: descriptor, in: buffer)
                    materialized += 1
                }
            }
        }

        materializeRange(editedRange)
        for changed in changedRanges {
            if materialized >= Self.defaultEagerInlineLimit {
                break
            }
            materializeRange(changed.byteRange)
        }
        return materialized
    }

    private static func milliseconds(from duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000.0
            + Double(duration.components.attoseconds) / 1e15
    }
}
