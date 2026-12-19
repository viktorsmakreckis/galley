enum PlainTextRenderer {
    static func render(_ document: RichTextDocument) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(max(128, document.blocks.count * 80))
        renderBlocks(document.blocks, indentLevel: 0, separator: "\n\n", into: &out)
        return String(decoding: out, as: UTF8.self)
    }

    static func render(inlines: [RichTextInline]) -> String {
        var out: [UInt8] = []
        renderInlines(inlines, into: &out)
        return String(decoding: out, as: UTF8.self)
    }

    private static func renderBlocks(
        _ blocks: [RichTextBlock],
        indentLevel: Int,
        separator: String,
        into out: inout [UInt8]
    ) {
        var wroteAny = false
        for block in blocks {
            var blockOut: [UInt8] = []
            renderBlock(block, indentLevel: indentLevel, leadingPrefix: nil, into: &blockOut)
            if blockOut.isEmpty {
                continue
            }
            if wroteAny {
                out.append(contentsOf: separator.utf8)
            }
            out.append(contentsOf: blockOut)
            wroteAny = true
        }
    }

    private static func renderBlock(
        _ block: RichTextBlock,
        indentLevel: Int,
        leadingPrefix: String?,
        into out: inout [UInt8]
    ) {
        switch block {
        case .heading(_, let content), .paragraph(let content):
            appendIndent(indentLevel, into: &out)
            if let leadingPrefix {
                out.append(contentsOf: leadingPrefix.utf8)
            }
            renderInlines(content, into: &out)

        case .codeBlock(_, let code):
            if let leadingPrefix {
                appendIndent(indentLevel, into: &out)
                out.append(contentsOf: leadingPrefix.utf8)
                out.append(UInt8(ascii: "\n"))
            }
            if indentLevel == 0 {
                out.append(contentsOf: code.utf8)
            } else {
                let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
                for (idx, line) in lines.enumerated() {
                    if idx > 0 {
                        out.append(UInt8(ascii: "\n"))
                    }
                    appendIndent(indentLevel, into: &out)
                    out.append(contentsOf: line.utf8)
                }
            }

        case .blockQuote(let innerBlocks):
            if let leadingPrefix {
                appendIndent(indentLevel, into: &out)
                out.append(contentsOf: leadingPrefix.utf8)
                out.append(UInt8(ascii: "\n"))
            }
            renderBlocks(innerBlocks, indentLevel: indentLevel, separator: "\n\n", into: &out)

        case .list(let kind, let items):
            if let leadingPrefix {
                appendIndent(indentLevel, into: &out)
                out.append(contentsOf: leadingPrefix.utf8)
                out.append(UInt8(ascii: "\n"))
            }
            var wroteItem = false
            for (index, item) in items.enumerated() {
                let marker: String
                switch item.taskState {
                case .checked:
                    marker = "☑ "
                case .unchecked:
                    marker = "☐ "
                case nil:
                    switch kind {
                    case .unordered:
                        marker = "• "
                    case .ordered(let start):
                        marker = "\(start + index). "
                    }
                }

                if wroteItem {
                    out.append(UInt8(ascii: "\n"))
                }
                wroteItem = true

                if item.blocks.isEmpty {
                    appendIndent(indentLevel, into: &out)
                    out.append(contentsOf: marker.utf8)
                } else {
                    renderBlock(item.blocks[0], indentLevel: indentLevel, leadingPrefix: marker, into: &out)
                    if item.blocks.count > 1 {
                        for child in item.blocks.dropFirst() {
                            out.append(UInt8(ascii: "\n"))
                            renderBlock(child, indentLevel: indentLevel + 1, leadingPrefix: nil, into: &out)
                        }
                    }
                }
            }

        case .thematicBreak:
            appendIndent(indentLevel, into: &out)
            out.append(contentsOf: "———".utf8)

        case .table(let headers, let rows):
            if let leadingPrefix {
                appendIndent(indentLevel, into: &out)
                out.append(contentsOf: leadingPrefix.utf8)
                out.append(UInt8(ascii: "\n"))
            }
            var wroteRow = false
            if !headers.isEmpty {
                appendIndent(indentLevel, into: &out)
                for (colIdx, cell) in headers.enumerated() {
                    if colIdx > 0 {
                        out.append(UInt8(ascii: "\t"))
                    }
                    renderInlines(cell, into: &out)
                }
                wroteRow = true
            }
            for row in rows {
                if wroteRow {
                    out.append(UInt8(ascii: "\n"))
                }
                appendIndent(indentLevel, into: &out)
                for (colIdx, cell) in row.enumerated() {
                    if colIdx > 0 {
                        out.append(UInt8(ascii: "\t"))
                    }
                    renderInlines(cell, into: &out)
                }
                wroteRow = true
            }
        }
    }

    private static func renderInlines(_ inlines: [RichTextInline], into out: inout [UInt8]) {
        for inline in inlines {
            switch inline {
            case .text(let value), .code(let value):
                out.append(contentsOf: value.utf8)

            case .emphasis(let inner), .strong(let inner), .strikethrough(let inner), .link(_, _, let inner):
                renderInlines(inner, into: &out)

            case .image(_, let altText):
                out.append(contentsOf: altText.utf8)

            case .lineBreak(let hard):
                out.append(hard ? UInt8(ascii: "\n") : UInt8(ascii: " "))
            }
        }
    }

    @inline(__always)
    private static func appendIndent(_ level: Int, into out: inout [UInt8]) {
        guard level > 0 else {
            return
        }
        for _ in 0..<level {
            out.append(UInt8(ascii: " "))
            out.append(UInt8(ascii: " "))
        }
    }
}
