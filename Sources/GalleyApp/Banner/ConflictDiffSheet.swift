import AppKit
import GalleyCore

@MainActor
private final class ConflictDiffRowView: NSTableRowView {
    var rowBackgroundColor: NSColor = BannerPalette.diffContextBackground {
        didSet {
            if rowBackgroundColor != oldValue {
                needsDisplay = true
            }
        }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        rowBackgroundColor.setFill()
        dirtyRect.fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

@MainActor
public final class ConflictDiffRowCellView: NSTableCellView {
    private static let monoFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
    private static let monoBoldFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .semibold)
    private static let gutterFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
    private static let gutterLeftPadding: CGFloat = 8
    private static let gutterColumnWidth: CGFloat = 46
    private static let gutterColumnGap: CGFloat = 6
    private static let gutterDividerGap: CGFloat = 8
    private static let contentLeadingGap: CGFloat = 10
    private static let contentTrailingPadding: CGFloat = 12
    private static let verticalPadding: CGFloat = 3
    private static let minRowHeight: CGFloat = 20

    private static var contentOriginX: CGFloat {
        gutterLeftPadding + gutterColumnWidth + gutterColumnGap + gutterColumnWidth + gutterDividerGap + 1 + contentLeadingGap
    }

    internal static func rowHeight(for row: ConflictDiffRow, totalWidth: CGFloat) -> CGFloat {
        let availableWidth = max(120, totalWidth - contentOriginX - contentTrailingPadding)
        let font: NSFont
        switch row {
        case .fileHeader, .hunkHeader:
            font = monoBoldFont
        case .line, .noNewlineMarker:
            font = monoFont
        }
        let bounds = (row.displayText as NSString).boundingRect(
            with: NSSize(width: availableWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return max(minRowHeight, ceil(bounds.height) + verticalPadding * 2)
    }

    private let diskLineLabel: NSTextField
    private let memoryLineLabel: NSTextField
    private let gutterDivider: NSView
    private let contentField: NSTextField

    public var stringValue: String {
        contentField.stringValue
    }

    public override init(frame frameRect: NSRect) {
        let diskLabel = NSTextField(labelWithString: "")
        diskLabel.font = Self.gutterFont
        diskLabel.textColor = BannerPalette.sheetGutterText
        diskLabel.alignment = .right
        diskLabel.lineBreakMode = .byClipping

        let memoryLabel = NSTextField(labelWithString: "")
        memoryLabel.font = Self.gutterFont
        memoryLabel.textColor = BannerPalette.sheetGutterText
        memoryLabel.alignment = .right
        memoryLabel.lineBreakMode = .byClipping

        let divider = NSView(frame: .zero)
        divider.wantsLayer = true

        let content = NSTextField(wrappingLabelWithString: "")
        content.font = Self.monoFont
        content.textColor = BannerPalette.diffContextText
        content.lineBreakMode = .byWordWrapping
        content.maximumNumberOfLines = 0
        content.usesSingleLineMode = false

        self.diskLineLabel = diskLabel
        self.memoryLineLabel = memoryLabel
        self.gutterDivider = divider
        self.contentField = content

        super.init(frame: frameRect)

        self.textField = content
        addSubview(diskLabel)
        addSubview(memoryLabel)
        addSubview(divider)
        addSubview(content)
        applyAppearanceColors()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override var isFlipped: Bool {
        true
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceColors()
    }

    private func applyAppearanceColors() {
        gutterDivider.layer?.backgroundColor = BannerPalette.sheetDivider.resolvedCGColor(for: effectiveAppearance)
        needsDisplay = true
    }

    public override func accessibilityValue() -> Any? {
        stringValue
    }

    public override func accessibilityLabel() -> String? {
        stringValue
    }

    internal func configure(with row: ConflictDiffRow) {
        let displayText = row.displayText
        contentField.stringValue = displayText
        contentField.setAccessibilityValue(displayText)
        setAccessibilityValue(displayText)

        switch row {
        case .fileHeader:
            diskLineLabel.stringValue = ""
            memoryLineLabel.stringValue = ""
            contentField.font = Self.monoBoldFont
            contentField.textColor = BannerPalette.diffMetaText
        case .hunkHeader:
            diskLineLabel.stringValue = "··"
            memoryLineLabel.stringValue = "··"
            contentField.font = Self.monoBoldFont
            contentField.textColor = BannerPalette.diffHunkText
        case .line(let line):
            diskLineLabel.stringValue = line.diskLineNumber.map(String.init) ?? ""
            memoryLineLabel.stringValue = line.memoryLineNumber.map(String.init) ?? ""
            contentField.font = Self.monoFont
            switch line.kind {
            case .context:
                contentField.textColor = BannerPalette.diffContextText
            case .removed:
                contentField.textColor = BannerPalette.diffRemovedText
            case .added:
                contentField.textColor = BannerPalette.diffAddedText
            }
        case .noNewlineMarker:
            diskLineLabel.stringValue = ""
            memoryLineLabel.stringValue = ""
            contentField.font = Self.monoFont
            contentField.textColor = BannerPalette.diffMetaText
        }
        needsLayout = true
    }

    public override func layout() {
        super.layout()
        let h = bounds.height
        let lineNumberHeight = min(16, max(0, h - 4))

        diskLineLabel.frame = NSRect(
            x: Self.gutterLeftPadding,
            y: Self.verticalPadding,
            width: Self.gutterColumnWidth,
            height: lineNumberHeight
        )
        memoryLineLabel.frame = NSRect(
            x: diskLineLabel.frame.maxX + Self.gutterColumnGap,
            y: Self.verticalPadding,
            width: Self.gutterColumnWidth,
            height: lineNumberHeight
        )
        let dividerX = memoryLineLabel.frame.maxX + Self.gutterDividerGap
        gutterDivider.frame = NSRect(x: dividerX, y: 0, width: 1, height: h)

        let textX = dividerX + 1 + Self.contentLeadingGap
        let textWidth = max(0, bounds.width - textX - Self.contentTrailingPadding)
        contentField.frame = NSRect(
            x: textX,
            y: Self.verticalPadding,
            width: textWidth,
            height: max(0, h - Self.verticalPadding * 2)
        )
    }
}

@MainActor
private final class DiffLegendBadgeView: NSView {
    private let label: NSTextField
    private let backgroundColorToken: NSColor
    private let foregroundColorToken: NSColor
    private let horizontalPadding: CGFloat
    private let badgeHeight: CGFloat

    init(
        text: String,
        background: NSColor,
        foreground: NSColor,
        horizontalPadding: CGFloat = 9,
        height: CGFloat = 22
    ) {
        self.backgroundColorToken = background
        self.foregroundColorToken = foreground
        self.horizontalPadding = horizontalPadding
        self.badgeHeight = height

        let field = NSTextField(labelWithString: text)
        field.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        field.textColor = foreground
        field.alignment = .center
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        self.label = field

        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.masksToBounds = true
        addSubview(field)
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
    }

    private func applyAppearanceColors() {
        layer?.backgroundColor = backgroundColorToken.resolvedCGColor(for: effectiveAppearance)
        label.textColor = foregroundColorToken
        needsDisplay = true
    }

    var preferredSize: NSSize {
        let measured = label.sizeThatFits(NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        return NSSize(width: ceil(measured.width) + horizontalPadding * 2, height: badgeHeight)
    }

    override func layout() {
        super.layout()
        let measured = label.sizeThatFits(NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        let textW = ceil(measured.width)
        let textH = ceil(measured.height)
        label.frame = NSRect(
            x: floor((bounds.width - textW) / 2),
            y: floor((bounds.height - textH) / 2),
            width: textW,
            height: textH
        )
    }
}

@MainActor
private final class ConflictDiffSheetRootView: NSView {
    var onLayout: (() -> Void)?
    var onCancel: (() -> Void)?
    var onEffectiveAppearanceDidChange: (() -> Void)?

    override var isFlipped: Bool {
        true
    }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onEffectiveAppearanceDidChange?()
    }
}

@MainActor
public final class ConflictDiffSheetController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("galley.conflictDiffSheet.rowCell")
    private static let rowViewIdentifier = NSUserInterfaceItemIdentifier("galley.conflictDiffSheet.rowView")
    private static let columnIdentifier = NSUserInterfaceItemIdentifier("galley.conflictDiffSheet.diffColumn")

    public let sheetWindow: NSWindow
    public let tableView: NSTableView
    public let titleLabel: NSTextField
    public let summaryLabel: NSTextField
    public let closeButton: NSButton
    public let keepButton: NSButton
    public let reloadButton: NSButton

    public private(set) var diffResult: BufferDiffResult
    public private(set) var rows: [ConflictDiffRow]
    public private(set) var summary: ConflictDiffSummary
    public private(set) var formattedUnifiedDiff: String

    private let rootView: ConflictDiffSheetRootView
    private let headerView: FlippedBannerContainerView
    private let headerDivider: NSView
    private let diskLegendBadge: DiffLegendBadgeView
    private let memoryLegendBadge: DiffLegendBadgeView
    private let tableScrollView: NSScrollView
    private let diffColumn: NSTableColumn
    private let footerView: FlippedBannerContainerView
    private let footerDivider: NSView
    private let closeActionButton: BannerActionButton
    private let keepActionButton: BannerActionButton
    private let reloadActionButton: BannerActionButton

    private weak var parentWindow: NSWindow?
    private var onAction: ((ConflictBannerAction) -> Void)?
    private var onDismiss: (() -> Void)?
    private var isPresented = false
    private var lastMeasuredTableWidth: CGFloat = 0

    public init(fileName: String, diskText: String, memoryText: String) {
        let initialDiff = BufferDiff.diff(diskText: diskText, memoryText: memoryText)
        let initialRows = ConflictDiffRow.buildRows(
            from: initialDiff,
            diskLabel: "Disk (\(fileName))",
            memoryLabel: "Unsaved Buffer"
        )
        let initialSummary = ConflictDiffSummary(diffResult: initialDiff)
        let initialFormatted = initialDiff.formattedUnifiedDiff(
            diskLabel: "Disk (\(fileName))",
            memoryLabel: "Unsaved Buffer"
        )

        self.diffResult = initialDiff
        self.rows = initialRows
        self.summary = initialSummary
        self.formattedUnifiedDiff = initialFormatted

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 540),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 560, height: 340)
        window.isReleasedWhenClosed = false
        window.backgroundColor = BannerPalette.canvasBackground
        window.title = "\(fileName) — Disk vs. Unsaved Buffer"
        window.identifier = NSUserInterfaceItemIdentifier("galley.conflictDiffSheet")
        window.setAccessibilityIdentifier("galley.conflictDiffSheet")

        let root = ConflictDiffSheetRootView(frame: window.contentLayoutRect)
        root.wantsLayer = true

        let header = FlippedBannerContainerView(frame: .zero)
        header.wantsLayer = true

        let hDivider = NSView(frame: .zero)
        hDivider.wantsLayer = true

        let title = NSTextField(labelWithString: "\(fileName) — Disk vs. Unsaved Buffer")
        title.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        title.textColor = BannerPalette.sheetTitleText
        title.lineBreakMode = .byTruncatingMiddle

        let summaryField = NSTextField(labelWithString: initialSummary.summaryText)
        summaryField.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        summaryField.textColor = BannerPalette.sheetSecondaryText
        summaryField.lineBreakMode = .byTruncatingTail
        summaryField.identifier = NSUserInterfaceItemIdentifier("galley.conflictDiffSheet.summary")
        summaryField.setAccessibilityIdentifier("galley.conflictDiffSheet.summary")

        let diskLegend = DiffLegendBadgeView(
            text: "- Disk",
            background: BannerPalette.diffRemovedBackground,
            foreground: BannerPalette.diffRemovedText
        )
        let memoryLegend = DiffLegendBadgeView(
            text: "+ Unsaved Buffer",
            background: BannerPalette.diffAddedBackground,
            foreground: BannerPalette.diffAddedText
        )

        let column = NSTableColumn(identifier: Self.columnIdentifier)
        column.resizingMask = .autoresizingMask
        column.minWidth = 200

        let table = NSTableView(frame: .zero)
        table.addTableColumn(column)
        table.headerView = nil
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = BannerPalette.canvasBackground
        table.intercellSpacing = .zero
        table.rowHeight = 20
        table.selectionHighlightStyle = .none
        table.gridStyleMask = []
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.identifier = NSUserInterfaceItemIdentifier("galley.conflictDiffSheet.diffTable")
        table.setAccessibilityIdentifier("galley.conflictDiffSheet.diffTable")

        let scroll = NSScrollView(frame: .zero)
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = BannerPalette.canvasBackground
        scroll.documentView = table

        let footer = FlippedBannerContainerView(frame: .zero)
        footer.wantsLayer = true

        let fDivider = NSView(frame: .zero)
        fDivider.wantsLayer = true

        let closeBtn = BannerActionButton(
            title: "Close",
            style: .secondarySlate,
            blocksFocus: false,
            target: nil,
            action: nil
        )
        closeBtn.keyEquivalent = "\u{1b}"
        closeBtn.identifier = NSUserInterfaceItemIdentifier("galley.conflictDiffSheet.closeButton")
        closeBtn.setAccessibilityIdentifier("galley.conflictDiffSheet.closeButton")

        let keepBtn = BannerActionButton(
            title: "Keep My Edits",
            style: .secondarySlate,
            blocksFocus: false,
            target: nil,
            action: nil
        )
        keepBtn.identifier = NSUserInterfaceItemIdentifier("galley.conflictDiffSheet.keepButton")
        keepBtn.setAccessibilityIdentifier("galley.conflictDiffSheet.keepButton")

        let reloadBtn = BannerActionButton(
            title: "Reload from Disk",
            style: .secondarySlate,
            blocksFocus: false,
            target: nil,
            action: nil
        )
        reloadBtn.identifier = NSUserInterfaceItemIdentifier("galley.conflictDiffSheet.reloadButton")
        reloadBtn.setAccessibilityIdentifier("galley.conflictDiffSheet.reloadButton")

        self.sheetWindow = window
        self.rootView = root
        self.headerView = header
        self.headerDivider = hDivider
        self.titleLabel = title
        self.summaryLabel = summaryField
        self.diskLegendBadge = diskLegend
        self.memoryLegendBadge = memoryLegend
        self.tableScrollView = scroll
        self.tableView = table
        self.diffColumn = column
        self.footerView = footer
        self.footerDivider = fDivider
        self.closeActionButton = closeBtn
        self.keepActionButton = keepBtn
        self.reloadActionButton = reloadBtn
        self.closeButton = closeBtn
        self.keepButton = keepBtn
        self.reloadButton = reloadBtn

        super.init()

        window.delegate = self
        window.contentView = root
        table.dataSource = self
        table.delegate = self

        closeBtn.target = self
        closeBtn.action = #selector(handleCloseClicked(_:))
        keepBtn.target = self
        keepBtn.action = #selector(handleKeepClicked(_:))
        reloadBtn.target = self
        reloadBtn.action = #selector(handleReloadClicked(_:))

        root.addSubview(header)
        root.addSubview(hDivider)
        root.addSubview(scroll)
        root.addSubview(fDivider)
        root.addSubview(footer)

        header.addSubview(title)
        header.addSubview(summaryField)
        header.addSubview(diskLegend)
        header.addSubview(memoryLegend)

        footer.addSubview(closeBtn)
        footer.addSubview(keepBtn)
        footer.addSubview(reloadBtn)

        root.onLayout = { [weak self] in
            self?.layoutSubviews()
        }
        root.onCancel = { [weak self] in
            self?.dismiss()
        }
        root.onEffectiveAppearanceDidChange = { [weak self] in
            self?.refreshAppearanceColors()
        }

        refreshAppearanceColors()
        layoutSubviews()
        table.reloadData()
    }

    internal var headerBackgroundLayerColor: CGColor? {
        headerView.layer?.backgroundColor
    }

    internal var rootBackgroundLayerColor: CGColor? {
        rootView.layer?.backgroundColor
    }

    private func refreshAppearanceColors() {
        let appearance = rootView.effectiveAppearance
        sheetWindow.backgroundColor = BannerPalette.canvasBackground
        rootView.layer?.backgroundColor = BannerPalette.canvasBackground.resolvedCGColor(for: appearance)
        headerView.layer?.backgroundColor = BannerPalette.sheetHeaderBackground.resolvedCGColor(for: appearance)
        headerDivider.layer?.backgroundColor = BannerPalette.sheetDivider.resolvedCGColor(for: appearance)
        footerView.layer?.backgroundColor = BannerPalette.sheetHeaderBackground.resolvedCGColor(for: appearance)
        footerDivider.layer?.backgroundColor = BannerPalette.sheetDivider.resolvedCGColor(for: appearance)
        tableView.backgroundColor = BannerPalette.canvasBackground
        tableScrollView.backgroundColor = BannerPalette.canvasBackground
        tableView.enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
            if let cell = rowView.view(atColumn: 0) as? NSView {
                cell.needsDisplay = true
            }
        }
        tableView.needsDisplay = true
    }

    public func update(fileName: String, diskText: String, memoryText: String) {
        let updatedDiff = BufferDiff.diff(diskText: diskText, memoryText: memoryText)
        let diskLabel = "Disk (\(fileName))"
        let memoryLabel = "Unsaved Buffer"

        diffResult = updatedDiff
        rows = ConflictDiffRow.buildRows(from: updatedDiff, diskLabel: diskLabel, memoryLabel: memoryLabel)
        summary = ConflictDiffSummary(diffResult: updatedDiff)
        formattedUnifiedDiff = updatedDiff.formattedUnifiedDiff(diskLabel: diskLabel, memoryLabel: memoryLabel)

        let titleText = "\(fileName) — Disk vs. Unsaved Buffer"
        sheetWindow.title = titleText
        titleLabel.stringValue = titleText
        summaryLabel.stringValue = summary.summaryText

        tableView.reloadData()
        layoutSubviews()
    }

    internal func configureHandlers(
        onAction: @escaping (ConflictBannerAction) -> Void,
        onDismiss: (() -> Void)? = nil
    ) {
        self.onAction = onAction
        self.onDismiss = onDismiss
    }

    public func present(
        on parentWindow: NSWindow,
        onAction: @escaping (ConflictBannerAction) -> Void,
        onDismiss: (() -> Void)? = nil
    ) {
        self.parentWindow = parentWindow
        self.onAction = onAction
        self.onDismiss = onDismiss

        guard !isPresented else {
            return
        }
        isPresented = true
        layoutSubviews()
        tableView.reloadData()

        parentWindow.beginSheet(sheetWindow) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finishDismissalIfNeeded()
            }
        }
    }

    public func dismiss() {
        if let parent = parentWindow, parent.attachedSheet === sheetWindow {
            parent.endSheet(sheetWindow)
        }
        sheetWindow.orderOut(nil)
        finishDismissalIfNeeded()
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        dismiss()
        return false
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard row >= 0 && row < rows.count else {
            return 20
        }
        let width = max(200, diffColumn.width)
        return ConflictDiffRowCellView.rowHeight(for: rows[row], totalWidth: width)
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = (tableView.makeView(withIdentifier: Self.rowViewIdentifier, owner: self) as? ConflictDiffRowView)
            ?? ConflictDiffRowView(frame: .zero)
        rowView.identifier = Self.rowViewIdentifier
        if row >= 0 && row < rows.count {
            rowView.rowBackgroundColor = Self.backgroundColor(for: rows[row])
        }
        return rowView
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0 && row < rows.count else {
            return nil
        }
        let cell = (tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? ConflictDiffRowCellView)
            ?? ConflictDiffRowCellView(frame: .zero)
        cell.identifier = Self.cellIdentifier
        cell.configure(with: rows[row])
        return cell
    }

    private func finishDismissalIfNeeded() {
        let dismissCallback = onDismiss
        isPresented = false
        parentWindow = nil
        onDismiss = nil
        onAction = nil
        dismissCallback?()
    }

    private func layoutSubviews() {
        let bounds = rootView.bounds
        let headerHeight: CGFloat = 58
        let footerHeight: CGFloat = 52
        let dividerHeight: CGFloat = 1

        headerView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        headerDivider.frame = NSRect(x: 0, y: headerHeight, width: bounds.width, height: dividerHeight)

        let footerY = max(headerHeight + dividerHeight, bounds.height - footerHeight)
        footerDivider.frame = NSRect(x: 0, y: max(0, footerY - dividerHeight), width: bounds.width, height: dividerHeight)
        footerView.frame = NSRect(x: 0, y: footerY, width: bounds.width, height: footerHeight)

        let tableY = headerHeight + dividerHeight
        let tableHeight = max(0, footerDivider.frame.minY - tableY)
        tableScrollView.frame = NSRect(x: 0, y: tableY, width: bounds.width, height: tableHeight)
        let newColumnWidth = max(200, tableScrollView.contentSize.width)
        diffColumn.width = newColumnWidth
        if abs(newColumnWidth - lastMeasuredTableWidth) > 1.0, !rows.isEmpty {
            lastMeasuredTableWidth = newColumnWidth
            tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rows.count))
        }

        let paddingX: CGFloat = 16
        let memoryLegendSize = memoryLegendBadge.preferredSize
        let diskLegendSize = diskLegendBadge.preferredSize
        let badgeY = floor((headerHeight - memoryLegendSize.height) / 2)

        memoryLegendBadge.frame = NSRect(
            x: max(paddingX, bounds.width - paddingX - memoryLegendSize.width),
            y: badgeY,
            width: memoryLegendSize.width,
            height: memoryLegendSize.height
        )
        diskLegendBadge.frame = NSRect(
            x: max(paddingX, memoryLegendBadge.frame.minX - 8 - diskLegendSize.width),
            y: badgeY,
            width: diskLegendSize.width,
            height: diskLegendSize.height
        )

        let textMaxWidth = max(120, diskLegendBadge.frame.minX - paddingX - 12)
        titleLabel.frame = NSRect(x: paddingX, y: 10, width: textMaxWidth, height: 20)
        summaryLabel.frame = NSRect(x: paddingX, y: 32, width: textMaxWidth, height: 17)

        let buttonHeight: CGFloat = 28
        let buttonY = floor((footerHeight - buttonHeight) / 2)
        let buttonSpacing: CGFloat = 8

        let closeSize = closeActionButton.preferredSize(height: buttonHeight, horizontalPadding: 14)
        let keepSize = keepActionButton.preferredSize(height: buttonHeight, horizontalPadding: 14)
        let reloadSize = reloadActionButton.preferredSize(height: buttonHeight, horizontalPadding: 14)

        closeActionButton.frame = NSRect(
            x: paddingX,
            y: buttonY,
            width: closeSize.width,
            height: buttonHeight
        )

        let reloadX = max(closeActionButton.frame.maxX + buttonSpacing, bounds.width - paddingX - reloadSize.width)
        reloadActionButton.frame = NSRect(
            x: reloadX,
            y: buttonY,
            width: reloadSize.width,
            height: buttonHeight
        )

        let keepX = max(closeActionButton.frame.maxX + buttonSpacing, reloadX - buttonSpacing - keepSize.width)
        keepActionButton.frame = NSRect(
            x: keepX,
            y: buttonY,
            width: keepSize.width,
            height: buttonHeight
        )
    }

    private static func backgroundColor(for row: ConflictDiffRow) -> NSColor {
        switch row {
        case .fileHeader, .noNewlineMarker:
            return BannerPalette.diffMetaBackground
        case .hunkHeader:
            return BannerPalette.diffHunkBackground
        case .line(let line):
            switch line.kind {
            case .context:
                return BannerPalette.diffContextBackground
            case .removed:
                return BannerPalette.diffRemovedBackground
            case .added:
                return BannerPalette.diffAddedBackground
            }
        }
    }

    @objc private func handleCloseClicked(_ sender: Any?) {
        dismiss()
    }

    @objc private func handleKeepClicked(_ sender: Any?) {
        let actionHandler = onAction
        dismiss()
        actionHandler?(.keepMyEdits)
    }

    @objc private func handleReloadClicked(_ sender: Any?) {
        let actionHandler = onAction
        dismiss()
        actionHandler?(.reloadFromDisk)
    }
}
