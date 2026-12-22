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

    func spans(in units: [UInt16]) -> [InlineSpan] {
        let bytes = Array(String(decoding: units, as: UTF16.self).utf8)
        guard let tree = parser.parse(bytes: bytes) else {
            return []
        }
        var spans: [InlineSpan] = []
        withExtendedLifetime(tree) {
            let offsets = UTF16Offsets(utf8: bytes, utf16Count: units.count)
            Self.collect(from: tree.rootNode(), offsets: offsets, into: &spans)
        }
        spans.removeAll { !$0.isDelimited(in: units) }
        return spans.map { $0.includingOuterTildes(in: units, unlessPartOf: spans) }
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
                let delimiter = ts_node_named_child(child, 0)
                appendDelimited(.code, width: offsets.range(of: delimiter).count)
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

extension InlineSpan {
    /// Some malformed input gives nodes that do not end in a delimiter. Editing those would delete text.
    fileprivate func isDelimited(in units: [UInt16]) -> Bool {
        guard !units.continuesKeycap(at: range.upperBound) else {
            return false
        }
        let delimiter: UInt16
        switch kind {
        case .strong, .emphasis:
            delimiter = units[opening.lowerBound]
        case .strikethrough:
            delimiter = .tilde
        case .code:
            delimiter = .backtick
        case .link, .image, .atom:
            return true
        }
        return (Array(opening) + closing).allSatisfy { units.isDelimiter(delimiter, at: $0) }
    }

    /// Next to punctuation, the grammar leaves the outer tildes of `~~&amp;~~` out of the node.
    fileprivate func includingOuterTildes(in units: [UInt16], unlessPartOf spans: [InlineSpan]) -> InlineSpan {
        func isLoneTilde(_ offset: Int, next: Int) -> Bool {
            units.indices.contains(offset) && units[offset] == .tilde
                && !(units.indices.contains(next) && units[next] == .tilde)
                && !spans.contains { $0.kind == .strikethrough && $0.range.contains(offset) }
        }
        let outer = opening.lowerBound - 1..<closing.upperBound + 1
        guard kind == .strikethrough, opening.count == 1,
              isLoneTilde(outer.lowerBound, next: outer.lowerBound - 1),
              isLoneTilde(outer.upperBound - 1, next: outer.upperBound)
        else {
            return self
        }
        return InlineSpan(
            kind: kind,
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

extension [UInt16] {
    /// The keycap emoji `*️⃣` starts with a plain asterisk that must stay with the rest of the character.
    func isDelimiter(_ delimiter: UInt16, at offset: Int) -> Bool {
        self[offset] == delimiter && !continuesKeycap(at: offset + 1)
    }

    fileprivate func continuesKeycap(at offset: Int) -> Bool {
        offset < count && self[offset] == 0xFE0F
    }
}
