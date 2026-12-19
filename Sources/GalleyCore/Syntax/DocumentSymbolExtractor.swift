import CTreeSitter
import CTreeSitterMarkdownInline
import Foundation

public enum HeadingKind: String, Sendable, Equatable, Hashable, Codable {
    case atx
    case setext
}

/// A heading outline entry with raw title, deduplicated GitHub anchor slug, and UTF-8/UTF-16 spans.
public struct DocumentSymbol: Sendable, Equatable, Hashable, Codable {
    public let kind: HeadingKind
    public let level: Int
    public let title: String
    public let slug: String
    public let line: DocumentLineIndex
    public let utf8Range: UTF8ByteRange
    public let contentUTF8Range: UTF8ByteRange
    public let utf16Range: UTF16Range
    public let contentUTF16Range: UTF16Range

    public init(
        kind: HeadingKind,
        level: Int,
        title: String,
        slug: String,
        line: DocumentLineIndex,
        utf8Range: UTF8ByteRange,
        contentUTF8Range: UTF8ByteRange,
        utf16Range: UTF16Range,
        contentUTF16Range: UTF16Range
    ) {
        self.kind = kind
        self.level = level
        self.title = title
        self.slug = slug
        self.line = line
        self.utf8Range = utf8Range
        self.contentUTF8Range = contentUTF8Range
        self.utf16Range = utf16Range
        self.contentUTF16Range = contentUTF16Range
    }
}

public enum DocumentSymbolExtractor {
    public static func extract(from engine: DualGrammarEngine) -> [DocumentSymbol] {
        var usedSlugs: Set<String> = []
        var symbols: [DocumentSymbol] = []

        engine.withBlockTree { blockTree in
            let root = blockTree.rootNode()
            SyntaxNode.forEachDescendant(of: root, in: nil) { node in
                if SyntaxNode.isType(node, "atx_heading") {
                    if let symbol = extractATXHeading(node, engine: engine, usedSlugs: &usedSlugs) {
                        symbols.append(symbol)
                    }
                    return false
                }
                if SyntaxNode.isType(node, "setext_heading") {
                    if let symbol = extractSetextHeading(node, engine: engine, usedSlugs: &usedSlugs) {
                        symbols.append(symbol)
                    }
                    return false
                }
                if isNonHeadingContainer(node) {
                    return false
                }
                return true
            }
        }

        return symbols
    }

    /// Generates a GitHub-style anchor slug from raw heading text, stripping inline Markdown
    /// delimiters without deduplication.
    public static func githubSlug(for rawHeadingTitle: String) -> String {
        guard containsInlineDelimiterTrigger(rawHeadingTitle) else {
            return slugifyPlainText(rawHeadingTitle)
        }
        let tempBuffer = UTF8GapBuffer(rawHeadingTitle)
        guard !tempBuffer.isEmpty, let inlineLang = tree_sitter_markdown_inline() else {
            return slugifyPlainText(rawHeadingTitle)
        }
        let parser = ManagedTSParser(language: inlineLang)
        guard let tree = parser.parse(buffer: tempBuffer) else {
            return slugifyPlainText(rawHeadingTitle)
        }
        let plain = renderPlainText(
            node: tree.rootNode(),
            allowedRanges: [tempBuffer.fullRange],
            buffer: tempBuffer
        )
        return slugifyPlainText(plain)
    }

    private static func isNonHeadingContainer(_ node: TSNode) -> Bool {
        SyntaxNode.isType(node, "fenced_code_block")
            || SyntaxNode.isType(node, "indented_code_block")
            || SyntaxNode.isType(node, "html_block")
            || SyntaxNode.isType(node, "minus_metadata")
            || SyntaxNode.isType(node, "plus_metadata")
            || SyntaxNode.isType(node, "link_reference_definition")
            || SyntaxNode.isType(node, "pipe_table")
            || SyntaxNode.isType(node, "paragraph")
            || SyntaxNode.isType(node, "thematic_break")
    }

    private static func extractATXHeading(
        _ node: TSNode,
        engine: DualGrammarEngine,
        usedSlugs: inout Set<String>
    ) -> DocumentSymbol? {
        var level: Int?
        var markerNode: TSNode?
        var inlineNode: TSNode?

        let childCount = ts_node_named_child_count(node)
        for index in 0..<childCount {
            let child = ts_node_named_child(node, index)
            if let detectedLevel = atxLevel(for: child) {
                level = detectedLevel
                markerNode = child
            } else if SyntaxNode.isType(child, "inline") {
                inlineNode = child
            }
        }

        guard let headingLevel = level else {
            return nil
        }

        let headingUTF8Range = SyntaxNode.byteRange(of: node)
        let line = DocumentLineIndex(ts_node_start_point(node).row)

        let rawContentRange: UTF8ByteRange
        let title: String
        let plainTextForSlug: String

        if let inline = inlineNode {
            let inlineRange = SyntaxNode.byteRange(of: inline)
            let trimmed = trimATXHeadingBytes(in: inlineRange, buffer: engine.buffer)
            rawContentRange = trimmed.range
            title = trimmed.text
            plainTextForSlug = plainHeadingText(
                rawTitle: title,
                inlineNode: inline,
                trimmedRange: trimmed.range,
                engine: engine
            )
        } else {
            let emptyOffset = markerNode.map { UTF8ByteOffset(ts_node_end_byte($0)) } ?? headingUTF8Range.upperBound
            rawContentRange = UTF8ByteRange(emptyAt: emptyOffset)
            title = ""
            plainTextForSlug = ""
        }

        guard let utf16Range = engine.bridge.utf16Range(for: headingUTF8Range, in: engine.buffer),
              let contentUTF16Range = engine.bridge.utf16Range(for: rawContentRange, in: engine.buffer)
        else {
            return nil
        }

        let slug = deduplicateSlug(slugifyPlainText(plainTextForSlug), usedSlugs: &usedSlugs)

        return DocumentSymbol(
            kind: .atx,
            level: headingLevel,
            title: title,
            slug: slug,
            line: line,
            utf8Range: headingUTF8Range,
            contentUTF8Range: rawContentRange,
            utf16Range: utf16Range,
            contentUTF16Range: contentUTF16Range
        )
    }

    private static func extractSetextHeading(
        _ node: TSNode,
        engine: DualGrammarEngine,
        usedSlugs: inout Set<String>
    ) -> DocumentSymbol? {
        var level: Int?
        var paragraphNode: TSNode?

        let childCount = ts_node_named_child_count(node)
        for index in 0..<childCount {
            let child = ts_node_named_child(node, index)
            if SyntaxNode.isType(child, "setext_h1_underline") {
                level = 1
            } else if SyntaxNode.isType(child, "setext_h2_underline") {
                level = 2
            } else if SyntaxNode.isType(child, "paragraph") {
                paragraphNode = child
            }
        }

        guard let headingLevel = level else {
            return nil
        }

        let headingUTF8Range = SyntaxNode.byteRange(of: node)
        let line = DocumentLineIndex(ts_node_start_point(node).row)

        var inlineNode: TSNode?
        if let paragraph = paragraphNode {
            let pCount = ts_node_named_child_count(paragraph)
            for idx in 0..<pCount {
                let child = ts_node_named_child(paragraph, idx)
                if SyntaxNode.isType(child, "inline") {
                    inlineNode = child
                    break
                }
            }
        }

        let contentUTF8Range: UTF8ByteRange
        let title: String
        let plainTextForSlug: String

        if let inline = inlineNode {
            let extracted = extractSetextInlineContent(inline, buffer: engine.buffer)
            contentUTF8Range = extracted.range
            title = extracted.text
            plainTextForSlug = plainHeadingText(
                rawTitle: title,
                inlineNode: inline,
                trimmedRange: extracted.range,
                engine: engine
            )
        } else {
            contentUTF8Range = UTF8ByteRange(emptyAt: headingUTF8Range.lowerBound)
            title = ""
            plainTextForSlug = ""
        }

        guard let utf16Range = engine.bridge.utf16Range(for: headingUTF8Range, in: engine.buffer),
              let contentUTF16Range = engine.bridge.utf16Range(for: contentUTF8Range, in: engine.buffer)
        else {
            return nil
        }

        let slug = deduplicateSlug(slugifyPlainText(plainTextForSlug), usedSlugs: &usedSlugs)

        return DocumentSymbol(
            kind: .setext,
            level: headingLevel,
            title: title,
            slug: slug,
            line: line,
            utf8Range: headingUTF8Range,
            contentUTF8Range: contentUTF8Range,
            utf16Range: utf16Range,
            contentUTF16Range: contentUTF16Range
        )
    }

    private static func atxLevel(for node: TSNode) -> Int? {
        if SyntaxNode.isType(node, "atx_h1_marker") { return 1 }
        if SyntaxNode.isType(node, "atx_h2_marker") { return 2 }
        if SyntaxNode.isType(node, "atx_h3_marker") { return 3 }
        if SyntaxNode.isType(node, "atx_h4_marker") { return 4 }
        if SyntaxNode.isType(node, "atx_h5_marker") { return 5 }
        if SyntaxNode.isType(node, "atx_h6_marker") { return 6 }
        return nil
    }

    private static func trimATXHeadingBytes(
        in inlineRange: UTF8ByteRange,
        buffer: UTF8GapBuffer
    ) -> (range: UTF8ByteRange, text: String) {
        guard let rawBytes = buffer.bytes(in: inlineRange), !rawBytes.isEmpty else {
            return (UTF8ByteRange(emptyAt: inlineRange.lowerBound), "")
        }

        var start = 0
        var end = rawBytes.count

        while start < end && isASCIISpaceOrTab(rawBytes[start]) {
            start += 1
        }
        while end > start && isASCIIWhitespaceOrLineBreak(rawBytes[end - 1]) {
            end -= 1
        }

        var hashEnd = end
        while hashEnd > start && rawBytes[hashEnd - 1] == UInt8(ascii: "#") {
            hashEnd -= 1
        }
        if hashEnd < end {
            if hashEnd == start {
                end = start
            } else if isASCIISpaceOrTab(rawBytes[hashEnd - 1]) {
                end = hashEnd
                while end > start && isASCIISpaceOrTab(rawBytes[end - 1]) {
                    end -= 1
                }
            }
        }

        let trimmedStartOffset = UTF8ByteOffset(exact: inlineRange.lowerBound.rawValue + start) ?? inlineRange.lowerBound
        let trimmedRange = UTF8ByteRange(location: trimmedStartOffset, length: end - start)
            ?? UTF8ByteRange(emptyAt: trimmedStartOffset)
        let text = start < end ? String(decoding: rawBytes[start..<end], as: UTF8.self) : ""
        return (trimmedRange, text)
    }

    private static func extractSetextInlineContent(
        _ inlineNode: TSNode,
        buffer: UTF8GapBuffer
    ) -> (range: UTF8ByteRange, text: String) {
        let inlineRange = SyntaxNode.byteRange(of: inlineNode)
        let namedChildCount = ts_node_named_child_count(inlineNode)

        var segments: [UTF8ByteRange] = []
        var cursor = inlineRange.lowerBound.rawValue
        for idx in 0..<namedChildCount {
            let child = ts_node_named_child(inlineNode, idx)
            guard SyntaxNode.isType(child, "block_continuation") else {
                continue
            }
            let childStart = Int(ts_node_start_byte(child))
            let childEnd = Int(ts_node_end_byte(child))
            if childStart > cursor,
               let startOff = UTF8ByteOffset(exact: cursor),
               let endOff = UTF8ByteOffset(exact: childStart),
               let seg = UTF8ByteRange(lowerBound: startOff, upperBound: endOff)
            {
                segments.append(seg)
            }
            cursor = max(cursor, childEnd)
        }
        if inlineRange.upperBound.rawValue > cursor,
           let startOff = UTF8ByteOffset(exact: cursor),
           let seg = UTF8ByteRange(lowerBound: startOff, upperBound: inlineRange.upperBound)
        {
            segments.append(seg)
        }

        var combinedBytes: [UInt8] = []
        combinedBytes.reserveCapacity(inlineRange.length)
        for seg in segments {
            if let bytes = buffer.bytes(in: seg) {
                combinedBytes.append(contentsOf: bytes)
            }
        }

        var normalizedLines: [String] = []
        var lineStart = 0
        var i = 0
        while i <= combinedBytes.count {
            if i == combinedBytes.count || combinedBytes[i] == 0x0A {
                var s = lineStart
                var e = i
                if e > s && combinedBytes[e - 1] == 0x0D {
                    e -= 1
                }
                while s < e && isASCIISpaceOrTab(combinedBytes[s]) {
                    s += 1
                }
                while e > s && isASCIISpaceOrTab(combinedBytes[e - 1]) {
                    e -= 1
                }
                if s < e {
                    normalizedLines.append(String(decoding: combinedBytes[s..<e], as: UTF8.self))
                }
                lineStart = i + 1
            }
            i += 1
        }

        let trimmedText = normalizedLines.joined(separator: " ")

        var rangeStart = inlineRange.lowerBound.rawValue
        var rangeEnd = inlineRange.upperBound.rawValue
        if let rawInline = buffer.bytes(in: inlineRange) {
            var s = 0
            var e = rawInline.count
            while s < e && isASCIIWhitespaceOrLineBreak(rawInline[s]) {
                s += 1
            }
            while e > s && isASCIIWhitespaceOrLineBreak(rawInline[e - 1]) {
                e -= 1
            }
            rangeStart = inlineRange.lowerBound.rawValue + s
            rangeEnd = inlineRange.lowerBound.rawValue + e
        }
        let startOff = UTF8ByteOffset(exact: rangeStart) ?? inlineRange.lowerBound
        let endOff = UTF8ByteOffset(exact: max(rangeStart, rangeEnd)) ?? startOff
        let trimmedRange = UTF8ByteRange(lowerBound: startOff, upperBound: endOff) ?? UTF8ByteRange(emptyAt: startOff)

        return (trimmedRange, trimmedText)
    }

    private static func plainHeadingText(
        rawTitle: String,
        inlineNode: TSNode,
        trimmedRange: UTF8ByteRange,
        engine: DualGrammarEngine
    ) -> String {
        guard containsInlineDelimiterTrigger(rawTitle) else {
            return rawTitle
        }
        let descriptor = InlineNodeDescriptor.from(blockInlineNode: inlineNode)
        let allowedRanges = absoluteAllowedRanges(for: descriptor, clippedTo: trimmedRange)
        guard let stripped = engine.withInlineRoot(for: descriptor, { inlineRoot in
            renderPlainText(
                node: inlineRoot,
                allowedRanges: allowedRanges,
                buffer: engine.buffer
            )
        }) else {
            return rawTitle
        }
        return stripped
    }

    private static func absoluteAllowedRanges(
        for descriptor: InlineNodeDescriptor,
        clippedTo clipRange: UTF8ByteRange
    ) -> [UTF8ByteRange] {
        guard !descriptor.relativeIncludedRanges.isEmpty else {
            return [clipRange]
        }
        let base = descriptor.byteRange.lowerBound.rawValue
        var ranges: [UTF8ByteRange] = []
        ranges.reserveCapacity(descriptor.relativeIncludedRanges.count)
        for rel in descriptor.relativeIncludedRanges {
            let absStart = max(base + rel.byteRange.lowerBound.rawValue, clipRange.lowerBound.rawValue)
            let absEnd = min(base + rel.byteRange.upperBound.rawValue, clipRange.upperBound.rawValue)
            if absStart < absEnd,
               let startOff = UTF8ByteOffset(exact: absStart),
               let endOff = UTF8ByteOffset(exact: absEnd),
               let range = UTF8ByteRange(lowerBound: startOff, upperBound: endOff)
            {
                ranges.append(range)
            }
        }
        return ranges
    }

    private static func containsInlineDelimiterTrigger(_ text: String) -> Bool {
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "*"), UInt8(ascii: "_"), UInt8(ascii: "`"),
                 UInt8(ascii: "["), UInt8(ascii: "]"), UInt8(ascii: "~"),
                 UInt8(ascii: "\\"), UInt8(ascii: "<"), UInt8(ascii: "!"):
                return true
            default:
                continue
            }
        }
        return false
    }

    private static func renderPlainText(
        node: TSNode,
        allowedRanges: [UTF8ByteRange],
        buffer: UTF8GapBuffer
    ) -> String {
        guard !allowedRanges.isEmpty else {
            return ""
        }
        var bytes: [UInt8] = []
        let totalCapacity = allowedRanges.reduce(0) { $0 + $1.length }
        bytes.reserveCapacity(totalCapacity)
        appendPlainBytes(of: node, allowedRanges: allowedRanges, buffer: buffer, into: &bytes)
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func appendPlainBytes(
        of node: TSNode,
        allowedRanges: [UTF8ByteRange],
        buffer: UTF8GapBuffer,
        into out: inout [UInt8]
    ) {
        let nodeStart = Int(ts_node_start_byte(node))
        let nodeEnd = Int(ts_node_end_byte(node))
        guard let firstAllowed = allowedRanges.first, let lastAllowed = allowedRanges.last else {
            return
        }
        if nodeEnd <= firstAllowed.lowerBound.rawValue || nodeStart >= lastAllowed.upperBound.rawValue {
            return
        }

        if SyntaxNode.isType(node, "emphasis_delimiter")
            || SyntaxNode.isType(node, "code_span_delimiter")
            || SyntaxNode.isType(node, "latex_span_delimiter")
            || SyntaxNode.isType(node, "link_destination")
            || SyntaxNode.isType(node, "link_title")
            || SyntaxNode.isType(node, "link_label")
            || SyntaxNode.isType(node, "html_tag")
        {
            return
        }

        if SyntaxNode.isType(node, "backslash_escape") {
            if nodeStart + 1 < nodeEnd {
                appendAllowedRange((nodeStart + 1)..<nodeEnd, allowedRanges: allowedRanges, buffer: buffer, into: &out)
            }
            return
        }

        if SyntaxNode.isType(node, "inline_link")
            || SyntaxNode.isType(node, "full_reference_link")
            || SyntaxNode.isType(node, "collapsed_reference_link")
            || SyntaxNode.isType(node, "shortcut_link")
        {
            let count = ts_node_named_child_count(node)
            for idx in 0..<count {
                let child = ts_node_named_child(node, idx)
                if SyntaxNode.isType(child, "link_text") {
                    appendPlainBytes(of: child, allowedRanges: allowedRanges, buffer: buffer, into: &out)
                }
            }
            return
        }

        if SyntaxNode.isType(node, "image") {
            let count = ts_node_named_child_count(node)
            for idx in 0..<count {
                let child = ts_node_named_child(node, idx)
                if SyntaxNode.isType(child, "image_description") {
                    appendPlainBytes(of: child, allowedRanges: allowedRanges, buffer: buffer, into: &out)
                }
            }
            return
        }

        let childCount = ts_node_child_count(node)
        if childCount == 0 {
            if !ts_node_is_named(node) && isAnonymousDelimiterToken(node) {
                return
            }
            if nodeStart < nodeEnd {
                appendAllowedRange(nodeStart..<nodeEnd, allowedRanges: allowedRanges, buffer: buffer, into: &out)
            }
            return
        }

        var cursor = nodeStart
        for idx in 0..<childCount {
            let child = ts_node_child(node, idx)
            let childStart = Int(ts_node_start_byte(child))
            let childEnd = Int(ts_node_end_byte(child))
            if childStart > cursor {
                appendAllowedRange(cursor..<childStart, allowedRanges: allowedRanges, buffer: buffer, into: &out)
            }
            appendPlainBytes(of: child, allowedRanges: allowedRanges, buffer: buffer, into: &out)
            cursor = max(cursor, childEnd)
        }
        if nodeEnd > cursor {
            appendAllowedRange(cursor..<nodeEnd, allowedRanges: allowedRanges, buffer: buffer, into: &out)
        }
    }

    private static func appendAllowedRange(
        _ rawRange: Range<Int>,
        allowedRanges: [UTF8ByteRange],
        buffer: UTF8GapBuffer,
        into out: inout [UInt8]
    ) {
        for allowed in allowedRanges {
            let clampedStart = max(rawRange.lowerBound, allowed.lowerBound.rawValue)
            let clampedEnd = min(rawRange.upperBound, allowed.upperBound.rawValue)
            guard clampedStart < clampedEnd,
                  let startOff = UTF8ByteOffset(exact: clampedStart),
                  let endOff = UTF8ByteOffset(exact: clampedEnd),
                  let range = UTF8ByteRange(lowerBound: startOff, upperBound: endOff),
                  let slice = buffer.bytes(in: range)
            else {
                continue
            }
            out.append(contentsOf: slice)
        }
    }

    private static func isAnonymousDelimiterToken(_ node: TSNode) -> Bool {
        let parent = ts_node_parent(node)
        guard !ts_node_is_null(parent) else {
            return false
        }
        if SyntaxNode.isType(parent, "strikethrough") && SyntaxNode.isType(node, "~") {
            return true
        }
        if SyntaxNode.isType(parent, "emphasis") || SyntaxNode.isType(parent, "strong_emphasis") {
            return SyntaxNode.isType(node, "*") || SyntaxNode.isType(node, "_")
        }
        return false
    }

    private static func slugifyPlainText(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var result = ""
        result.reserveCapacity(trimmed.count)

        for scalar in trimmed.unicodeScalars {
            if scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" {
                result.append("-")
            } else if scalar == "-" || scalar == "_" {
                result.append(Character(scalar))
            } else {
                let category = scalar.properties.generalCategory
                switch category {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter,
                     .modifierLetter, .otherLetter,
                     .decimalNumber, .letterNumber, .otherNumber,
                     .nonspacingMark, .spacingMark, .enclosingMark:
                    result.append(Character(scalar))
                default:
                    continue
                }
            }
        }
        return result
    }

    private static func deduplicateSlug(_ base: String, usedSlugs: inout Set<String>) -> String {
        if usedSlugs.insert(base).inserted {
            return base
        }
        var counter = 1
        while true {
            let candidate = "\(base)-\(counter)"
            if usedSlugs.insert(candidate).inserted {
                return candidate
            }
            counter += 1
        }
    }

    @inline(__always)
    private static func isASCIISpaceOrTab(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09
    }

    @inline(__always)
    private static func isASCIIWhitespaceOrLineBreak(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }
}
