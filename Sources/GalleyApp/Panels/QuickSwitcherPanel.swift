import AppKit
import CoreText
import Foundation
import GalleyCore
import QuartzCore

@MainActor
private final class QuickSwitcherRowView: NSTableRowView {
    var isFrecencyPromoted: Bool = false {
        didSet {
            if oldValue != isFrecencyPromoted {
                needsDisplay = true
            }
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else {
            return
        }
        let pillRect = bounds.insetBy(dx: 14, dy: 0.5)
        guard pillRect.width > 0, pillRect.height > 0 else {
            return
        }
        let path = NSBezierPath(roundedRect: pillRect, xRadius: 8, yRadius: 8)
        let fill = isFrecencyPromoted
            ? PanelPalette.frecencySelectedCardFill
            : PanelPalette.selectedCardFill
        let border = isFrecencyPromoted
            ? PanelPalette.frecencySelectedCardBorder
            : PanelPalette.selectedCardBorder
        fill.setFill()
        path.fill()
        border.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        .normal
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

@MainActor
private final class QuickSwitcherCellView: NSTableCellView {
    private static let fileNameFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
    private static let directoryFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
    private static let directoryHighlightFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)
    private static let recencyFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    private static let baseNameAttrs: [NSAttributedString.Key: Any] = [
        .font: fileNameFont,
        .foregroundColor: PanelPalette.primaryText
    ]
    private static let highlightNameBlueAttrs: [NSAttributedString.Key: Any] = [
        .font: fileNameFont,
        .foregroundColor: PanelPalette.highlightBlue
    ]
    private static let highlightNameAmberAttrs: [NSAttributedString.Key: Any] = [
        .font: fileNameFont,
        .foregroundColor: PanelPalette.highlightAmber
    ]
    private static let baseDirAttrs: [NSAttributedString.Key: Any] = [
        .font: directoryFont,
        .foregroundColor: PanelPalette.mutedText
    ]
    private static let highlightDirBlueAttrs: [NSAttributedString.Key: Any] = [
        .font: directoryHighlightFont,
        .foregroundColor: PanelPalette.highlightBlue
    ]
    private static let highlightDirAmberAttrs: [NSAttributedString.Key: Any] = [
        .font: directoryHighlightFont,
        .foregroundColor: PanelPalette.highlightAmber
    ]
    private static let recencyAttrs: [NSAttributedString.Key: Any] = [
        .font: recencyFont,
        .foregroundColor: PanelPalette.mutedText
    ]

    private static func makeEllipsisLine(
        attributes: [NSAttributedString.Key: Any],
        appearanceName: NSAppearance.Name
    ) -> CTLine {
        var line: CTLine?
        if let appearance = NSAppearance(named: appearanceName) {
            appearance.performAsCurrentDrawingAppearance {
                line = CTLineCreateWithAttributedString(
                    NSAttributedString(string: "…", attributes: attributes)
                )
            }
        }
        return line ?? CTLineCreateWithAttributedString(
            NSAttributedString(string: "…", attributes: attributes)
        )
    }

    private static let ellipsisFileLightLine: CTLine = makeEllipsisLine(
        attributes: baseNameAttrs,
        appearanceName: .aqua
    )
    private static let ellipsisFileDarkLine: CTLine = makeEllipsisLine(
        attributes: baseNameAttrs,
        appearanceName: .darkAqua
    )
    private static let ellipsisDirLightLine: CTLine = makeEllipsisLine(
        attributes: baseDirAttrs,
        appearanceName: .aqua
    )
    private static let ellipsisDirDarkLine: CTLine = makeEllipsisLine(
        attributes: baseDirAttrs,
        appearanceName: .darkAqua
    )

    private var isMarkdownFile = false
    private var glyphColor: NSColor = ChromePalette.dimText
    private var fileNameAttr: NSAttributedString?
    private var directoryAttr: NSAttributedString?
    private var recencyAttr: NSAttributedString?
    private var fileNameLine: CTLine?
    private var directoryLine: CTLine?
    private var recencyLine: CTLine?
    private var recencyWidth: CGFloat = 0
    private var lastRecencyText: String?
    private var renderedAppearanceName: NSAppearance.Name?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizesSubviews = false
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool {
        true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshForEffectiveAppearance()
    }

    func refreshForEffectiveAppearance() {
        rebuildCTLinesForEffectiveAppearance()
        needsDisplay = true
    }

    func configure(
        rowModel: QuickSwitcherRowModel,
        rowIndex: Int,
        now: TimeInterval,
        isSelected: Bool
    ) {
        isMarkdownFile = rowModel.isMarkdownFile
        let useAmberAccent = rowModel.isFrecencyPromoted && isSelected
        if useAmberAccent {
            glyphColor = PanelPalette.highlightAmber
        } else if isSelected {
            glyphColor = PanelPalette.highlightBlue
        } else {
            glyphColor = ChromePalette.dimText
        }

        let fileRanges = rowModel.fileNameUTF16HighlightRanges()
        let nextFileAttr: NSAttributedString
        if fileRanges.isEmpty {
            nextFileAttr = NSAttributedString(string: rowModel.fileName, attributes: Self.baseNameAttrs)
        } else {
            let mutable = NSMutableAttributedString(string: rowModel.fileName, attributes: Self.baseNameAttrs)
            let hl = useAmberAccent ? Self.highlightNameAmberAttrs : Self.highlightNameBlueAttrs
            for range in fileRanges {
                mutable.addAttributes(hl, range: range)
            }
            nextFileAttr = mutable
        }
        fileNameAttr = nextFileAttr

        let dirRanges = rowModel.directoryUTF16HighlightRanges()
        let nextDirAttr: NSAttributedString
        if dirRanges.isEmpty {
            nextDirAttr = NSAttributedString(string: rowModel.directoryDisplay, attributes: Self.baseDirAttrs)
        } else {
            let mutable = NSMutableAttributedString(string: rowModel.directoryDisplay, attributes: Self.baseDirAttrs)
            let hl = useAmberAccent ? Self.highlightDirAmberAttrs : Self.highlightDirBlueAttrs
            for range in dirRanges {
                mutable.addAttributes(hl, range: range)
            }
            nextDirAttr = mutable
        }
        directoryAttr = nextDirAttr

        let recencyText = rowModel.recencyLabelText(now: now)
        let currentAppearanceName = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        let recencyNeedsRebuild = lastRecencyText != recencyText || renderedAppearanceName != currentAppearanceName
        if lastRecencyText != recencyText {
            lastRecencyText = recencyText
            recencyAttr = recencyText.map { NSAttributedString(string: $0, attributes: Self.recencyAttrs) }
        }

        effectiveAppearance.performAsCurrentDrawingAppearance {
            fileNameLine = CTLineCreateWithAttributedString(nextFileAttr)
            directoryLine = CTLineCreateWithAttributedString(nextDirAttr)
            if recencyNeedsRebuild {
                if let recencyAttr {
                    let line = CTLineCreateWithAttributedString(recencyAttr)
                    recencyLine = line
                    recencyWidth = ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
                } else {
                    recencyLine = nil
                    recencyWidth = 0
                }
            }
        }
        renderedAppearanceName = currentAppearanceName

        setAccessibilityIdentifier("galley.panel.quickSwitcher.row.\(rowIndex)")
        setAccessibilityTitle(rowModel.fileName)
        setAccessibilityValue(rowModel.relativePath)
        setAccessibilityHelp(recencyText)
        needsDisplay = true
    }

    private func rebuildCTLinesForEffectiveAppearance() {
        let appearance = effectiveAppearance
        let currentName = appearance.bestMatch(from: [.darkAqua, .aqua])
        renderedAppearanceName = currentName
        appearance.performAsCurrentDrawingAppearance {
            fileNameLine = fileNameAttr.map { CTLineCreateWithAttributedString($0) }
            directoryLine = directoryAttr.map { CTLineCreateWithAttributedString($0) }
            if let recencyAttr {
                let line = CTLineCreateWithAttributedString(recencyAttr)
                recencyLine = line
                recencyWidth = ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
            } else {
                recencyLine = nil
                recencyWidth = 0
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        let currentName = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        if renderedAppearanceName != currentName {
            rebuildCTLinesForEffectiveAppearance()
        }
        context.saveGState()
        drawFileGlyph(in: context)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let maxTextWidth: CGFloat
        if let recencyLine, recencyWidth > 0 {
            let recencyX = drawRecencyLabel(recencyLine, width: recencyWidth, in: context)
            maxTextWidth = max(40, recencyX - 60)
        } else {
            maxTextWidth = max(40, bounds.width - 26 - 48)
        }
        drawTextLines(in: context, maxTextWidth: maxTextWidth, isDark: currentName == .darkAqua)
        context.restoreGState()
    }

    private func drawFileGlyph(in context: CGContext) {
        let glyphCenterX: CGFloat = 31
        let glyphCenterY: CGFloat = 19
        let resolvedGlyphColor = glyphColor.resolvedCGColor(for: effectiveAppearance)
        if isMarkdownFile {
            let size: CGFloat = 7.0
            let rect = CGRect(
                x: floor(glyphCenterX - size * 0.5),
                y: floor(glyphCenterY - size * 0.5),
                width: size,
                height: size
            )
            let path = CGPath(roundedRect: rect, cornerWidth: 1.8, cornerHeight: 1.8, transform: nil)
            context.setFillColor(resolvedGlyphColor)
            context.addPath(path)
            context.fillPath()
            return
        }

        let r: CGFloat = 3.8
        let path = CGMutablePath()
        path.move(to: CGPoint(x: glyphCenterX, y: glyphCenterY - r))
        path.addLine(to: CGPoint(x: glyphCenterX + r, y: glyphCenterY))
        path.addLine(to: CGPoint(x: glyphCenterX, y: glyphCenterY + r))
        path.addLine(to: CGPoint(x: glyphCenterX - r, y: glyphCenterY))
        path.closeSubpath()
        context.setStrokeColor(resolvedGlyphColor)
        context.setLineWidth(1.25)
        context.addPath(path)
        context.strokePath()
    }

    private func drawRecencyLabel(_ line: CTLine, width: CGFloat, in context: CGContext) -> CGFloat {
        let rightInset: CGFloat = 26
        let drawX = max(120, bounds.width - rightInset - width)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let baselineY = (bounds.height + ascent - descent) * 0.5
        context.textPosition = CGPoint(x: round(drawX * 2) * 0.5, y: round(baselineY * 2) * 0.5)
        CTLineDraw(line, context)
        return drawX
    }

    private func drawTextLines(in context: CGContext, maxTextWidth: CGFloat, isDark: Bool) {
        let textX: CGFloat = 48
        drawTruncatedLine(
            fileNameLine,
            in: context,
            origin: CGPoint(x: textX, y: 23),
            maxWidth: maxTextWidth,
            truncationType: .end,
            truncationToken: isDark ? Self.ellipsisFileDarkLine : Self.ellipsisFileLightLine
        )
        drawTruncatedLine(
            directoryLine,
            in: context,
            origin: CGPoint(x: textX, y: 41),
            maxWidth: maxTextWidth,
            truncationType: .middle,
            truncationToken: isDark ? Self.ellipsisDirDarkLine : Self.ellipsisDirLightLine
        )
    }

    private func drawTruncatedLine(
        _ line: CTLine?,
        in context: CGContext,
        origin: CGPoint,
        maxWidth: CGFloat,
        truncationType: CTLineTruncationType,
        truncationToken: CTLine
    ) {
        guard let line else {
            return
        }
        let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let drawnLine: CTLine
        if lineWidth > maxWidth,
           let truncated = CTLineCreateTruncatedLine(line, Double(maxWidth), truncationType, truncationToken)
        {
            drawnLine = truncated
        } else {
            drawnLine = line
        }
        context.textPosition = origin
        CTLineDraw(drawnLine, context)
    }
}

@MainActor
private final class QuickSwitcherContentView: NSView {
    static let searchBarHeight: CGFloat = 54
    static let footerHeight: CGFloat = 34
    static let listVerticalPadding: CGFloat = 8

    let searchIconView = NSImageView(frame: .zero)
    let searchField: PanelSearchTextField
    let telemetryLabel = NSTextField(labelWithString: "0.00 ms · 0")
    let topDivider = NSView(frame: .zero)
    let scrollView = NSScrollView(frame: .zero)
    let tableView: NSTableView
    let emptyLabel = NSTextField(labelWithString: "No matching files")
    let bottomDivider = NSView(frame: .zero)
    let footerLeftLabel = NSTextField(labelWithString: "↑↓ Navigate   ↵ Open   ⎋ Dismiss")
    let footerRightLabel = NSTextField(labelWithString: "")

    var onEffectiveAppearanceDidChange: (() -> Void)?

    override init(frame frameRect: NSRect) {
        self.searchField = PanelSearchTextField(
            placeholder: "Search files...",
            font: NSFont.monospacedSystemFont(ofSize: 15.5, weight: .medium)
        )
        let table = NSTableView(frame: .zero)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = QuickSwitcherPanel.rowHeight
        table.usesAutomaticRowHeights = false
        table.intercellSpacing = NSSize(width: 0, height: QuickSwitcherPanel.rowSpacing)
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("QuickSwitcherColumn"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        self.tableView = table

        super.init(frame: frameRect)
        autoresizesSubviews = false

        if let symbolImage = NSImage(
            systemSymbolName: "magnifyingglass",
            accessibilityDescription: "Search"
        ) {
            let config = NSImage.SymbolConfiguration(pointSize: 14.5, weight: .medium)
            searchIconView.image = symbolImage.withSymbolConfiguration(config)
            searchIconView.contentTintColor = PanelPalette.mutedText
        }

        telemetryLabel.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        telemetryLabel.textColor = PanelPalette.mutedText
        telemetryLabel.alignment = .right
        telemetryLabel.lineBreakMode = .byClipping
        telemetryLabel.setAccessibilityIdentifier("galley.panel.quickSwitcher.telemetry")

        topDivider.wantsLayer = true

        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = tableView

        emptyLabel.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        emptyLabel.textColor = PanelPalette.mutedText
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        bottomDivider.wantsLayer = true

        footerLeftLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        footerLeftLabel.textColor = PanelPalette.mutedText
        footerLeftLabel.lineBreakMode = .byTruncatingTail

        footerRightLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        footerRightLabel.textColor = PanelPalette.mutedText
        footerRightLabel.alignment = .right
        footerRightLabel.lineBreakMode = .byClipping

        searchField.setAccessibilityIdentifier("galley.panel.quickSwitcher.searchField")
        tableView.setAccessibilityIdentifier("galley.panel.quickSwitcher.table")

        addSubview(searchIconView)
        addSubview(searchField)
        addSubview(telemetryLabel)
        addSubview(topDivider)
        addSubview(scrollView)
        addSubview(emptyLabel)
        addSubview(bottomDivider)
        addSubview(footerLeftLabel)
        addSubview(footerRightLabel)
        applyAppearanceColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool {
        true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceColors()
        onEffectiveAppearanceDidChange?()
    }

    private func applyAppearanceColors() {
        let appearance = effectiveAppearance
        topDivider.layer?.backgroundColor = PanelPalette.divider.resolvedCGColor(for: appearance)
        bottomDivider.layer?.backgroundColor = PanelPalette.divider.resolvedCGColor(for: appearance)
        searchIconView.contentTintColor = PanelPalette.mutedText
        telemetryLabel.textColor = PanelPalette.mutedText
        emptyLabel.textColor = PanelPalette.mutedText
        footerLeftLabel.textColor = PanelPalette.mutedText
        footerRightLabel.textColor = PanelPalette.mutedText
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height

        let iconSize: CGFloat = 16
        searchIconView.frame = NSRect(
            x: 18,
            y: floor((Self.searchBarHeight - iconSize) * 0.5),
            width: iconSize,
            height: iconSize
        )

        telemetryLabel.sizeToFit()
        let telemetryWidth = max(116, ceil(telemetryLabel.frame.width))
        let telemetryHeight = ceil(telemetryLabel.frame.height)
        telemetryLabel.frame = NSRect(
            x: width - 18 - telemetryWidth,
            y: floor((Self.searchBarHeight - telemetryHeight) * 0.5),
            width: telemetryWidth,
            height: telemetryHeight
        )

        let fieldX = searchIconView.frame.maxX + 10
        let fieldHeight: CGFloat = 24
        searchField.frame = NSRect(
            x: fieldX,
            y: floor((Self.searchBarHeight - fieldHeight) * 0.5),
            width: max(80, telemetryLabel.frame.minX - fieldX - 12),
            height: fieldHeight
        )

        topDivider.frame = NSRect(x: 0, y: Self.searchBarHeight, width: width, height: 1)

        let footerY = max(Self.searchBarHeight + 2, height - Self.footerHeight)
        bottomDivider.frame = NSRect(x: 0, y: footerY - 1, width: width, height: 1)

        footerRightLabel.sizeToFit()
        let rightWidth = max(140, ceil(footerRightLabel.frame.width))
        let rightHeight = max(14, ceil(footerRightLabel.frame.height))
        footerRightLabel.frame = NSRect(
            x: width - 18 - rightWidth,
            y: footerY + floor((Self.footerHeight - rightHeight) * 0.5),
            width: rightWidth,
            height: rightHeight
        )

        footerLeftLabel.sizeToFit()
        let leftHeight = ceil(footerLeftLabel.frame.height)
        footerLeftLabel.frame = NSRect(
            x: 18,
            y: footerY + floor((Self.footerHeight - leftHeight) * 0.5),
            width: max(40, footerRightLabel.frame.minX - 30),
            height: leftHeight
        )

        let listTop = Self.searchBarHeight + 1 + Self.listVerticalPadding
        let listBottom = max(listTop, footerY - 1 - Self.listVerticalPadding)
        scrollView.frame = NSRect(
            x: 0,
            y: listTop,
            width: width,
            height: max(0, listBottom - listTop)
        )
        if let column = tableView.tableColumns.first, abs(column.width - width) > 0.5 {
            column.width = max(40, width)
        }

        emptyLabel.sizeToFit()
        let emptyHeight = ceil(emptyLabel.frame.height)
        emptyLabel.frame = NSRect(
            x: 18,
            y: listTop + floor((scrollView.frame.height - emptyHeight) * 0.35),
            width: max(40, width - 36),
            height: emptyHeight
        )
    }
}

@MainActor
public final class QuickSwitcherPanel: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    public struct QueryPhaseTimings: Sendable, Equatable {
        public let searchMilliseconds: Double
        public let tableReloadAndLayoutMilliseconds: Double
    }

    public static let preferredWidth: CGFloat = 600
    public static let preferredHeight: CGFloat = 480
    public static let rowHeight: CGFloat = 54
    public static let rowSpacing: CGFloat = 4

    private static let cellIdentifier = NSUserInterfaceItemIdentifier("QuickSwitcherCell")
    private static let rowIdentifier = NSUserInterfaceItemIdentifier("QuickSwitcherRow")

    public enum SearchSource {
        case none
        case unreadFolder
        case workspace(workspaceId: WorkspaceID, snapshot: WorktreeSnapshot)
        case directIndex(
            index: FuzzyIndex,
            frecency: FrecencyTracker,
            visitMetadata: [String: FrecencyVisitMetadata]
        )
    }

    public let window: FloatingPanelWindow
    public let searchStore: WorkspaceFuzzySearchStore
    public var onSelectRow: ((QuickSwitcherRowModel) -> Void)?
    public var onDismiss: (() -> Void)?

    public private(set) var currentSnapshot: QuickSwitcherQuerySnapshot = .empty
    public private(set) var selectedRowIndex: Int?
    public private(set) var lastQueryPhaseTimings = QueryPhaseTimings(
        searchMilliseconds: 0,
        tableReloadAndLayoutMilliseconds: 0
    )

    public var tableView: NSTableView {
        contentView.tableView
    }

    public var searchField: PanelSearchTextField {
        contentView.searchField
    }

    public var telemetryText: String {
        contentView.telemetryLabel.stringValue
    }

    public var footerMatchSummaryText: String {
        contentView.footerRightLabel.stringValue
    }

    public var footerHintsText: String {
        contentView.footerLeftLabel.stringValue
    }

    private let backdropView: PanelBackdropView
    private let contentView: QuickSwitcherContentView
    private(set) var searchSource: SearchSource = .none
    public private(set) var lastQueryTimestamp: TimeInterval = Date().timeIntervalSinceReferenceDate
    private var isProgrammaticQueryUpdate = false
    private var lastFooterMatchSummary: String = ""
    private var hasInitializedTableRows = false

    public init(searchStore: WorkspaceFuzzySearchStore) {
        self.searchStore = searchStore
        let rect = NSRect(x: 0, y: 0, width: Self.preferredWidth, height: Self.preferredHeight)
        let panelWindow = FloatingPanelWindow(contentRect: rect)
        panelWindow.setAccessibilityIdentifier("galley.panel.quickSwitcher")
        panelWindow.setAccessibilityLabel("Quick Switcher")

        let backdrop = PanelBackdropView(frame: rect)
        let content = QuickSwitcherContentView(frame: rect)
        backdrop.contentContainerView.addSubview(content)
        panelWindow.contentView = backdrop

        self.window = panelWindow
        self.backdropView = backdrop
        self.contentView = content

        super.init()

        content.tableView.dataSource = self
        content.tableView.delegate = self
        content.tableView.target = self
        content.tableView.action = #selector(handleTableClick(_:))

        panelWindow.onCancelOperation = { [weak self] in
            self?.onDismiss?()
        }

        content.searchField.onQueryChanged = { [weak self] query in
            guard let self, !self.isProgrammaticQueryUpdate else {
                return
            }
            self.updateQuery(query)
        }
        content.searchField.onMoveUp = { [weak self] in
            self?.moveSelection(delta: -1)
        }
        content.searchField.onMoveDown = { [weak self] in
            self?.moveSelection(delta: 1)
        }
        content.searchField.onCommit = { [weak self] in
            _ = self?.activateSelectedRow()
        }
        content.searchField.onCancel = { [weak self] in
            self?.onDismiss?()
        }
        content.onEffectiveAppearanceDidChange = { [weak self] in
            self?.refreshVisibleRowsForAppearanceChange()
        }
    }

    private func refreshVisibleRowsForAppearanceChange() {
        contentView.tableView.enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
            if let cell = rowView.view(atColumn: 0) as? QuickSwitcherCellView {
                cell.refreshForEffectiveAppearance()
            }
        }
        contentView.tableView.needsDisplay = true
    }

    public func configureShortcutBadge(chord: KeyChord?) {}

    public func configureSearchSource(_ source: SearchSource) {
        self.searchSource = source
    }

    public func configureLayout(forParentFrame parentFrame: NSRect) {
        let width = min(Self.preferredWidth, max(440, parentFrame.width - 48))
        let height = min(Self.preferredHeight, max(260, parentFrame.height - 80))
        let originX = floor(parentFrame.midX - width * 0.5)
        let topAnchor = parentFrame.maxY - min(96, max(44, parentFrame.height * 0.14))
        let originY = max(parentFrame.minY + 24, floor(topAnchor - height))
        let targetFrame = NSRect(x: originX, y: originY, width: width, height: height)
        if window.frame != targetFrame {
            window.setFrame(targetFrame, display: false)
        }
        let localBounds = NSRect(origin: .zero, size: targetFrame.size)
        backdropView.frame = localBounds
        contentView.frame = localBounds
        backdropView.layoutSubtreeIfNeeded()
        window.invalidateShadow()
    }

    public func resetTransientQuery() {
        isProgrammaticQueryUpdate = true
        contentView.searchField.stringValue = ""
        isProgrammaticQueryUpdate = false
    }

    @discardableResult
    public func updateQuery(
        _ query: String,
        now: TimeInterval = Date().timeIntervalSinceReferenceDate,
        limit: Int = WorkspaceFuzzySearchStore.defaultResultLimit
    ) -> QuickSwitcherQuerySnapshot {
        lastQueryTimestamp = now
        if contentView.searchField.stringValue != query {
            isProgrammaticQueryUpdate = true
            contentView.searchField.stringValue = query
            isProgrammaticQueryUpdate = false
        }

        let searchStart = ContinuousClock.now
        let snapshot: QuickSwitcherQuerySnapshot
        switch searchSource {
        case .none, .unreadFolder:
            snapshot = QuickSwitcherQuerySnapshot(
                query: query,
                rows: [],
                totalIndexedPaths: 0,
                elapsedMilliseconds: 0,
                usedParallelExecution: false,
                stage1SurvivorCount: 0
            )
        case .workspace(let workspaceId, let worktreeSnapshot):
            snapshot = searchStore.search(
                query: query,
                workspaceId: workspaceId,
                snapshot: worktreeSnapshot,
                now: now,
                limit: limit
            )
        case .directIndex(let index, let frecency, let visitMetadata):
            snapshot = searchStore.search(
                query: query,
                in: index,
                frecency: frecency,
                visitMetadata: visitMetadata,
                now: now,
                limit: limit
            )
        }
        let searchElapsed = searchStart.duration(to: ContinuousClock.now)

        let tableStart = ContinuousClock.now
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let previousRowCount = currentSnapshot.rows.count
        currentSnapshot = snapshot
        contentView.telemetryLabel.stringValue = snapshot.telemetryText

        let matchSummary = snapshot.matchSummaryText
        if lastFooterMatchSummary != matchSummary {
            lastFooterMatchSummary = matchSummary
            contentView.footerRightLabel.stringValue = matchSummary
        }

        let isEmpty = snapshot.rows.isEmpty
        if contentView.emptyLabel.isHidden == isEmpty {
            contentView.emptyLabel.isHidden = !isEmpty
            contentView.scrollView.isHidden = isEmpty
        }
        if isEmpty {
            if case .unreadFolder = searchSource {
                contentView.emptyLabel.stringValue = "Reading the folder…"
            } else {
                contentView.emptyLabel.stringValue = snapshot.totalIndexedPaths == 0
                    ? "No files in workspace"
                    : "No matching files"
            }
        }

        let table = contentView.tableView
        let clipView = contentView.scrollView.contentView
        if clipView.bounds.origin.y != 0 {
            clipView.scroll(to: .zero)
            contentView.scrollView.reflectScrolledClipView(clipView)
        }

        if isEmpty {
            selectedRowIndex = nil
            if previousRowCount > 0 || hasInitializedTableRows {
                table.reloadData()
                table.deselectAll(nil)
            }
            hasInitializedTableRows = false
        } else {
            selectedRowIndex = 0
            if !hasInitializedTableRows || previousRowCount == 0 {
                table.reloadData()
                hasInitializedTableRows = true
            } else if previousRowCount != snapshot.rows.count {
                table.noteNumberOfRowsChanged()
            }

            if table.selectedRow != 0 {
                table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            }

            let visibleRect = table.visibleRect
            let visibleRange = table.rows(in: visibleRect)
            let visibleStart = max(0, visibleRange.location)
            let visibleEnd = min(snapshot.rows.count, visibleRange.location + visibleRange.length)
            var updatedRows = IndexSet()

            table.enumerateAvailableRowViews { rowView, row in
                guard snapshot.rows.indices.contains(row) else {
                    return
                }
                let model = snapshot.rows[row]
                if let switcherRowView = rowView as? QuickSwitcherRowView {
                    switcherRowView.isFrecencyPromoted = model.isFrecencyPromoted
                    if row == 0 {
                        switcherRowView.needsDisplay = true
                    }
                }
                if let cell = rowView.view(atColumn: 0) as? QuickSwitcherCellView {
                    cell.configure(
                        rowModel: model,
                        rowIndex: row,
                        now: now,
                        isSelected: row == 0
                    )
                    updatedRows.insert(row)
                }
            }

            if visibleStart < visibleEnd {
                for row in visibleStart..<visibleEnd where !updatedRows.contains(row) {
                    if let rowView = table.rowView(atRow: row, makeIfNecessary: true) as? QuickSwitcherRowView {
                        rowView.isFrecencyPromoted = snapshot.rows[row].isFrecencyPromoted
                        if row == 0 {
                            rowView.needsDisplay = true
                        }
                    }
                    if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? QuickSwitcherCellView {
                        cell.configure(
                            rowModel: snapshot.rows[row],
                            rowIndex: row,
                            now: now,
                            isSelected: row == 0
                        )
                    }
                }
            }
        }

        CATransaction.commit()
        let tableElapsed = tableStart.duration(to: ContinuousClock.now)

        lastQueryPhaseTimings = QueryPhaseTimings(
            searchMilliseconds: Self.milliseconds(from: searchElapsed),
            tableReloadAndLayoutMilliseconds: Self.milliseconds(from: tableElapsed)
        )
        return snapshot
    }

    public func moveSelection(delta: Int) {
        let count = currentSnapshot.rows.count
        guard count > 0 else {
            selectedRowIndex = nil
            return
        }
        let previous = selectedRowIndex
        let current = previous ?? (delta >= 0 ? -1 : count)
        let next = min(max(0, current + delta), count - 1)
        guard next != previous else {
            return
        }
        applySelection(index: next, previous: previous)
        contentView.tableView.scrollRowToVisible(next)
    }

    @discardableResult
    public func activateSelectedRow() -> Bool {
        guard let index = selectedRowIndex,
              currentSnapshot.rows.indices.contains(index)
        else {
            return false
        }
        onSelectRow?(currentSnapshot.rows[index])
        return true
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        currentSnapshot.rows.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView: QuickSwitcherRowView
        if let reused = tableView.makeView(withIdentifier: Self.rowIdentifier, owner: self) as? QuickSwitcherRowView {
            rowView = reused
        } else {
            rowView = QuickSwitcherRowView()
            rowView.identifier = Self.rowIdentifier
        }
        if currentSnapshot.rows.indices.contains(row) {
            rowView.isFrecencyPromoted = currentSnapshot.rows[row].isFrecencyPromoted
        } else {
            rowView.isFrecencyPromoted = false
        }
        return rowView
    }

    public func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        guard currentSnapshot.rows.indices.contains(row) else {
            return nil
        }
        let cell: QuickSwitcherCellView
        if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? QuickSwitcherCellView {
            cell = reused
        } else {
            cell = QuickSwitcherCellView(frame: .zero)
            cell.identifier = Self.cellIdentifier
        }
        cell.configure(
            rowModel: currentSnapshot.rows[row],
            rowIndex: row,
            now: lastQueryTimestamp,
            isSelected: row == selectedRowIndex
        )
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        let tableSelected = contentView.tableView.selectedRow
        let normalized: Int? = currentSnapshot.rows.indices.contains(tableSelected) ? tableSelected : nil
        guard normalized != selectedRowIndex else {
            return
        }
        let previous = selectedRowIndex
        selectedRowIndex = normalized
        refreshVisibleRow(previous)
        refreshVisibleRow(normalized)
    }

    @objc private func handleTableClick(_ sender: Any?) {
        let clicked = contentView.tableView.clickedRow
        let row = clicked >= 0 ? clicked : contentView.tableView.selectedRow
        guard currentSnapshot.rows.indices.contains(row) else {
            return
        }
        applySelection(index: row, previous: selectedRowIndex)
        _ = activateSelectedRow()
    }

    private func applySelection(index: Int, previous: Int?) {
        selectedRowIndex = index
        contentView.tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        refreshVisibleRow(previous)
        refreshVisibleRow(index)
    }

    private func refreshVisibleRow(_ row: Int?) {
        guard let row, currentSnapshot.rows.indices.contains(row) else {
            return
        }
        let model = currentSnapshot.rows[row]
        if let rowView = contentView.tableView.rowView(atRow: row, makeIfNecessary: false) as? QuickSwitcherRowView {
            rowView.isFrecencyPromoted = model.isFrecencyPromoted
            rowView.needsDisplay = true
        }
        if let cell = contentView.tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? QuickSwitcherCellView {
            cell.configure(
                rowModel: model,
                rowIndex: row,
                now: lastQueryTimestamp,
                isSelected: row == selectedRowIndex
            )
        }
    }

    private static func milliseconds(from duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000.0
            + Double(duration.components.attoseconds) / 1e15
    }
}
