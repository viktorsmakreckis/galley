import CTreeSitter
import Foundation

struct SourceLine {
    /// UTF-16 document offset of the first unit.
    let start: Int
    let units: [UInt16]
    /// `nil` on the last line of the document.
    let ending: LineEnding?
    /// Includes the line ending.
    let byteRange: Range<Int>

    var end: Int {
        start + units.count
    }

    var isBlank: Bool {
        units.allSatisfy(\.isBlank)
    }
}

/// Line-level and block-level reads over a `DualGrammarEngine`, in UTF-16 document offsets.
///
/// Lines end at LF, CRLF or a lone CR, as they do on screen. `UTF8UTF16Bridge` rows end at LF only.
struct MarkdownSource {
    let engine: DualGrammarEngine

    func line(at offset: Int) -> SourceLine {
        line(containingByte: byteOffset(at: offset))
    }

    func line(before line: SourceLine) -> SourceLine? {
        line.byteRange.lowerBound > 0 ? self.line(containingByte: line.byteRange.lowerBound - 1) : nil
    }

    func line(after line: SourceLine) -> SourceLine? {
        line.ending == nil ? nil : self.line(containingByte: line.byteRange.upperBound)
    }

    /// Lines touched by `selection`. A selection that ends at the very start of a line leaves that line out.
    func lines(in selection: Range<Int>) -> [SourceLine] {
        var lines = [line(at: selection.lowerBound)]
        while let next = line(after: lines[lines.count - 1]), next.start < selection.upperBound {
            lines.append(next)
        }
        return lines
    }

    func units(in range: Range<Int>) -> [UInt16] {
        units(inBytes: byteOffset(at: range.lowerBound)..<byteOffset(at: range.upperBound))
    }

    /// The line's own ending. The last line has none, so it takes the one above it.
    ///
    /// A loaded file holds LF only, and `FileCodec` writes its real endings back on save. Text pasted
    /// from elsewhere can still bring CRLF or CR into the buffer.
    func lineEnding(near line: SourceLine) -> LineEnding {
        line.ending ?? self.line(before: line)?.ending ?? .lf
    }

    /// Clamps to the document and widens to whole characters, so no edit lands inside a CRLF,
    /// a surrogate pair, an emoji sequence or a letter and its combining marks.
    func snapped(_ selection: UTF16Range) -> Range<Int> {
        let lower = characterRange(at: selection.lowerBound.rawValue).lowerBound
        guard !selection.isEmpty else {
            return lower..<lower
        }
        return lower..<max(lower, characterRange(at: selection.upperBound.rawValue).upperBound)
    }

    /// Quote depth of the `literalBlock(on:)`.
    func literalBlockQuoteDepth(on line: SourceLine) -> Int? {
        literalBlock(on: line)?.quoteDepth
    }

    struct LiteralBlock {
        enum Kind {
            case fencedCode, indentedCode, html, frontmatter
        }

        let kind: Kind
        let quoteDepth: Int
        /// On the first line of the block, after everything that holds it.
        let startByte: Int
        /// `nil` when the block has no fences, or its last one is missing.
        let closingFenceByte: Int?
    }

    /// The fenced code, indented code, HTML or frontmatter block that `line` belongs to, or `nil` when its text
    /// is ordinary Markdown.
    func literalBlock(on line: SourceLine) -> LiteralBlock? {
        let isAtDocumentEnd = line.byteRange.isEmpty
        guard !isAtDocumentEnd || line.byteRange.lowerBound > 0 else {
            return nil
        }
        let probe = isAtDocumentEnd
            ? line.byteRange.lowerBound - 1..<line.byteRange.lowerBound
            : line.byteRange

        var block: LiteralBlock?
        forEachBlock(in: probe) { node in
            let isFence = SyntaxNode.isType(node, "fenced_code_block")
            let isFrontmatter = SyntaxNode.isType(node, "minus_metadata") || SyntaxNode.isType(node, "plus_metadata")
            let isIndentedCode = SyntaxNode.isType(node, "indented_code_block")
            let isCodeOrHTML = isIndentedCode || SyntaxNode.isType(node, "html_block")
            guard isFence || isFrontmatter || isCodeOrHTML else {
                return block == nil
            }
            let quoteDepth = Self.quoteDepth(of: node)
            let isInside = isAtDocumentEnd
                ? isFence && !Self.endsAbove(line, node)
                : !Self.endsAbove(line, node) && !(isCodeOrHTML && isTrailingBlank(line, of: node, quoteDepth: quoteDepth))
            if isInside {
                block = LiteralBlock(
                    kind: isFence ? .fencedCode : isFrontmatter ? .frontmatter : isIndentedCode ? .indentedCode : .html,
                    quoteDepth: quoteDepth,
                    startByte: Int(ts_node_start_byte(node)),
                    closingFenceByte: isFence ? Self.closingFence(of: node).map { Int(ts_node_start_byte($0)) } : nil
                )
            }
            return false
        }
        return block
    }

    /// Blocks are made of whole lines, but the grammar adds the indentation and `>` of the line below.
    private static func endsAbove(_ line: SourceLine, _ block: TSNode) -> Bool {
        // Only a fence is worth asking for its children. Other blocks have one for every line in them.
        if SyntaxNode.isType(block, "fenced_code_block"), let fence = closingFence(of: block) {
            return ts_node_end_byte(fence) <= line.byteRange.lowerBound
        }
        return ts_node_start_byte(block) < line.byteRange.lowerBound && ts_node_end_byte(block) < line.byteRange.upperBound
    }

    private static func closingFence(of block: TSNode) -> TSNode? {
        let fences = SyntaxNode.namedChildren(of: block).filter { SyntaxNode.isType($0, "fenced_code_block_delimiter") }
        return fences.count > 1 ? fences[1] : nil
    }

    /// Whether `line` is blank and nothing but blank lines follow in `block`. Those are not code or HTML.
    private func isTrailingBlank(_ line: SourceLine, of block: TSNode, quoteDepth: Int) -> Bool {
        var next: SourceLine? = line
        while let line = next, !Self.endsAbove(line, block), line.byteRange.lowerBound < ts_node_end_byte(block) {
            let quotes = MarkdownLinePrefix(line.units).containers.prefix(quoteDepth).prefix { $0.marker.isQuote }
            guard line.units[(quotes.last?.end ?? 0)...].allSatisfy(\.isBlank) else {
                return false
            }
            next = self.line(after: line)
        }
        return true
    }

    /// The runs of inline Markdown (paragraph text, heading text, table cells) that touch `range`.
    func inlineRuns(in range: Range<Int>) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        forEachBlock(in: byteOffset(at: range.lowerBound)..<byteOffset(at: range.upperBound)) { node in
            guard SyntaxNode.isType(node, "inline") || SyntaxNode.isType(node, "pipe_table_cell") else {
                return true
            }
            let bytes = SyntaxNode.byteRange(of: node)
            runs.append(utf16Offset(atByte: bytes.lowerBound.rawValue)..<utf16Offset(atByte: bytes.upperBound.rawValue))
            return false
        }
        return runs
    }

    enum ParagraphPlacement {
        case standalone
        /// `itemLine` is the line that holds the list marker.
        case insideListItem(itemLine: SourceLine)
    }

    /// Where the paragraph on `line` sits, or `nil` when the line is not paragraph text.
    func paragraphPlacement(of line: SourceLine) -> ParagraphPlacement? {
        var placement: ParagraphPlacement?
        forEachBlock(in: line.byteRange) { node in
            if SyntaxNode.isType(node, "setext_heading") {
                return false
            }
            guard SyntaxNode.isType(node, "paragraph") else {
                return placement == nil
            }
            guard !Self.endsAbove(line, node) else {
                return false
            }
            var ancestor = ts_node_parent(node)
            while !ts_node_is_null(ancestor), !SyntaxNode.isType(ancestor, "list_item") {
                ancestor = ts_node_parent(ancestor)
            }
            placement = ts_node_is_null(ancestor)
                ? .standalone
                : .insideListItem(itemLine: self.line(containingByte: Int(ts_node_start_byte(ancestor))))
            return false
        }
        return placement
    }

    /// The markers at the start of `line`, without a list marker that is really text. In
    /// `born in⏎1986. A great year` the number goes on with the paragraph.
    func prefix(of line: SourceLine) -> MarkdownLinePrefix {
        let prefix = MarkdownLinePrefix(line.units)
        guard prefix.itemIndex != nil, !prefix.isContentBlank, continuesParagraph(line) else {
            return prefix
        }
        return MarkdownLinePrefix(line.units, readsListMarkers: false)
    }

    /// Whether the text on `line` goes on with a paragraph that starts above it.
    func continuesParagraph(_ line: SourceLine) -> Bool {
        var start: Int?
        forEachBlock(in: line.byteRange) { node in
            guard SyntaxNode.isType(node, "paragraph") else {
                return start == nil
            }
            if start == nil, ts_node_start_byte(node) < line.byteRange.lowerBound, !Self.endsAbove(line, node) {
                start = Int(ts_node_start_byte(node))
            }
            return false
        }
        return start.map { !startsItem(line, belowEmptyItemAfter: $0) } ?? false
    }

    /// Whether `line` is a list item below an empty one that the grammar takes for more text of the paragraph at
    /// `start`, as in `a⏎1.⏎2. b`. Once the empty item has text, both are items.
    private func startsItem(_ line: SourceLine, belowEmptyItemAfter start: Int) -> Bool {
        guard MarkdownListItem(line: line, prefix: MarkdownLinePrefix(line.units)) != nil else {
            return false
        }
        let searchLimit = 200
        var lines = [line]
        while lines.count < searchLimit, let above = self.line(before: lines[lines.count - 1]), above.byteRange.lowerBound > start {
            lines.append(above)
        }
        var lastItem: MarkdownListItem?
        for current in lines.reversed() {
            let prefix = MarkdownLinePrefix(current.units)
            guard let item = MarkdownListItem(line: current, prefix: prefix) else {
                continue
            }
            // Right below text, only a bullet or the number 1 starts a list.
            let canStartList = (item.number ?? 1) == 1
            let isItem = lastItem.map { last in
                item.quoteDepth == last.quoteDepth && (item.column < last.contentColumn
                    || canStartList && item.column < last.contentColumn + MarkdownEditAssistant.codeIndent)
            } ?? (canStartList && prefix.isContentBlank)
            if isItem {
                lastItem = item
            } else if current.start == line.start {
                return false
            }
        }
        return lastItem?.line.start == line.start
    }

    private func forEachBlock(in bytes: Range<Int>, _ body: (TSNode) -> Bool) {
        guard let lower = UTF8ByteOffset(exact: bytes.lowerBound),
              let range = UTF8ByteRange(location: lower, length: bytes.count)
        else {
            return
        }
        engine.withBlockTree { tree in
            SyntaxNode.forEachDescendant(of: tree.rootNode(), in: range, body)
        }
    }

    private static func quoteDepth(of node: TSNode) -> Int {
        var depth = 0
        var ancestor = ts_node_parent(node)
        while !ts_node_is_null(ancestor) {
            if SyntaxNode.isType(ancestor, "block_quote") {
                depth += 1
            }
            ancestor = ts_node_parent(ancestor)
        }
        return depth
    }

    func line(containingByte offset: Int) -> SourceLine {
        let count = engine.buffer.byteCount
        var start = offset
        while start > 0, !endsLine(byteAt: start - 1) {
            start -= 1
        }
        var contentEnd = start
        while contentEnd < count, let byte = byte(at: contentEnd), byte != 0x0A, byte != 0x0D {
            contentEnd += 1
        }

        let ending: LineEnding?
        if contentEnd == count {
            ending = nil
        } else if byte(at: contentEnd) == 0x0A {
            ending = .lf
        } else {
            ending = byte(at: contentEnd + 1) == 0x0A ? .crlf : .cr
        }
        return SourceLine(
            start: utf16Offset(atByte: start),
            units: units(inBytes: start..<contentEnd),
            ending: ending,
            byteRange: start..<contentEnd + (ending?.bytes.count ?? 0)
        )
    }

    private func endsLine(byteAt offset: Int) -> Bool {
        switch byte(at: offset) {
        case 0x0A:
            return true
        case 0x0D:
            return byte(at: offset + 1) != 0x0A
        default:
            return false
        }
    }

    private func byte(at offset: Int) -> UInt8? {
        UTF8ByteOffset(exact: offset).flatMap(engine.buffer.byte(at:))
    }

    private func units(inBytes bytes: Range<Int>) -> [UInt16] {
        guard let lower = UTF8ByteOffset(exact: bytes.lowerBound),
              let range = UTF8ByteRange(location: lower, length: bytes.count),
              let text = engine.buffer.string(in: range)
        else {
            return []
        }
        return Array(text.utf16)
    }

    private func utf16Offset(atByte offset: Int) -> Int {
        UTF8ByteOffset(exact: offset)
            .flatMap { engine.bridge.utf16Offset(for: $0, in: engine.buffer) }?
            .rawValue ?? engine.bridge.utf16CodeUnitCount
    }

    /// Offsets inside a surrogate pair resolve to the start of the pair.
    private func byteOffset(at offset: Int) -> Int {
        for candidate in [offset, offset - 1] {
            if let utf16 = UTF16CodeUnitOffset(exact: candidate),
               let utf8 = engine.bridge.utf8Offset(for: utf16, in: engine.buffer)
            {
                return utf8.rawValue
            }
        }
        return engine.buffer.byteCount
    }

    /// The character around `offset`, or an empty range when `offset` already sits between two characters.
    private func characterRange(at offset: Int) -> Range<Int> {
        let clamped = min(offset, engine.bridge.utf16CodeUnitCount)
        let line = line(at: clamped)
        let local = clamped - line.start
        if local > line.units.count {
            return line.end..<line.end + 2
        }
        let firstCombiningMark: UInt16 = 0x300
        guard local > 0, local < line.units.count, line.units[local] >= firstCombiningMark else {
            return clamped..<clamped
        }
        let character = NSString(characters: line.units, length: line.units.count)
            .rangeOfComposedCharacterSequence(at: local)
        guard character.location < local else {
            return clamped..<clamped
        }
        return line.start + character.location..<line.start + NSMaxRange(character)
    }
}
