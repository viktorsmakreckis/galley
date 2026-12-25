import CTreeSitter

/// Text in brackets that names a definition: `[label]`, `[label][]` or `[text][label]`, also in a picture.
public struct LinkReferenceUse: Sendable, Equatable {
    /// The paragraph, heading or table cell around it. The text of a link can start some lines before its label.
    public let text: UTF16Range
    public let table: UTF16Range?

    /// The uses of `labels` in the whole document, in order. `labels` are normalized.
    ///
    /// Goes through the text and not through the syntax, because the inline syntax of a long document is only known
    /// near the screen.
    public static func all(of labels: Set<String>, in engine: DualGrammarEngine) -> [LinkReferenceUse] {
        guard !labels.isEmpty else {
            return []
        }
        var uses: [LinkReferenceUse] = []
        for byte in positions(of: labels, in: engine.buffer) {
            if let use = use(at: byte, in: engine), use != uses.last {
                uses.append(use)
            }
        }
        return uses
    }

    private static func use(at byte: Int, in engine: DualGrammarEngine) -> LinkReferenceUse? {
        guard let bracket = LinkMarkup.byteRange(byte, byte + 1) else {
            return nil
        }
        func utf16Range(of node: TSNode) -> UTF16Range? {
            engine.bridge.utf16Range(for: SyntaxNode.byteRange(of: node), in: engine.buffer)
        }
        var text: UTF16Range?
        var table: UTF16Range?
        engine.withBlockTree { blockTree in
            SyntaxNode.forEachDescendant(of: blockTree.rootNode(), in: bracket) { node in
                if SyntaxNode.isType(node, "pipe_table") {
                    table = utf16Range(of: node)
                } else if SyntaxNode.isType(node, "inline") || SyntaxNode.isType(node, "pipe_table_cell") {
                    text = utf16Range(of: node)
                }
                return text == nil
            }
        }
        return text.map { LinkReferenceUse(text: $0, table: table) }
    }

    /// Where `[label]` stands, also in code and in definitions.
    private static func positions(of labels: Set<String>, in buffer: UTF8GapBuffer) -> [Int] {
        let firstBytes = Set(labels.compactMap(\.utf8.first))
        /// Most brackets hold something else, and one byte is enough to see that.
        func canStartLabel(_ byte: UInt8) -> Bool {
            let isLetter = (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
            return byte >= 0x80 || byte <= UInt8(ascii: " ") || firstBytes.contains(isLetter ? byte | 0x20 : byte)
        }

        var positions: [Int] = []
        var open: Int?
        var label: [UInt8] = []
        var isEscaped = false
        var position = 0
        buffer.withSegments { first, second in
            for segment in [first, second] {
                for byte in segment {
                    if isEscaped {
                        isEscaped = false
                        if open != nil {
                            label.append(byte)
                        }
                    } else if byte == UInt8(ascii: "[") {
                        open = position
                        label.removeAll(keepingCapacity: true)
                    } else if let start = open {
                        if byte == UInt8(ascii: "]") {
                            if matches(label, labels) {
                                positions.append(start)
                            }
                            open = nil
                        } else if label.isEmpty && !canStartLabel(byte) || label.count > 4_000 {
                            open = nil
                        } else {
                            label.append(byte)
                            isEscaped = byte == UInt8(ascii: "\\")
                        }
                    } else {
                        isEscaped = byte == UInt8(ascii: "\\")
                    }
                    position += 1
                }
            }
        }
        return positions
    }

    private static func matches(_ bytes: [UInt8], _ labels: Set<String>) -> Bool {
        let raw = String(decoding: bytes, as: UTF8.self)
        if labels.contains(LinkMarkup.normalizedLabel(raw)) {
            return true
        }
        guard bytes.contains(UInt8(ascii: "\n")) else {
            return false
        }
        // In a quote, every line of the label starts with the marks of the quote.
        let lines = raw.split(whereSeparator: \.isNewline).map { $0.drop { $0 == ">" || $0 == " " || $0 == "\t" } }
        return labels.contains(LinkMarkup.normalizedLabel(lines.joined(separator: " ")))
    }
}
