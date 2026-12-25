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

    /// The text of a paragraph or table cell and the parts of it that a quote or list around it leaves. The addresses
    /// in it depend on nothing else.
    private struct Paragraph: Hashable {
        let hash: RangeHash128
        let includedRanges: [SyntaxRange]
    }

    private struct Addresses {
        let text: [UInt8]
        /// Counted from the start of the paragraph.
        let ranges: [Range<UInt32>]
    }

    /// In document order, never overlapping. Each goes from the start of an address to the end of its title.
    private let hiddenRanges: [UTF16Range]
    /// Every paragraph and table cell that can have an address, for the classifier after the next edit.
    private let paragraphs: [Paragraph: Addresses]
    /// How many paragraphs and table cells it had to parse. For tests.
    let parsedCount: Int

    /// Parses every paragraph and table cell with an inline link or picture, so a long document takes too long
    /// for the main thread. What `earlier` knows is not parsed again. Returns `nil` once the enclosing `Task` is cancelled.
    public init?(_ source: Source, reusing earlier: HiddenMatchClassifier? = nil) {
        let candidates = Self.linkCandidates(in: source.buffer)
        let parser = ManagedTSParser.forInlineText()
        var ranges: [UTF16Range] = []
        var paragraphs: [Paragraph: Addresses] = [:]
        paragraphs.reserveCapacity(earlier?.paragraphs.count ?? 0)
        var next = 0
        var parsedCount = 0
        SyntaxNode.forEachDescendant(of: source.blockTree.rootNode()) { node in
            let start = ts_node_start_byte(node)
            while next < candidates.count, candidates[next] < Int(start) {
                next += 1
            }
            guard next < candidates.count, candidates[next] < Int(ts_node_end_byte(node)), !Task.isCancelled else {
                return false
            }
            guard SyntaxNode.isType(node, "inline") || SyntaxNode.isType(node, "pipe_table_cell") else {
                return true
            }
            let descriptor = InlineNodeDescriptor.from(blockInlineNode: node)
            guard let hash = source.buffer.hash128(in: descriptor.byteRange) else {
                return false
            }
            let paragraph = Paragraph(hash: hash, includedRanges: descriptor.relativeIncludedRanges)
            let known = [earlier?.paragraphs[paragraph], paragraphs[paragraph]].lazy.compactMap { $0 }.first {
                source.buffer.equalsBytes(in: descriptor.byteRange, to: $0.text)
            }
            parsedCount += known == nil ? 1 : 0
            guard let addresses = known ?? Self.addresses(in: descriptor, of: source.buffer, parser) else {
                return false
            }
            paragraphs[paragraph] = addresses
            ranges += addresses.ranges.compactMap {
                let range = UTF8ByteRange(
                    lowerBound: UTF8ByteOffset(start + $0.lowerBound), upperBound: UTF8ByteOffset(start + $0.upperBound)
                )
                return range.flatMap { source.bridge.utf16Range(for: $0, in: source.buffer) }
            }
            return false
        }
        guard !Task.isCancelled else {
            return nil
        }
        hiddenRanges = ranges
        self.paragraphs = paragraphs
        self.parsedCount = parsedCount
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

    private static func addresses(
        in descriptor: InlineNodeDescriptor, of buffer: UTF8GapBuffer, _ parser: ManagedTSParser
    ) -> Addresses? {
        guard let text = buffer.bytes(in: descriptor.byteRange) else {
            return nil
        }
        let tree = parser.parseSlice(buffer: buffer, range: descriptor.byteRange, includedRanges: descriptor.includedRanges)
        guard let tree else {
            // It takes too long to parse. The page shows it as plain text, so nothing in it is hidden.
            return Addresses(text: text, ranges: [])
        }
        return withExtendedLifetime(tree) {
            Addresses(text: text, ranges: hiddenRanges(in: tree.rootNode()))
        }
    }

    private static func hiddenRanges(in inlineRoot: TSNode) -> [Range<UInt32>] {
        var ranges: [Range<UInt32>] = []
        SyntaxNode.forEachDescendant(of: inlineRoot) { node in
            guard SyntaxNode.isType(node, "inline_link") || SyntaxNode.isType(node, "image") else {
                return true
            }
            let parts = SyntaxNode.namedChildren(of: node).filter {
                SyntaxNode.isType($0, "link_destination") || SyntaxNode.isType($0, "link_title")
            }
            if let first = parts.first, let last = parts.last {
                ranges.append(ts_node_start_byte(first)..<ts_node_end_byte(last))
            }
            return true
        }
        // A link comes before the picture inside its text, but its address comes after the picture's.
        return ranges.sorted { $0.lowerBound < $1.lowerBound }
    }
}
