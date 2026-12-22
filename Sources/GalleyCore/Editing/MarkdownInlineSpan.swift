import CTreeSitter
import CTreeSitterMarkdownInline
import Foundation

struct InlineSpan {
    enum Kind: Equatable {
        case strong
        case emphasis
        case strikethrough
        case code
        case link
        case image
        /// Autolinks, HTML tags, escapes and entities: text that must not be split.
        case atom
    }

    let kind: Kind
    let opening: Range<Int>
    let closing: Range<Int>

    var range: Range<Int> {
        opening.lowerBound..<closing.upperBound
    }

    var content: Range<Int> {
        opening.upperBound..<closing.lowerBound
    }
}

final class InlineSpanParser {
    private let parser: ManagedTSParser

    init() {
        guard let language = tree_sitter_markdown_inline() else {
            preconditionFailure("tree_sitter_markdown_inline returned nil")
        }
        parser = ManagedTSParser(language: language)
    }

    /// Outer spans come before the spans inside them.
    func spans(in units: [UInt16]) -> [InlineSpan] {
        let (drawn, others) = parse(units)
        let styled = Self.spansOnScreen(drawn: drawn, paired: Self.emphasis(in: units, around: others))
        return (others + styled).sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// The spans that the grammar finds. `drawn` holds bold, italic and strikethrough, which the editor draws
    /// the same way.
    private func parse(_ units: [UInt16]) -> (drawn: [InlineSpan], others: [InlineSpan]) {
        // Between two `$` the grammar expects math and finds nothing else. `%` means nothing to it.
        let bytes = String(decoding: units, as: UTF16.self).utf8.map { $0 == UInt8(ascii: "$") ? UInt8(ascii: "%") : $0 }
        guard let tree = parser.parse(bytes: bytes) else {
            return ([], [])
        }
        var spans: [InlineSpan] = []
        withExtendedLifetime(tree) {
            let offsets = UTF16Offsets(utf8: bytes, utf16Count: units.count)
            Self.collect(from: tree.rootNode(), offsets: offsets, into: &spans)
        }
        spans.removeAll { !$0.isWhole(in: units) }
        let drawn = spans.filter(\.kind.isEmphasis)
        return (drawn.map { $0.withOuterDelimiters(in: units, unlessPartOf: drawn) }, spans.filter { !$0.kind.isEmphasis })
    }

    /// Bold, italic and strikethrough by the CommonMark rules. A link's text is on its own: no style reaches
    /// in or out.
    private static func emphasis(in units: [UInt16], around spans: [InlineSpan]) -> [InlineSpan] {
        let emphasis = MarkdownEmphasis(units: units)
        var styled = emphasis.spans(in: 0..<units.count, skipping: spans.map(\.range))
        for (index, span) in spans.enumerated() where span.kind == .link {
            let inner = spans[(index + 1)...].prefix { $0.range.lowerBound < span.content.upperBound }
            styled += emphasis.spans(in: span.content, skipping: inner.map(\.range))
        }
        return styled
    }

    /// Wherever the two readings differ, the one on screen counts: by CommonMark, `中文**“强调”**中文` has no bold.
    /// But the grammar loses styles that meet inside a word, as in `**bold*both***`, so CommonMark wins where it
    /// finds a partner for as many delimiters.
    private static func spansOnScreen(drawn: [InlineSpan], paired: [InlineSpan]) -> [InlineSpan] {
        let all = (drawn.map { (span: $0, isDrawn: true) } + paired.map { (span: $0, isDrawn: false) })
            .sorted { $0.span.range.lowerBound < $1.span.range.lowerBound }
        var result: [InlineSpan] = []
        var start = 0
        while start < all.count {
            var end = start + 1
            var reach = all[start].span.range.upperBound
            while end < all.count, all[end].span.range.lowerBound < reach {
                reach = max(reach, all[end].span.range.upperBound)
                end += 1
            }
            let group = all[start..<end]
            let drawn = group.filter(\.isDrawn).map(\.span)
            let paired = group.filter { !$0.isDrawn }.map(\.span)
            result += drawn.delimiterCount > paired.delimiterCount ? drawn : paired
            start = end
        }
        return result
    }

    private struct UTF16Offsets {
        private let table: [Int]?

        init(utf8: [UInt8], utf16Count: Int) {
            guard utf8.count != utf16Count else {
                table = nil
                return
            }
            var table: [Int] = []
            table.reserveCapacity(utf8.count + 1)
            var offset = 0
            for byte in utf8 {
                table.append(offset)
                let isContinuation = byte & 0xC0 == 0x80
                if !isContinuation {
                    offset += byte >= 0xF0 ? 2 : 1
                }
            }
            table.append(offset)
            self.table = table
        }

        func range(of node: TSNode) -> Range<Int> {
            let bytes = SyntaxNode.byteRange(of: node)
            let lower = bytes.lowerBound.rawValue
            let upper = bytes.upperBound.rawValue
            return (table?[lower] ?? lower)..<(table?[upper] ?? upper)
        }
    }

    private static func collect(from node: TSNode, offsets: UTF16Offsets, into spans: inout [InlineSpan]) {
        for child in SyntaxNode.namedChildren(of: node) {
            let range = offsets.range(of: child)
            var interior = child

            func appendDelimited(_ kind: InlineSpan.Kind, width: Int) {
                guard range.count >= 2 * width else {
                    return
                }
                spans.append(
                    InlineSpan(
                        kind: kind,
                        opening: range.lowerBound..<range.lowerBound + width,
                        closing: range.upperBound - width..<range.upperBound
                    )
                )
            }

            func appendBracketed(_ kind: InlineSpan.Kind, textType: StaticString, openingWidth: Int) {
                let contentStart = range.lowerBound + openingWidth
                let content = SyntaxNode.namedChildren(of: child)
                    .first { SyntaxNode.isType($0, textType) }
                    .map(offsets.range(of:)) ?? contentStart..<contentStart
                spans.append(
                    InlineSpan(
                        kind: kind,
                        opening: range.lowerBound..<content.lowerBound,
                        closing: content.upperBound..<range.upperBound
                    )
                )
            }

            switch SyntaxNode.type(of: child) {
            case "strong_emphasis":
                appendDelimited(.strong, width: 2)
            case "emphasis":
                appendDelimited(.emphasis, width: 1)
            case "strikethrough":
                // The grammar nests one node per `~`, so `~~a~~` arrives as two.
                var width = 1
                while let inner = SyntaxNode.namedChildren(of: interior).first(where: {
                    let innerRange = offsets.range(of: $0)
                    return SyntaxNode.isType($0, "strikethrough")
                        && innerRange.lowerBound == range.lowerBound + width
                        && innerRange.upperBound == range.upperBound - width
                }) {
                    interior = inner
                    width += 1
                }
                appendDelimited(.strikethrough, width: width)
            case "code_span":
                appendDelimited(.code, width: offsets.range(of: ts_node_named_child(child, 0)).count)
            case "inline_link", "full_reference_link", "collapsed_reference_link":
                appendBracketed(.link, textType: "link_text", openingWidth: 1)
            case "image":
                appendBracketed(.image, textType: "image_description", openingWidth: 2)
            case "uri_autolink", "email_autolink", "html_tag", "backslash_escape",
                 "entity_reference", "numeric_character_reference":
                spans.append(
                    InlineSpan(kind: .atom, opening: range, closing: range.upperBound..<range.upperBound)
                )
            default:
                break
            }
            collect(from: interior, offsets: offsets, into: &spans)
        }
    }
}

private extension InlineSpan.Kind {
    var isEmphasis: Bool {
        self == .strong || self == .emphasis || self == .strikethrough
    }
}

extension InlineSpan {
    /// Some malformed input gives nodes that do not end in a delimiter, and the escape in `\*️⃣` ends in the
    /// middle of the emoji.
    fileprivate func isWhole(in units: [UInt16]) -> Bool {
        guard !units.continuesKeycap(at: range.upperBound) else {
            return false
        }
        return !kind.isEmphasis || (Array(opening) + closing).allSatisfy { units.isDelimiter(units[opening.lowerBound], at: $0) }
    }

    /// Next to punctuation, the grammar leaves the outer half of the delimiters out. It draws `report**.md**` as
    /// italic between two asterisks.
    fileprivate func withOuterDelimiters(in units: [UInt16], unlessPartOf spans: [InlineSpan]) -> InlineSpan {
        let outer = opening.lowerBound - 1..<closing.upperBound + 1
        let delimiter = units[opening.lowerBound]
        guard opening.count == 1, outer.lowerBound >= 0, outer.upperBound <= units.count,
              [outer.lowerBound, outer.upperBound - 1].allSatisfy({ offset in
                  units.isDelimiter(delimiter, at: offset)
                      && !spans.contains { $0.opening.contains(offset) || $0.closing.contains(offset) }
              })
        else {
            return self
        }
        return InlineSpan(
            kind: kind == .emphasis ? .strong : kind,
            opening: outer.lowerBound..<opening.upperBound,
            closing: closing.lowerBound..<outer.upperBound
        )
    }

    func splitsDelimiter(at offset: Int) -> Bool {
        kind != .atom && range.lowerBound < offset && offset < range.upperBound
            && (offset < content.lowerBound || content.upperBound < offset)
    }

    /// Whether delimiters of `style` would be plain text inside this span. `nil` stands for a link.
    func isOpaque(to style: MarkdownInlineStyle?) -> Bool {
        kind == .atom || (kind == .code && style != .inlineCode)
    }
}

extension [InlineSpan] {
    /// How many `*`, `_` and `~` have a partner.
    var delimiterCount: Int {
        reduce(0) { $0 + ($1.kind.isEmphasis ? $1.opening.count + $1.closing.count : 0) }
    }
}

extension [UInt16] {
    /// The keycap emoji `*️⃣` starts with a plain asterisk that must stay with the rest of the character.
    func isDelimiter(_ delimiter: UInt16, at offset: Int) -> Bool {
        self[offset] == delimiter && !continuesKeycap(at: offset + 1)
    }

    fileprivate func continuesKeycap(at offset: Int) -> Bool {
        offset < count && self[offset] == 0xFE0F
    }
}
