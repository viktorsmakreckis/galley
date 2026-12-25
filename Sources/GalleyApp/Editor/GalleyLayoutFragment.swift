import AppKit
import CoreText
import GalleyCore

public enum BlockEdgePosition: Sendable, Equatable {
    case single
    case first
    case middle
    case last
}

public enum FencedCodeFragmentChrome: Sendable, Equatable {
    case styledCard(position: BlockEdgePosition, language: String?)
    case hangingContent(position: BlockEdgePosition, language: String?)

    public var position: BlockEdgePosition {
        switch self {
        case .styledCard(let position, _), .hangingContent(let position, _):
            return position
        }
    }

    public var language: String? {
        switch self {
        case .styledCard(_, let language), .hangingContent(_, let language):
            return language
        }
    }
}

public enum BlockSurfaceChrome: Sendable, Equatable {
    case fencedCode(FencedCodeFragmentChrome)
    case pipeTable(PipeTableRowRenderModel)
    case frontmatter(position: BlockEdgePosition, kind: FrontmatterKind)
    case thematicBreak
}

public enum ListLineOrnament: Sendable, Equatable {
    case unorderedBullet(depth: Int, bullet: UnorderedListBullet)
    case taskCheckbox(depth: Int, isChecked: Bool, bracketRange: UTF16Range, orderedPrefixColumns: Int)
}

public struct TaskCheckboxHitTarget: Sendable, Equatable {
    public let bracketRange: UTF16Range
    public let isChecked: Bool
    public let visualRect: CGRect
    public let hitRect: CGRect

    public init(
        bracketRange: UTF16Range,
        isChecked: Bool,
        visualRect: CGRect,
        hitRect: CGRect
    ) {
        self.bracketRange = bracketRange
        self.isChecked = isChecked
        self.visualRect = visualRect
        self.hitRect = hitRect
    }
}

public struct GalleyFragmentDecoration: Sendable, Equatable {
    public let hangingMarker: HangingMarginMarker?
    public let isActiveLine: Bool
    public let blockquoteDepth: Int
    public let blockSurface: BlockSurfaceChrome?
    public let listOrnament: ListLineOrnament?
    public let theme: GalleyEditorTheme
    public let containerWidth: CGFloat

    public var fencedCodeChrome: FencedCodeFragmentChrome? {
        if case .fencedCode(let chrome) = blockSurface {
            return chrome
        }
        return nil
    }

    public init(
        hangingMarker: HangingMarginMarker?,
        isActiveLine: Bool,
        blockquoteDepth: Int,
        blockSurface: BlockSurfaceChrome?,
        listOrnament: ListLineOrnament? = nil,
        theme: GalleyEditorTheme,
        containerWidth: CGFloat
    ) {
        self.hangingMarker = hangingMarker
        self.isActiveLine = isActiveLine
        self.blockquoteDepth = blockquoteDepth
        self.blockSurface = blockSurface
        self.listOrnament = listOrnament
        self.theme = theme
        self.containerWidth = containerWidth
    }

    public init(
        hangingMarker: HangingMarginMarker?,
        isActiveLine: Bool,
        blockquoteDepth: Int,
        fencedCodeChrome: FencedCodeFragmentChrome?,
        theme: GalleyEditorTheme,
        containerWidth: CGFloat
    ) {
        self.init(
            hangingMarker: hangingMarker,
            isActiveLine: isActiveLine,
            blockquoteDepth: blockquoteDepth,
            blockSurface: fencedCodeChrome.map(BlockSurfaceChrome.fencedCode),
            listOrnament: nil,
            theme: theme,
            containerWidth: containerWidth
        )
    }

    public static func plain(
        theme: GalleyEditorTheme,
        containerWidth: CGFloat
    ) -> GalleyFragmentDecoration {
        GalleyFragmentDecoration(
            hangingMarker: nil,
            isActiveLine: false,
            blockquoteDepth: 0,
            blockSurface: nil,
            listOrnament: nil,
            theme: theme,
            containerWidth: containerWidth
        )
    }
}

public final class GalleyLayoutFragment: NSTextLayoutFragment {
    public let decoration: GalleyFragmentDecoration
    /// Where the paragraph started when `decoration` was made. TextKit keeps this fragment when only
    /// text above it changes, so the source offsets in `decoration` fall behind by that change.
    private let decoratedStartOffset: Int
    internal weak var layoutDelegate: GalleyLayoutManagerDelegate?

    public init(
        textElement: NSTextElement,
        range rangeInElement: NSTextRange?,
        decoration: GalleyFragmentDecoration
    ) {
        self.decoration = decoration
        decoratedStartOffset = Self.startOffset(of: textElement)
        super.init(textElement: textElement, range: rangeInElement)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static func startOffset(of element: NSTextElement?) -> Int {
        guard let content = element?.textContentManager, let range = element?.elementRange else {
            return 0
        }
        return content.offset(from: content.documentRange.location, to: range.location)
    }

    private var offsetShift: Int {
        Self.startOffset(of: textElement) - decoratedStartOffset
    }

    public var taskCheckboxHitTarget: TaskCheckboxHitTarget? {
        guard case .taskCheckbox(let depth, let isChecked, let decoratedRange, let orderedPrefixColumns) = decoration.listOrnament,
              let bracketStart = decoratedRange.lowerBound.advanced(by: offsetShift),
              let bracketRange = UTF16Range(location: bracketStart, length: decoratedRange.length)
        else {
            return nil
        }
        let visualRect = checkboxVisualRect(
            depth: depth,
            orderedPrefixColumns: orderedPrefixColumns,
            at: .zero
        )
        return TaskCheckboxHitTarget(
            bracketRange: bracketRange,
            isChecked: isChecked,
            visualRect: visualRect,
            hitRect: visualRect.insetBy(dx: -3, dy: -3)
        )
    }

    public func taskCheckboxContainerHitRect() -> CGRect? {
        guard let target = taskCheckboxHitTarget else {
            return nil
        }
        return target.hitRect.offsetBy(
            dx: layoutFragmentFrame.origin.x,
            dy: layoutFragmentFrame.origin.y
        )
    }

    public func hitTestRenderedTableUTF16Offset(atContainerPoint containerPoint: CGPoint) -> Int? {
        hitTestRenderedTable(atContainerPoint: containerPoint).map { $0.nearestOffset + offsetShift }
    }

    func renderedTableCharacterUTF16Offset(underContainerPoint containerPoint: CGPoint) -> Int? {
        hitTestRenderedTable(atContainerPoint: containerPoint)?.characterOffset.map { $0 + offsetShift }
    }

    /// The caret and the character for a click in a finished row.
    func finishedPress(atContainerPoint containerPoint: CGPoint) -> (caret: Int, character: Int)? {
        hitTestRenderedTable(atContainerPoint: containerPoint).map {
            (startOfEscape(at: $0.nearestOffset + offsetShift), ($0.nearestCharacterOffset ?? $0.nearestOffset) + offsetShift)
        }
    }

    var isRenderedTableRow: Bool {
        finishedRow != nil
    }

    private var finishedRow: PipeTableRowRenderModel? {
        guard case .pipeTable(let row) = decoration.blockSurface, !row.isActive else {
            return nil
        }
        return row
    }

    /// The `|---|` row, which a finished table shows as a line. Up and Down pass over it.
    var isFoldedDelimiterRow: Bool {
        finishedRow?.kind == .delimiter
    }

    /// How many lines the text of the cell at `x` has. All of these take places in the coordinates of the text container.
    func finishedLineCount(atX x: CGFloat) -> Int? {
        finishedRow.map {
            PipeTableLayoutEngine.lineCount(in: $0, cardRect: cardRectInContainer(for: $0), atX: x, theme: decoration.theme)
        }
    }

    func finishedPlace(ofOffset offset: Int, isAtLineEnd: Bool) -> (x: CGFloat, line: Int)? {
        finishedRow.flatMap {
            PipeTableLayoutEngine.place(
                ofSource: offset - offsetShift, isAtLineEnd: isAtLineEnd, in: $0, cardRect: cardRectInContainer(for: $0),
                theme: decoration.theme
            )
        }
    }

    func finishedOffset(atX x: CGFloat, line: Int) -> (offset: Int, isAtLineEnd: Bool)? {
        finishedRow.map {
            let found = PipeTableLayoutEngine.offset(
                atX: x, line: line, in: $0, cardRect: cardRectInContainer(for: $0), theme: decoration.theme
            )
            return (startOfEscape(at: found.offset + offsetShift), found.isAtLineEnd)
        }
    }

    /// `\|` is one character for the reader. Without its backslash the `|` would end the cell, so both go together.
    func startOfEscape(at offset: Int) -> Int {
        let start = Self.startOffset(of: textElement)
        guard isRenderedTableRow, offset > start,
              let text = (textElement as? NSTextParagraph)?.attributedString.string as NSString?,
              offset - start < text.length,
              text.character(at: offset - start - 1) == 0x5C, // a backslash
              boxes(ofText: offset - 1..<offset, at: .zero).isEmpty
        else {
            return offset
        }
        return offset - 1
    }

    func endOfFinishedText(before offset: Int) -> Int {
        finishedRow.map { PipeTableLayoutEngine.endOfText(before: offset - offsetShift, in: $0) + offsetShift } ?? offset
    }

    private func cardRectInContainer(for row: PipeTableRowRenderModel) -> CGRect {
        pipeTableCardRect(for: row, at: layoutFragmentFrame.origin)
    }

    private func hitTestRenderedTable(atContainerPoint containerPoint: CGPoint) -> PipeTableHit? {
        guard let row = finishedRow else {
            return nil
        }
        let localPoint = CGPoint(
            x: containerPoint.x - layoutFragmentFrame.origin.x,
            y: containerPoint.y - layoutFragmentFrame.origin.y
        )
        let cardRect = pipeTableCardRect(for: row, at: .zero)
        return PipeTableLayoutEngine.hitTest(
            in: row,
            cardRect: cardRect,
            atFragmentPoint: localPoint,
            theme: decoration.theme
        )
    }

    /// TextKit puts all the extra height of a line above its letters. They are drawn this much higher, so that they
    /// stand in the middle of the line, and with that of the caret, the selection and the card. The layout stays as
    /// it is. Everything that is drawn on the baseline has to move by the same.
    var textRise: CGFloat {
        textLineFragments.first.map(textRise(of:)) ?? 0
    }

    /// Not the same in every line. In a wrapped heading, a line of only inline code has smaller letters.
    private func textRise(of line: NSTextLineFragment) -> CGFloat {
        guard let text = (textElement as? NSTextParagraph)?.attributedString, text.length > 0,
              let room = text.attribute(.lineRoom, at: 0, effectiveRange: nil) as? CGFloat
        else {
            return 0
        }
        return room - (line.typographicBounds.height - line.glyphOrigin.y)
    }

    private func drawLines(at origin: CGPoint, in context: CGContext) {
        let rise = textRise
        guard textLineFragments.contains(where: { abs(textRise(of: $0) - rise) > 0.01 }) else {
            super.draw(at: CGPoint(x: origin.x, y: origin.y - rise), in: context)
            return
        }
        for line in drawnLines(at: origin, in: context) {
            let place = line.typographicBounds.origin
            line.draw(at: CGPoint(x: origin.x + place.x, y: origin.y + place.y - textRise(of: line)), in: context)
        }
    }

    static let leastRawRowPadding: CGFloat = 4

    /// The room above and below the Markdown of the table row with the caret in it. The row stays as tall as it was,
    /// so that the text below stays where it is. TextKit asks for the margins before it lays out the lines, so they
    /// are counted here.
    private lazy var rawRowPadding: CGFloat = {
        guard case .pipeTable(let row) = decoration.blockSurface,
              let text = (textElement as? NSTextParagraph)?.attributedString, text.length > 0,
              let style = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        else {
            return Self.leastRawRowPadding
        }
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        let width = Double(decoration.containerWidth - style.headIndent + style.tailIndent)
        let end = text.length - (text.string.hasSuffix("\n") ? 1 : 0)
        var start = 0
        var lines: CGFloat = 0
        while start < end {
            start += max(1, CTTypesetterSuggestLineBreak(typesetter, start, width))
            lines += 1
        }
        return max(Self.leastRawRowPadding, (row.rowHeight - lines * style.minimumLineHeight) / 2)
    }()

    public override var topMargin: CGFloat {
        switch decoration.blockSurface {
        case .fencedCode(let chrome):
            switch chrome.position {
            case .single, .first:
                return decoration.theme.fencedCodeVerticalPadding
            case .middle, .last:
                return 0
            }
        case .pipeTable(let row):
            let outerTop = row.isTopOfCard ? decoration.theme.tableOuterVerticalMargin : 0
            return row.isActive ? outerTop + rawRowPadding : outerTop
        case .frontmatter(let position, _):
            switch position {
            case .single, .first:
                return decoration.theme.frontmatterVerticalPadding
            case .middle, .last:
                return 0
            }
        case .thematicBreak, .none:
            return super.topMargin
        }
    }

    public override var bottomMargin: CGFloat {
        switch decoration.blockSurface {
        case .fencedCode(let chrome):
            switch chrome.position {
            case .single, .last:
                return decoration.theme.fencedCodeVerticalPadding
            case .first, .middle:
                return 0
            }
        case .pipeTable(let row):
            let outerBottom = row.isBottomOfCard ? decoration.theme.tableOuterVerticalMargin : 0
            if row.isActive {
                return outerBottom + rawRowPadding
            }
            guard row.kind != .delimiter else {
                return outerBottom
            }
            return outerBottom + max(0, row.rowHeight - row.collapsedFirstLineHeight)
        case .frontmatter(let position, _):
            switch position {
            case .single, .last:
                return decoration.theme.frontmatterVerticalPadding
            case .first, .middle:
                return 0
            }
        case .thematicBreak, .none:
            return super.bottomMargin
        }
    }

    public override var renderingSurfaceBounds: CGRect {
        var bounds = super.renderingSurfaceBounds
        // TextKit cuts off what is above the line. The text moves up, and tall stacks of accents reach further still.
        bounds = bounds.union(bounds.offsetBy(dx: 0, dy: -2 * textRise))
        let height = max(bounds.height, decoratedContentHeight)
        let columnOffsetX = -layoutFragmentFrame.origin.x
        let blockquoteOffset = CGFloat(decoration.blockquoteDepth) * decoration.theme.blockquoteIndent

        if decoration.hangingMarker != nil {
            // The box around a match in the marker of a code fence reaches below that short line. AppKit may ask
            // for the bounds before there are matches, so they always leave room for it.
            let font = decoration.theme.languageBadgeFont
            let boxMaxY = baselineYForFirstLine(at: .zero, fallbackAscender: font.ascender) - font.descender + 1
            let gutterRect = CGRect(
                x: columnOffsetX - decoration.theme.leftGutterWidth,
                y: bounds.minY,
                width: decoration.theme.leftGutterWidth,
                height: max(height, boxMaxY - bounds.minY)
            )
            bounds = bounds.union(gutterRect)
        }

        if decoration.blockquoteDepth > 0 {
            let barRect = CGRect(
                x: columnOffsetX,
                y: bounds.minY,
                width: blockquoteOffset,
                height: height
            )
            bounds = bounds.union(barRect)
        }

        switch decoration.blockSurface {
        case .pipeTable(let row):
            let minY = min(bounds.minY, 0)
            let maxY = max(bounds.maxY, decoratedContentHeight)
            let cardRect = CGRect(
                x: columnOffsetX + row.blockquoteOffset - 1,
                y: minY - 1,
                width: row.tableWidth + 2,
                height: max(height, maxY - minY) + 2
            )
            bounds = bounds.union(cardRect)

        case .fencedCode, .frontmatter:
            let totalWidth = max(bounds.width + layoutFragmentFrame.origin.x, decoration.containerWidth)
            let cardWidth = max(0, totalWidth - blockquoteOffset)
            let cardRect = CGRect(
                x: columnOffsetX + blockquoteOffset - 1,
                y: bounds.minY - 1,
                width: cardWidth + 2,
                height: height + 2
            )
            bounds = bounds.union(cardRect)

        case .thematicBreak:
            let totalWidth = max(bounds.width + layoutFragmentFrame.origin.x, decoration.containerWidth)
            let ruleRect = CGRect(
                x: columnOffsetX + blockquoteOffset,
                y: bounds.minY,
                width: max(0, totalWidth - blockquoteOffset),
                height: height
            )
            bounds = bounds.union(ruleRect)

        case .none:
            break
        }

        if let layoutDelegate, MainActor.assumeIsolated({ !layoutDelegate.matchHighlights.ranges.isEmpty }) {
            bounds = bounds.union(
                CGRect(x: -2, y: 0, width: MatchHighlightStyle.lineBreakWidth + 4, height: layoutFragmentFrame.height)
            )
        }

        switch decoration.listOrnament {
        case .unorderedBullet(let depth, _):
            let center = bulletCenterPoint(depth: depth, at: .zero)
            let extent = max(decoration.theme.listBulletRadius, 2.5) + 2.0
            let bulletRect = CGRect(
                x: center.x - extent,
                y: center.y - extent,
                width: extent * 2,
                height: extent * 2
            )
            bounds = bounds.union(bulletRect)

        case .taskCheckbox(let depth, _, _, let orderedPrefixColumns):
            let boxRect = checkboxVisualRect(
                depth: depth,
                orderedPrefixColumns: orderedPrefixColumns,
                at: .zero
            )
            bounds = bounds.union(boxRect.insetBy(dx: -2, dy: -2))

        case .none:
            break
        }

        return bounds
    }

    public override func draw(at renderingOrigin: CGPoint, in context: CGContext) {
        if case .pipeTable(let row) = decoration.blockSurface {
            let cardRect = pipeTableCardRect(for: row, at: renderingOrigin)
            PipeTableLayoutEngine.drawRenderedRow(
                row,
                selection: tableSelection,
                cardRect: cardRect,
                in: context,
                theme: decoration.theme
            )

            if decoration.blockquoteDepth > 0 {
                drawPipeTableBlockquoteBars(
                    depth: decoration.blockquoteDepth,
                    row: row,
                    cardRect: cardRect,
                    at: renderingOrigin,
                    in: context
                )
            }

            if row.isActive {
                drawLines(at: renderingOrigin, in: context)
            }
            if let marker = decoration.hangingMarker {
                drawHangingMarker(marker, at: renderingOrigin, in: context)
            }
            drawMatchHighlights(at: renderingOrigin, in: context)

            if let delegate = layoutDelegate {
                MainActor.assumeIsolated {
                    delegate.recordFragmentDraw()
                }
            }
            return
        }

        if let surface = decoration.blockSurface {
            drawBlockSurface(surface, at: renderingOrigin, in: context)
        }

        if decoration.blockquoteDepth > 0 {
            drawBlockquoteBars(depth: decoration.blockquoteDepth, at: renderingOrigin, in: context)
        }

        drawLines(at: renderingOrigin, in: context)

        if let marker = decoration.hangingMarker {
            drawHangingMarker(marker, at: renderingOrigin, in: context)
        }
        drawMatchHighlights(at: renderingOrigin, in: context)

        if let ornament = decoration.listOrnament {
            drawListOrnament(ornament, at: renderingOrigin, in: context)
        }

        if let delegate = layoutDelegate {
            MainActor.assumeIsolated {
                delegate.recordFragmentDraw()
            }
        }
    }

    private var tableSelection: TableSelection? {
        guard let layoutDelegate, var selection = MainActor.assumeIsolated({ layoutDelegate.tableSelection }) else {
            return nil
        }
        selection.range = selection.range.lowerBound - offsetShift..<selection.range.upperBound - offsetShift
        return selection
    }

    private func drawMatchHighlights(at origin: CGPoint, in context: CGContext) {
        guard let layoutDelegate, let drawn = drawnText(at: origin, in: context) else {
            return
        }
        let highlights = MainActor.assumeIsolated { layoutDelegate.matchHighlights }
        for index in highlights.indices(touching: drawn) {
            let match = highlights.ranges[index].lowerBound.rawValue..<highlights.ranges[index].upperBound.rawValue
            guard match.isEmpty || match.overlaps(drawn) else {
                continue
            }
            let isCurrent = index == highlights.currentIndex
            var boxes = boxes(ofText: match, at: origin) + boxes(ofHangingMarkerIn: match, at: origin)
            if boxes.isEmpty, isCurrent, drawn.contains(match.lowerBound) {
                boxes = self.boxes(ofText: match.lowerBound..<match.lowerBound, at: origin)
                if boxes.isEmpty, case .pipeTable(let row) = decoration.blockSurface {
                    let width = MatchHighlightStyle.lineBreakWidth
                    let card = pipeTableCardRect(for: row, at: origin)
                    boxes = [CGRect(x: card.maxX - width, y: card.minY, width: width, height: card.height)]
                }
            }
            if isCurrent {
                MatchHighlightStyle.drawCurrentMatch(boxes, in: context) { color in
                    drawText(color: color, at: origin, in: context)
                }
            } else {
                MatchHighlightStyle.draw(boxes, seeThrough: seeThroughBoxes(ofText: match, at: origin), in: context)
            }
        }
    }

    /// Where a match lies on a fill that lets the page through.
    private func seeThroughBoxes(ofText match: Range<Int>, at origin: CGPoint) -> [CGRect] {
        switch decoration.blockSurface {
        case .fencedCode, .frontmatter:
            return boxes(ofText: match, at: origin)
        case .pipeTable(let row):
            return row.isActive ? boxes(ofText: match, at: origin) : []
        case .thematicBreak, .none:
            break
        }
        guard let text = (textElement as? NSTextParagraph)?.attributedString else {
            return []
        }
        let start = Self.startOffset(of: textElement)
        let local = (match.lowerBound - start..<match.upperBound - start).clamped(to: 0..<text.length)
        var found: [CGRect] = []
        text.enumerateAttribute(.backgroundColor, in: NSRange(local)) { fill, range, _ in
            if fill as? NSColor == decoration.theme.inlineCodeBackgroundColor {
                let code = start + range.location..<start + NSMaxRange(range)
                found += boxes(ofText: code, inFontOf: match, at: origin)
            }
        }
        return found
    }

    private func drawText(color: NSColor, at origin: CGPoint, in context: CGContext) {
        if case .pipeTable(let row) = decoration.blockSurface, !row.isActive {
            PipeTableLayoutEngine.drawText(
                of: row, color: color, cardRect: pipeTableCardRect(for: row, at: origin), in: context, theme: decoration.theme
            )
        } else {
            for line in drawnLines(at: origin, in: context) {
                drawLine(line, color: color, at: origin, in: context)
            }
        }
        if let marker = decoration.hangingMarker {
            drawHangingMarker(marker, color: color, at: origin, in: context)
        }
    }

    /// Uses Core Text, because TextKit can only draw a line with the colors it was laid out with.
    private func drawLine(_ line: NSTextLineFragment, color: NSColor, at origin: CGPoint, in context: CGContext) {
        let text = NSMutableAttributedString(
            attributedString: line.attributedString.attributedSubstring(from: line.characterRange)
        )
        let wholeText = NSRange(location: 0, length: text.length)
        text.addAttributes([.foregroundColor: color, .underlineColor: color], range: wholeText)
        text.removeAttribute(.backgroundColor, range: wholeText)
        var struckThrough: [(range: NSRange, xHeight: CGFloat)] = []
        text.enumerateAttributes(in: wholeText) { attributes, range, _ in
            if attributes[.strikethroughStyle] != nil, let font = attributes[.font] as? NSFont {
                struckThrough.append((range, font.xHeight))
            }
        }
        // Core Text draws this line too, but not on every version of macOS.
        text.removeAttribute(.strikethroughStyle, range: wholeText)
        // Tab stops are measured from the edge of the page, not from where the line starts.
        let ctLine = CTTypesetterCreateLineWithOffset(
            CTTypesetterCreateWithAttributedString(text),
            CFRange(),
            layoutFragmentFrame.minX + line.typographicBounds.minX
        )
        let baseline = CGPoint(
            x: origin.x + line.typographicBounds.minX + line.glyphOrigin.x,
            y: origin.y + line.typographicBounds.minY + line.glyphOrigin.y - textRise(of: line)
        )
        drawCTLine(ctLine, at: baseline, in: context)

        context.setFillColor(color.cgColor)
        for (range, xHeight) in struckThrough {
            let start = CTLineGetOffsetForStringIndex(ctLine, range.location, nil)
            let end = CTLineGetOffsetForStringIndex(ctLine, NSMaxRange(range), nil)
            context.fill(CGRect(x: baseline.x + start, y: baseline.y - xHeight / 2 - 0.5, width: end - start, height: 1))
        }
    }

    private func drawnLines(at origin: CGPoint, in context: CGContext) -> [NSTextLineFragment] {
        let clip = context.boundingBoxOfClipPath
        return textLineFragments.filter { line in
            let minY = origin.y + line.typographicBounds.minY
            return minY <= clip.maxY && minY + line.typographicBounds.height >= clip.minY
        }
    }

    private func drawnText(at origin: CGPoint, in context: CGContext) -> Range<Int>? {
        let lines = isRenderedTableRow ? textLineFragments : drawnLines(at: origin, in: context)
        guard let first = lines.first, let last = lines.last else {
            return nil
        }
        let start = Self.startOffset(of: textElement)
        return start + first.characterRange.location..<start + NSMaxRange(last.characterRange)
    }

    private func boxes(ofHangingMarkerIn range: Range<Int>, at origin: CGPoint) -> [CGRect] {
        guard let marker = decoration.hangingMarker,
              range.overlaps(
                marker.prefixRange.lowerBound.rawValue + offsetShift..<marker.prefixRange.upperBound.rawValue + offsetShift
              ),
              let (line, font, baseline, shown) = layOutHangingMarker(marker, at: origin)
        else {
            return []
        }
        // What was cut off is found on the ellipsis.
        let firstShown: Int = shown.lowerBound > 0 ? 1 : 0
        func x(_ index: Int) -> CGFloat {
            baseline.x + CTLineGetOffsetForStringIndex(line, index, nil)
        }
        func start(_ index: Int) -> Int {
            index < shown.lowerBound ? 0 : firstShown + min(index, shown.upperBound) - shown.lowerBound
        }
        func end(_ index: Int) -> Int {
            index > shown.upperBound ? firstShown + shown.count + 1 : firstShown + max(index, shown.lowerBound) - shown.lowerBound
        }
        let length = marker.displayText.utf16.count
        var visible = 0..<length
        if marker.markerRange.length == length {
            let start = marker.markerRange.lowerBound.rawValue + offsetShift
            let matched = (range.lowerBound - start..<range.upperBound - start).clamped(to: visible)
            visible = matched.isEmpty ? visible : matched
        }
        return [
            MatchHighlightStyle.box(
                minX: x(start(visible.lowerBound)),
                maxX: x(end(visible.upperBound)),
                baseline: baseline.y,
                font: font
            )
        ]
    }

    /// `whole` is the match that `range` is a part of, when the boxes of both have to be equally high.
    func boxes(ofText range: Range<Int>, inFontOf whole: Range<Int>? = nil, at origin: CGPoint) -> [CGRect] {
        if case .pipeTable(let row) = decoration.blockSurface, !row.isActive {
            let decorated = (range.lowerBound - offsetShift)..<(range.upperBound - offsetShift)
            return PipeTableLayoutEngine.boxes(
                ofSource: decorated,
                in: row,
                cardRect: pipeTableCardRect(for: row, at: origin),
                theme: decoration.theme
            )
        }

        guard let text = (textElement as? NSTextParagraph)?.attributedString,
              let paragraph = textElement?.elementRange,
              let layoutManager = textLayoutManager,
              let content = layoutManager.textContentManager
        else {
            return []
        }
        let start = Self.startOffset(of: textElement)
        let lineEnd = text.length - (text.string.hasSuffix("\n") ? 1 : 0)
        let lower = max(0, range.lowerBound - start)
        // TextKit would stretch the line break to the edge of the page.
        let upper = min(lineEnd, range.upperBound - start)
        let includesLineBreak = lower <= lineEnd && range.upperBound - start > lineEnd
        guard lower <= upper,
              let lowerLocation = content.location(paragraph.location, offsetBy: lower),
              let upperLocation = content.location(paragraph.location, offsetBy: upper),
              let textRange = NSTextRange(location: lowerLocation, end: upperLocation)
        else {
            return []
        }

        var font: NSFont?
        let measured = whole.map { ($0.lowerBound - start..<$0.upperBound - start).clamped(to: 0..<lineEnd) } ?? lower..<upper
        let fontRange = measured.isEmpty ? NSRange(location: 0, length: text.length) : NSRange(measured)
        text.enumerateAttribute(.font, in: fontRange) { candidate, _, _ in
            if let candidate = candidate as? NSFont, candidate.pointSize > font?.pointSize ?? 0 {
                font = candidate
            }
        }
        guard let font else {
            return []
        }

        var boxes: [CGRect] = []
        let toDrawing = CGVector(dx: origin.x - layoutFragmentFrame.minX, dy: origin.y - layoutFragmentFrame.minY)
        layoutManager.enumerateTextSegments(in: textRange, type: .highlight, options: [.rangeNotRequired]) {
            _, segment, baseline, _ in
            if segment.width >= 0.5 || lower == upper {
                let y = segment.midY - layoutFragmentFrame.minY
                let line = textLineFragments.last { $0.typographicBounds.minY <= y }
                boxes.append(
                    MatchHighlightStyle.box(
                        minX: segment.minX + toDrawing.dx,
                        maxX: segment.maxX + toDrawing.dx,
                        baseline: segment.minY + baseline - (line.map(textRise(of:)) ?? textRise) + toDrawing.dy,
                        font: font
                    )
                )
            }
            return true
        }
        if includesLineBreak, !boxes.isEmpty {
            boxes[boxes.count - 1].size.width += MatchHighlightStyle.lineBreakWidth
        }
        return boxes
    }

    private func pipeTableCardRect(
        for row: PipeTableRowRenderModel,
        at origin: CGPoint
    ) -> CGRect {
        let leftX = origin.x - layoutFragmentFrame.origin.x + row.blockquoteOffset
        let outerMargin = decoration.theme.tableOuterVerticalMargin
        let cardMinY = origin.y + (row.isTopOfCard ? outerMargin : 0)
        let cardMaxY = origin.y + decoratedContentHeight - (row.isBottomOfCard ? outerMargin : 0)
        return CGRect(
            x: leftX,
            y: cardMinY,
            width: row.tableWidth,
            height: max(0, cardMaxY - cardMinY)
        )
    }

    private var decoratedContentHeight: CGFloat {
        if textLineFragments.count > 1,
           let last = textLineFragments.last,
           last.characterRange.length == 0
        {
            let prev = textLineFragments[textLineFragments.count - 2]
            return prev.typographicBounds.maxY + bottomMargin
        }
        return layoutFragmentFrame.height
    }

    private func drawBlockSurface(
        _ surface: BlockSurfaceChrome,
        at origin: CGPoint,
        in context: CGContext
    ) {
        let theme = decoration.theme
        switch surface {
        case .fencedCode(let chrome):
            let position = chrome.position
            guard let rect = drawRoundedCard(
                position: position,
                fillColor: theme.fencedCodeBackgroundColor,
                borderColor: theme.fencedCodeBorderColor,
                cornerRadius: theme.fencedCodeCornerRadius,
                at: origin,
                in: context
            ) else {
                return
            }

            if position == .single || position == .first, let language = chrome.language, !language.isEmpty {
                let badgeText = NSAttributedString(
                    string: language,
                    attributes: [
                        .font: theme.languageBadgeFont,
                        .foregroundColor: theme.fencedCodeLanguageBadgeColor
                    ]
                )
                let ctLine = CTLineCreateWithAttributedString(badgeText)
                let badgeWidth = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
                let badgeX = rect.maxX - theme.fencedCodeHorizontalInset - badgeWidth
                let baselineY = baselineYForFirstLine(at: origin, fallbackAscender: theme.languageBadgeFont.ascender)
                drawCTLine(ctLine, at: CGPoint(x: badgeX, y: baselineY), in: context)
            }

        case .pipeTable:
            break

        case .frontmatter(let position, _):
            _ = drawRoundedCard(
                position: position,
                fillColor: theme.frontmatterBackgroundColor,
                borderColor: theme.frontmatterBorderColor,
                cornerRadius: theme.frontmatterCornerRadius,
                at: origin,
                in: context
            )

        case .thematicBreak:
            drawThematicBreakRule(at: origin, in: context)
        }
    }

    @discardableResult
    private func drawRoundedCard(
        position: BlockEdgePosition,
        fillColor: NSColor,
        borderColor: NSColor,
        cornerRadius: CGFloat,
        at origin: CGPoint,
        in context: CGContext
    ) -> CGRect? {
        let theme = decoration.theme
        let columnOriginX = origin.x - layoutFragmentFrame.origin.x
        let blockquoteOffset = CGFloat(decoration.blockquoteDepth) * theme.blockquoteIndent
        let totalWidth = max(layoutFragmentFrame.width + layoutFragmentFrame.origin.x, decoration.containerWidth)
        let width = max(0, totalWidth - blockquoteOffset)
        let height = decoratedContentHeight
        guard width > 0, height > 0 else {
            return nil
        }

        let roundTop = position == .single || position == .first
        let roundBottom = position == .single || position == .last

        let rect = context.onWholePixels(
            CGRect(x: columnOriginX + blockquoteOffset, y: origin.y, width: width, height: height)
        )
        let radius = min(cornerRadius, min(width, height) * 0.5)

        let fillPath = Self.cardPath(
            in: rect,
            topRadius: roundTop ? radius : 0,
            bottomRadius: roundBottom ? radius : 0
        )

        context.saveGState()
        context.setFillColor(fillColor.cgColor)
        context.addPath(fillPath)
        context.fillPath()

        let strokeRect = rect.insetBy(dx: 0.5, dy: 0)
        let topY = roundTop ? (rect.minY + 0.5) : rect.minY
        let bottomY = roundBottom ? (rect.maxY - 0.5) : rect.maxY
        let borderRect = CGRect(
            x: strokeRect.minX,
            y: topY,
            width: strokeRect.width,
            height: max(0, bottomY - topY)
        )
        let strokeRadius = min(radius, min(borderRect.width, borderRect.height) * 0.5)

        context.setStrokeColor(borderColor.cgColor)
        context.setLineWidth(1.0)

        let borderPath = CGMutablePath()
        switch position {
        case .single:
            borderPath.addPath(
                Self.cardPath(in: borderRect, topRadius: strokeRadius, bottomRadius: strokeRadius)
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

        context.addPath(borderPath)
        context.strokePath()
        context.restoreGState()

        return rect
    }

    private func drawThematicBreakRule(at origin: CGPoint, in context: CGContext) {
        let theme = decoration.theme
        let columnOriginX = origin.x - layoutFragmentFrame.origin.x
        let blockquoteOffset = CGFloat(decoration.blockquoteDepth) * theme.blockquoteIndent
        let totalWidth = max(layoutFragmentFrame.width + layoutFragmentFrame.origin.x, decoration.containerWidth)
        let startX = columnOriginX + blockquoteOffset
        let endX = columnOriginX + totalWidth
        let height = decoratedContentHeight
        guard endX > startX, height > 0 else {
            return
        }

        let ruleY = origin.y + floor(height * 0.5) + 0.5
        context.saveGState()
        context.setStrokeColor(theme.thematicBreakColor.cgColor)
        context.setLineWidth(theme.thematicBreakThickness)
        context.move(to: CGPoint(x: startX, y: ruleY))
        context.addLine(to: CGPoint(x: endX, y: ruleY))
        context.strokePath()
        context.restoreGState()
    }

    private func drawListOrnament(
        _ ornament: ListLineOrnament,
        at origin: CGPoint,
        in context: CGContext
    ) {
        let theme = decoration.theme
        switch ornament {
        case .unorderedBullet(let depth, _):
            let center = bulletCenterPoint(depth: depth, at: origin)
            let radius = theme.listBulletRadius
            context.saveGState()
            switch depth % 3 {
            case 1:
                let circleRect = CGRect(
                    x: center.x - radius,
                    y: center.y - radius,
                    width: radius * 2,
                    height: radius * 2
                )
                context.setFillColor(theme.listBulletColor.cgColor)
                context.fillEllipse(in: circleRect)

            case 2:
                let circleRect = CGRect(
                    x: center.x - radius,
                    y: center.y - radius,
                    width: radius * 2,
                    height: radius * 2
                )
                context.setStrokeColor(theme.listBulletColor.cgColor)
                context.setLineWidth(1.25)
                context.strokeEllipse(in: circleRect)

            default:
                let side: CGFloat = 4.5
                let squareRect = CGRect(
                    x: center.x - side * 0.5,
                    y: center.y - side * 0.5,
                    width: side,
                    height: side
                )
                let squarePath = CGPath(
                    roundedRect: squareRect,
                    cornerWidth: 1.0,
                    cornerHeight: 1.0,
                    transform: nil
                )
                context.setFillColor(theme.listBulletColor.cgColor)
                context.addPath(squarePath)
                context.fillPath()
            }
            context.restoreGState()

        case .taskCheckbox(let depth, let isChecked, _, let orderedPrefixColumns):
            let boxRect = checkboxVisualRect(
                depth: depth,
                orderedPrefixColumns: orderedPrefixColumns,
                at: origin
            )
            let cornerRadius = min(theme.taskCheckboxCornerRadius, boxRect.width * 0.5)
            context.saveGState()
            if isChecked {
                let fillPath = CGPath(
                    roundedRect: boxRect,
                    cornerWidth: cornerRadius,
                    cornerHeight: cornerRadius,
                    transform: nil
                )
                context.setFillColor(theme.checkboxCheckedFillColor.cgColor)
                context.addPath(fillPath)
                context.fillPath()

                let checkPath = CGMutablePath()
                checkPath.move(to: CGPoint(
                    x: boxRect.minX + boxRect.width * 0.23,
                    y: boxRect.minY + boxRect.height * 0.52
                ))
                checkPath.addLine(to: CGPoint(
                    x: boxRect.minX + boxRect.width * 0.43,
                    y: boxRect.minY + boxRect.height * 0.72
                ))
                checkPath.addLine(to: CGPoint(
                    x: boxRect.minX + boxRect.width * 0.78,
                    y: boxRect.minY + boxRect.height * 0.30
                ))
                context.setStrokeColor(theme.checkboxCheckmarkColor.cgColor)
                context.setLineWidth(1.6)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.addPath(checkPath)
                context.strokePath()
            } else {
                let strokeRect = boxRect.insetBy(dx: 0.625, dy: 0.625)
                let strokeRadius = max(0, cornerRadius - 0.5)
                let boxPath = CGPath(
                    roundedRect: strokeRect,
                    cornerWidth: strokeRadius,
                    cornerHeight: strokeRadius,
                    transform: nil
                )
                context.setFillColor(theme.checkboxUncheckedFillColor.cgColor)
                context.addPath(boxPath)
                context.fillPath()

                context.setStrokeColor(theme.checkboxBorderColor.cgColor)
                context.setLineWidth(1.25)
                context.addPath(boxPath)
                context.strokePath()
            }
            context.restoreGState()
        }
    }

    private func bulletCenterPoint(depth: Int, at origin: CGPoint) -> CGPoint {
        let theme = decoration.theme
        let columnOriginX = origin.x - layoutFragmentFrame.origin.x
        let blockquoteOffset = CGFloat(decoration.blockquoteDepth) * theme.blockquoteIndent
        let centerX = columnOriginX + blockquoteOffset + CGFloat(depth) * theme.listIndentStep - 11.0
        let baselineY = baselineYForFirstLine(at: origin, fallbackAscender: theme.bodyFont.ascender)
        let centerY = baselineY - theme.bodyFont.xHeight * 0.5
        return CGPoint(x: centerX, y: centerY)
    }

    private func checkboxVisualRect(
        depth: Int,
        orderedPrefixColumns: Int,
        at origin: CGPoint
    ) -> CGRect {
        let theme = decoration.theme
        let columnOriginX = origin.x - layoutFragmentFrame.origin.x
        let blockquoteOffset = CGFloat(decoration.blockquoteDepth) * theme.blockquoteIndent
        let size = theme.taskCheckboxSize

        let boxX: CGFloat
        if orderedPrefixColumns > 0 {
            let firstLineHeadIndent = resolvedFirstLineHeadIndent(
                fallback: blockquoteOffset + CGFloat(max(0, depth - 1)) * theme.listIndentStep
            )
            boxX = columnOriginX + firstLineHeadIndent
                + CGFloat(orderedPrefixColumns) * theme.listMarkerCharAdvance + 2.0
        } else {
            boxX = columnOriginX + blockquoteOffset + CGFloat(depth) * theme.listIndentStep - 11.0 - size * 0.5
        }

        let baselineY = baselineYForFirstLine(at: origin, fallbackAscender: theme.bodyFont.ascender)
        let centerY = baselineY - theme.bodyFont.xHeight * 0.5
        return CGRect(x: boxX, y: centerY - size * 0.5, width: size, height: size)
    }

    private func resolvedFirstLineHeadIndent(fallback: CGFloat) -> CGFloat {
        if let paragraph = textElement as? NSTextParagraph,
           paragraph.attributedString.length > 0,
           let style = paragraph.attributedString.attribute(
               .paragraphStyle,
               at: 0,
               effectiveRange: nil
           ) as? NSParagraphStyle
        {
            return style.firstLineHeadIndent
        }
        return fallback
    }

    private func drawPipeTableBlockquoteBars(
        depth: Int,
        row: PipeTableRowRenderModel,
        cardRect: CGRect,
        at origin: CGPoint,
        in context: CGContext
    ) {
        let theme = decoration.theme
        let columnOriginX = origin.x - layoutFragmentFrame.origin.x
        let barMinY = cardRect.minY + (row.isTopOfCard ? 1 : 0)
        let barMaxY = cardRect.maxY - (row.isBottomOfCard ? 1 : 0)
        let barHeight = barMaxY - barMinY
        guard barHeight > 0 else {
            return
        }

        context.saveGState()
        context.setFillColor(theme.blockquoteBarColor.cgColor)
        let radius = theme.blockquoteBarWidth * 0.5
        let topRadius = row.isTopOfCard ? radius : 0
        let bottomRadius = row.isBottomOfCard ? radius : 0
        for level in 0..<depth {
            let barX = columnOriginX + CGFloat(level) * theme.blockquoteIndent + 2
            let barRect = CGRect(
                x: barX,
                y: barMinY,
                width: theme.blockquoteBarWidth,
                height: barHeight
            )
            let barPath = Self.cardPath(in: barRect, topRadius: topRadius, bottomRadius: bottomRadius)
            context.addPath(barPath)
            context.fillPath()
        }
        context.restoreGState()
    }

    private func drawBlockquoteBars(
        depth: Int,
        at origin: CGPoint,
        in context: CGContext
    ) {
        let theme = decoration.theme
        let columnOriginX = origin.x - layoutFragmentFrame.origin.x
        let height = decoratedContentHeight
        guard height > 0 else {
            return
        }

        context.saveGState()
        context.setFillColor(theme.blockquoteBarColor.cgColor)
        let cornerRadius = theme.blockquoteBarWidth * 0.5
        for level in 0..<depth {
            let barX = columnOriginX + CGFloat(level) * theme.blockquoteIndent + 2
            let barRect = CGRect(
                x: barX,
                y: origin.y + 1,
                width: theme.blockquoteBarWidth,
                height: max(0, height - 2)
            )
            let barPath = CGPath(
                roundedRect: barRect,
                cornerWidth: cornerRadius,
                cornerHeight: cornerRadius,
                transform: nil
            )
            context.addPath(barPath)
            context.fillPath()
        }
        context.restoreGState()
    }

    private func drawHangingMarker(
        _ marker: HangingMarginMarker,
        color: NSColor? = nil,
        at origin: CGPoint,
        in context: CGContext
    ) {
        guard let layout = layOutHangingMarker(marker, color: color, at: origin) else {
            return
        }
        drawCTLine(layout.line, at: layout.baseline, in: context)
    }

    /// `shown` is the part of a long text that stands there, next to an ellipsis for what was cut off.
    private func layOutHangingMarker(
        _ marker: HangingMarginMarker,
        color: NSColor? = nil,
        at origin: CGPoint
    ) -> (line: CTLine, font: NSFont, baseline: CGPoint, shown: Range<Int>)? {
        guard !marker.displayText.isEmpty else {
            return nil
        }
        // The first line of a code block shows its text here.
        let text = DamagedByte.drawn(in: marker.displayText)
        let theme = decoration.theme
        let columnOriginX = origin.x - layoutFragmentFrame.origin.x
        let ink = color ?? (decoration.isActiveLine ? theme.gutterMarkerActiveColor : theme.gutterMarkerColor)

        let preferredFont: NSFont
        switch marker.kind {
        case .fencedCodeOpening, .fencedCodeClosing:
            preferredFont = theme.languageBadgeFont
        case .heading, .blockquote:
            preferredFont = theme.gutterMarkerFont
        }

        func layOut(_ text: String, in font: NSFont) -> (line: CTLine, width: CGFloat) {
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
            )
            return (line, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        }
        var markerFont = preferredFont
        var (ctLine, markerWidth) = layOut(text, in: markerFont)
        var shown: Range<Int> = 0..<text.utf16.count

        let availableWidth = max(16, theme.leftGutterWidth - theme.gutterMarkerGap - 4)
        if markerWidth > availableWidth, markerWidth > 0 {
            let scaledSize = max(8.5, floor(markerFont.pointSize * (availableWidth / markerWidth) * 2) / 2)
            markerFont = NSFont.monospacedSystemFont(ofSize: scaledSize, weight: .regular)
            (ctLine, markerWidth) = layOut(text, in: markerFont)
            if markerWidth > availableWidth {
                let ellipsis = "…"
                shown = Self.shownPart(
                    of: text, in: markerFont, caret: caretIn(marker), width: availableWidth,
                    ellipsisWidth: layOut(ellipsis, in: markerFont).width
                )
                let part: String = (text as NSString).substring(with: NSRange(shown))
                let front: String = shown.lowerBound > 0 ? ellipsis : ""
                let back: String = shown.upperBound < text.utf16.count ? ellipsis : ""
                (ctLine, markerWidth) = layOut(front + part + back, in: markerFont)
            }
        }

        if case .pipeTable(let row) = decoration.blockSurface, !row.isActive, row.kind == .delimiter {
            return nil
        }
        let baselineY = baselineYForFirstLine(at: origin, fallbackAscender: markerFont.ascender)
        let drawX = columnOriginX - theme.gutterMarkerGap - markerWidth
        return (ctLine, markerFont, CGPoint(x: drawX, y: baselineY), shown)
    }

    /// Where the caret is in the text of the marker, while it is in that line.
    private func caretIn(_ marker: HangingMarginMarker) -> Int? {
        guard decoration.isActiveLine, let layoutDelegate,
              let caret = MainActor.assumeIsolated({ layoutDelegate.caretInActiveLine })
        else {
            return nil
        }
        return max(0, caret - offsetShift - marker.markerRange.lowerBound.rawValue)
    }

    /// The beginning of a text that is too long, or the part up to the caret, so that you see what you type.
    private static func shownPart(
        of text: String, in font: NSFont, caret: Int?, width: CGFloat, ellipsisWidth: CGFloat
    ) -> Range<Int> {
        let typesetter: CTTypesetter = CTTypesetterCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [.font: font])
        )
        let length: Int = text.utf16.count
        let endAtRest: Int = CTTypesetterSuggestClusterBreak(typesetter, 0, Double(width - ellipsisWidth))
        guard let caret, caret > endAtRest else {
            return 0..<endAtRest
        }
        let end: Int = min(caret, length)
        let room: CGFloat = width - (end < length ? 2 : 1) * ellipsisWidth
        var start: Int = end
        while start > 0 {
            let previous: Int = (text as NSString).rangeOfComposedCharacterSequence(at: start - 1).location
            let part: CTLine = CTTypesetterCreateLine(typesetter, CFRange(location: previous, length: end - previous))
            guard CTLineGetTypographicBounds(part, nil, nil, nil) <= Double(room) else {
                break
            }
            start = previous
        }
        return start..<end
    }

    /// Where the letters of the first line stand on the page.
    func baselineYForFirstLine(at origin: CGPoint, fallbackAscender: CGFloat) -> CGFloat {
        if case .pipeTable(let row) = decoration.blockSurface, !row.isActive, row.kind != .delimiter {
            // Core Text starts the first line of a cell at a whole point.
            let font = row.kind == .header ? decoration.theme.tableHeaderFont : decoration.theme.tableBodyFont
            return pipeTableCardRect(for: row, at: origin).minY + row.textInset(in: decoration.theme) + ceil(font.ascender)
        }
        if let firstLine = textLineFragments.first {
            return origin.y + firstLine.typographicBounds.origin.y + firstLine.glyphOrigin.y - textRise
        }
        return origin.y + fallbackAscender
    }

    private func drawCTLine(_ ctLine: CTLine, at baselinePoint: CGPoint, in context: CGContext) {
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = baselinePoint
        CTLineDraw(ctLine, context)
        context.restoreGState()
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
}

@MainActor
public final class GalleyLayoutManagerDelegate: NSObject, NSTextLayoutManagerDelegate {
    private unowned let documentState: EditorDocumentState
    private let liveFragments = NSHashTable<GalleyLayoutFragment>.weakObjects()
    public private(set) var drawnFragmentCount: Int = 0
    internal var onDidDrawFragment: (() -> Void)?
    var matchHighlights = MatchHighlights.none
    var tableSelection: TableSelection?
    var caretInActiveLine: Int? { documentState.caretInActiveLine }

    public init(documentState: EditorDocumentState) {
        self.documentState = documentState
        super.init()
    }

    public var liveFragmentCount: Int {
        liveFragments.allObjects.count
    }

    public var activeLayoutFragmentCount: Int {
        liveFragments.allObjects.reduce(into: 0) { count, fragment in
            if fragment.state == .layoutAvailable {
                count += 1
            }
        }
    }

    public func resetTrackedFragments() {
        liveFragments.removeAllObjects()
        drawnFragmentCount = 0
    }

    internal func recordFragmentDraw() {
        drawnFragmentCount += 1
        onDidDrawFragment?()
    }

    internal func blockSurfaceRanges(
        notDecoratedFor containerWidth: CGFloat,
        in contentManager: NSTextContentManager
    ) -> [NSRange] {
        let docStart = contentManager.documentRange.location
        return liveFragments.allObjects.compactMap { fragment in
            guard fragment.decoration.blockSurface != nil,
                  fragment.decoration.containerWidth != containerWidth
            else {
                return nil
            }
            let start = contentManager.offset(from: docStart, to: fragment.rangeInElement.location)
            let end = contentManager.offset(from: docStart, to: fragment.rangeInElement.endLocation)
            guard start != NSNotFound, end != NSNotFound, end > start else {
                return nil
            }
            return NSRange(location: start, length: end - start)
        }
    }

    public nonisolated func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        nonisolated(unsafe) let layoutManager = textLayoutManager
        nonisolated(unsafe) let element = textElement
        nonisolated(unsafe) var result: NSTextLayoutFragment!
        MainActor.assumeIsolated {
            let containerWidth = layoutManager.textContainer?.size.width ?? 640
            let theme = GalleyEditorTheme.theme(for: documentState.chromeMode)
            let decoration: GalleyFragmentDecoration

            if let elementRange = element.elementRange,
               let contentManager = layoutManager.textContentManager
            {
                let docStart = contentManager.documentRange.location
                let startOffset = contentManager.offset(from: docStart, to: elementRange.location)
                let length = contentManager.offset(from: elementRange.location, to: elementRange.endLocation)
                if startOffset != NSNotFound,
                   length != NSNotFound,
                   startOffset >= 0,
                   length >= 0,
                   let paragraphUTF16 = UTF16Range(nsRange: NSRange(location: startOffset, length: length))
                {
                    decoration = documentState.fragmentDecoration(
                        forParagraphRange: paragraphUTF16,
                        theme: theme,
                        containerWidth: containerWidth
                    )
                } else {
                    decoration = .plain(theme: theme, containerWidth: containerWidth)
                }
            } else {
                decoration = .plain(theme: theme, containerWidth: containerWidth)
            }

            let fragment = GalleyLayoutFragment(
                textElement: element,
                range: element.elementRange,
                decoration: decoration
            )
            fragment.layoutDelegate = self
            liveFragments.add(fragment)
            result = fragment
        }
        return result
    }
}
