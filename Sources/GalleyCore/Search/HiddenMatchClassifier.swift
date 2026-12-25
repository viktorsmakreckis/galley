import CTreeSitter

/// Tells a match in the text from a match in the address or title of an inline link or picture, which the page
/// hides. The label and the definition of a reference link both count as text, because they only work together.
public struct HiddenMatchClassifier: Sendable {
    /// What the classifier reads. It stays as it is while the document changes.
    ///
    /// Tree-sitter lets every copy of a tree be used on a thread of its own, and this copy is never handed out.
    public struct Source: @unchecked Sendable {
        fileprivate let buffer: UTF8GapBuffer
        fileprivate let bridge: UTF8UTF16Bridge
        fileprivate let blockTree: ManagedTSTree

        public init(_ engine: DualGrammarEngine) {
            buffer = engine.buffer
            bridge = engine.bridge
            blockTree = engine.withBlockTree { $0.copy() }
        }
    }

    /// In document order, never overlapping. Each goes from the start of an address to the end of its title.
    private let hiddenRanges: [UTF16Range]

    /// Parses every paragraph and table cell with an inline link or picture, so a long document takes too long
    /// for the main thread. Returns `nil` once the enclosing `Task` is cancelled.
    public init?(_ source: Source) {
        let candidates = Self.linkCandidates(in: source.buffer)
        let parser = ManagedTSParser.forInlineText()
        var ranges: [UTF16Range] = []
        var next = 0
        SyntaxNode.forEachDescendant(of: source.blockTree.rootNode()) { node in
            let start = Int(ts_node_start_byte(node))
            while next < candidates.count, candidates[next] < start {
                next += 1
            }
            guard next < candidates.count, candidates[next] < Int(ts_node_end_byte(node)), !Task.isCancelled else {
                return false
            }
            guard SyntaxNode.isType(node, "inline") || SyntaxNode.isType(node, "pipe_table_cell") else {
                return true
            }
            let descriptor = InlineNodeDescriptor.from(blockInlineNode: node)
            let tree = parser.parseSlice(
                buffer: source.buffer, range: descriptor.byteRange, includedRanges: descriptor.includedRanges
            )
            if let tree {
                withExtendedLifetime(tree) {
                    let root = tree.rootNodeWithOffset(bytes: descriptor.byteRange.lowerBound, point: descriptor.startPoint)
                    ranges += Self.hiddenRanges(in: root).compactMap { source.bridge.utf16Range(for: $0, in: source.buffer) }
                }
            }
            return false
        }
        guard !Task.isCancelled else {
            return nil
        }
        hiddenRanges = ranges
    }

    /// `matches` must be in document order, as a search returns them.
    public func hiddenCount(in matches: [DocumentSearchMatch]) -> Int {
        var next = 0
        return matches.reduce(0) { $0 + (isHidden($1, from: &next) ? 1 : 0) }
    }

    /// `matches` must be in document order, as a search returns them.
    public func matchesInText(_ matches: [DocumentSearchMatch]) -> [DocumentSearchMatch] {
        var next = 0
        return matches.filter { !isHidden($0, from: &next) }
    }

    /// An empty match also counts at the two ends of an address, because text put there becomes part of it.
    private func isHidden(_ match: DocumentSearchMatch, from next: inout Int) -> Bool {
        let range = match.range
        func isBefore(_ hidden: UTF16Range) -> Bool {
            range.isEmpty ? hidden.upperBound < range.lowerBound : hidden.upperBound <= range.lowerBound
        }
        while next < hiddenRanges.count, isBefore(hiddenRanges[next]) {
            next += 1
        }
        guard next < hiddenRanges.count else {
            return false
        }
        let start = hiddenRanges[next].lowerBound
        return range.isEmpty ? start <= range.lowerBound : start < range.upperBound
    }

    /// Every inline link and picture has `](` in front of its address.
    private static func linkCandidates(in buffer: UTF8GapBuffer) -> [Int] {
        var candidates: [Int] = []
        var previous: UInt8 = 0
        var position = 0
        buffer.withSegments { first, second in
            for segment in [first, second] {
                for byte in segment {
                    if byte == UInt8(ascii: "("), previous == UInt8(ascii: "]") {
                        candidates.append(position)
                    }
                    previous = byte
                    position += 1
                }
            }
        }
        return candidates
    }

    private static func hiddenRanges(in inlineRoot: TSNode) -> [UTF8ByteRange] {
        var ranges: [UTF8ByteRange] = []
        SyntaxNode.forEachDescendant(of: inlineRoot) { node in
            guard SyntaxNode.isType(node, "inline_link") || SyntaxNode.isType(node, "image") else {
                return true
            }
            let parts = SyntaxNode.namedChildren(of: node).filter {
                SyntaxNode.isType($0, "link_destination") || SyntaxNode.isType($0, "link_title")
            }
            if let first = parts.first, let last = parts.last,
               let range = UTF8ByteRange(
                   lowerBound: SyntaxNode.byteRange(of: first).lowerBound,
                   upperBound: SyntaxNode.byteRange(of: last).upperBound
               )
            {
                ranges.append(range)
            }
            return true
        }
        // A link comes before the picture inside its text, but its address comes after the picture's.
        return ranges.sorted { $0.lowerBound < $1.lowerBound }
    }
}
