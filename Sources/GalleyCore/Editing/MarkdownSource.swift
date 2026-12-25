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
///
/// Good for one state of the document. After an edit, make a new one.
struct MarkdownSource {
    let engine: DualGrammarEngine
    /// See `finishingItems(on:)`.
    private let finishedTree: ManagedTSTree?
    private let memo = Memo()

    init(engine: DualGrammarEngine) {
        self.init(engine: engine, finishedTree: nil)
    }

    private init(engine: DualGrammarEngine, finishedTree: ManagedTSTree?) {
        self.engine = engine
        self.finishedTree = finishedTree
    }

    /// The same text, read as if an empty item on `line`, and each one in the paragraph there, had its first letter.
    /// `nil` when there is none, or when that changes nothing.
    ///
    /// Right below text an empty item is text as well, and right above a blank line it ends there. When more of the item
    /// follows, everything from there on is read in another way: the text is outside of the item, a number below goes on
    /// with that text, and the end of a code block starts one.
    func finishingItems(on line: SourceLine) -> MarkdownSource? {
        guard finishedTree == nil else {
            return nil
        }
        var items: [Paragraph.Item] = []
        var last = line
        forEachBlock(in: line.byteRange) { node in
            // Until it has text, a dash right below text makes a heading of that.
            guard SyntaxNode.isType(node, "paragraph") || SyntaxNode.isType(node, "setext_heading") else {
                return true
            }
            if !Self.endsAbove(line, node) {
                let range = lines(of: node)
                items = self.items(in: range)
                last = self.line(containingByte: range.upperBound - 1)
            }
            return false
        }
        let prefix = MarkdownLinePrefix(line.units)
        if items.isEmpty, let item = MarkdownListItem(line: line, prefix: prefix)?.withItemsOnItsLine(prefix: prefix).last,
           let next = self.line(after: line), Self.isBlank(next, quoteDepth: item.quoteDepth)
        {
            items = [Paragraph.Item(item)]
        }
        let letters = items.compactMap(\.firstLetter).compactMap(UTF8ByteOffset.init(exact:))
        guard !letters.isEmpty, let contentColumn = items.map(\.contentColumn).min(),
              let indent = indentOfText(below: last, quoteDepth: items[0].quoteDepth), indent.width >= contentColumn,
              let tree = engine.blockTree(withLettersAt: letters)
        else {
            return nil
        }
        return MarkdownSource(engine: engine, finishedTree: tree)
    }

    /// `nil` when the first line below that is not blank is not quoted that deep.
    private func indentOfText(below line: SourceLine, quoteDepth: Int) -> LineIndent? {
        var next = self.line(after: line)
        while let line = next {
            let indent = LineIndent(of: line, prefix: MarkdownLinePrefix(line.units), quoteDepth: quoteDepth)
            guard indent?.range.upperBound == line.units.count else {
                return indent
            }
            next = self.line(after: line)
        }
        return nil
    }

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
        /// The grammar adds blank lines, and the indentation and `>` of the line below. See `block(continuedBy:)`.
        let endByte: Int
        /// `nil` when the block has no fences, or its last one is missing.
        let closingFenceByte: Int?
    }

    /// The fenced code, indented code, HTML or frontmatter block that `line` belongs to, or `nil` when its text
    /// is ordinary Markdown.
    func literalBlock(on line: SourceLine) -> LiteralBlock? {
        for (node, kind) in textBlocks(on: line) {
            guard let kind, !Self.endsAbove(line, node) else {
                continue
            }
            let quoteDepth = Self.quoteDepth(of: node)
            let isAtDocumentEnd = line.byteRange.isEmpty
            let isInside = switch kind {
            case .fencedCode: true
            case .frontmatter: !isAtDocumentEnd
            case .indentedCode, .html: !isAtDocumentEnd && !isTrailingBlank(line, of: node, quoteDepth: quoteDepth)
            }
            if isInside {
                return LiteralBlock(
                    kind: kind,
                    quoteDepth: quoteDepth,
                    startByte: Int(ts_node_start_byte(node)),
                    endByte: Int(ts_node_end_byte(node)),
                    closingFenceByte: kind == .fencedCode ? Self.closingFence(of: node).map { Int(ts_node_start_byte($0)) } : nil
                )
            }
        }
        return nil
    }

    /// A paragraph, or a literal block of some kind.
    private typealias TextBlock = (node: TSNode, literal: LiteralBlock.Kind?)

    private static let textBlockTypes: [(name: StaticString, literal: LiteralBlock.Kind?)] = [
        ("paragraph", nil), ("fenced_code_block", .fencedCode), ("indented_code_block", .indentedCode), ("html_block", .html),
        ("minus_metadata", .frontmatter), ("plus_metadata", .frontmatter)
    ]

    /// The paragraphs and literal blocks that touch `line`, or the end of the text above when that is all there is.
    private func textBlocks(on line: SourceLine) -> [TextBlock] {
        let end = line.byteRange.upperBound
        let start = line.byteRange.isEmpty ? max(0, end - 1) : line.byteRange.lowerBound
        if memo.textBlocks.range.lowerBound > start || memo.textBlocks.range.upperBound < end {
            // The way down the tree takes longer than anything else in a walk over lines, so one is for all lines nearby.
            let size = 256
            let first = start / size * size
            let nearby = first..<max(first + size, end)
            memo.textBlocks = (nearby, [])
            forEachBlock(in: nearby) { node in
                guard let type = Self.textBlockTypes.first(where: { SyntaxNode.isType(node, $0.name) }) else {
                    return true
                }
                memo.textBlocks.blocks.append((node, type.literal))
                return false
            }
        }
        return memo.textBlocks.blocks.filter {
            ts_node_end_byte($0.node) > start && ts_node_start_byte($0.node) < end
        }
    }

    /// Blocks are made of whole lines, but the grammar adds the indentation and `>` of the line below.
    private static func endsAbove(_ line: SourceLine, _ block: TSNode) -> Bool {
        // Only a fence is worth asking for its children. Other blocks have one for every line in them.
        if SyntaxNode.isType(block, "fenced_code_block"), let fence = closingFence(of: block) {
            return ts_node_end_byte(fence) <= line.byteRange.lowerBound
        }
        return startsAbove(line, block) && ts_node_end_byte(block) < line.byteRange.upperBound
    }

    private static func startsAbove(_ line: SourceLine, _ block: TSNode) -> Bool {
        ts_node_start_byte(block) < line.byteRange.lowerBound
    }

    private static func closingFence(of block: TSNode) -> TSNode? {
        let fences = SyntaxNode.namedChildren(of: block).filter { SyntaxNode.isType($0, "fenced_code_block_delimiter") }
        return fences.count > 1 ? fences[1] : nil
    }

    /// Whether `line` is blank and nothing but blank lines follow in `block`. Those are not code or HTML.
    private func isTrailingBlank(_ line: SourceLine, of block: TSNode, quoteDepth: Int) -> Bool {
        var next: SourceLine? = line
        while let line = next, !Self.endsAbove(line, block), line.byteRange.lowerBound < ts_node_end_byte(block) {
            guard Self.isBlank(line, quoteDepth: quoteDepth) else {
                return false
            }
            next = self.line(after: line)
        }
        return true
    }

    private static func isBlank(_ line: SourceLine, quoteDepth: Int) -> Bool {
        let quotes = MarkdownLinePrefix(line.units).containers.prefix(quoteDepth).prefix { $0.marker.isQuote }
        return line.units[(quotes.last?.end ?? 0)...].allSatisfy(\.isBlank)
    }

    /// The paragraph, or the code, HTML or frontmatter, that starts above `line` and goes on with it, up to the end of
    /// its last line that is not blank, in bytes. Nothing in there starts an item, so a walk over lines can skip it.
    /// `nil` for a blank line.
    func block(continuedBy line: SourceLine) -> Range<Int>? {
        if let paragraph = paragraph(continuedBy: line) {
            return paragraph
        }
        guard !line.isBlank, let block = literalBlock(on: line), block.startByte < line.byteRange.lowerBound else {
            return nil
        }
        var last = self.line(containingByte: block.closingFenceByte ?? endOfLastLine(endingAt: block.endByte) - 1)
        while last.start > line.start, Self.isBlank(last, quoteDepth: block.quoteDepth), let above = self.line(before: last) {
            last = above
        }
        return block.startByte..<max(last.byteRange.upperBound, line.byteRange.upperBound)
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

    /// Whether `line` goes on with a paragraph that starts above it. A marker at its start is text then, and no item.
    func continuesParagraph(_ line: SourceLine) -> Bool {
        paragraph(continuedBy: line) != nil
    }

    /// The paragraph that starts above `line` and goes on with it, up to the end of its last line, in bytes.
    ///
    /// The tree tells, but for an empty item right below text. It is text as well, and so is `2. b` below it. Here they are
    /// the items that they become with the next letter.
    func paragraph(continuedBy line: SourceLine) -> Range<Int>? {
        guard !line.isBlank else {
            return nil
        }
        let start = line.byteRange.lowerBound
        if memo.paragraph?.range.contains(start) != true {
            memo.paragraph = findParagraph(continuedBy: line)
        }
        return memo.paragraph?.part(continuedAt: start)
    }

    private final class Memo {
        /// Saves reading a long paragraph again for each of its lines.
        var paragraph: Paragraph?
        /// Those near the last line.
        var textBlocks: (range: Range<Int>, blocks: [TextBlock]) = (0..<0, [])
    }

    private struct Paragraph {
        let range: Range<Int>
        /// Items in the text of the paragraph, the first of them empty.
        let items: [Item]

        struct Item {
            let startByte: Int
            let quoteDepth: Int
            let contentColumn: Int
            /// Where the text of an empty item will start, in bytes. `nil` when it has some.
            let firstLetter: Int?

            /// Up to the text, all is ASCII.
            init(_ item: MarkdownListItem) {
                let line = item.line
                startByte = line.byteRange.lowerBound
                quoteDepth = item.quoteDepth
                contentColumn = item.contentColumn
                firstLetter = line.units[item.contentStart...].allSatisfy(\.isBlank) ? startByte + item.contentStart : nil
            }
        }

        /// The text above the first item, or one of the items, if it starts above the line at `offset`.
        func part(continuedAt offset: Int) -> Range<Int>? {
            // The number of items that start at or above `offset`.
            var (low, high) = (0, items.count)
            while low < high {
                let middle = (low + high) / 2
                (low, high) = items[middle].startByte <= offset ? (middle + 1, high) : (low, middle)
            }
            let start = low > 0 ? items[low - 1].startByte : range.lowerBound
            let end = low < items.count ? items[low].startByte : range.upperBound
            return start < offset && offset < end ? start..<end : nil
        }
    }

    private func findParagraph(continuedBy line: SourceLine) -> Paragraph? {
        let block = textBlocks(on: line).first {
            $0.literal == nil && Self.startsAbove(line, $0.node) && !Self.endsAbove(line, $0.node)
        }
        return block.map { block in
            let range = lines(of: block.node)
            return Paragraph(range: range, items: items(in: range))
        }
    }

    private func lines(of paragraph: TSNode) -> Range<Int> {
        Int(ts_node_start_byte(paragraph))..<endOfLastLine(endingAt: Int(ts_node_end_byte(paragraph)))
    }

    /// Blocks are made of whole lines, but the grammar adds the indentation and `>` of the line below.
    private func endOfLastLine(endingAt end: Int) -> Int {
        let line = line(containingByte: end)
        return end < line.byteRange.upperBound ? line.byteRange.lowerBound : end
    }

    /// Whether a table starts or goes on at `line`.
    func isInTable(_ line: SourceLine) -> Bool {
        var isInside = false
        forEachBlock(in: line.byteRange) { node in
            let isTable = SyntaxNode.isType(node, "pipe_table")
            isInside = isInside || isTable && !Self.endsAbove(line, node)
            return !isTable && !isInside
        }
        return isInside
    }

    /// The items in the text of a paragraph that are text only because the first of them is empty.
    private func items(in paragraph: Range<Int>) -> [Paragraph.Item] {
        let bytes = UTF8ByteOffset(exact: paragraph.lowerBound)
            .flatMap { UTF8ByteRange(location: $0, length: paragraph.count) }
            .flatMap(engine.buffer.bytes(in:)) ?? []
        // An item that only has its first letter in the tree starts with an empty line.
        let lines = bytes.split(omittingEmptySubsequences: false) { $0 == 0x0A || $0 == 0x0D }
            .dropFirst().drop { !Self.isEmptyItem($0) }
        guard !lines.isEmpty else {
            return []
        }
        let textLine = line(containingByte: paragraph.lowerBound)
        let textStart = MarkdownLinePrefix.skipBlanks(
            in: textLine.units,
            from: MarkdownLinePrefix(textLine.units).containers.last?.end ?? 0
        )
        let textColumn = MarkdownListItem.columnWidth(of: textLine.units[..<textStart])

        var items: [Paragraph.Item] = []
        for line in lines {
            // Up to the text, all is ASCII.
            let start = paragraph.lowerBound + line.startIndex
            let ascii = SourceLine(start: start, units: line.map(UInt16.init), ending: nil, byteRange: start..<start + line.count)
            guard let item = MarkdownListItem(outermostOn: ascii) else {
                continue
            }
            let isItem = items.last.map { last in
                item.quoteDepth == last.quoteDepth && (item.column < last.contentColumn
                    || !item.isTextBelowText && item.column < last.contentColumn + MarkdownEditAssistant.codeIndent)
            } ?? (!item.isTextBelowText && item.origin + item.column < textColumn + MarkdownEditAssistant.codeIndent)
            if isItem {
                items.append(.init(item))
            }
        }
        return items
    }

    private static func isEmptyItem(_ line: ArraySlice<UInt8>) -> Bool {
        let blanks = Array(" \t".utf8)
        let marker = line.drop { blanks.contains($0) || $0 == UInt8(ascii: ">") }
        let delimiter = marker.drop { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
        let delimiters = delimiter.startIndex == marker.startIndex ? "-*+" : ".)"
        return delimiter.first.map(delimiters.utf8.contains) == true && delimiter.dropFirst().allSatisfy(blanks.contains)
    }

    private func forEachBlock(in bytes: Range<Int>, _ body: (TSNode) -> Bool) {
        guard let lower = UTF8ByteOffset(exact: bytes.lowerBound),
              let range = UTF8ByteRange(location: lower, length: bytes.count)
        else {
            return
        }
        engine.withBlockTree { tree in
            SyntaxNode.forEachDescendant(of: (finishedTree ?? tree).rootNode(), in: range, body)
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
