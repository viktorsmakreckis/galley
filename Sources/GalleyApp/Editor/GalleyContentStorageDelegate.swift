import AppKit
import GalleyCore

@MainActor
public final class GalleyContentStorageDelegate: NSObject, NSTextContentStorageDelegate {
    private unowned let documentState: EditorDocumentState

    public init(documentState: EditorDocumentState) {
        self.documentState = documentState
        super.init()
    }

    public nonisolated func textContentStorage(
        _ textContentStorage: NSTextContentStorage,
        textParagraphWith range: NSRange
    ) -> NSTextParagraph? {
        nonisolated(unsafe) let storage = textContentStorage
        nonisolated(unsafe) var result: NSTextParagraph?
        MainActor.assumeIsolated {
            result = buildTextParagraph(in: storage, range: range)
        }
        return result
    }

    @MainActor
    private func buildTextParagraph(
        in textContentStorage: NSTextContentStorage,
        range: NSRange
    ) -> NSTextParagraph? {
        guard range.location != NSNotFound, range.length >= 0 else {
            return nil
        }

        let backingString: NSString
        if let textStorage = textContentStorage.textStorage {
            backingString = textStorage.string as NSString
        } else if let attributed = textContentStorage.attributedString {
            backingString = attributed.string as NSString
        } else {
            return nil
        }

        guard range.location + range.length <= backingString.length else {
            return nil
        }

        let theme = GalleyEditorTheme.theme(for: documentState.chromeMode)
        if range.length == 0 {
            return NSTextParagraph(
                attributedString: NSAttributedString(
                    string: "",
                    attributes: theme.defaultTypingAttributes()
                )
            )
        }

        guard let paragraphUTF16 = UTF16Range(nsRange: range) else {
            return nil
        }

        let rawText = backingString.substring(with: range)
        let plan = documentState.plan(covering: paragraphUTF16)
        let paragraphLine = documentState.engine.bridge.lineIndex(for: paragraphUTF16.lowerBound)

        let blockContext = resolveBlockContext(
            paragraphUTF16: paragraphUTF16,
            paragraphLine: paragraphLine,
            plan: plan
        )

        let baseAttributes = makeBaseAttributes(for: blockContext, theme: theme)
        let attributed = NSMutableAttributedString(string: rawText, attributes: baseAttributes)

        if !blockContext.isFencedCodeBlock {
            applySemanticSpans(
                plan.semanticSpans,
                paragraphUTF16: paragraphUTF16,
                blockContext: blockContext,
                theme: theme,
                to: attributed
            )
            applyRevealedDelimiters(
                plan.revealedDelimiterSpans,
                paragraphUTF16: paragraphUTF16,
                blockContext: blockContext,
                theme: theme,
                to: attributed
            )
            applyConcealedSpans(
                plan.concealedSpans,
                paragraphUTF16: paragraphUTF16,
                theme: theme,
                to: attributed
            )
        } else {
            applyFencedSemanticSpans(
                plan.semanticSpans,
                paragraphUTF16: paragraphUTF16,
                theme: theme,
                to: attributed
            )
        }

        applyHangingMarkers(
            plan.hangingMarkers,
            paragraphUTF16: paragraphUTF16,
            theme: theme,
            to: attributed
        )

        return NSTextParagraph(attributedString: attributed)
    }

    private struct ParagraphBlockContext {
        var isFencedCodeBlock: Bool = false
        var isFencedCodeDelimiter: Bool = false
        var headingLevel: Int?
        var blockquoteDepth: Int = 0
    }

    @MainActor
    private func resolveBlockContext(
        paragraphUTF16: UTF16Range,
        paragraphLine: DocumentLineIndex?,
        plan: ConcealmentPlan
    ) -> ParagraphBlockContext {
        var context = ParagraphBlockContext()

        if let line = paragraphLine {
            for marker in plan.hangingMarkers {
                if marker.line > line {
                    break
                }
                guard marker.line == line else {
                    continue
                }
                switch marker.kind {
                case .heading(let level):
                    context.headingLevel = level
                case .blockquote(let depth):
                    context.blockquoteDepth = max(context.blockquoteDepth, depth)
                case .fencedCodeOpening, .fencedCodeClosing:
                    context.isFencedCodeBlock = true
                    context.isFencedCodeDelimiter = true
                }
            }
        }

        for block in plan.fencedCodeBlocks {
            if block.fullRange.lowerBound > paragraphUTF16.upperBound {
                break
            }
            if overlaps(block.fullRange, paragraphUTF16) {
                context.isFencedCodeBlock = true
                if overlaps(block.openingDelimiterRange, paragraphUTF16) {
                    context.isFencedCodeDelimiter = true
                } else if let closeRange = block.closingDelimiterRange,
                          overlaps(closeRange, paragraphUTF16)
                {
                    context.isFencedCodeDelimiter = true
                }
                break
            }
        }

        if !context.isFencedCodeBlock {
            for span in plan.semanticSpans {
                if span.range.lowerBound >= paragraphUTF16.upperBound {
                    break
                }
                guard overlaps(span.range, paragraphUTF16) else {
                    continue
                }
                switch span.kind {
                case .heading(let level):
                    context.headingLevel = level
                case .blockquote:
                    context.blockquoteDepth = max(context.blockquoteDepth, 1)
                default:
                    break
                }
            }
        }

        return context
    }

    private func makeBaseAttributes(
        for context: ParagraphBlockContext,
        theme: GalleyEditorTheme
    ) -> [NSAttributedString.Key: Any] {
        if context.isFencedCodeBlock {
            return [
                .font: theme.fencedCodeFont,
                .foregroundColor: context.isFencedCodeDelimiter
                    ? theme.fencedCodeDelimiterColor
                    : theme.fencedCodeTextColor,
                .paragraphStyle: context.isFencedCodeDelimiter
                    ? theme.fencedCodeDelimiterParagraphStyle
                    : theme.fencedCodeParagraphStyle
            ]
        }

        if let level = context.headingLevel {
            let paragraphStyle = context.blockquoteDepth > 0
                ? theme.blockquoteParagraphStyle(depth: context.blockquoteDepth)
                : theme.headingParagraphStyle(level: level)
            return [
                .font: theme.headingFont(level: level, traits: []),
                .foregroundColor: theme.headingColor,
                .paragraphStyle: paragraphStyle
            ]
        }

        if context.blockquoteDepth > 0 {
            return [
                .font: theme.blockquoteFont,
                .foregroundColor: theme.blockquoteTextColor,
                .paragraphStyle: theme.blockquoteParagraphStyle(depth: context.blockquoteDepth)
            ]
        }

        return theme.defaultTypingAttributes()
    }

    private func applyFencedSemanticSpans(
        _ spans: [SemanticSpan],
        paragraphUTF16: UTF16Range,
        theme: GalleyEditorTheme,
        to attributed: NSMutableAttributedString
    ) {
        for span in spans {
            if span.range.lowerBound >= paragraphUTF16.upperBound {
                break
            }
            guard let localRange = localNSRange(for: span.range, in: paragraphUTF16) else {
                continue
            }
            switch span.kind {
            case .fencedCodeDelimiter:
                attributed.addAttributes(
                    [
                        .font: theme.fencedCodeFont,
                        .foregroundColor: theme.fencedCodeDelimiterColor
                    ],
                    range: localRange
                )
            case .fencedCodeContent:
                attributed.addAttributes(
                    [
                        .font: theme.fencedCodeFont,
                        .foregroundColor: theme.fencedCodeTextColor
                    ],
                    range: localRange
                )
            default:
                break
            }
        }
    }

    private func applySemanticSpans(
        _ spans: [SemanticSpan],
        paragraphUTF16: UTF16Range,
        blockContext: ParagraphBlockContext,
        theme: GalleyEditorTheme,
        to attributed: NSMutableAttributedString
    ) {
        for span in spans {
            if span.range.lowerBound >= paragraphUTF16.upperBound {
                break
            }
            guard let localRange = localNSRange(for: span.range, in: paragraphUTF16) else {
                continue
            }
            switch span.kind {
            case .heading(let level):
                attributed.addAttributes(
                    [
                        .font: theme.headingFont(level: level, traits: []),
                        .foregroundColor: theme.headingColor
                    ],
                    range: localRange
                )

            case .headingUnderline:
                attributed.addAttribute(
                    .foregroundColor,
                    value: theme.revealedDelimiterColor,
                    range: localRange
                )

            case .blockquote:
                break

            case .emphasis:
                applyFontTrait(
                    .italic,
                    in: localRange,
                    headingLevel: blockContext.headingLevel,
                    theme: theme,
                    to: attributed
                )

            case .strongEmphasis:
                applyFontTrait(
                    .bold,
                    in: localRange,
                    headingLevel: blockContext.headingLevel,
                    theme: theme,
                    to: attributed
                )
                attributed.enumerateAttribute(.foregroundColor, in: localRange) { existing, subrange, _ in
                    if let color = existing as? NSColor, color == theme.linkColor {
                        return
                    }
                    attributed.addAttribute(.foregroundColor, value: theme.strongColor, range: subrange)
                }

            case .strikethrough:
                attributed.addAttributes(
                    [
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .strikethroughColor: theme.secondaryTextColor,
                        .foregroundColor: theme.secondaryTextColor
                    ],
                    range: localRange
                )

            case .codeSpan:
                attributed.addAttributes(
                    [
                        .font: theme.inlineCodeFont,
                        .foregroundColor: theme.inlineCodeColor,
                        .backgroundColor: theme.inlineCodeBackgroundColor
                    ],
                    range: localRange
                )

            case .link, .image:
                // Intentionally omit `.link` so clicking places the caret to reveal delimiters instead of opening URLs.
                attributed.addAttributes(
                    [
                        .foregroundColor: theme.linkColor,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                        .underlineColor: theme.linkColor
                    ],
                    range: localRange
                )

            case .fencedCodeBlock, .fencedCodeDelimiter, .fencedCodeContent:
                break
            }
        }
    }

    private func applyRevealedDelimiters(
        _ spans: [ConcealedSpan],
        paragraphUTF16: UTF16Range,
        blockContext: ParagraphBlockContext,
        theme: GalleyEditorTheme,
        to attributed: NSMutableAttributedString
    ) {
        guard !spans.isEmpty else {
            return
        }

        let startIndex = firstIndexPotentiallyOverlapping(spans, lowerBound: paragraphUTF16.lowerBound)
        var highlightedOwners: Set<UTF16Range> = []

        for index in startIndex..<spans.count {
            let span = spans[index]
            if span.range.lowerBound >= paragraphUTF16.upperBound {
                break
            }

            if highlightedOwners.insert(span.ownerNodeRange).inserted,
               let ownerLocal = localNSRange(for: span.ownerNodeRange, in: paragraphUTF16)
            {
                attributed.addAttribute(
                    .backgroundColor,
                    value: theme.activeSpanBackgroundColor,
                    range: ownerLocal
                )
            }

            guard let localRange = localNSRange(for: span.range, in: paragraphUTF16) else {
                continue
            }

            let delimiterFont: NSFont
            if span.kind == .codeSpan {
                delimiterFont = theme.inlineCodeFont
            } else if let level = blockContext.headingLevel {
                delimiterFont = theme.headingFont(level: level, traits: [])
            } else {
                delimiterFont = theme.bodyFont
            }

            attributed.removeAttribute(.underlineStyle, range: localRange)
            attributed.removeAttribute(.underlineColor, range: localRange)
            attributed.removeAttribute(.strikethroughStyle, range: localRange)
            attributed.removeAttribute(.strikethroughColor, range: localRange)
            attributed.addAttributes(
                [
                    .font: delimiterFont,
                    .foregroundColor: theme.revealedDelimiterColor,
                    .backgroundColor: theme.activeSpanBackgroundColor
                ],
                range: localRange
            )
        }
    }

    private func applyConcealedSpans(
        _ spans: [ConcealedSpan],
        paragraphUTF16: UTF16Range,
        theme: GalleyEditorTheme,
        to attributed: NSMutableAttributedString
    ) {
        guard !spans.isEmpty else {
            return
        }

        let startIndex = firstIndexPotentiallyOverlapping(spans, lowerBound: paragraphUTF16.lowerBound)
        for index in startIndex..<spans.count {
            let span = spans[index]
            if span.range.lowerBound >= paragraphUTF16.upperBound {
                break
            }
            guard let localRange = localNSRange(for: span.range, in: paragraphUTF16) else {
                continue
            }
            collapseRange(localRange, theme: theme, in: attributed)
        }
    }

    private func applyHangingMarkers(
        _ markers: [HangingMarginMarker],
        paragraphUTF16: UTF16Range,
        theme: GalleyEditorTheme,
        to attributed: NSMutableAttributedString
    ) {
        guard !markers.isEmpty else {
            return
        }

        var low = 0
        var high = markers.count
        while low < high {
            let mid = low + (high - low) / 2
            if markers[mid].prefixRange.upperBound <= paragraphUTF16.lowerBound {
                low = mid + 1
            } else {
                high = mid
            }
        }

        for index in low..<markers.count {
            let marker = markers[index]
            if marker.prefixRange.lowerBound >= paragraphUTF16.upperBound {
                break
            }
            guard let localRange = localNSRange(for: marker.prefixRange, in: paragraphUTF16) else {
                continue
            }
            collapseRange(localRange, theme: theme, in: attributed)
        }
    }

    private func collapseRange(
        _ localRange: NSRange,
        theme: GalleyEditorTheme,
        in attributed: NSMutableAttributedString
    ) {
        attributed.removeAttribute(.backgroundColor, range: localRange)
        attributed.removeAttribute(.underlineStyle, range: localRange)
        attributed.removeAttribute(.underlineColor, range: localRange)
        attributed.removeAttribute(.strikethroughStyle, range: localRange)
        attributed.removeAttribute(.strikethroughColor, range: localRange)
        attributed.addAttributes(
            [
                .font: theme.concealedFont,
                .foregroundColor: NSColor.clear
            ],
            range: localRange
        )
    }

    private func applyFontTrait(
        _ addedTrait: GalleyFontTraits,
        in localRange: NSRange,
        headingLevel: Int?,
        theme: GalleyEditorTheme,
        to attributed: NSMutableAttributedString
    ) {
        attributed.enumerateAttribute(.font, in: localRange) { existing, subrange, _ in
            guard let currentFont = existing as? NSFont else {
                return
            }
            if currentFont === theme.inlineCodeFont || currentFont === theme.fencedCodeFont {
                return
            }
            var traits = existingTraits(of: currentFont, headingLevel: headingLevel, theme: theme)
            traits.insert(addedTrait)
            let updatedFont: NSFont
            if let level = headingLevel {
                updatedFont = theme.headingFont(level: level, traits: traits)
            } else {
                updatedFont = theme.bodyFont(traits: traits)
            }
            attributed.addAttribute(.font, value: updatedFont, range: subrange)
        }
    }

    private func existingTraits(
        of font: NSFont,
        headingLevel: Int?,
        theme: GalleyEditorTheme
    ) -> GalleyFontTraits {
        if let level = headingLevel {
            if font === theme.headingFont(level: level, traits: [.bold, .italic]) {
                return [.bold, .italic]
            }
            if font === theme.headingFont(level: level, traits: .bold) {
                return .bold
            }
            if font === theme.headingFont(level: level, traits: .italic) {
                return .italic
            }
            return []
        }

        if font === theme.bodyBoldItalicFont {
            return [.bold, .italic]
        }
        if font === theme.bodyBoldFont {
            return .bold
        }
        if font === theme.bodyItalicFont {
            return .italic
        }
        return []
    }

    private func firstIndexPotentiallyOverlapping(
        _ spans: [ConcealedSpan],
        lowerBound: UTF16CodeUnitOffset
    ) -> Int {
        var low = 0
        var high = spans.count
        while low < high {
            let mid = low + (high - low) / 2
            if spans[mid].range.upperBound <= lowerBound {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    @inline(__always)
    private func overlaps(_ span: UTF16Range, _ paragraph: UTF16Range) -> Bool {
        span.lowerBound < paragraph.upperBound && span.upperBound > paragraph.lowerBound
    }

    @inline(__always)
    private func localNSRange(for span: UTF16Range, in paragraph: UTF16Range) -> NSRange? {
        let start = max(span.lowerBound.rawValue, paragraph.lowerBound.rawValue)
        let end = min(span.upperBound.rawValue, paragraph.upperBound.rawValue)
        guard start < end else {
            return nil
        }
        return NSRange(location: start - paragraph.lowerBound.rawValue, length: end - start)
    }
}
