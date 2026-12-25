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

        var rawText = backingString.substring(with: range)
        if documentState.metadata.hasDamagedBytes {
            rawText = DamagedByte.drawn(in: rawText)
        }
        let plan = documentState.plan(covering: paragraphUTF16)
        let paragraphLine = documentState.engine.bridge.lineIndex(for: paragraphUTF16.lowerBound)

        let blockContext = resolveBlockContext(
            paragraphUTF16: paragraphUTF16,
            paragraphLine: paragraphLine,
            plan: plan
        )

        let baseAttributes = makeBaseAttributes(for: blockContext, theme: theme)
        let attributed = NSMutableAttributedString(string: rawText, attributes: baseAttributes)

        switch blockContext.role {
        case .frontmatter:
            applyFrontmatterSemanticSpans(
                plan.semanticSpans,
                paragraphUTF16: paragraphUTF16,
                theme: theme,
                to: attributed
            )

        case .fencedCode:
            applyFencedSemanticSpans(
                plan.semanticSpans,
                paragraphUTF16: paragraphUTF16,
                theme: theme,
                to: attributed
            )
            applyHangingMarkers(
                plan.hangingMarkers,
                paragraphUTF16: paragraphUTF16,
                theme: theme,
                to: attributed
            )

        case .thematicBreak:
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
            applyHangingMarkers(
                plan.hangingMarkers,
                paragraphUTF16: paragraphUTF16,
                theme: theme,
                to: attributed
            )

        case .pipeTable:
            if let paragraphLine,
               let rowModel = documentState.pipeTableRowRenderModel(
                   forLine: paragraphLine,
                   theme: theme,
                   containerWidth: documentState.tableContainerWidth,
                   blockquoteDepth: blockContext.blockquoteDepth
               ),
               !rowModel.isActive
            {
                let collapsedAttributes: [NSAttributedString.Key: Any] = [
                    .font: theme.concealedFont,
                    .foregroundColor: NSColor.clear,
                    .paragraphStyle: theme.collapsedTableRowParagraphStyle(
                        height: rowModel.collapsedFirstLineHeight,
                        blockquoteDepth: blockContext.blockquoteDepth
                    )
                ]
                return NSTextParagraph(
                    attributedString: NSAttributedString(
                        string: rawText,
                        attributes: collapsedAttributes
                    )
                )
            }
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
            applyHangingMarkers(
                plan.hangingMarkers,
                paragraphUTF16: paragraphUTF16,
                theme: theme,
                to: attributed
            )

        case .body, .heading:
            if let listContext = blockContext.listContext {
                applyListLineFormatting(
                    listContext,
                    paragraphUTF16: paragraphUTF16,
                    theme: theme,
                    to: attributed
                )
            }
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
            applyHangingMarkers(
                plan.hangingMarkers,
                paragraphUTF16: paragraphUTF16,
                theme: theme,
                to: attributed
            )
        }

        return NSTextParagraph(attributedString: attributed)
    }

    private enum ParagraphRole {
        case body
        case heading(level: Int)
        case fencedCode(isDelimiter: Bool)
        case pipeTable(isHeader: Bool, isDelimiter: Bool)
        case frontmatter(isFence: Bool)
        case thematicBreak
    }

    private struct ParagraphListContext {
        let depth: Int
        let itemOnLine: ListItemDescriptor?
        let taskOnLine: TaskCheckboxDescriptor?
        let isOrdered: Bool
        let leadingWhitespaceColumns: Int
        let markerWithSpaceColumns: Int
    }

    private struct ParagraphBlockContext {
        var role: ParagraphRole = .body
        var blockquoteDepth: Int = 0
        var listContext: ParagraphListContext?
    }

    @MainActor
    private func resolveBlockContext(
        paragraphUTF16: UTF16Range,
        paragraphLine: DocumentLineIndex?,
        plan: ConcealmentPlan
    ) -> ParagraphBlockContext {
        if let frontmatter = plan.frontmatter, overlaps(frontmatter.fullRange, paragraphUTF16) {
            let isFence = overlaps(frontmatter.openingFenceRange, paragraphUTF16)
                || (frontmatter.closingFenceRange.map { overlaps($0, paragraphUTF16) } ?? false)
            return ParagraphBlockContext(
                role: .frontmatter(isFence: isFence),
                blockquoteDepth: 0,
                listContext: nil
            )
        }

        var blockquoteDepth = 0
        var headingLevelFromMarker: Int?
        var fencedDelimFromMarker = false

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
                    headingLevelFromMarker = level
                case .blockquote(let depth):
                    blockquoteDepth = max(blockquoteDepth, depth)
                case .fencedCodeOpening, .fencedCodeClosing:
                    fencedDelimFromMarker = true
                }
            }
        }

        func resolveBlockquoteFallbackIfNeeded() {
            guard blockquoteDepth == 0 else {
                return
            }
            for span in plan.semanticSpans {
                if span.range.lowerBound >= paragraphUTF16.upperBound {
                    break
                }
                if case .blockquote = span.kind, overlaps(span.range, paragraphUTF16) {
                    blockquoteDepth = 1
                    return
                }
            }
        }

        for block in plan.fencedCodeBlocks {
            if block.fullRange.lowerBound > paragraphUTF16.upperBound {
                break
            }
            if overlaps(block.fullRange, paragraphUTF16) {
                let isDelimiter = overlaps(block.openingDelimiterRange, paragraphUTF16)
                    || (block.closingDelimiterRange.map { overlaps($0, paragraphUTF16) } ?? false)
                resolveBlockquoteFallbackIfNeeded()
                return ParagraphBlockContext(
                    role: .fencedCode(isDelimiter: isDelimiter),
                    blockquoteDepth: blockquoteDepth,
                    listContext: nil
                )
            }
        }

        if fencedDelimFromMarker {
            resolveBlockquoteFallbackIfNeeded()
            return ParagraphBlockContext(
                role: .fencedCode(isDelimiter: true),
                blockquoteDepth: blockquoteDepth,
                listContext: nil
            )
        }

        for table in plan.pipeTables {
            if table.fullRange.lowerBound > paragraphUTF16.upperBound {
                break
            }
            if overlaps(table.fullRange, paragraphUTF16) {
                let isHeader = overlaps(table.headerRowRange, paragraphUTF16)
                let isDelimiter = table.delimiterRowRange.map { overlaps($0, paragraphUTF16) } ?? false
                resolveBlockquoteFallbackIfNeeded()
                return ParagraphBlockContext(
                    role: .pipeTable(isHeader: isHeader, isDelimiter: isDelimiter),
                    blockquoteDepth: blockquoteDepth,
                    listContext: nil
                )
            }
        }

        if let line = paragraphLine {
            for thematicBreak in plan.thematicBreaks {
                if thematicBreak.line > line {
                    break
                }
                if thematicBreak.line == line {
                    resolveBlockquoteFallbackIfNeeded()
                    return ParagraphBlockContext(
                        role: .thematicBreak,
                        blockquoteDepth: blockquoteDepth,
                        listContext: nil
                    )
                }
            }
        }

        var headingLevel = headingLevelFromMarker
        for span in plan.semanticSpans {
            if span.range.lowerBound >= paragraphUTF16.upperBound {
                break
            }
            guard overlaps(span.range, paragraphUTF16) else {
                continue
            }
            switch span.kind {
            case .heading(let level):
                headingLevel = level
            case .blockquote:
                blockquoteDepth = max(blockquoteDepth, 1)
            default:
                break
            }
        }

        if let level = headingLevel {
            return ParagraphBlockContext(
                role: .heading(level: level),
                blockquoteDepth: blockquoteDepth,
                listContext: nil
            )
        }

        let listContext = resolveListContext(
            paragraphUTF16: paragraphUTF16,
            paragraphLine: paragraphLine,
            plan: plan
        )
        return ParagraphBlockContext(
            role: .body,
            blockquoteDepth: blockquoteDepth,
            listContext: listContext
        )
    }

    private func resolveListContext(
        paragraphUTF16: UTF16Range,
        paragraphLine: DocumentLineIndex?,
        plan: ConcealmentPlan
    ) -> ParagraphListContext? {
        guard !plan.listItems.isEmpty else {
            return nil
        }

        var itemOnLine: ListItemDescriptor?
        if let line = paragraphLine {
            for item in plan.listItems {
                if item.line > line {
                    break
                }
                if item.line == line {
                    itemOnLine = item
                }
            }
        }

        if let item = itemOnLine {
            var taskOnLine: TaskCheckboxDescriptor?
            if let line = paragraphLine {
                for task in plan.taskCheckboxes {
                    if task.line > line {
                        break
                    }
                    if task.line == line {
                        taskOnLine = task
                    }
                }
            }

            let isOrdered = !item.markerKind.isUnordered
            let leadingWhitespaceColumns: Int
            let markerWithSpaceColumns: Int
            if isOrdered {
                leadingWhitespaceColumns = max(
                    0,
                    item.markerRange.lowerBound.rawValue - item.prefixRange.lowerBound.rawValue
                )
                let baseMarkerCols = max(
                    0,
                    item.prefixRange.upperBound.rawValue - item.markerRange.lowerBound.rawValue
                )
                if let task = taskOnLine, task.isOrderedList {
                    let toBracketCols = max(
                        0,
                        task.bracketRange.lowerBound.rawValue - item.markerRange.lowerBound.rawValue
                    )
                    markerWithSpaceColumns = max(baseMarkerCols, toBracketCols)
                } else {
                    markerWithSpaceColumns = baseMarkerCols
                }
            } else {
                leadingWhitespaceColumns = 0
                let markerRange = taskOnLine?.markerPrefixRange ?? item.prefixRange
                markerWithSpaceColumns = item.isMarkerRevealed ? markerRange.length : 0
            }

            return ParagraphListContext(
                depth: item.depth,
                itemOnLine: item,
                taskOnLine: taskOnLine,
                isOrdered: isOrdered,
                leadingWhitespaceColumns: leadingWhitespaceColumns,
                markerWithSpaceColumns: markerWithSpaceColumns
            )
        }

        var deepestDepth = 0
        for item in plan.listItems {
            if item.fullRange.lowerBound >= paragraphUTF16.upperBound {
                break
            }
            if overlaps(item.fullRange, paragraphUTF16) {
                deepestDepth = max(deepestDepth, item.depth)
            }
        }
        guard deepestDepth > 0 else {
            return nil
        }

        return ParagraphListContext(
            depth: deepestDepth,
            itemOnLine: nil,
            taskOnLine: nil,
            isOrdered: false,
            leadingWhitespaceColumns: 0,
            markerWithSpaceColumns: 0
        )
    }

    private func makeBaseAttributes(
        for context: ParagraphBlockContext,
        theme: GalleyEditorTheme
    ) -> [NSAttributedString.Key: Any] {
        switch context.role {
        case .frontmatter(let isFence):
            return [
                .font: theme.frontmatterFont,
                .foregroundColor: isFence ? theme.frontmatterFenceColor : theme.frontmatterTextColor,
                .paragraphStyle: theme.frontmatterParagraphStyle,
                .lineRoom: theme.frontmatterLine.room
            ]

        case .fencedCode(let isDelimiter):
            return [
                .font: theme.fencedCodeFont,
                .foregroundColor: isDelimiter ? theme.fencedCodeDelimiterColor : theme.fencedCodeTextColor,
                .paragraphStyle: theme.fencedCodeParagraphStyle(
                    blockquoteDepth: context.blockquoteDepth,
                    isDelimiter: isDelimiter
                ),
                .lineRoom: theme.codeLine.room
            ]

        case .pipeTable(let isHeader, let isDelimiter):
            let foregroundColor: NSColor
            if isDelimiter {
                foregroundColor = theme.tableDelimiterColor
            } else if isHeader {
                foregroundColor = theme.strongColor
            } else {
                foregroundColor = theme.proseColor
            }
            return [
                .font: theme.tableFont(traits: [], isHeader: isHeader),
                .foregroundColor: foregroundColor,
                .paragraphStyle: theme.tableParagraphStyle(blockquoteDepth: context.blockquoteDepth),
                .lineRoom: theme.tableLine.room
            ]

        case .thematicBreak:
            return [
                .font: theme.bodyFont,
                .foregroundColor: theme.revealedDelimiterColor,
                .paragraphStyle: theme.thematicBreakParagraphStyle(blockquoteDepth: context.blockquoteDepth),
                .lineRoom: theme.bodyLine.room
            ]

        case .heading(let level):
            return [
                .font: theme.headingFont(level: level, traits: []),
                .foregroundColor: theme.headingColor,
                .paragraphStyle: theme.headingParagraphStyle(level: level, blockquoteDepth: context.blockquoteDepth),
                .lineRoom: theme.headingLine(level: level).room
            ]

        case .body:
            if let listContext = context.listContext {
                let paragraphStyle: NSParagraphStyle
                if listContext.isOrdered {
                    paragraphStyle = theme.orderedListParagraphStyle(
                        depth: listContext.depth,
                        blockquoteDepth: context.blockquoteDepth,
                        leadingWhitespaceColumns: listContext.leadingWhitespaceColumns,
                        markerWithSpaceColumns: listContext.markerWithSpaceColumns,
                        hasTaskCheckbox: listContext.itemOnLine?.hasTaskCheckbox ?? false
                    )
                } else {
                    paragraphStyle = theme.listParagraphStyle(
                        depth: listContext.depth,
                        blockquoteDepth: context.blockquoteDepth,
                        revealedMarkerColumns: listContext.markerWithSpaceColumns
                    )
                }
                return [
                    .font: context.blockquoteDepth > 0 ? theme.blockquoteFont : theme.bodyFont,
                    .foregroundColor: context.blockquoteDepth > 0 ? theme.blockquoteTextColor : theme.proseColor,
                    .paragraphStyle: paragraphStyle,
                    .lineRoom: theme.bodyLine.room
                ]
            }

            if context.blockquoteDepth > 0 {
                return [
                    .font: theme.blockquoteFont,
                    .foregroundColor: theme.blockquoteTextColor,
                    .paragraphStyle: theme.blockquoteParagraphStyle(depth: context.blockquoteDepth),
                    .lineRoom: theme.bodyLine.room
                ]
            }

            return theme.defaultTypingAttributes().merging([.lineRoom: theme.bodyLine.room]) { $1 }
        }
    }

    private func applyFrontmatterSemanticSpans(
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
            case .frontmatterFence:
                attributed.addAttributes(
                    [
                        .font: theme.frontmatterFont,
                        .foregroundColor: theme.frontmatterFenceColor
                    ],
                    range: localRange
                )
            case .frontmatterKey:
                attributed.addAttributes(
                    [
                        .font: theme.frontmatterKeyFont,
                        .foregroundColor: theme.frontmatterKeyColor
                    ],
                    range: localRange
                )
            default:
                break
            }
        }
    }

    private func applyListLineFormatting(
        _ listContext: ParagraphListContext,
        paragraphUTF16: UTF16Range,
        theme: GalleyEditorTheme,
        to attributed: NSMutableAttributedString
    ) {
        guard listContext.isOrdered, let item = listContext.itemOnLine else {
            return
        }
        if let prefixLocal = localNSRange(for: item.prefixRange, in: paragraphUTF16) {
            attributed.addAttribute(.font, value: theme.listMarkerFont, range: prefixLocal)
        }
        if let task = listContext.taskOnLine,
           task.isOrderedList,
           !task.isRevealed
        {
            let precedingIndex = task.bracketRange.lowerBound.rawValue - paragraphUTF16.lowerBound.rawValue - 1
            if precedingIndex >= 0, precedingIndex < attributed.length {
                attributed.addAttribute(
                    .kern,
                    value: theme.taskCheckboxSize + 6,
                    range: NSRange(location: precedingIndex, length: 1)
                )
            }
        }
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
                    role: blockContext.role,
                    theme: theme,
                    to: attributed
                )

            case .strongEmphasis:
                applyFontTrait(
                    .bold,
                    in: localRange,
                    role: blockContext.role,
                    theme: theme,
                    to: attributed
                )
                attributed.enumerateAttribute(.foregroundColor, in: localRange) { existing, subrange, _ in
                    if let color = existing as? NSColor,
                       color == theme.linkColor || color == theme.completedTaskTextColor
                    {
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
                var fill = theme.inlineCodeBackgroundColor
                if case .pipeTable = blockContext.role {
                    fill = theme.tableActiveRowCodeBackgroundColor
                }
                attributed.addAttributes(
                    [
                        .font: theme.inlineCodeFont,
                        .foregroundColor: theme.inlineCodeColor,
                        .backgroundColor: fill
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

            case .orderedListMarker:
                attributed.addAttributes(
                    [
                        .font: theme.listMarkerFont,
                        .foregroundColor: theme.listMarkerColor
                    ],
                    range: localRange
                )

            case .completedTaskItem:
                attributed.addAttributes(
                    [
                        .foregroundColor: theme.completedTaskTextColor,
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .strikethroughColor: theme.completedTaskTextColor
                    ],
                    range: localRange
                )

            case .pipeTablePipe:
                attributed.addAttributes(
                    [
                        .font: theme.tableFont,
                        .foregroundColor: theme.revealedDelimiterColor
                    ],
                    range: localRange
                )

            case .pipeTableDelimiterRow:
                attributed.addAttribute(
                    .foregroundColor,
                    value: theme.tableDelimiterColor,
                    range: localRange
                )

            case .pipeTableHeader,
                 .fencedCodeBlock, .fencedCodeDelimiter, .fencedCodeContent,
                 .frontmatterFence, .frontmatterKey:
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
            } else if case .pipeTable = blockContext.role {
                delimiterFont = theme.tableFont
            } else if span.kind == .listMarker || span.kind == .taskListMarker {
                delimiterFont = theme.listMarkerFont
            } else if case .heading(let level) = blockContext.role {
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
        attributed.removeAttribute(.kern, range: localRange)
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
        role: ParagraphRole,
        theme: GalleyEditorTheme,
        to attributed: NSMutableAttributedString
    ) {
        attributed.enumerateAttribute(.font, in: localRange) { existing, subrange, _ in
            guard let currentFont = existing as? NSFont else {
                return
            }

            if case .pipeTable(let isHeader, _) = role {
                var traits = existingTableTraits(of: currentFont, theme: theme)
                traits.insert(addedTrait)
                attributed.addAttribute(
                    .font,
                    value: theme.tableFont(traits: traits, isHeader: isHeader),
                    range: subrange
                )
                return
            }

            if currentFont === theme.inlineCodeFont || currentFont === theme.fencedCodeFont {
                return
            }

            let headingLevel: Int?
            if case .heading(let level) = role {
                headingLevel = level
            } else {
                headingLevel = nil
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

    private func existingTableTraits(
        of font: NSFont,
        theme: GalleyEditorTheme
    ) -> GalleyFontTraits {
        if font === theme.tableBoldItalicFont {
            return [.bold, .italic]
        }
        if font === theme.tableBoldFont {
            return .bold
        }
        if font === theme.tableItalicFont {
            return .italic
        }
        return []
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
