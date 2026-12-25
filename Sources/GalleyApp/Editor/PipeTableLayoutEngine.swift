import AppKit
import CoreText
import Foundation
import GalleyCore

public enum GalleyTableAttributes {
    public static let inlineCodeBackground = NSAttributedString.Key("GalleyTableInlineCodeBackground")
    public static let strikethroughColor = NSAttributedString.Key("GalleyTableStrikethroughColor")
    public static let underlineColor = NSAttributedString.Key("GalleyTableUnderlineColor")
}

public struct PipeTableCellRenderModel: @unchecked Sendable, Equatable {
    public let columnIndex: Int
    public let alignment: PipeTableColumnAlignment
    public let sourceContentRange: UTF16Range
    public let displayAttributedString: NSAttributedString
    public let proseToSourceUTF16Offsets: [Int]
    public let textHeight: CGFloat

    public init(
        columnIndex: Int,
        alignment: PipeTableColumnAlignment,
        sourceContentRange: UTF16Range,
        displayAttributedString: NSAttributedString,
        proseToSourceUTF16Offsets: [Int],
        textHeight: CGFloat
    ) {
        self.columnIndex = columnIndex
        self.alignment = alignment
        self.sourceContentRange = sourceContentRange
        self.displayAttributedString = displayAttributedString
        self.proseToSourceUTF16Offsets = proseToSourceUTF16Offsets
        self.textHeight = textHeight
    }

    public static func == (lhs: PipeTableCellRenderModel, rhs: PipeTableCellRenderModel) -> Bool {
        lhs.columnIndex == rhs.columnIndex
            && lhs.alignment == rhs.alignment
            && lhs.sourceContentRange == rhs.sourceContentRange
            && lhs.proseToSourceUTF16Offsets == rhs.proseToSourceUTF16Offsets
            && lhs.textHeight == rhs.textHeight
            && lhs.displayAttributedString.isEqual(to: rhs.displayAttributedString)
    }
}

public struct PipeTableRowRenderModel: @unchecked Sendable, Equatable {
    public let line: DocumentLineIndex
    public let kind: PipeTableRowKind
    public let bodyRowIndex: Int
    public let position: BlockEdgePosition
    public let isActive: Bool
    public let tableWidth: CGFloat
    public let blockquoteOffset: CGFloat
    public let columnWidths: [CGFloat]
    /// How tall the finished row is, also while the caret is in it.
    public let rowHeight: CGFloat
    public let collapsedFirstLineHeight: CGFloat
    public let cells: [PipeTableCellRenderModel]
    public let sourceRowRange: UTF16Range
    public let isTopOfCard: Bool
    public let isBottomOfCard: Bool
    public let hasRenderedRowAbove: Bool

    public init(
        line: DocumentLineIndex,
        kind: PipeTableRowKind,
        bodyRowIndex: Int,
        position: BlockEdgePosition,
        isActive: Bool,
        tableWidth: CGFloat,
        blockquoteOffset: CGFloat,
        columnWidths: [CGFloat],
        rowHeight: CGFloat,
        collapsedFirstLineHeight: CGFloat,
        cells: [PipeTableCellRenderModel],
        sourceRowRange: UTF16Range,
        hasRenderedRowAbove: Bool
    ) {
        self.line = line
        self.kind = kind
        self.bodyRowIndex = bodyRowIndex
        self.position = position
        self.isActive = isActive
        self.tableWidth = tableWidth
        self.blockquoteOffset = blockquoteOffset
        self.columnWidths = columnWidths
        self.rowHeight = rowHeight
        self.collapsedFirstLineHeight = collapsedFirstLineHeight
        self.cells = cells
        self.sourceRowRange = sourceRowRange
        self.isTopOfCard = position == .single || position == .first
        self.isBottomOfCard = position == .single || position == .last
        self.hasRenderedRowAbove = hasRenderedRowAbove
    }

    /// From the top of a finished row to its text. The lines at the top and at the bottom of a row are part of its
    /// height, and not every row has both, so the text moves to the middle between those that are there.
    func textInset(in theme: GalleyEditorTheme) -> CGFloat {
        let padding = kind == .header ? theme.tableHeaderVerticalPadding : theme.tableCellVerticalPadding
        let hasLineAbove = isTopOfCard || hasRenderedRowAbove
        return padding - (hasLineAbove ? 0 : 0.5) - (isBottomOfCard ? 0.5 : 0)
    }
}

public struct PipeTableLayoutSnapshot: @unchecked Sendable, Equatable {
    public let tableFullRange: UTF16Range
    public let tableWidth: CGFloat
    public let columnWidths: [CGFloat]
    public let rowsByLine: [DocumentLineIndex: PipeTableRowRenderModel]

    public init(
        tableFullRange: UTF16Range,
        tableWidth: CGFloat,
        columnWidths: [CGFloat],
        rowsByLine: [DocumentLineIndex: PipeTableRowRenderModel]
    ) {
        self.tableFullRange = tableFullRange
        self.tableWidth = tableWidth
        self.columnWidths = columnWidths
        self.rowsByLine = rowsByLine
    }
}

/// How wide the text of each column wants to be. The first rows of the table decide, whatever is on screen.
final class MeasuredTableColumns {
    let headerWidths: [CGFloat]
    let preferredWidths: [CGFloat]

    init(headerWidths: [CGFloat], preferredWidths: [CGFloat]) {
        self.headerWidths = headerWidths
        self.preferredWidths = preferredWidths
    }

    func isSame(as other: MeasuredTableColumns) -> Bool {
        headerWidths == other.headerWidths && preferredWidths == other.preferredWidths
    }
}

struct PipeTableHit: Equatable {
    /// Where a caret goes.
    let nearestOffset: Int
    /// The character that is hit, or in the blank around the text the nearest one on its line.
    var nearestCharacterOffset: Int?
    let characterOffset: Int?
}

/// The selected Markdown, and the color it has in finished rows.
struct TableSelection: Equatable {
    var range: Range<Int>
    let color: NSColor
}

public enum PipeTableLayoutEngine {
    private static let cellLineSpacing: CGFloat = 5.0

    private struct PreparedCell {
        let columnIndex: Int
        let alignment: PipeTableColumnAlignment
        let sourceContentRange: UTF16Range
        let displayAttributedString: NSAttributedString
        let proseToSourceUTF16Offsets: [Int]
    }

    /// Builds the text of cells as a finished row shows it, also for the row that is open.
    private struct CellBuilder {
        let table: PipeTableDescriptor
        let engine: DualGrammarEngine
        let theme: GalleyEditorTheme
        let columnCount: Int
        let firstBodyLine: Int
        let hiddenSpans: [UTF16Range]
        let inlineSemantics: [SemanticSpan]
        let paragraphStyles: [NSParagraphStyle]

        init(table: PipeTableDescriptor, plan: ConcealmentPlan, engine: DualGrammarEngine, theme: GalleyEditorTheme) {
            self.table = table
            self.engine = engine
            self.theme = theme
            columnCount = max(1, table.columnCount)
            let lastHeaderRange = table.delimiterRowRange ?? table.headerRowRange
            firstBodyLine = (engine.bridge.lineIndex(for: lastHeaderRange.lowerBound)?.rawValue ?? 0) + 1
            hiddenSpans = collectTableHiddenSpans(in: table.fullRange, plan: plan)
            inlineSemantics = collectTableInlineSemantics(in: table.fullRange, plan: plan)
            paragraphStyles = buildColumnParagraphStyles(columnCount: columnCount, alignments: table.columnAlignments)
        }

        func cells(of row: PipeTableRowDescriptor) -> [PreparedCell] {
            let isHeader = row.kind == .header
            let isAltRow = (row.line.rawValue - firstBodyLine) % 2 == 1
            return (0..<columnCount).map { column in
                let contentRange = column < row.cells.count
                    ? row.cells[column].contentRange
                    : UTF16Range(emptyAt: row.range.upperBound)
                let built = buildCellAttributedString(
                    contentRange: contentRange,
                    isHeader: isHeader,
                    codeFill: isHeader
                        ? theme.tableHeaderCodeBackgroundColor
                        : isAltRow ? theme.tableAltRowCodeBackgroundColor : theme.tableCodeBackgroundColor,
                    paragraphStyle: paragraphStyles[column],
                    hiddenSpans: hiddenSpans,
                    inlineSemantics: inlineSemantics,
                    engine: engine,
                    theme: theme
                )
                return PreparedCell(
                    columnIndex: column,
                    alignment: column < table.columnAlignments.count ? table.columnAlignments[column] : .none,
                    sourceContentRange: contentRange,
                    displayAttributedString: built.attributedString,
                    proseToSourceUTF16Offsets: built.proseToSource
                )
            }
        }
    }

    /// `plan` has to cover the measured rows, because it hides Markdown marks only in its own lines.
    static func measureColumns(
        of table: PipeTableDescriptor,
        plan: ConcealmentPlan,
        engine: DualGrammarEngine,
        theme: GalleyEditorTheme
    ) -> MeasuredTableColumns {
        let builder = CellBuilder(table: table, plan: plan, engine: engine, theme: theme)
        let padding = 2 * theme.tableCellHorizontalPadding + 2
        var headerWidths = [CGFloat](repeating: padding, count: builder.columnCount)
        var preferredWidths = headerWidths
        for row in table.rows.prefix(PipeTableDescriptor.measuredRowCount) where row.kind != .delimiter {
            for cell in builder.cells(of: row) {
                let width = measureNaturalWidth(of: cell.displayAttributedString) + padding
                if row.kind == .header {
                    headerWidths[cell.columnIndex] = max(headerWidths[cell.columnIndex], width)
                }
                preferredWidths[cell.columnIndex] = max(preferredWidths[cell.columnIndex], width)
            }
        }
        return MeasuredTableColumns(headerWidths: headerWidths, preferredWidths: preferredWidths)
    }

    /// The rows in the lines of `plan`. A longer word in one of them wraps in its column.
    static func buildSnapshot(
        table: PipeTableDescriptor,
        columns: MeasuredTableColumns,
        plan: ConcealmentPlan,
        engine: DualGrammarEngine,
        theme: GalleyEditorTheme,
        containerWidth: CGFloat,
        blockquoteDepth: Int
    ) -> PipeTableLayoutSnapshot {
        let blockquoteOffset = CGFloat(max(0, blockquoteDepth)) * theme.blockquoteIndent
        let tableWidth = max(120, floor(containerWidth - blockquoteOffset))
        let padX = theme.tableCellHorizontalPadding

        let tableStartLine = engine.bridge.lineIndex(for: table.fullRange.lowerBound) ?? .zero
        let tableLastOffset = table.fullRange.isEmpty
            ? table.fullRange.lowerBound
            : (table.fullRange.upperBound.advanced(by: -1) ?? table.fullRange.lowerBound)
        let tableEndLine = engine.bridge.lineIndex(for: tableLastOffset) ?? tableStartLine
        let delimiterRowIsActive = table.rows.first(where: { $0.kind == .delimiter })?.isActive ?? false

        let builder = CellBuilder(table: table, plan: plan, engine: engine, theme: theme)
        let columnWidths = allocateColumnWidths(
            columnCount: builder.columnCount,
            tableWidth: tableWidth,
            headerWidths: columns.headerWidths,
            preferredWidths: columns.preferredWidths
        )

        let headerSingleLineHeight = singleLineHeight(for: theme.tableHeaderFont)
        let bodySingleLineHeight = singleLineHeight(for: theme.tableBodyFont)

        var rowsByLine: [DocumentLineIndex: PipeTableRowRenderModel] = [:]

        for row in table.rows where row.range.upperBound >= plan.viewportUTF16Range.lowerBound
            && row.range.lowerBound < plan.viewportUTF16Range.upperBound
        {
            let position = edgePosition(
                line: row.line,
                firstLine: tableStartLine,
                lastLine: tableEndLine
            )

            switch row.kind {
            case .delimiter:
                rowsByLine[row.line] = PipeTableRowRenderModel(
                    line: row.line,
                    kind: .delimiter,
                    bodyRowIndex: -1,
                    position: position,
                    isActive: row.isActive,
                    tableWidth: tableWidth,
                    blockquoteOffset: blockquoteOffset,
                    columnWidths: columnWidths,
                    rowHeight: 1.0,
                    collapsedFirstLineHeight: 1.0,
                    cells: [],
                    sourceRowRange: row.range,
                    hasRenderedRowAbove: false
                )

            case .header, .body:
                let isHeader = row.kind == .header
                let bodyIndex = isHeader ? -1 : max(0, row.line.rawValue - builder.firstBodyLine)
                let padY = isHeader ? theme.tableHeaderVerticalPadding : theme.tableCellVerticalPadding
                let minLineHeight = isHeader ? headerSingleLineHeight : bodySingleLineHeight
                let preparedCells = builder.cells(of: row)

                var measuredCells: [PipeTableCellRenderModel] = []
                measuredCells.reserveCapacity(preparedCells.count)
                var maxCellHeight = minLineHeight

                for prepared in preparedCells {
                    let colWidth = columnWidths[prepared.columnIndex]
                    let textWidth = max(12, colWidth - 2 * padX)
                    let cellHeight = measureWrappedHeight(
                        of: prepared.displayAttributedString,
                        width: textWidth,
                        minLineHeight: minLineHeight
                    )
                    maxCellHeight = max(maxCellHeight, cellHeight)
                    measuredCells.append(
                        PipeTableCellRenderModel(
                            columnIndex: prepared.columnIndex,
                            alignment: prepared.alignment,
                            sourceContentRange: prepared.sourceContentRange,
                            displayAttributedString: prepared.displayAttributedString,
                            proseToSourceUTF16Offsets: prepared.proseToSourceUTF16Offsets,
                            textHeight: cellHeight
                        )
                    )
                }

                let rowHeight = ceil(maxCellHeight + 2 * padY)
                let font = isHeader ? theme.tableHeaderFont : theme.tableBodyFont
                let collapsedFirstLineHeight = min(rowHeight, max(1.0, ceil(padY + font.ascender)))
                let hasRenderedRowAbove = !isHeader && (bodyIndex > 0 || delimiterRowIsActive || table.delimiterRowRange == nil)

                rowsByLine[row.line] = PipeTableRowRenderModel(
                    line: row.line,
                    kind: row.kind,
                    bodyRowIndex: bodyIndex,
                    position: position,
                    isActive: row.isActive,
                    tableWidth: tableWidth,
                    blockquoteOffset: blockquoteOffset,
                    columnWidths: columnWidths,
                    rowHeight: rowHeight,
                    collapsedFirstLineHeight: collapsedFirstLineHeight,
                    cells: measuredCells,
                    sourceRowRange: row.range,
                    hasRenderedRowAbove: hasRenderedRowAbove
                )
            }
        }

        return PipeTableLayoutSnapshot(
            tableFullRange: table.fullRange,
            tableWidth: tableWidth,
            columnWidths: columnWidths,
            rowsByLine: rowsByLine
        )
    }

    public static func allocateColumnWidths(
        columnCount: Int,
        tableWidth: CGFloat,
        headerWidths: [CGFloat],
        preferredWidths: [CGFloat]
    ) -> [CGFloat] {
        guard columnCount > 0 else {
            return []
        }
        if columnCount == 1 {
            return [tableWidth]
        }

        let maxUniformMin = max(12, floor(tableWidth / CGFloat(columnCount)))
        let minFloor = min(44, maxUniformMin)
        var minWidths = [CGFloat](repeating: minFloor, count: columnCount)
        for c in 0..<columnCount {
            let headerW = c < headerWidths.count ? headerWidths[c] : minFloor
            minWidths[c] = max(minFloor, min(headerW, min(96, maxUniformMin)))
        }

        var normalizedPreferred = [CGFloat](repeating: minFloor, count: columnCount)
        for c in 0..<columnCount {
            let pref = c < preferredWidths.count ? preferredWidths[c] : minFloor
            normalizedPreferred[c] = max(minWidths[c], pref)
        }

        let preferredSum = normalizedPreferred.reduce(0, +)
        var widths = [CGFloat](repeating: 0, count: columnCount)

        if preferredSum <= tableWidth {
            let slack = tableWidth - preferredSum
            if preferredSum > 0 {
                for c in 0..<columnCount {
                    widths[c] = normalizedPreferred[c] + slack * (normalizedPreferred[c] / preferredSum)
                }
            } else {
                let even = tableWidth / CGFloat(columnCount)
                for c in 0..<columnCount {
                    widths[c] = even
                }
            }
        } else {
            var locked = [Bool](repeating: false, count: columnCount)
            var lockedSum: CGFloat = 0
            var unlockedCount = columnCount

            while unlockedCount > 0 {
                let remaining = max(0, tableWidth - lockedSum)
                let fairShare = remaining / CGFloat(unlockedCount)
                var lockedAny = false
                for c in 0..<columnCount where !locked[c] {
                    if normalizedPreferred[c] <= fairShare {
                        locked[c] = true
                        widths[c] = normalizedPreferred[c]
                        lockedSum += normalizedPreferred[c]
                        unlockedCount -= 1
                        lockedAny = true
                    }
                }
                if !lockedAny {
                    break
                }
            }

            let maxLockedBudget = tableWidth * 0.60
            while unlockedCount > 0 && lockedSum > maxLockedBudget {
                var widestLockedIndex: Int?
                var widestLockedWidth: CGFloat = -1
                for c in 0..<columnCount where locked[c] {
                    if widths[c] > widestLockedWidth {
                        widestLockedWidth = widths[c]
                        widestLockedIndex = c
                    }
                }
                guard let unlockIdx = widestLockedIndex else {
                    break
                }
                locked[unlockIdx] = false
                lockedSum -= widths[unlockIdx]
                widths[unlockIdx] = 0
                unlockedCount += 1
            }

            if unlockedCount > 0 {
                var remainingBudget = max(0, tableWidth - lockedSum)
                var clampedMin = [Bool](repeating: false, count: columnCount)

                while true {
                    var weightSum: CGFloat = 0
                    for c in 0..<columnCount where !locked[c] && !clampedMin[c] {
                        weightSum += pow(max(1, normalizedPreferred[c]), 0.55)
                    }
                    guard weightSum > 0 else {
                        break
                    }

                    var clampedAny = false
                    for c in 0..<columnCount where !locked[c] && !clampedMin[c] {
                        let share = remainingBudget * (pow(max(1, normalizedPreferred[c]), 0.55) / weightSum)
                        if share < minWidths[c] {
                            widths[c] = minWidths[c]
                            clampedMin[c] = true
                            remainingBudget = max(0, remainingBudget - minWidths[c])
                            clampedAny = true
                        }
                    }

                    if !clampedAny {
                        for c in 0..<columnCount where !locked[c] && !clampedMin[c] {
                            widths[c] = remainingBudget * (pow(max(1, normalizedPreferred[c]), 0.55) / weightSum)
                        }
                        break
                    }
                }
            }
        }

        for c in 0..<columnCount {
            widths[c] = max(1, round(widths[c]))
        }

        var delta = tableWidth - widths.reduce(0, +)
        if delta != 0 {
            var widestIndex = 0
            for c in 1..<columnCount where widths[c] > widths[widestIndex] {
                widestIndex = c
            }
            if widths[widestIndex] + delta >= 1 {
                widths[widestIndex] += delta
            } else {
                let step: CGFloat = delta > 0 ? 1 : -1
                var remainingSteps = Int(abs(delta))
                var cursor = widestIndex
                while remainingSteps > 0 {
                    if widths[cursor] + step >= 1 {
                        widths[cursor] += step
                        remainingSteps -= 1
                    }
                    cursor = (cursor + 1) % columnCount
                    if remainingSteps > 0 && cursor == widestIndex && step < 0 {
                        let canDecrement = widths.contains { $0 > 1 }
                        if !canDecrement {
                            break
                        }
                    }
                }
                delta = tableWidth - widths.reduce(0, +)
                if delta != 0 {
                    widths[widestIndex] = max(1, widths[widestIndex] + delta)
                }
            }
        }

        return widths
    }

    static func drawRenderedRow(
        _ row: PipeTableRowRenderModel,
        selection: TableSelection?,
        cardRect: CGRect,
        in context: CGContext,
        theme: GalleyEditorTheme
    ) {
        guard cardRect.width > 0, cardRect.height > 0 else {
            return
        }

        if row.isActive {
            drawActiveRow(row, cardRect: cardRect, in: context, theme: theme)
            return
        }

        if row.kind == .delimiter {
            drawInactiveDelimiterRow(row, cardRect: cardRect, in: context, theme: theme)
            return
        }

        drawInactiveDataRow(row, selection: selection, cardRect: cardRect, in: context, theme: theme)
    }

    /// The selection fills a finished row from top to bottom. Between two cells it runs over the line of the grid when
    /// the `|` between them is selected.
    static func selectionBoxes(
        ofSource source: Range<Int>,
        in row: PipeTableRowRenderModel,
        cardRect: CGRect,
        theme: GalleyEditorTheme
    ) -> [CGRect] {
        let cells = cells(of: row, cardRect: cardRect, theme: theme)
        var boxes: [CGRect] = []
        for (index, (cell, cellRect, textRect)) in cells.enumerated() {
            let content = cell.sourceContentRange.lowerBound.rawValue..<cell.sourceContentRange.upperBound.rawValue
            let previousEnd = index == 0
                ? row.sourceRowRange.lowerBound.rawValue
                : cells[index - 1].cell.sourceContentRange.upperBound.rawValue
            let nextStart = index == cells.count - 1
                ? row.sourceRowRange.upperBound.rawValue + 1
                : cells[index + 1].cell.sourceContentRange.lowerBound.rawValue
            guard source.lowerBound < nextStart, source.upperBound > previousEnd else {
                continue
            }
            let startsBefore = source.lowerBound < content.lowerBound
            let endsAfter = source.upperBound > content.upperBound
            let length = cell.displayAttributedString.length
            guard length > 0 else {
                if startsBefore, endsAfter {
                    boxes.append(cellRect)
                }
                continue
            }
            let offsets = cell.proseToSourceUTF16Offsets
            let lower = min(length, offsets.partitioningIndex(where: { $0 >= source.lowerBound }))
            let upper = min(length, offsets.partitioningIndex(where: { $0 >= source.upperBound }))
            let (lines, origins, frameHeight) = layOutText(cell.displayAttributedString, of: cell, in: textRect)
            var top = cellRect.minY
            for (number, (line, origin)) in zip(lines, origins).enumerated() {
                var descent: CGFloat = 0
                let width = CTLineGetTypographicBounds(line, nil, &descent, nil)
                let isLast = number == lines.count - 1
                let bottom = isLast
                    ? cellRect.maxY
                    : textRect.minY + frameHeight - origin.y + descent + cellLineSpacing / 2
                defer { top = bottom }
                let text = CTLineGetStringRange(line)
                let textEnd = text.location + text.length
                let lineX = textRect.minX + origin.x
                var spans = selectedSpans(of: line, from: lower, to: upper).map { ($0.lowerBound + lineX)...($0.upperBound + lineX) }
                if number == 0 ? startsBefore : lower < text.location && upper > text.location {
                    spans.append(cellRect.minX...max(cellRect.minX, lineX))
                }
                if isLast ? endsAfter : lower < textEnd && upper > textEnd {
                    let lineEnd = min(cellRect.maxX, lineX + width - CTLineGetTrailingWhitespaceWidth(line))
                    spans.append(lineEnd...cellRect.maxX)
                }
                for span in joined(spans) {
                    boxes.append(CGRect(x: span.lowerBound, y: top, width: span.upperBound - span.lowerBound, height: bottom - top))
                }
            }
        }
        return boxes
    }

    /// Text that runs from right to left has its start at the right, so one selection can have more than one span.
    private static func selectedSpans(of line: CTLine, from lower: Int, to upper: Int) -> [ClosedRange<CGFloat>] {
        let runs = (CTLineGetGlyphRuns(line) as? [CTRun]) ?? []
        return runs.compactMap { run in
            let text = CTRunGetStringRange(run)
            let textEnd = text.location + text.length
            guard lower < upper, lower < textEnd, upper > text.location else {
                return nil
            }
            var position = CGPoint.zero
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &position)
            let left = position.x
            let right = left + CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil)
            let isRightToLeft = CTRunGetStatus(run).contains(.rightToLeft)
            let start = lower <= text.location
                ? (isRightToLeft ? right : left)
                : CTLineGetOffsetForStringIndex(line, lower, nil)
            let end = upper >= textEnd
                ? (isRightToLeft ? left : right)
                : CTLineGetOffsetForStringIndex(line, upper, nil)
            return min(start, end)...max(start, end)
        }
    }

    private static func joined(_ spans: [ClosedRange<CGFloat>]) -> [ClosedRange<CGFloat>] {
        spans.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { joined, span in
            if let last = joined.last, span.lowerBound <= last.upperBound + 0.5 {
                joined[joined.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else {
                joined.append(span)
            }
        }
    }

    static func boxes(
        ofSource source: Range<Int>,
        in row: PipeTableRowRenderModel,
        cardRect: CGRect,
        theme: GalleyEditorTheme
    ) -> [CGRect] {
        guard row.kind != .delimiter else {
            return []
        }
        var boxes: [CGRect] = []
        for (cell, _, textRect) in cells(of: row, cardRect: cardRect, theme: theme) {
            let offsets = cell.proseToSourceUTF16Offsets
            let lower = offsets.partitioningIndex(where: { $0 >= source.lowerBound })
            let upper = offsets.partitioningIndex(where: { $0 >= source.upperBound })
            guard cell.displayAttributedString.length > 0,
                  lower < upper || (source.isEmpty && lower < offsets.count && offsets[lower] == source.lowerBound)
            else {
                continue
            }
            let (lines, origins, frameHeight) = layOutText(cell.displayAttributedString, of: cell, in: textRect)
            for (line, origin) in zip(lines, origins) {
                let lineRange = CTLineGetStringRange(line)
                let start = max(lower, lineRange.location)
                let end = min(upper, lineRange.location + lineRange.length)
                guard start < end || (source.isEmpty && start == end) else {
                    continue
                }
                let minX = CTLineGetOffsetForStringIndex(line, start, nil)
                let maxX = CTLineGetOffsetForStringIndex(line, end, nil)
                boxes.append(
                    MatchHighlightStyle.box(
                        minX: textRect.minX + origin.x + min(minX, maxX),
                        maxX: textRect.minX + origin.x + max(minX, maxX),
                        baseline: textRect.minY + frameHeight - origin.y,
                        font: row.kind == .header ? theme.tableHeaderFont : theme.tableBodyFont
                    )
                )
            }
        }
        return boxes
    }

    /// Draws the text without its backgrounds, everything in one color.
    static func drawText(
        of row: PipeTableRowRenderModel,
        color: NSColor,
        cardRect: CGRect,
        in context: CGContext,
        theme: GalleyEditorTheme
    ) {
        guard row.kind != .delimiter else {
            return
        }
        for (cell, cellRect, textRect) in cells(of: row, cardRect: cardRect, theme: theme) {
            drawCellText(cell, color: color, cellRect: cellRect, textRect: textRect, in: context)
        }
    }

    private static func cells(
        of row: PipeTableRowRenderModel,
        cardRect: CGRect,
        theme: GalleyEditorTheme
    ) -> [(cell: PipeTableCellRenderModel, rect: CGRect, textRect: CGRect)] {
        let padX = theme.tableCellHorizontalPadding
        let insetY = row.textInset(in: theme)
        var colX = cardRect.minX
        return zip(row.cells, row.columnWidths).map { cell, colWidth in
            defer { colX += colWidth }
            let rect = CGRect(x: colX, y: cardRect.minY, width: colWidth, height: cardRect.height)
            let textRect = CGRect(
                x: rect.minX + padX,
                y: rect.minY + insetY,
                width: max(1, rect.width - 2 * padX),
                height: max(1, rect.height - 2 * insetY)
            )
            return (cell, rect, textRect)
        }
    }

    private static func layOutText(
        _ text: NSAttributedString,
        of cell: PipeTableCellRenderModel,
        in textRect: CGRect
    ) -> (lines: [CTLine], origins: [CGPoint], height: CGFloat) {
        let height = max(textRect.height, cell.textHeight + 4)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: textRect.width, height: height), transform: nil)
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        let lines = (CTFrameGetLines(frame) as? [CTLine]) ?? []
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        return (lines, origins, height)
    }

    static func hitTest(
        in row: PipeTableRowRenderModel,
        cardRect: CGRect,
        atFragmentPoint point: CGPoint,
        theme: GalleyEditorTheme
    ) -> PipeTableHit {
        if row.kind == .delimiter || row.cells.isEmpty {
            return PipeTableHit(nearestOffset: row.sourceRowRange.lowerBound.rawValue, characterOffset: nil)
        }

        guard let (cell, _, textRect) = cell(atX: point.x, of: row, cardRect: cardRect, theme: theme) else {
            return PipeTableHit(nearestOffset: row.sourceRowRange.lowerBound.rawValue, characterOffset: nil)
        }
        if cell.displayAttributedString.length == 0 || cell.proseToSourceUTF16Offsets.isEmpty {
            return PipeTableHit(nearestOffset: cell.sourceContentRange.lowerBound.rawValue, characterOffset: nil)
        }

        let (lines, origins, frameHeight) = layOutText(cell.displayAttributedString, of: cell, in: textRect)
        guard !lines.isEmpty else {
            return PipeTableHit(nearestOffset: cell.sourceContentRange.lowerBound.rawValue, characterOffset: nil)
        }

        let ctX = point.x - textRect.minX
        let ctY = (textRect.minY + frameHeight) - point.y

        var bestLineIndex = 0
        var isOnLine = false
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for index in 0..<lines.count {
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            CTLineGetTypographicBounds(lines[index], &ascent, &descent, nil)
            let lineMinY = origins[index].y - descent
            let lineMaxY = origins[index].y + ascent
            if ctY >= lineMinY && ctY <= lineMaxY {
                bestLineIndex = index
                isOnLine = true
                break
            }
            let centerY = (lineMinY + lineMaxY) * 0.5
            let distance = abs(ctY - centerY)
            if distance < bestDistance {
                bestDistance = distance
                bestLineIndex = index
            }
        }

        let localLineX = ctX - origins[bestLineIndex].x
        let rawIndex = CTLineGetStringIndexForPosition(lines[bestLineIndex], CGPoint(x: localLineX, y: 0))
        guard rawIndex != kCFNotFound else {
            return PipeTableHit(nearestOffset: cell.sourceContentRange.lowerBound.rawValue, characterOffset: nil)
        }

        let clampedIdx = startOfCharacter(at: rawIndex, in: cell)
        let character = characterIndex(atX: localLineX, nearestBoundary: rawIndex, in: lines[bestLineIndex], of: cell)
        let text = CTLineGetStringRange(lines[bestLineIndex])
        let edge = localLineX < 0 ? text.location : text.location + text.length - 1
        return PipeTableHit(
            nearestOffset: cell.proseToSourceUTF16Offsets[clampedIdx],
            nearestCharacterOffset: cell.proseToSourceUTF16Offsets[character ?? startOfCharacter(at: edge, in: cell)],
            characterOffset: isOnLine ? character.map { cell.proseToSourceUTF16Offsets[$0] } : nil
        )
    }

    private static func cell(
        atX x: CGFloat,
        of row: PipeTableRowRenderModel,
        cardRect: CGRect,
        theme: GalleyEditorTheme
    ) -> (cell: PipeTableCellRenderModel, rect: CGRect, textRect: CGRect)? {
        let cells = cells(of: row, cardRect: cardRect, theme: theme)
        return cells.first { x < $0.rect.maxX } ?? cells.last
    }

    /// Without a glyph for all of it, Core Text also finds places inside a character that has several parts.
    private static func startOfCharacter(at index: Int, in cell: PipeTableCellRenderModel) -> Int {
        let text = cell.displayAttributedString.string as NSString
        guard index < text.length else {
            return text.length
        }
        return text.rangeOfComposedCharacterSequence(at: max(0, index)).location
    }

    /// Up and Down step through the lines that the text of a cell is wrapped into.
    static func lineCount(
        in row: PipeTableRowRenderModel,
        cardRect: CGRect,
        atX x: CGFloat,
        theme: GalleyEditorTheme
    ) -> Int {
        guard let (cell, _, textRect) = cell(atX: x, of: row, cardRect: cardRect, theme: theme),
              cell.displayAttributedString.length > 0
        else {
            return 1
        }
        return max(1, layOutText(cell.displayAttributedString, of: cell, in: textRect).lines.count)
    }

    /// Where the caret would be in the finished row. At the place where a line wraps, `isAtLineEnd` picks the line above.
    static func place(
        ofSource offset: Int,
        isAtLineEnd: Bool,
        in row: PipeTableRowRenderModel,
        cardRect: CGRect,
        theme: GalleyEditorTheme
    ) -> (x: CGFloat, line: Int)? {
        let cells = cells(of: row, cardRect: cardRect, theme: theme)
        guard let (cell, _, textRect) = cells.first(where: { offset <= $0.cell.sourceContentRange.upperBound.rawValue }) ?? cells.last
        else {
            return nil
        }
        let index = min(
            cell.displayAttributedString.length,
            cell.proseToSourceUTF16Offsets.partitioningIndex(where: { $0 >= offset })
        )
        let (lines, origins, _) = layOutText(cell.displayAttributedString, of: cell, in: textRect)
        guard var number = lines.lastIndex(where: { CTLineGetStringRange($0).location <= index }) else {
            return (textRect.minX, 0)
        }
        if isAtLineEnd, number > 0, CTLineGetStringRange(lines[number]).location == index {
            number -= 1
        }
        return (textRect.minX + origins[number].x + CTLineGetOffsetForStringIndex(lines[number], index, nil), number)
    }

    /// The Markdown offset nearest to `x` on one of the lines of a cell, and if that is where the line wraps.
    static func offset(
        atX x: CGFloat,
        line number: Int,
        in row: PipeTableRowRenderModel,
        cardRect: CGRect,
        theme: GalleyEditorTheme
    ) -> (offset: Int, isAtLineEnd: Bool) {
        guard let (cell, _, textRect) = cell(atX: x, of: row, cardRect: cardRect, theme: theme) else {
            return (row.sourceRowRange.lowerBound.rawValue, false)
        }
        let (lines, origins, _) = layOutText(cell.displayAttributedString, of: cell, in: textRect)
        guard cell.displayAttributedString.length > 0, lines.indices.contains(number) else {
            return (cell.sourceContentRange.lowerBound.rawValue, false)
        }
        let found = CTLineGetStringIndexForPosition(
            lines[number], CGPoint(x: x - textRect.minX - origins[number].x, y: 0)
        )
        let index = startOfCharacter(at: found, in: cell)
        let text = CTLineGetStringRange(lines[number])
        return (
            cell.proseToSourceUTF16Offsets[index],
            number < lines.count - 1 && index == text.location + text.length
        )
    }

    /// The last selected character in the row may have hidden Markdown after it, such as `**`. The selection ends before that.
    static func endOfText(before offset: Int, in row: PipeTableRowRenderModel) -> Int {
        guard let cell = row.cells.first(where: {
            $0.sourceContentRange.lowerBound.rawValue < offset && offset <= $0.sourceContentRange.upperBound.rawValue
        }) else {
            return offset
        }
        let index = cell.proseToSourceUTF16Offsets.partitioningIndex(where: { $0 >= offset })
        return index == 0 ? offset : min(offset, cell.proseToSourceUTF16Offsets[index - 1] + 1)
    }

    /// `nearestBoundary` is a caret position, so past the middle of a glyph it names the next character.
    private static func characterIndex(
        atX x: CGFloat,
        nearestBoundary: Int,
        in line: CTLine,
        of cell: PipeTableCellRenderModel
    ) -> Int? {
        guard x >= 0, x < CTLineGetTypographicBounds(line, nil, nil, nil) else {
            return nil
        }
        let isPastPointer = CTLineGetOffsetForStringIndex(line, nearestBoundary, nil) > x
        let index = isPastPointer ? nearestBoundary - 1 : nearestBoundary
        let text = cell.displayAttributedString.string as NSString
        guard index >= 0, index < text.length else {
            return nil
        }
        return text.rangeOfComposedCharacterSequence(at: index).location
    }

    private static func drawInactiveDelimiterRow(
        _ row: PipeTableRowRenderModel,
        cardRect: CGRect,
        in context: CGContext,
        theme: GalleyEditorTheme
    ) {
        context.saveGState()
        let sepColor = row.isBottomOfCard ? theme.tableBorderColor : theme.tableHeaderBorderColor
        context.setFillColor(sepColor.cgColor)
        context.fill(
            CGRect(
                x: cardRect.minX + 1.0,
                y: cardRect.minY,
                width: max(0, cardRect.width - 2.0),
                height: cardRect.height
            )
        )

        context.setFillColor(theme.tableBorderColor.cgColor)
        context.fill(CGRect(x: cardRect.minX, y: cardRect.minY, width: 1.0, height: cardRect.height))
        context.fill(CGRect(x: cardRect.maxX - 1.0, y: cardRect.minY, width: 1.0, height: cardRect.height))
        context.restoreGState()
    }

    private static func drawInactiveDataRow(
        _ row: PipeTableRowRenderModel,
        selection: TableSelection?,
        cardRect: CGRect,
        in context: CGContext,
        theme: GalleyEditorTheme
    ) {
        let isHeader = row.kind == .header
        let radius = min(theme.tableCornerRadius, min(cardRect.width, cardRect.height) * 0.5)
        let topRadius = row.isTopOfCard ? radius : 0
        let bottomRadius = row.isBottomOfCard ? radius : 0

        let fillColor: NSColor
        if isHeader {
            fillColor = theme.tableHeaderBackgroundColor
        } else if row.bodyRowIndex % 2 == 1 {
            fillColor = theme.tableAltRowBackgroundColor
        } else {
            fillColor = theme.tableBackgroundColor
        }

        context.saveGState()
        let fillPath = cardPath(in: cardRect, topRadius: topRadius, bottomRadius: bottomRadius)
        context.setFillColor(fillColor.cgColor)
        context.addPath(fillPath)
        context.fillPath()

        if let selection {
            context.saveGState()
            context.addPath(fillPath)
            context.clip()
            context.setFillColor(selection.color.cgColor)
            context.fill(
                selectionBoxes(ofSource: selection.range, in: row, cardRect: cardRect, theme: theme)
                    .map(context.onWholePixels)
            )
            context.restoreGState()
        }

        if row.hasRenderedRowAbove {
            let lineY = cardRect.minY + 0.5
            context.setStrokeColor(theme.tableGridLineColor.cgColor)
            context.setLineWidth(1.0)
            context.move(to: CGPoint(x: cardRect.minX + 0.5, y: lineY))
            context.addLine(to: CGPoint(x: cardRect.maxX - 0.5, y: lineY))
            context.strokePath()
        }

        if row.columnWidths.count > 1 {
            let lineTop = cardRect.minY + (row.isTopOfCard ? 1.0 : 0)
            let lineBottom = cardRect.maxY - (row.isBottomOfCard ? 1.0 : 0)
            context.setStrokeColor(theme.tableGridLineColor.cgColor)
            context.setLineWidth(1.0)
            var colX = cardRect.minX
            for index in 0..<(row.columnWidths.count - 1) {
                colX += row.columnWidths[index]
                let x = colX + 0.5
                context.move(to: CGPoint(x: x, y: lineTop))
                context.addLine(to: CGPoint(x: x, y: lineBottom))
            }
            context.strokePath()
        }

        for (cell, cellRect, textRect) in cells(of: row, cardRect: cardRect, theme: theme) {
            drawCellText(cell, cellRect: cellRect, textRect: textRect, in: context)
        }

        strokeOuterCardBorder(
            position: row.position,
            cardRect: cardRect,
            radius: radius,
            borderColor: theme.tableBorderColor,
            in: context
        )
        context.restoreGState()
    }

    private static func drawActiveRow(
        _ row: PipeTableRowRenderModel,
        cardRect: CGRect,
        in context: CGContext,
        theme: GalleyEditorTheme
    ) {
        let cardRect = context.onWholePixels(cardRect)
        let radius = min(theme.tableCornerRadius, min(cardRect.width, cardRect.height) * 0.5)
        let topRadius = row.isTopOfCard ? radius : 0
        let bottomRadius = row.isBottomOfCard ? radius : 0

        context.saveGState()
        let fillPath = cardPath(in: cardRect, topRadius: topRadius, bottomRadius: bottomRadius)
        context.setFillColor(theme.tableActiveRowBackgroundColor.cgColor)
        context.addPath(fillPath)
        context.fillPath()

        context.setStrokeColor(theme.tableHeaderBorderColor.cgColor)
        context.setLineWidth(1.0)
        if !row.isTopOfCard {
            let topY = cardRect.minY + 0.5
            context.move(to: CGPoint(x: cardRect.minX + 0.5, y: topY))
            context.addLine(to: CGPoint(x: cardRect.maxX - 0.5, y: topY))
        }
        if !row.isBottomOfCard {
            let bottomY = cardRect.maxY - 0.5
            context.move(to: CGPoint(x: cardRect.minX + 0.5, y: bottomY))
            context.addLine(to: CGPoint(x: cardRect.maxX - 0.5, y: bottomY))
        }
        context.strokePath()

        strokeOuterCardBorder(
            position: row.position,
            cardRect: cardRect,
            radius: radius,
            borderColor: theme.tableBorderColor,
            in: context
        )
        context.restoreGState()
    }

    private static func drawCellText(
        _ cell: PipeTableCellRenderModel,
        color: NSColor? = nil,
        cellRect: CGRect,
        textRect: CGRect,
        in context: CGContext
    ) {
        guard cell.displayAttributedString.length > 0 else {
            return
        }

        let resolvedAttributed = resolveForegroundColorsForCurrentAppearance(cell.displayAttributedString, replacedBy: color)
        let (lines, origins, frameHeight) = layOutText(resolvedAttributed, of: cell, in: textRect)
        guard !lines.isEmpty else {
            return
        }

        context.saveGState()
        context.clip(to: cellRect.insetBy(dx: 1, dy: 0.5))
        context.translateBy(x: textRect.minX, y: textRect.minY + frameHeight)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity

        for lineIndex in 0..<lines.count {
            let line = lines[lineIndex]
            let lineOrigin = origins[lineIndex]
            let runs = (CTLineGetGlyphRuns(line) as? [CTRun]) ?? []

            var pendingPillRect: CGRect?
            var pendingPillColor: NSColor?

            func flushPill() {
                guard let rect = pendingPillRect, let color = pendingPillColor else {
                    return
                }
                let pillRect = rect.insetBy(dx: -2.5, dy: -1.0)
                let pillPath = CGPath(
                    roundedRect: pillRect,
                    cornerWidth: 3.0,
                    cornerHeight: 3.0,
                    transform: nil
                )
                context.setFillColor(color.cgColor)
                context.addPath(pillPath)
                context.fillPath()
                pendingPillRect = nil
                pendingPillColor = nil
            }

            for run in runs {
                let attrs = CTRunGetAttributes(run) as NSDictionary
                if color == nil, let bgColor = attrs[GalleyTableAttributes.inlineCodeBackground] as? NSColor {
                    let runRange = CTRunGetStringRange(run)
                    let xStart = CTLineGetOffsetForStringIndex(line, runRange.location, nil)
                    let xEnd = CTLineGetOffsetForStringIndex(line, runRange.location + runRange.length, nil)
                    var ascent: CGFloat = 0
                    var descent: CGFloat = 0
                    CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil)
                    let runRect = CGRect(
                        x: lineOrigin.x + min(xStart, xEnd),
                        y: lineOrigin.y - descent,
                        width: abs(xEnd - xStart),
                        height: ascent + descent
                    )
                    if let existingRect = pendingPillRect, pendingPillColor == bgColor {
                        pendingPillRect = existingRect.union(runRect)
                    } else {
                        flushPill()
                        pendingPillRect = runRect
                        pendingPillColor = bgColor
                    }
                } else {
                    flushPill()
                }
            }
            flushPill()
        }

        for lineIndex in 0..<lines.count {
            context.textPosition = origins[lineIndex]
            CTLineDraw(lines[lineIndex], context)
        }

        for lineIndex in 0..<lines.count {
            let line = lines[lineIndex]
            let lineOrigin = origins[lineIndex]
            let runs = (CTLineGetGlyphRuns(line) as? [CTRun]) ?? []

            for run in runs {
                let attrs = CTRunGetAttributes(run) as NSDictionary
                let underlineColor = attrs[GalleyTableAttributes.underlineColor] as? NSColor
                let strikethroughColor = attrs[GalleyTableAttributes.strikethroughColor] as? NSColor
                guard underlineColor != nil || strikethroughColor != nil else {
                    continue
                }

                let runRange = CTRunGetStringRange(run)
                let xStart = CTLineGetOffsetForStringIndex(line, runRange.location, nil)
                let xEnd = CTLineGetOffsetForStringIndex(line, runRange.location + runRange.length, nil)
                let minX = lineOrigin.x + min(xStart, xEnd)
                let maxX = lineOrigin.x + max(xStart, xEnd)
                guard maxX > minX else {
                    continue
                }

                if let underlineColor {
                    let y = lineOrigin.y - 2.0
                    context.setStrokeColor((color ?? underlineColor).cgColor)
                    context.setLineWidth(1.0)
                    context.move(to: CGPoint(x: minX, y: y))
                    context.addLine(to: CGPoint(x: maxX, y: y))
                    context.strokePath()
                }

                if let strikethroughColor {
                    let font = attrs[NSAttributedString.Key.font] as? NSFont
                    let xHeight = font?.xHeight ?? 6.5
                    let y = lineOrigin.y + xHeight * 0.48
                    context.setStrokeColor((color ?? strikethroughColor).cgColor)
                    context.setLineWidth(1.0)
                    context.move(to: CGPoint(x: minX, y: y))
                    context.addLine(to: CGPoint(x: maxX, y: y))
                    context.strokePath()
                }
            }
        }

        context.restoreGState()
    }

    private static func resolveForegroundColorsForCurrentAppearance(
        _ source: NSAttributedString,
        replacedBy color: NSColor?
    ) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: source)
        let fullRange = NSRange(location: 0, length: mutable.length)
        if let color {
            mutable.addAttribute(.foregroundColor, value: color, range: fullRange)
        }
        mutable.enumerateAttribute(.foregroundColor, in: fullRange) { value, subrange, _ in
            if let nsColor = value as? NSColor {
                mutable.addAttribute(
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String),
                    value: nsColor.cgColor,
                    range: subrange
                )
            }
        }
        return mutable
    }

    private static func strokeOuterCardBorder(
        position: BlockEdgePosition,
        cardRect: CGRect,
        radius: CGFloat,
        borderColor: NSColor,
        in context: CGContext
    ) {
        let roundTop = position == .single || position == .first
        let roundBottom = position == .single || position == .last

        let leftX = cardRect.minX + 0.5
        let rightX = cardRect.maxX - 0.5
        let topY = roundTop ? (cardRect.minY + 0.5) : cardRect.minY
        let bottomY = roundBottom ? (cardRect.maxY - 0.5) : cardRect.maxY
        let borderRect = CGRect(
            x: leftX,
            y: topY,
            width: max(0, rightX - leftX),
            height: max(0, bottomY - topY)
        )
        let strokeRadius = min(radius, min(borderRect.width, borderRect.height) * 0.5)

        let borderPath = CGMutablePath()
        switch position {
        case .single:
            borderPath.addPath(
                cardPath(in: borderRect, topRadius: strokeRadius, bottomRadius: strokeRadius)
            )
        case .first:
            borderPath.move(to: CGPoint(x: borderRect.minX, y: borderRect.maxY))
            borderPath.addLine(to: CGPoint(x: borderRect.minX, y: borderRect.minY + strokeRadius))
            borderPath.addArc(
                tangent1End: CGPoint(x: borderRect.minX, y: borderRect.minY),
                tangent2End: CGPoint(x: borderRect.minX + strokeRadius, y: borderRect.minY),
                radius: strokeRadius
            )
            borderPath.addLine(to: CGPoint(x: borderRect.maxX - strokeRadius, y: borderRect.minY))
            borderPath.addArc(
                tangent1End: CGPoint(x: borderRect.maxX, y: borderRect.minY),
                tangent2End: CGPoint(x: borderRect.maxX, y: borderRect.minY + strokeRadius),
                radius: strokeRadius
            )
            borderPath.addLine(to: CGPoint(x: borderRect.maxX, y: borderRect.maxY))
        case .middle:
            borderPath.move(to: CGPoint(x: borderRect.minX, y: borderRect.minY))
            borderPath.addLine(to: CGPoint(x: borderRect.minX, y: borderRect.maxY))
            borderPath.move(to: CGPoint(x: borderRect.maxX, y: borderRect.minY))
            borderPath.addLine(to: CGPoint(x: borderRect.maxX, y: borderRect.maxY))
        case .last:
            borderPath.move(to: CGPoint(x: borderRect.minX, y: borderRect.minY))
            borderPath.addLine(to: CGPoint(x: borderRect.minX, y: borderRect.maxY - strokeRadius))
            borderPath.addArc(
                tangent1End: CGPoint(x: borderRect.minX, y: borderRect.maxY),
                tangent2End: CGPoint(x: borderRect.minX + strokeRadius, y: borderRect.maxY),
                radius: strokeRadius
            )
            borderPath.addLine(to: CGPoint(x: borderRect.maxX - strokeRadius, y: borderRect.maxY))
            borderPath.addArc(
                tangent1End: CGPoint(x: borderRect.maxX, y: borderRect.maxY),
                tangent2End: CGPoint(x: borderRect.maxX, y: borderRect.maxY - strokeRadius),
                radius: strokeRadius
            )
            borderPath.addLine(to: CGPoint(x: borderRect.maxX, y: borderRect.minY))
        }

        context.setStrokeColor(borderColor.cgColor)
        context.setLineWidth(1.0)
        context.addPath(borderPath)
        context.strokePath()
    }

    private static func cardPath(
        in rect: CGRect,
        topRadius: CGFloat,
        bottomRadius: CGFloat
    ) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + topRadius, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - topRadius, y: rect.minY))
        if topRadius > 0 {
            path.addArc(
                tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                tangent2End: CGPoint(x: rect.maxX, y: rect.minY + topRadius),
                radius: topRadius
            )
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - bottomRadius))
        if bottomRadius > 0 {
            path.addArc(
                tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                tangent2End: CGPoint(x: rect.maxX - bottomRadius, y: rect.maxY),
                radius: bottomRadius
            )
        }
        path.addLine(to: CGPoint(x: rect.minX + bottomRadius, y: rect.maxY))
        if bottomRadius > 0 {
            path.addArc(
                tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                tangent2End: CGPoint(x: rect.minX, y: rect.maxY - bottomRadius),
                radius: bottomRadius
            )
        }
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + topRadius))
        if topRadius > 0 {
            path.addArc(
                tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                tangent2End: CGPoint(x: rect.minX + topRadius, y: rect.minY),
                radius: topRadius
            )
        }
        path.closeSubpath()
        return path
    }

    private static func collectTableHiddenSpans(
        in tableRange: UTF16Range,
        plan: ConcealmentPlan
    ) -> [UTF16Range] {
        var ranges: [UTF16Range] = []

        func collect(from spans: [ConcealedSpan]) {
            guard !spans.isEmpty else {
                return
            }
            var low = 0
            var high = spans.count
            while low < high {
                let mid = low + (high - low) / 2
                if spans[mid].range.upperBound <= tableRange.lowerBound {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            for index in low..<spans.count {
                let span = spans[index]
                if span.range.lowerBound >= tableRange.upperBound {
                    break
                }
                if !span.kind.isBlockLevel, !span.range.isEmpty {
                    ranges.append(span.range)
                }
            }
        }

        collect(from: plan.concealedSpans)
        collect(from: plan.revealedDelimiterSpans)

        if ranges.count > 1 {
            ranges.sort { lhs, rhs in
                if lhs.lowerBound != rhs.lowerBound {
                    return lhs.lowerBound < rhs.lowerBound
                }
                return lhs.upperBound < rhs.upperBound
            }
        }
        return ranges
    }

    private static func collectTableInlineSemantics(
        in tableRange: UTF16Range,
        plan: ConcealmentPlan
    ) -> [SemanticSpan] {
        let spans = plan.semanticSpans
        guard !spans.isEmpty else {
            return []
        }

        var low = 0
        var high = spans.count
        while low < high {
            let mid = low + (high - low) / 2
            if spans[mid].range.lowerBound < tableRange.lowerBound {
                low = mid + 1
            } else {
                high = mid
            }
        }

        var result: [SemanticSpan] = []
        for index in low..<spans.count {
            let span = spans[index]
            if span.range.lowerBound >= tableRange.upperBound {
                break
            }
            switch span.kind {
            case .emphasis, .strongEmphasis, .strikethrough, .codeSpan, .link, .image:
                result.append(span)
            default:
                break
            }
        }
        return result
    }

    private static func buildColumnParagraphStyles(
        columnCount: Int,
        alignments: [PipeTableColumnAlignment]
    ) -> [NSParagraphStyle] {
        var styles: [NSParagraphStyle] = []
        styles.reserveCapacity(columnCount)
        for col in 0..<columnCount {
            let alignment: PipeTableColumnAlignment = col < alignments.count ? alignments[col] : .none
            let style = NSMutableParagraphStyle()
            switch alignment {
            case .center:
                style.alignment = .center
            case .right:
                style.alignment = .right
            case .left, .none:
                style.alignment = .left
            }
            style.lineBreakMode = .byWordWrapping
            style.lineSpacing = cellLineSpacing
            styles.append(style.copy() as! NSParagraphStyle)
        }
        return styles
    }

    private static func buildCellAttributedString(
        contentRange: UTF16Range,
        isHeader: Bool,
        codeFill: NSColor,
        paragraphStyle: NSParagraphStyle,
        hiddenSpans: [UTF16Range],
        inlineSemantics: [SemanticSpan],
        engine: DualGrammarEngine,
        theme: GalleyEditorTheme
    ) -> (attributedString: NSAttributedString, proseToSource: [Int]) {
        let baseFont = isHeader ? theme.tableHeaderFont : theme.tableBodyFont
        let baseColor = isHeader ? theme.headingColor : theme.proseColor
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: baseColor,
            .paragraphStyle: paragraphStyle
        ]

        guard !contentRange.isEmpty,
              let utf8Range = engine.bridge.utf8Range(for: contentRange, in: engine.buffer),
              let rawText = engine.buffer.string(in: utf8Range)
        else {
            return (
                NSAttributedString(string: "", attributes: baseAttrs),
                [contentRange.lowerBound.rawValue]
            )
        }

        let rawNS = DamagedByte.drawn(in: rawText) as NSString
        let rawLength = rawNS.length
        let cellStart = contentRange.lowerBound.rawValue
        let cellEnd = contentRange.upperBound.rawValue

        var hiddenLocal: [Range<Int>] = []
        if !hiddenSpans.isEmpty {
            var low = 0
            var high = hiddenSpans.count
            while low < high {
                let mid = low + (high - low) / 2
                if hiddenSpans[mid].upperBound <= contentRange.lowerBound {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            for index in low..<hiddenSpans.count {
                let span = hiddenSpans[index]
                if span.lowerBound >= contentRange.upperBound {
                    break
                }
                let localStart = max(0, span.lowerBound.rawValue - cellStart)
                let localEnd = min(rawLength, span.upperBound.rawValue - cellStart)
                if localStart < localEnd {
                    if let last = hiddenLocal.last, localStart <= last.upperBound {
                        hiddenLocal[hiddenLocal.count - 1] = last.lowerBound..<max(last.upperBound, localEnd)
                    } else {
                        hiddenLocal.append(localStart..<localEnd)
                    }
                }
            }
        }

        var displayUnits: [unichar] = []
        displayUnits.reserveCapacity(rawLength)
        var proseToSource: [Int] = []
        proseToSource.reserveCapacity(rawLength + 1)
        var localToProse = [Int](repeating: 0, count: rawLength + 1)

        var hiddenIdx = 0
        var prosePos = 0
        for localPos in 0..<rawLength {
            localToProse[localPos] = prosePos
            while hiddenIdx < hiddenLocal.count && hiddenLocal[hiddenIdx].upperBound <= localPos {
                hiddenIdx += 1
            }
            if hiddenIdx < hiddenLocal.count && hiddenLocal[hiddenIdx].contains(localPos) {
                continue
            }
            displayUnits.append(rawNS.character(at: localPos))
            proseToSource.append(cellStart + localPos)
            prosePos += 1
        }
        localToProse[rawLength] = prosePos
        proseToSource.append(cellEnd)

        let displayText = NSString(characters: displayUnits, length: displayUnits.count) as String
        let attributed = NSMutableAttributedString(string: displayText, attributes: baseAttrs)

        if !inlineSemantics.isEmpty && attributed.length > 0 {
            var low = 0
            var high = inlineSemantics.count
            while low < high {
                let mid = low + (high - low) / 2
                if inlineSemantics[mid].range.lowerBound < contentRange.lowerBound {
                    low = mid + 1
                } else {
                    high = mid
                }
            }

            for index in low..<inlineSemantics.count {
                let span = inlineSemantics[index]
                if span.range.lowerBound >= contentRange.upperBound {
                    break
                }
                let localStart = max(0, span.range.lowerBound.rawValue - cellStart)
                let localEnd = min(rawLength, span.range.upperBound.rawValue - cellStart)
                guard localStart < localEnd else {
                    continue
                }
                let proseStart = localToProse[localStart]
                let proseEnd = localToProse[localEnd]
                guard proseStart < proseEnd else {
                    continue
                }
                let proseNSRange = NSRange(location: proseStart, length: proseEnd - proseStart)

                switch span.kind {
                case .emphasis:
                    applyCellFontTrait(.italic, in: proseNSRange, isHeader: isHeader, theme: theme, to: attributed)

                case .strongEmphasis:
                    applyCellFontTrait(.bold, in: proseNSRange, isHeader: isHeader, theme: theme, to: attributed)
                    attributed.enumerateAttribute(.foregroundColor, in: proseNSRange) { existing, subrange, _ in
                        if let color = existing as? NSColor,
                           color == theme.linkColor || color == theme.inlineCodeColor
                        {
                            return
                        }
                        attributed.addAttribute(.foregroundColor, value: theme.strongColor, range: subrange)
                    }

                case .strikethrough:
                    attributed.addAttributes(
                        [
                            .foregroundColor: theme.secondaryTextColor,
                            GalleyTableAttributes.strikethroughColor: theme.secondaryTextColor
                        ],
                        range: proseNSRange
                    )

                case .codeSpan:
                    attributed.addAttributes(
                        [
                            .font: theme.tableInlineCodeFont,
                            .foregroundColor: theme.inlineCodeColor,
                            GalleyTableAttributes.inlineCodeBackground: codeFill
                        ],
                        range: proseNSRange
                    )

                case .link, .image:
                    attributed.addAttributes(
                        [
                            .foregroundColor: theme.linkColor,
                            GalleyTableAttributes.underlineColor: theme.linkColor
                        ],
                        range: proseNSRange
                    )

                default:
                    break
                }
            }
        }

        return (attributed.copy() as! NSAttributedString, proseToSource)
    }

    private static func applyCellFontTrait(
        _ addedTrait: GalleyFontTraits,
        in range: NSRange,
        isHeader: Bool,
        theme: GalleyEditorTheme,
        to attributed: NSMutableAttributedString
    ) {
        attributed.enumerateAttribute(.font, in: range) { existing, subrange, _ in
            guard let currentFont = existing as? NSFont else {
                return
            }
            if currentFont === theme.tableInlineCodeFont {
                return
            }
            var traits = existingCellTraits(of: currentFont, isHeader: isHeader, theme: theme)
            traits.insert(addedTrait)
            attributed.addAttribute(
                .font,
                value: theme.tableCellFont(traits: traits, isHeader: isHeader),
                range: subrange
            )
        }
    }

    private static func existingCellTraits(
        of font: NSFont,
        isHeader: Bool,
        theme: GalleyEditorTheme
    ) -> GalleyFontTraits {
        if isHeader {
            return font === theme.tableHeaderItalicFont ? [.bold, .italic] : .bold
        }
        if font === theme.tableBodyBoldItalicFont {
            return [.bold, .italic]
        }
        if font === theme.tableBodyBoldFont {
            return .bold
        }
        if font === theme.tableBodyItalicFont {
            return .italic
        }
        return []
    }

    private static func measureNaturalWidth(of attributed: NSAttributedString) -> CGFloat {
        guard attributed.length > 0 else {
            return 0
        }
        let line = CTLineCreateWithAttributedString(attributed)
        return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }

    private static func singleLineHeight(for font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    private static func measureWrappedHeight(
        of attributed: NSAttributedString,
        width: CGFloat,
        minLineHeight: CGFloat
    ) -> CGFloat {
        guard attributed.length > 0 else {
            return minLineHeight
        }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: width, height: .greatestFiniteMagnitude),
            nil
        )
        return max(minLineHeight, ceil(suggested.height))
    }

    private static func edgePosition(
        line: DocumentLineIndex,
        firstLine: DocumentLineIndex,
        lastLine: DocumentLineIndex
    ) -> BlockEdgePosition {
        if firstLine == lastLine {
            return .single
        }
        if line == firstLine {
            return .first
        }
        if line == lastLine {
            return .last
        }
        return .middle
    }
}
