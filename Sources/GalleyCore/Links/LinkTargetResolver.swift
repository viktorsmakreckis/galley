import CTreeSitter
import Foundation

public enum ResolvedLinkTarget: Sendable, Equatable {
    case externalURL(URL)
    /// A heading in the same document. An empty slug (`[top](#)`) is the start of the document.
    case documentAnchor(slug: String)
    /// A percent-decoded path as written, and the heading to jump to once the file is open.
    case relativeFile(path: String, anchor: String?)
}

public struct ResolvedLink: Sendable, Equatable {
    /// The whole link in the source, brackets and destination included.
    public let range: UTF16Range
    public let target: ResolvedLinkTarget
    /// What the page shows for the link, without marks.
    public let displayText: String
}

public enum LinkTargetResolver {
    /// The innermost link whose source contains the character at `offset` and that leads somewhere.
    ///
    /// Bracketed text without a matching reference definition is prose in CommonMark, so it is
    /// skipped and an enclosing link still resolves.
    public static func link(
        at offset: UTF16CodeUnitOffset,
        in engine: DualGrammarEngine,
        references: LinkReferenceDefinitionIndex
    ) -> ResolvedLink? {
        guard let byte = engine.bridge.utf8Offset(for: offset, in: engine.buffer),
              let afterByte = UTF8ByteOffset(exact: byte.rawValue + 1),
              let character = UTF8ByteRange(lowerBound: byte, upperBound: afterByte),
              let descriptor = inlineContent(containing: character, in: engine)
        else {
            return nil
        }

        let included = LinkMarkup.includedRanges(of: descriptor)
        return engine.withInlineRoot(for: descriptor) { root -> ResolvedLink? in
            var innermost: ResolvedLink?
            SyntaxNode.forEachDescendant(of: root, in: character) { node in
                if let destination = destination(of: node, in: engine, included: included, references: references),
                   let target = target(forDestination: destination),
                   let range = engine.bridge.utf16Range(for: SyntaxNode.byteRange(of: node), in: engine.buffer)
                {
                    let text = displayText(of: node, in: engine, included: included)
                    innermost = ResolvedLink(range: range, target: target, displayText: text)
                }
                return true
            }
            return innermost
        } ?? nil
    }

    public static func target(forDestination rawDestination: String) -> ResolvedLinkTarget? {
        let destination = rawDestination.trimmingCharacters(in: .whitespacesAndNewlines)
        if destination.hasPrefix("#") {
            return .documentAnchor(slug: percentDecoded(destination.dropFirst()))
        }
        if destination.hasPrefix("//") {
            return externalURL("https:" + destination)
        }
        if hasScheme(destination) {
            return externalURL(destination)
        }

        let parts = destination.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let path = percentDecoded(parts[0])
        guard !path.isEmpty, !path.contains("\0") else {
            return nil
        }
        let anchor = parts.count > 1 && !parts[1].isEmpty ? percentDecoded(parts[1]) : nil
        return .relativeFile(path: path, anchor: anchor)
    }

    /// The heading an anchor names. Falls back to slugifying the anchor, so `#Setup Guide`
    /// finds the heading that `#setup-guide` names.
    public static func symbol(forAnchor anchor: String, in symbols: [DocumentSymbol]) -> DocumentSymbol? {
        if let exact = symbols.first(where: { $0.slug == anchor }) {
            return exact
        }
        let slug = DocumentSymbolExtractor.githubSlug(for: anchor)
        return symbols.first { $0.slug == slug }
    }

    private static func inlineContent(
        containing character: UTF8ByteRange,
        in engine: DualGrammarEngine
    ) -> InlineNodeDescriptor? {
        engine.withBlockTree { blockTree in
            var descriptor: InlineNodeDescriptor?
            SyntaxNode.forEachDescendant(of: blockTree.rootNode(), in: character) { node in
                if SyntaxNode.isType(node, "inline") || SyntaxNode.isType(node, "pipe_table_cell") {
                    descriptor = InlineNodeDescriptor.from(blockInlineNode: node)
                }
                return descriptor == nil
            }
            return descriptor
        }
    }

    private static func destination(
        of node: TSNode,
        in engine: DualGrammarEngine,
        included: [UTF8ByteRange],
        references: LinkReferenceDefinitionIndex
    ) -> String? {
        func text(of node: TSNode) -> String {
            LinkMarkup.text(of: node, in: engine.buffer, within: included)
        }
        func child(_ type: StaticString) -> TSNode? {
            SyntaxNode.namedChildren(of: node).first { SyntaxNode.isType($0, type) }
        }

        if SyntaxNode.isType(node, "inline_link") {
            return child("link_destination").map { LinkMarkup.destination(fromRaw: text(of: $0)) }
        }
        if SyntaxNode.isType(node, "full_reference_link")
            || SyntaxNode.isType(node, "collapsed_reference_link")
            || SyntaxNode.isType(node, "shortcut_link")
        {
            guard let label = LinkMarkup.label(ofReference: node) else {
                return nil
            }
            return references.definition(forLabel: text(of: label))?.destination
        }
        if SyntaxNode.isType(node, "uri_autolink") {
            return String(text(of: node).dropFirst().dropLast())
        }
        if SyntaxNode.isType(node, "email_autolink") {
            return "mailto:" + text(of: node).dropFirst().dropLast()
        }
        return nil
    }

    private static func displayText(of link: TSNode, in engine: DualGrammarEngine, included: [UTF8ByteRange]) -> String {
        guard let text = SyntaxNode.namedChildren(of: link).first(where: { SyntaxNode.isType($0, "link_text") }) else {
            return String(LinkMarkup.text(of: link, in: engine.buffer, within: included).dropFirst().dropLast())
        }
        return visibleText(of: text, in: engine, included: included)
    }

    private static func visibleText(of node: TSNode, in engine: DualGrammarEngine, included: [UTF8ByteRange]) -> String {
        var visible = ""
        var position = Int(ts_node_start_byte(node))
        func addText(upTo end: Int) {
            if position < end {
                visible += LinkMarkup.text(from: position, to: end, in: engine.buffer, within: included)
            }
        }
        for child in SyntaxNode.namedChildren(of: node) {
            addText(upTo: Int(ts_node_start_byte(child)))
            position = Int(ts_node_end_byte(child))
            if SyntaxNode.isType(child, "image") {
                let description = SyntaxNode.namedChildren(of: child).first { SyntaxNode.isType($0, "image_description") }
                visible += description.map { visibleText(of: $0, in: engine, included: included) } ?? ""
            } else if SyntaxNode.isType(child, "backslash_escape")
                || SyntaxNode.isType(child, "entity_reference")
                || SyntaxNode.isType(child, "numeric_character_reference")
            {
                visible += LinkMarkup.unescape(LinkMarkup.text(of: child, in: engine.buffer, within: included))
            } else if !SyntaxNode.isType(child, "emphasis_delimiter"), !SyntaxNode.isType(child, "code_span_delimiter"),
                      !SyntaxNode.isType(child, "html_tag")
            {
                visible += visibleText(of: child, in: engine, included: included)
            }
        }
        addText(upTo: Int(ts_node_end_byte(node)))
        return visible
    }

    private static func externalURL(_ address: String) -> ResolvedLinkTarget? {
        URL(string: withTwoSlashes(address)).map(ResolvedLinkTarget.externalURL)
    }

    /// Browsers find the host after any number of slashes and backslashes, also none. Written as `https://`, everyone
    /// reads the same host: the tip, the question and the app that opens the address.
    private static func withTwoSlashes(_ address: String) -> String {
        guard let scheme = address.range(of: "^https?:", options: [.regularExpression, .caseInsensitive]) else {
            return address
        }
        // Not by `Character`, because a mark after a slash would make another character of it.
        let rest = address.unicodeScalars[scheme.upperBound...].drop {
            "/\\".unicodeScalars.contains($0) || $0.properties.isWhitespace || $0.properties.isDefaultIgnorableCodePoint
        }
        return address[scheme] + "//" + String(rest)
    }

    /// CommonMark's scheme rule: a letter, then 1 to 31 letters, digits, `+`, `.` or `-`, then `:`.
    private static func hasScheme(_ destination: String) -> Bool {
        guard let colon = destination.utf8.firstIndex(of: UInt8(ascii: ":")) else {
            return false
        }
        let scheme = destination.utf8[..<colon]
        return (2...32).contains(scheme.count)
            && destination.first!.isLetter
            && scheme.allSatisfy { byte in
                switch byte {
                case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                     UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "+"), UInt8(ascii: "."), UInt8(ascii: "-"):
                    return true
                default:
                    return false
                }
            }
    }

    private static func percentDecoded(_ text: Substring) -> String {
        text.removingPercentEncoding ?? String(text)
    }
}
