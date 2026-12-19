enum HTMLRenderer {
    private static let documentPrefix: [UInt8] = Array(
        "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body>".utf8
    )
    private static let documentSuffix: [UInt8] = Array("</body></html>".utf8)
    private static let escapedAmp: [UInt8] = Array("&amp;".utf8)
    private static let escapedLt: [UInt8] = Array("&lt;".utf8)
    private static let escapedGt: [UInt8] = Array("&gt;".utf8)
    private static let escapedQuot: [UInt8] = Array("&quot;".utf8)
    private static let escapedApos: [UInt8] = Array("&#39;".utf8)
    private static let checkedPrefix: [UInt8] = Array("☑ ".utf8)
    private static let uncheckedPrefix: [UInt8] = Array("☐ ".utf8)

    static func render(_ document: RichTextDocument) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(max(256, document.blocks.count * 128))
        out.append(contentsOf: documentPrefix)
        renderBlocks(document.blocks, into: &out)
        out.append(contentsOf: documentSuffix)
        return String(decoding: out, as: UTF8.self)
    }

    private static func renderBlocks(_ blocks: [RichTextBlock], into out: inout [UInt8]) {
        for block in blocks {
            renderBlock(block, into: &out)
        }
    }

    private static func renderBlock(_ block: RichTextBlock, into out: inout [UInt8]) {
        switch block {
        case .heading(let level, let content):
            let clamped = min(max(level, 1), 6)
            let digit = UInt8(ascii: "0") + UInt8(clamped)
            out.append(UInt8(ascii: "<"))
            out.append(UInt8(ascii: "h"))
            out.append(digit)
            out.append(UInt8(ascii: ">"))
            renderInlines(content, into: &out)
            out.append(UInt8(ascii: "<"))
            out.append(UInt8(ascii: "/"))
            out.append(UInt8(ascii: "h"))
            out.append(digit)
            out.append(UInt8(ascii: ">"))

        case .paragraph(let content):
            appendLiteral("<p>", into: &out)
            renderInlines(content, into: &out)
            appendLiteral("</p>", into: &out)

        case .codeBlock(let language, let code):
            if let language, !language.isEmpty {
                appendLiteral("<pre><code class=\"language-", into: &out)
                appendEscaped(language, into: &out)
                appendLiteral("\">", into: &out)
            } else {
                appendLiteral("<pre><code>", into: &out)
            }
            appendEscaped(code, into: &out)
            appendLiteral("</code></pre>", into: &out)

        case .blockQuote(let innerBlocks):
            appendLiteral("<blockquote>", into: &out)
            renderBlocks(innerBlocks, into: &out)
            appendLiteral("</blockquote>", into: &out)

        case .list(let kind, let items):
            switch kind {
            case .unordered:
                appendLiteral("<ul>", into: &out)
            case .ordered(let start):
                if start == 1 {
                    appendLiteral("<ol>", into: &out)
                } else {
                    appendLiteral("<ol start=\"", into: &out)
                    appendLiteral(String(start), into: &out)
                    appendLiteral("\">", into: &out)
                }
            }
            for item in items {
                renderListItem(item, into: &out)
            }
            switch kind {
            case .unordered:
                appendLiteral("</ul>", into: &out)
            case .ordered:
                appendLiteral("</ol>", into: &out)
            }

        case .thematicBreak:
            appendLiteral("<hr>", into: &out)

        case .table(let headers, let rows):
            appendLiteral("<table>", into: &out)
            if !headers.isEmpty {
                appendLiteral("<thead><tr>", into: &out)
                for cell in headers {
                    appendLiteral("<th>", into: &out)
                    renderInlines(cell, into: &out)
                    appendLiteral("</th>", into: &out)
                }
                appendLiteral("</tr></thead>", into: &out)
            }
            if !rows.isEmpty {
                appendLiteral("<tbody>", into: &out)
                for row in rows {
                    appendLiteral("<tr>", into: &out)
                    for cell in row {
                        appendLiteral("<td>", into: &out)
                        renderInlines(cell, into: &out)
                        appendLiteral("</td>", into: &out)
                    }
                    appendLiteral("</tr>", into: &out)
                }
                appendLiteral("</tbody>", into: &out)
            }
            appendLiteral("</table>", into: &out)
        }
    }

    private static func renderListItem(_ item: RichTextListItem, into out: inout [UInt8]) {
        appendLiteral("<li>", into: &out)
        let prefix: [UInt8]? = switch item.taskState {
        case .checked: checkedPrefix
        case .unchecked: uncheckedPrefix
        case nil: nil
        }

        if item.blocks.count == 1, case .paragraph(let inlines) = item.blocks[0] {
            if let prefix {
                out.append(contentsOf: prefix)
            }
            renderInlines(inlines, into: &out)
        } else if item.blocks.isEmpty {
            if let prefix {
                out.append(contentsOf: prefix)
            }
        } else if let prefix, case .paragraph(let firstInlines) = item.blocks[0] {
            appendLiteral("<p>", into: &out)
            out.append(contentsOf: prefix)
            renderInlines(firstInlines, into: &out)
            appendLiteral("</p>", into: &out)
            if item.blocks.count > 1 {
                renderBlocks(Array(item.blocks.dropFirst()), into: &out)
            }
        } else {
            if let prefix {
                out.append(contentsOf: prefix)
            }
            renderBlocks(item.blocks, into: &out)
        }
        appendLiteral("</li>", into: &out)
    }

    private static func renderInlines(_ inlines: [RichTextInline], into out: inout [UInt8]) {
        for inline in inlines {
            switch inline {
            case .text(let value):
                appendEscaped(value, into: &out)

            case .emphasis(let inner):
                appendLiteral("<em>", into: &out)
                renderInlines(inner, into: &out)
                appendLiteral("</em>", into: &out)

            case .strong(let inner):
                appendLiteral("<strong>", into: &out)
                renderInlines(inner, into: &out)
                appendLiteral("</strong>", into: &out)

            case .strikethrough(let inner):
                appendLiteral("<del>", into: &out)
                renderInlines(inner, into: &out)
                appendLiteral("</del>", into: &out)

            case .code(let value):
                appendLiteral("<code>", into: &out)
                appendEscaped(value, into: &out)
                appendLiteral("</code>", into: &out)

            case .link(let destination, let title, let content):
                if let safeURL = ClipboardURLSanitizer.sanitize(destination) {
                    appendLiteral("<a href=\"", into: &out)
                    appendEscaped(safeURL, into: &out)
                    if let title, !title.isEmpty {
                        appendLiteral("\" title=\"", into: &out)
                        appendEscaped(title, into: &out)
                    }
                    appendLiteral("\">", into: &out)
                    renderInlines(content, into: &out)
                    appendLiteral("</a>", into: &out)
                } else {
                    renderInlines(content, into: &out)
                }

            case .image(let source, let altText):
                if let safeURL = ClipboardURLSanitizer.sanitize(source) {
                    appendLiteral("<img src=\"", into: &out)
                    appendEscaped(safeURL, into: &out)
                    appendLiteral("\" alt=\"", into: &out)
                    appendEscaped(altText, into: &out)
                    appendLiteral("\">", into: &out)
                } else {
                    appendEscaped(altText, into: &out)
                }

            case .lineBreak(let hard):
                if hard {
                    appendLiteral("<br>", into: &out)
                } else {
                    out.append(UInt8(ascii: "\n"))
                }
            }
        }
    }

    @inline(__always)
    private static func appendLiteral(_ literal: String, into out: inout [UInt8]) {
        out.append(contentsOf: literal.utf8)
    }

    private static func appendEscaped(_ text: String, into out: inout [UInt8]) {
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "&"):
                out.append(contentsOf: escapedAmp)
            case UInt8(ascii: "<"):
                out.append(contentsOf: escapedLt)
            case UInt8(ascii: ">"):
                out.append(contentsOf: escapedGt)
            case UInt8(ascii: "\""):
                out.append(contentsOf: escapedQuot)
            case UInt8(ascii: "'"):
                out.append(contentsOf: escapedApos)
            default:
                out.append(byte)
            }
        }
    }
}
