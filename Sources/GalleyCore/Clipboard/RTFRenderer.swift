enum RTFRenderer {
    private static let documentHeader: [UInt8] = Array(
        "{\\rtf1\\ansi\\ansicpg1252\\uc1{\\fonttbl\\f0\\fswiss\\fcharset0 Helvetica;\\f1\\fmodern\\fcharset0 Menlo-Regular;}{\\colortbl;\\red0\\green0\\blue0;\\red0\\green102\\blue204;\\red100\\green100\\blue100;}\\f0\\fs28 ".utf8
    )

    private struct BlockContext {
        var leftIndentTwips: Int = 0
        var quoteDepth: Int = 0
        var needsParagraphSeparator: Bool = false
    }

    static func render(_ document: RichTextDocument) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(max(256, document.blocks.count * 160))
        out.append(contentsOf: documentHeader)
        var context = BlockContext()
        renderBlocks(document.blocks, context: &context, into: &out)
        out.append(UInt8(ascii: "}"))
        return String(decoding: out, as: UTF8.self)
    }

    private static func renderBlocks(
        _ blocks: [RichTextBlock],
        context: inout BlockContext,
        into out: inout [UInt8]
    ) {
        for block in blocks {
            renderBlock(block, leadingPrefix: nil, context: &context, into: &out)
        }
    }

    private static func renderBlock(
        _ block: RichTextBlock,
        leadingPrefix: String?,
        context: inout BlockContext,
        into out: inout [UInt8]
    ) {
        switch block {
        case .heading(let level, let content):
            beginParagraph(context: &context, into: &out)
            let clamped = min(max(level, 1), 6)
            let headingControl: String = switch clamped {
            case 1: "\\pard\\plain\\sb240\\sa120\\f0\\b\\fs48"
            case 2: "\\pard\\plain\\sb200\\sa100\\f0\\b\\fs40"
            case 3: "\\pard\\plain\\sb160\\sa80\\f0\\b\\fs34"
            case 4: "\\pard\\plain\\sb140\\sa60\\f0\\b\\fs30"
            case 5: "\\pard\\plain\\sb120\\sa60\\f0\\b\\fs28"
            default: "\\pard\\plain\\sb120\\sa60\\f0\\b\\fs26\\cf3"
            }
            appendLiteral(headingControl, into: &out)
            appendIndentAndQuoteColor(context: context, allowQuoteColor: clamped < 6, into: &out)
            out.append(UInt8(ascii: " "))
            if let leadingPrefix {
                appendEscapedText(leadingPrefix, into: &out)
            }
            renderInlines(content, into: &out)

        case .paragraph(let content):
            beginParagraph(context: &context, into: &out)
            appendLiteral("\\pard\\plain\\sa120\\f0\\fs28", into: &out)
            appendIndentAndQuoteColor(context: context, allowQuoteColor: true, into: &out)
            out.append(UInt8(ascii: " "))
            if let leadingPrefix {
                appendEscapedText(leadingPrefix, into: &out)
            }
            renderInlines(content, into: &out)

        case .codeBlock(_, let code):
            if let leadingPrefix {
                beginParagraph(context: &context, into: &out)
                appendLiteral("\\pard\\plain\\sa60\\f0\\fs28", into: &out)
                appendIndentAndQuoteColor(context: context, allowQuoteColor: true, into: &out)
                out.append(UInt8(ascii: " "))
                appendEscapedText(leadingPrefix, into: &out)
            }
            beginParagraph(context: &context, into: &out)
            appendLiteral("\\pard\\plain\\sa120\\li", into: &out)
            appendASCIIInt(context.leftIndentTwips + 240, into: &out)
            appendLiteral("\\f1\\fs24 ", into: &out)
            appendCodeBlockLines(code, into: &out)

        case .blockQuote(let innerBlocks):
            if let leadingPrefix {
                beginParagraph(context: &context, into: &out)
                appendLiteral("\\pard\\plain\\sa60\\f0\\fs28", into: &out)
                appendIndentAndQuoteColor(context: context, allowQuoteColor: true, into: &out)
                out.append(UInt8(ascii: " "))
                appendEscapedText(leadingPrefix, into: &out)
            }
            let savedIndent = context.leftIndentTwips
            let savedQuoteDepth = context.quoteDepth
            context.leftIndentTwips += 360
            context.quoteDepth += 1
            renderBlocks(innerBlocks, context: &context, into: &out)
            context.leftIndentTwips = savedIndent
            context.quoteDepth = savedQuoteDepth

        case .list(let kind, let items):
            if let leadingPrefix {
                beginParagraph(context: &context, into: &out)
                appendLiteral("\\pard\\plain\\sa60\\f0\\fs28", into: &out)
                appendIndentAndQuoteColor(context: context, allowQuoteColor: true, into: &out)
                out.append(UInt8(ascii: " "))
                appendEscapedText(leadingPrefix, into: &out)
            }
            let savedIndent = context.leftIndentTwips
            context.leftIndentTwips += 360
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

                if item.blocks.isEmpty {
                    beginParagraph(context: &context, into: &out)
                    appendLiteral("\\pard\\plain\\sa80\\f0\\fs28", into: &out)
                    appendIndentAndQuoteColor(context: context, allowQuoteColor: true, into: &out)
                    out.append(UInt8(ascii: " "))
                    appendEscapedText(marker, into: &out)
                } else {
                    renderBlock(item.blocks[0], leadingPrefix: marker, context: &context, into: &out)
                    if item.blocks.count > 1 {
                        for childBlock in item.blocks.dropFirst() {
                            renderBlock(childBlock, leadingPrefix: nil, context: &context, into: &out)
                        }
                    }
                }
            }
            context.leftIndentTwips = savedIndent

        case .thematicBreak:
            beginParagraph(context: &context, into: &out)
            appendLiteral("\\pard\\plain\\sa120\\f0\\fs28\\cf3", into: &out)
            appendIndentAndQuoteColor(context: context, allowQuoteColor: false, into: &out)
            out.append(UInt8(ascii: " "))
            appendLiteral("\\u8212?\\u8212?\\u8212?", into: &out)

        case .table(let headers, let rows):
            if let leadingPrefix {
                beginParagraph(context: &context, into: &out)
                appendLiteral("\\pard\\plain\\sa60\\f0\\fs28", into: &out)
                appendIndentAndQuoteColor(context: context, allowQuoteColor: true, into: &out)
                out.append(UInt8(ascii: " "))
                appendEscapedText(leadingPrefix, into: &out)
            }
            if !headers.isEmpty {
                beginParagraph(context: &context, into: &out)
                appendLiteral("\\pard\\plain\\sa80\\f0\\b\\fs28", into: &out)
                appendIndentAndQuoteColor(context: context, allowQuoteColor: true, into: &out)
                out.append(UInt8(ascii: " "))
                for (colIndex, cell) in headers.enumerated() {
                    if colIndex > 0 {
                        appendLiteral("\\tab ", into: &out)
                    }
                    renderInlines(cell, into: &out)
                }
            }
            for row in rows {
                beginParagraph(context: &context, into: &out)
                appendLiteral("\\pard\\plain\\sa80\\f0\\fs28", into: &out)
                appendIndentAndQuoteColor(context: context, allowQuoteColor: true, into: &out)
                out.append(UInt8(ascii: " "))
                for (colIndex, cell) in row.enumerated() {
                    if colIndex > 0 {
                        appendLiteral("\\tab ", into: &out)
                    }
                    renderInlines(cell, into: &out)
                }
            }
        }
    }

    private static func beginParagraph(context: inout BlockContext, into out: inout [UInt8]) {
        if context.needsParagraphSeparator {
            appendLiteral("\\par\n", into: &out)
        }
        context.needsParagraphSeparator = true
    }

    private static func appendIndentAndQuoteColor(
        context: BlockContext,
        allowQuoteColor: Bool,
        into out: inout [UInt8]
    ) {
        if context.leftIndentTwips > 0 {
            appendLiteral("\\li", into: &out)
            appendASCIIInt(context.leftIndentTwips, into: &out)
        }
        if allowQuoteColor && context.quoteDepth > 0 {
            appendLiteral("\\cf3", into: &out)
        }
    }

    private static func appendCodeBlockLines(_ code: String, into out: inout [UInt8]) {
        let utf16 = Array(code.utf16)
        var index = 0
        while index < utf16.count {
            let unit = utf16[index]
            if unit == 0x0D {
                appendLiteral("\\par\n", into: &out)
                if index + 1 < utf16.count && utf16[index + 1] == 0x0A {
                    index += 2
                } else {
                    index += 1
                }
            } else if unit == 0x0A {
                appendLiteral("\\par\n", into: &out)
                index += 1
            } else {
                appendEscapedUTF16Unit(unit, into: &out)
                index += 1
            }
        }
    }

    private static func renderInlines(_ inlines: [RichTextInline], into out: inout [UInt8]) {
        for inline in inlines {
            switch inline {
            case .text(let value):
                appendEscapedText(value, into: &out)

            case .emphasis(let inner):
                appendLiteral("{\\i ", into: &out)
                renderInlines(inner, into: &out)
                out.append(UInt8(ascii: "}"))

            case .strong(let inner):
                appendLiteral("{\\b ", into: &out)
                renderInlines(inner, into: &out)
                out.append(UInt8(ascii: "}"))

            case .strikethrough(let inner):
                appendLiteral("{\\strike ", into: &out)
                renderInlines(inner, into: &out)
                out.append(UInt8(ascii: "}"))

            case .code(let value):
                appendLiteral("{\\f1 ", into: &out)
                appendEscapedText(value, into: &out)
                out.append(UInt8(ascii: "}"))

            case .link(let destination, _, let content):
                if let safeURL = ClipboardURLSanitizer.sanitize(destination) {
                    appendLiteral("{\\field{\\*\\fldinst{HYPERLINK \"", into: &out)
                    appendEscapedHyperlinkURL(safeURL, into: &out)
                    appendLiteral("\"}}{\\fldrslt{\\cf2\\ul ", into: &out)
                    renderInlines(content, into: &out)
                    appendLiteral("}}}", into: &out)
                } else {
                    renderInlines(content, into: &out)
                }

            case .image(_, let altText):
                if !altText.isEmpty {
                    appendEscapedText(altText, into: &out)
                }

            case .lineBreak(let hard):
                if hard {
                    appendLiteral("\\line ", into: &out)
                } else {
                    out.append(UInt8(ascii: " "))
                }
            }
        }
    }

    private static func appendEscapedText(_ text: String, into out: inout [UInt8]) {
        var iterator = text.utf16.makeIterator()
        var pendingUnit = iterator.next()
        while let unit = pendingUnit {
            if unit == 0x0D {
                let nextUnit = iterator.next()
                appendLiteral("\\line ", into: &out)
                if nextUnit == 0x0A {
                    pendingUnit = iterator.next()
                } else {
                    pendingUnit = nextUnit
                }
                continue
            }
            if unit == 0x0A {
                appendLiteral("\\line ", into: &out)
            } else {
                appendEscapedUTF16Unit(unit, into: &out)
            }
            pendingUnit = iterator.next()
        }
    }

    private static func appendEscapedHyperlinkURL(_ url: String, into out: inout [UInt8]) {
        for unit in url.utf16 {
            switch unit {
            case 0x5C:
                appendLiteral("\\\\", into: &out)
            case 0x22:
                appendLiteral("%22", into: &out)
            case 0x7B:
                appendLiteral("\\{", into: &out)
            case 0x7D:
                appendLiteral("\\}", into: &out)
            case 0x20...0x7E:
                out.append(UInt8(unit))
            default:
                appendUnicodeEscape(unit, into: &out)
            }
        }
    }

    @inline(__always)
    private static func appendEscapedUTF16Unit(_ unit: UInt16, into out: inout [UInt8]) {
        switch unit {
        case 0x5C:
            appendLiteral("\\\\", into: &out)
        case 0x7B:
            appendLiteral("\\{", into: &out)
        case 0x7D:
            appendLiteral("\\}", into: &out)
        case 0x09:
            appendLiteral("\\tab ", into: &out)
        case 0x20...0x7E:
            out.append(UInt8(unit))
        default:
            appendUnicodeEscape(unit, into: &out)
        }
    }

    @inline(__always)
    private static func appendUnicodeEscape(_ unit: UInt16, into out: inout [UInt8]) {
        out.append(UInt8(ascii: "\\"))
        out.append(UInt8(ascii: "u"))
        appendASCIIInt(Int(Int16(bitPattern: unit)), into: &out)
        out.append(UInt8(ascii: "?"))
    }

    @inline(__always)
    private static func appendLiteral(_ literal: String, into out: inout [UInt8]) {
        out.append(contentsOf: literal.utf8)
    }

    private static func appendASCIIInt(_ value: Int, into out: inout [UInt8]) {
        if value == 0 {
            out.append(UInt8(ascii: "0"))
            return
        }
        var magnitude: UInt
        if value < 0 {
            out.append(UInt8(ascii: "-"))
            magnitude = UInt(bitPattern: 0 &- value)
        } else {
            magnitude = UInt(value)
        }
        var digits: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var count = 0
        withUnsafeMutableBytes(of: &digits) { rawBuf in
            while magnitude > 0 {
                rawBuf[count] = UInt8(ascii: "0") + UInt8(magnitude % 10)
                magnitude /= 10
                count += 1
            }
            while count > 0 {
                count -= 1
                out.append(rawBuf[count])
            }
        }
    }
}
