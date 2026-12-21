import AppKit
import Foundation
import GalleyCore
import QuartzCore

@MainActor
private final class CommandPaletteRowView: NSTableRowView {
    var isCommandEnabled: Bool = true {
        didSet {
            if oldValue != isCommandEnabled {
                needsDisplay = true
            }
        }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard !isCommandEnabled else {
            return
        }
        let cardRect = bounds.insetBy(dx: 14, dy: 0.5)
        guard cardRect.width > 0, cardRect.height > 0 else {
            return
        }
        let path = NSBezierPath(roundedRect: cardRect, xRadius: 8, yRadius: 8)
        PanelPalette.disabledCardFill.setFill()
        path.fill()
        PanelPalette.disabledCardBorder.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected, isCommandEnabled else {
            return
        }
        let pillRect = bounds.insetBy(dx: 14, dy: 0.5)
        guard pillRect.width > 0, pillRect.height > 0 else {
            return
        }
        let path = NSBezierPath(roundedRect: pillRect, xRadius: 8, yRadius: 8)
        PanelPalette.selectedCardFill.setFill()
        path.fill()
        PanelPalette.selectedCardBorder.setStroke()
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
private final class CommandPaletteCellView: NSTableCellView {
    private static let titleFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
    private static let subtitleFont = NSFont.systemFont(ofSize: 11.5, weight: .regular)
    private static let inlinePillFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)

    private static let enabledTitleAttrs: [NSAttributedString.Key: Any] = [
        .font: titleFont,
        .foregroundColor: PanelPalette.primaryText
    ]
    private static let highlightTitleAttrs: [NSAttributedString.Key: Any] = [
        .font: titleFont,
        .foregroundColor: PanelPalette.highlightBlue
    ]
    private static let disabledTitleAttrs: [NSAttributedString.Key: Any] = [
        .font: titleFont,
        .foregroundColor: PanelPalette.disabledText
    ]

    private let titleLabel = NSTextField(labelWithString: "")
    private let inlinePill = PanelBadgePillView(
        text: "",
        style: .disabled,
        font: CommandPaletteCellView.inlinePillFont,
        horizontalPadding: 7,
        verticalPadding: 2
    )
    private let subtitleLabel = NSTextField(labelWithString: "")
    let keycapGroupView = PanelKeycapGroupView(frame: .zero)

    private var showsInlinePill = false
    private var measuredTitleWidth: CGFloat = 0
    private var currentRowModel: CommandPaletteRowModel?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizesSubviews = false

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.font = Self.titleFont

        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.font = Self.subtitleFont

        inlinePill.isHidden = true

        addSubview(titleLabel)
        addSubview(inlinePill)
        addSubview(subtitleLabel)
        addSubview(keycapGroupView)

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
        if let currentRowModel {
            configure(rowModel: currentRowModel)
        }
        needsDisplay = true
    }

    func configure(rowModel: CommandPaletteRowModel) {
        currentRowModel = rowModel
        let baseAttrs = rowModel.isEnabled ? Self.enabledTitleAttrs : Self.disabledTitleAttrs
        if rowModel.isEnabled && !rowModel.titleHighlightUTF16Ranges.isEmpty {
            let attr = NSMutableAttributedString(
                string: rowModel.descriptor.title,
                attributes: baseAttrs
            )
            let maxLen = attr.length
            for range in rowModel.titleHighlightUTF16Ranges where range.location >= 0 && range.location + range.length <= maxLen {
                attr.addAttributes(Self.highlightTitleAttrs, range: range)
            }
            titleLabel.attributedStringValue = attr
        } else {
            titleLabel.attributedStringValue = NSAttributedString(
                string: rowModel.descriptor.title,
                attributes: baseAttrs
            )
        }
        titleLabel.sizeToFit()
        measuredTitleWidth = ceil(titleLabel.frame.width)

        if rowModel.showChangedBadge {
            showsInlinePill = true
            inlinePill.isHidden = false
            inlinePill.configure(text: "Changed", style: .amber, font: Self.inlinePillFont)
        } else if !rowModel.isEnabled, let reason = rowModel.disabledReason, !reason.isEmpty {
            showsInlinePill = true
            inlinePill.isHidden = false
            inlinePill.configure(text: reason, style: .disabled, font: Self.inlinePillFont)
        } else {
            showsInlinePill = false
            inlinePill.isHidden = true
        }

        subtitleLabel.stringValue = rowModel.formattedSubtitleLine
        subtitleLabel.textColor = rowModel.isEnabled
            ? ChromePalette.statusText
            : PanelPalette.disabledSubtitleText

        keycapGroupView.configure(
            chord: rowModel.descriptor.effectiveChord,
            isDimmed: !rowModel.isEnabled
        )

        setAccessibilityIdentifier("galley.panel.commandPalette.row.\(rowModel.descriptor.id.rawValue)")
        setAccessibilityTitle(rowModel.descriptor.title)
        setAccessibilityValue(
            rowModel.isEnabled ? "enabled" : (rowModel.disabledReason ?? "disabled")
        )
        setAccessibilityEnabled(rowModel.isEnabled)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height

        let leftX: CGFloat = 26
        let rightInset: CGFloat = 26

        let keycapSize = keycapGroupView.isHidden ? .zero : keycapGroupView.preferredSize()
        let contentMaxX: CGFloat
        if keycapSize.width > 0 {
            let keycapX = max(leftX + 120, width - rightInset - keycapSize.width)
            keycapGroupView.frame = NSRect(
                x: keycapX,
                y: floor((height - keycapSize.height) * 0.5),
                width: keycapSize.width,
                height: keycapSize.height
            )
            contentMaxX = keycapX - 12
        } else {
            keycapGroupView.frame = .zero
            contentMaxX = width - rightInset
        }

        let availableTopWidth = max(40, contentMaxX - leftX)
        if showsInlinePill {
            let pillSize = inlinePill.preferredSize()
            let gap: CGFloat = 8
            let maxTitleWidth = max(40, availableTopWidth - pillSize.width - gap)
            let actualTitleWidth = min(measuredTitleWidth, maxTitleWidth)
            titleLabel.frame = NSRect(x: leftX, y: 10, width: actualTitleWidth, height: 18)
            inlinePill.frame = NSRect(
                x: titleLabel.frame.maxX + gap,
                y: 9,
                width: min(pillSize.width, max(0, contentMaxX - (titleLabel.frame.maxX + gap))),
                height: pillSize.height
            )
        } else {
            titleLabel.frame = NSRect(x: leftX, y: 10, width: availableTopWidth, height: 18)
        }

        subtitleLabel.frame = NSRect(
            x: leftX,
            y: 31,
            width: availableTopWidth,
            height: 16
        )
    }
}

@MainActor
private final class CommandPaletteContentView: NSView {
    static let searchBarHeight: CGFloat = 54
    static let footerHeight: CGFloat = 34
    static let listVerticalPadding: CGFloat = 8

    let chevronLabel = NSTextField(labelWithString: ">")
    let searchField: PanelSearchTextField
    let topDivider = NSView(frame: .zero)
    let scrollView = NSScrollView(frame: .zero)
    let tableView: NSTableView
    let emptyLabel = NSTextField(labelWithString: "No matching commands")
    let bottomDivider = NSView(frame: .zero)
    let footerLeftLabel = NSTextField(labelWithString: "↑↓ Navigate   ↵ Run   ⎋ Dismiss")
    let footerStatusLabel = NSTextField(labelWithString: "0 matches")

    var onEffectiveAppearanceDidChange: (() -> Void)?

    override init(frame frameRect: NSRect) {
        self.searchField = PanelSearchTextField(
            placeholder: "Type a command...",
            font: NSFont.systemFont(ofSize: 15.5, weight: .regular)
        )

        let table = NSTableView(frame: .zero)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = CommandPalettePanel.rowHeight
        table.usesAutomaticRowHeights = false
        table.intercellSpacing = NSSize(width: 0, height: CommandPalettePanel.rowSpacing)
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("CommandPaletteColumn"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        self.tableView = table

        super.init(frame: frameRect)
        autoresizesSubviews = false

        chevronLabel.font = NSFont.monospacedSystemFont(ofSize: 16, weight: .bold)
        chevronLabel.textColor = PanelPalette.highlightBlue
        chevronLabel.alignment = .center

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

        footerStatusLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        footerStatusLabel.textColor = PanelPalette.mutedText
        footerStatusLabel.alignment = .right
        footerStatusLabel.lineBreakMode = .byClipping

        searchField.setAccessibilityIdentifier("galley.panel.commandPalette.searchField")
        footerStatusLabel.setAccessibilityIdentifier("galley.panel.commandPalette.footerStatus")
        tableView.setAccessibilityIdentifier("galley.panel.commandPalette.table")

        addSubview(chevronLabel)
        addSubview(searchField)
        addSubview(topDivider)
        addSubview(scrollView)
        addSubview(emptyLabel)
        addSubview(bottomDivider)
        addSubview(footerLeftLabel)
        addSubview(footerStatusLabel)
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
        chevronLabel.textColor = PanelPalette.highlightBlue
        emptyLabel.textColor = PanelPalette.mutedText
        footerLeftLabel.textColor = PanelPalette.mutedText
        footerStatusLabel.textColor = PanelPalette.mutedText
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height

        chevronLabel.sizeToFit()
        let chevronWidth: CGFloat = 16
        let chevronHeight = ceil(chevronLabel.frame.height)
        chevronLabel.frame = NSRect(
            x: 18,
            y: floor((Self.searchBarHeight - chevronHeight) * 0.5),
            width: chevronWidth,
            height: chevronHeight
        )

        let fieldX = chevronLabel.frame.maxX + 8
        let fieldHeight: CGFloat = 24
        searchField.frame = NSRect(
            x: fieldX,
            y: floor((Self.searchBarHeight - fieldHeight) * 0.5),
            width: max(80, width - 18 - fieldX),
            height: fieldHeight
        )

        topDivider.frame = NSRect(x: 0, y: Self.searchBarHeight, width: width, height: 1)

        let footerY = max(Self.searchBarHeight + 2, height - Self.footerHeight)
        bottomDivider.frame = NSRect(x: 0, y: footerY - 1, width: width, height: 1)

        footerStatusLabel.sizeToFit()
        let statusWidth = ceil(footerStatusLabel.frame.width)
        let statusHeight = ceil(footerStatusLabel.frame.height)
        footerStatusLabel.frame = NSRect(
            x: width - 18 - statusWidth,
            y: footerY + floor((Self.footerHeight - statusHeight) * 0.5),
            width: statusWidth,
            height: statusHeight
        )

        footerLeftLabel.sizeToFit()
        let leftHeight = ceil(footerLeftLabel.frame.height)
        footerLeftLabel.frame = NSRect(
            x: 18,
            y: footerY + floor((Self.footerHeight - leftHeight) * 0.5),
            width: max(40, footerStatusLabel.frame.minX - 30),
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
public final class CommandPalettePanel: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    public static let preferredWidth: CGFloat = 600
    public static let preferredHeight: CGFloat = 520
    public static let rowHeight: CGFloat = 56
    public static let rowSpacing: CGFloat = 4

    private static let cellIdentifier = NSUserInterfaceItemIdentifier("CommandPaletteCell")
    private static let rowIdentifier = NSUserInterfaceItemIdentifier("CommandPaletteRow")

    public let window: FloatingPanelWindow
    public var onExecuteCommand: ((CommandDescriptor) -> Void)?
    public var onDismiss: (() -> Void)?

    public private(set) var validationSnapshot: CommandPaletteValidationSnapshot
    public private(set) var filteredRows: [CommandPaletteRowModel] = []
    public private(set) var selectedRowIndex: Int?

    public var tableView: NSTableView {
        contentView.tableView
    }

    public var searchField: PanelSearchTextField {
        contentView.searchField
    }

    public var footerHintsText: String {
        contentView.footerLeftLabel.stringValue
    }

    public var footerStatusText: String {
        contentView.footerStatusLabel.stringValue
    }

    private let backdropView: PanelBackdropView
    private let contentView: CommandPaletteContentView
    private var currentQuery: String = ""
    private var isProgrammaticQueryUpdate = false

    public override init() {
        self.validationSnapshot = CommandPaletteValidationSnapshot(
            focusContext: .emptyWorkspace,
            items: []
        )

        let rect = NSRect(x: 0, y: 0, width: Self.preferredWidth, height: Self.preferredHeight)
        let panelWindow = FloatingPanelWindow(contentRect: rect)
        panelWindow.setAccessibilityIdentifier("galley.panel.commandPalette")
        panelWindow.setAccessibilityLabel("Command Palette")

        let backdrop = PanelBackdropView(frame: rect)
        let content = CommandPaletteContentView(frame: rect)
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
            if let cell = rowView.view(atColumn: 0) as? CommandPaletteCellView {
                cell.refreshForEffectiveAppearance()
            }
        }
        contentView.tableView.needsDisplay = true
    }

    public func configureLayout(forParentFrame parentFrame: NSRect) {
        let width = min(Self.preferredWidth, max(440, parentFrame.width - 48))
        let height = min(Self.preferredHeight, max(280, parentFrame.height - 80))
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
        currentQuery = ""
        isProgrammaticQueryUpdate = true
        contentView.searchField.stringValue = ""
        isProgrammaticQueryUpdate = false
    }

    public func applyValidationSnapshot(_ snapshot: CommandPaletteValidationSnapshot) {
        validationSnapshot = snapshot
        applyFilteredRows(for: currentQuery)
    }

    @discardableResult
    public func updateQuery(_ query: String) -> [CommandPaletteRowModel] {
        currentQuery = query
        if contentView.searchField.stringValue != query {
            isProgrammaticQueryUpdate = true
            contentView.searchField.stringValue = query
            isProgrammaticQueryUpdate = false
        }
        applyFilteredRows(for: query)
        return filteredRows
    }

    public func moveSelection(delta: Int) {
        guard !filteredRows.isEmpty, delta != 0 else {
            return
        }
        let step = delta > 0 ? 1 : -1
        let startIndex: Int
        if let current = selectedRowIndex {
            startIndex = current + step
        } else {
            startIndex = step > 0 ? 0 : filteredRows.count - 1
        }

        var cursor = startIndex
        while filteredRows.indices.contains(cursor) {
            if filteredRows[cursor].isEnabled {
                selectedRowIndex = cursor
                contentView.tableView.selectRowIndexes(
                    IndexSet(integer: cursor),
                    byExtendingSelection: false
                )
                contentView.tableView.scrollRowToVisible(cursor)
                return
            }
            cursor += step
        }
    }

    @discardableResult
    public func activateSelectedRow() -> Bool {
        guard let index = selectedRowIndex,
              filteredRows.indices.contains(index),
              filteredRows[index].isEnabled
        else {
            return false
        }
        onExecuteCommand?(filteredRows[index].descriptor)
        return true
    }

    @discardableResult
    public func activateCommand(_ commandId: CommandId) -> Bool {
        guard let row = validationSnapshot.row(for: commandId),
              row.isEnabled
        else {
            return false
        }
        onExecuteCommand?(row.descriptor)
        return true
    }

    public func keycapLabels(for commandId: CommandId) -> [String] {
        guard let row = validationSnapshot.row(for: commandId),
              let chord = row.descriptor.effectiveChord
        else {
            return []
        }
        return PanelKeycapGroupView.keycapTokens(for: chord).map(\.text)
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        filteredRows.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView: CommandPaletteRowView
        if let reused = tableView.makeView(withIdentifier: Self.rowIdentifier, owner: self) as? CommandPaletteRowView {
            rowView = reused
        } else {
            rowView = CommandPaletteRowView()
            rowView.identifier = Self.rowIdentifier
        }
        rowView.isCommandEnabled = filteredRows.indices.contains(row) ? filteredRows[row].isEnabled : false
        return rowView
    }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        filteredRows.indices.contains(row) && filteredRows[row].isEnabled
    }

    public func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        guard filteredRows.indices.contains(row) else {
            return nil
        }
        let cell: CommandPaletteCellView
        if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? CommandPaletteCellView {
            cell = reused
        } else {
            cell = CommandPaletteCellView(frame: .zero)
            cell.identifier = Self.cellIdentifier
        }
        cell.configure(rowModel: filteredRows[row])
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        let tableSelected = contentView.tableView.selectedRow
        if filteredRows.indices.contains(tableSelected), filteredRows[tableSelected].isEnabled {
            selectedRowIndex = tableSelected
        } else {
            selectedRowIndex = nil
        }
    }

    @objc private func handleTableClick(_ sender: Any?) {
        let clicked = contentView.tableView.clickedRow
        let row = clicked >= 0 ? clicked : contentView.tableView.selectedRow
        guard filteredRows.indices.contains(row), filteredRows[row].isEnabled else {
            return
        }
        selectedRowIndex = row
        contentView.tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        _ = activateSelectedRow()
    }

    private func applyFilteredRows(for query: String) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        filteredRows = CommandPaletteValidationEngine.filter(
            snapshot: validationSnapshot,
            query: query
        )

        let isEmpty = filteredRows.isEmpty
        if contentView.emptyLabel.isHidden == isEmpty {
            contentView.emptyLabel.isHidden = !isEmpty
            contentView.scrollView.isHidden = isEmpty
        }

        if isEmpty {
            contentView.footerStatusLabel.stringValue = "0 matches"
        } else {
            let visibleEnabled = filteredRows.reduce(into: 0) { count, row in
                if row.isEnabled {
                    count += 1
                }
            }
            contentView.footerStatusLabel.stringValue = visibleEnabled == 1
                ? "1 command"
                : "\(visibleEnabled) commands"
        }

        contentView.tableView.reloadData()

        if let firstEnabled = filteredRows.firstIndex(where: \.isEnabled) {
            selectedRowIndex = firstEnabled
            contentView.tableView.selectRowIndexes(
                IndexSet(integer: firstEnabled),
                byExtendingSelection: false
            )
            if contentView.scrollView.contentView.bounds.origin.y != 0 {
                contentView.tableView.scrollRowToVisible(firstEnabled)
            }
        } else {
            selectedRowIndex = nil
            contentView.tableView.deselectAll(nil)
        }

        contentView.needsLayout = true
        contentView.layoutSubtreeIfNeeded()
        CATransaction.commit()
    }
}
