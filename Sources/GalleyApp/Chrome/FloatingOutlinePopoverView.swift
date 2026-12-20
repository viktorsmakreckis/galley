import AppKit
import GalleyCore

@MainActor
private final class PopoverPillRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else {
            return
        }
        let pillRect = bounds.insetBy(dx: 10, dy: 1)
        guard pillRect.width > 0, pillRect.height > 0 else {
            return
        }
        let path = NSBezierPath(roundedRect: pillRect, xRadius: 6, yRadius: 6)
        ChromePalette.popoverSelectionFill.setFill()
        path.fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        .normal
    }
}

@MainActor
private final class PopoverSymbolCellView: NSTableCellView {
    private let hashLabel = NSTextField(labelWithString: "#")
    private let titleLabel = NSTextField(labelWithString: "")
    private var headingLevel: Int = 1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        hashLabel.alignment = .right
        hashLabel.lineBreakMode = .byClipping

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1

        addSubview(hashLabel)
        addSubview(titleLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool {
        true
    }

    func configure(symbol: DocumentSymbol, isActive: Bool) {
        headingLevel = min(max(symbol.level, 1), 6)
        hashLabel.stringValue = String(repeating: "#", count: headingLevel)
        hashLabel.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: isActive ? .semibold : .regular)
        hashLabel.textColor = isActive ? ChromePalette.accentBlue : ChromePalette.mutedText

        titleLabel.stringValue = symbol.title.isEmpty ? "(Untitled)" : symbol.title
        titleLabel.font = NSFont.monospacedSystemFont(ofSize: 12, weight: isActive ? .semibold : .regular)
        titleLabel.textColor = isActive ? ChromePalette.primaryText : ChromePalette.secondaryText
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height

        hashLabel.sizeToFit()
        let hashWidth = max(24, ceil(hashLabel.frame.width))
        let hashHeight = ceil(hashLabel.frame.height)
        let leadingX: CGFloat = 14
        hashLabel.frame = NSRect(
            x: leadingX,
            y: floor((height - hashHeight) * 0.5),
            width: hashWidth,
            height: hashHeight
        )

        titleLabel.sizeToFit()
        let titleX = hashLabel.frame.maxX + 8
        let titleHeight = ceil(titleLabel.frame.height)
        titleLabel.frame = NSRect(
            x: titleX,
            y: floor((height - titleHeight) * 0.5),
            width: max(0, width - titleX - 14),
            height: titleHeight
        )
    }
}

@MainActor
private final class ShortcutKeycapView: NSView {
    private let label: NSTextField

    init(text: String) {
        let field = NSTextField(labelWithString: text)
        field.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        field.textColor = ChromePalette.statusText
        field.alignment = .center
        field.lineBreakMode = .byClipping
        self.label = field

        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = ChromePalette.keycapFill.cgColor
        layer?.borderColor = ChromePalette.keycapBorder.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 5
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool {
        true
    }

    func preferredSize() -> NSSize {
        label.sizeToFit()
        return NSSize(width: ceil(label.frame.width) + 12, height: 20)
    }

    override func layout() {
        super.layout()
        label.sizeToFit()
        let h = ceil(label.frame.height)
        label.frame = NSRect(
            x: 0,
            y: floor((bounds.height - h) * 0.5),
            width: bounds.width,
            height: h
        )
    }
}

@MainActor
private final class FlippedPopoverContainerView: NSView {
    override var isFlipped: Bool {
        true
    }
}

@MainActor
private final class PopoverOutlineTableView: NSTableView {
    var onActivateSelectedRow: (() -> Void)?
    var onDismissRequested: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            onActivateSelectedRow?()
            return
        }
        if event.keyCode == 53 {
            onDismissRequested?()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onDismissRequested?()
    }
}

@MainActor
public final class FloatingOutlinePopoverView: NSVisualEffectView, NSTableViewDataSource, NSTableViewDelegate {
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("FloatingOutlineCell")
    private static let headerHeight: CGFloat = 38
    private static let footerHeight: CGFloat = 34
    private static let rowHeight: CGFloat = 28
    private static let listVerticalPadding: CGFloat = 8
    private static let cornerRadius: CGFloat = 12

    public static let preferredWidth: CGFloat = 268
    public static let rightInset: CGFloat = 20
    public static let topInset: CGFloat = 60

    public var onSelectSymbol: ((DocumentSymbol) -> Void)?
    public var onDismiss: (() -> Void)?
    public private(set) var model: OutlinePopoverModel
    public let tableView: NSTableView

    private let contentContainerView: NSView
    private let headerLabel: NSTextField
    private let keycapView: ShortcutKeycapView
    private let topDividerView: NSView
    private let scrollView: NSScrollView
    private let outlineTableView: PopoverOutlineTableView
    private let emptyLabel: NSTextField
    private let bottomDividerView: NSView
    private let footerLabel: NSTextField

    public init(
        frame: NSRect = .zero,
        model: OutlinePopoverModel = OutlinePopoverModel(
            symbols: [],
            activeSymbolIndex: nil,
            lineCount: 1,
            lineEndingDisplay: "LF"
        )
    ) {
        self.model = model

        let container = FlippedPopoverContainerView(frame: .zero)
        container.wantsLayer = true
        container.layer?.backgroundColor = ChromePalette.popoverTintOverlay.cgColor
        container.layer?.cornerRadius = Self.cornerRadius
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        container.layer?.borderColor = ChromePalette.popoverBorder.cgColor

        let header = NSTextField(labelWithString: "")
        header.attributedStringValue = NSAttributedString(
            string: "ON THIS PAGE",
            attributes: [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: ChromePalette.mutedText,
                .kern: 0.8
            ]
        )

        let keycap = ShortcutKeycapView(text: "⌘⇧\\")

        let topDivider = NSView(frame: .zero)
        topDivider.wantsLayer = true
        topDivider.layer?.backgroundColor = ChromePalette.popoverDivider.cgColor

        let table = PopoverOutlineTableView(frame: .zero)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.setAccessibilityIdentifier("galley.chrome.floatingOutlineTable")

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("FloatingOutlineColumn"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)

        let scroll = NSScrollView(frame: .zero)
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.documentView = table

        let empty = NSTextField(labelWithString: "No headings")
        empty.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        empty.textColor = ChromePalette.dimText

        let bottomDivider = NSView(frame: .zero)
        bottomDivider.wantsLayer = true
        bottomDivider.layer?.backgroundColor = ChromePalette.popoverDivider.cgColor

        let footer = NSTextField(labelWithString: model.footerText)
        footer.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        footer.textColor = ChromePalette.mutedText
        footer.lineBreakMode = .byTruncatingTail
        footer.setAccessibilityIdentifier("galley.chrome.floatingOutlineFooter")

        self.contentContainerView = container
        self.headerLabel = header
        self.keycapView = keycap
        self.topDividerView = topDivider
        self.scrollView = scroll
        self.outlineTableView = table
        self.tableView = table
        self.emptyLabel = empty
        self.bottomDividerView = bottomDivider
        self.footerLabel = footer

        super.init(frame: frame)

        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        maskImage = Self.makeRoundedMaskImage(cornerRadius: Self.cornerRadius)

        let dropShadow = NSShadow()
        dropShadow.shadowColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.48)
        dropShadow.shadowBlurRadius = 18
        dropShadow.shadowOffset = NSSize(width: 0, height: -6)
        shadow = dropShadow

        setAccessibilityElement(true)
        setAccessibilityRole(.popover)
        setAccessibilityIdentifier("galley.chrome.floatingOutlinePopover")

        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(handleTableClick(_:))
        table.onActivateSelectedRow = { [weak self] in
            self?.activateRow(at: table.selectedRow)
        }
        table.onDismissRequested = { [weak self] in
            self?.onDismiss?()
        }

        container.addSubview(header)
        container.addSubview(keycap)
        container.addSubview(topDivider)
        container.addSubview(scroll)
        container.addSubview(empty)
        container.addSubview(bottomDivider)
        container.addSubview(footer)
        addSubview(container)

        apply(model: model)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override var isFlipped: Bool {
        true
    }

    public var footerDisplayText: String {
        footerLabel.stringValue
    }

    public func preferredHeight(maxHeight: CGFloat) -> CGFloat {
        let rowCount = max(1, model.symbols.count)
        let listHeight = CGFloat(rowCount) * (Self.rowHeight + 2) + Self.listVerticalPadding * 2
        let ideal = Self.headerHeight + 1 + listHeight + 1 + Self.footerHeight
        let upper = max(116, maxHeight)
        return min(max(116, ideal), upper)
    }

    public func apply(model: OutlinePopoverModel) {
        let symbolsChanged = self.model.symbols != model.symbols
        let previousActive = self.model.activeSymbolIndex
        self.model = model
        footerLabel.stringValue = model.footerText

        if symbolsChanged {
            outlineTableView.reloadData()
            applySelectionIndex(model.activeSymbolIndex)
            updateEmptyState()
        } else if previousActive != model.activeSymbolIndex {
            applySelectionIndex(model.activeSymbolIndex)
            refreshRow(previousActive)
            refreshRow(model.activeSymbolIndex)
        }
        needsLayout = true
    }

    public func updateFooter(lineCount: Int, lineEndingDisplay: String) {
        guard model.lineCount != lineCount || model.lineEndingDisplay != lineEndingDisplay else {
            return
        }
        model = OutlinePopoverModel(
            symbols: model.symbols,
            activeSymbolIndex: model.activeSymbolIndex,
            lineCount: lineCount,
            lineEndingDisplay: lineEndingDisplay
        )
        footerLabel.stringValue = model.footerText
    }

    public func updateActiveSymbol(index: Int?) {
        let clamped: Int?
        if let index, model.symbols.indices.contains(index) {
            clamped = index
        } else {
            clamped = nil
        }
        let previousActive = model.activeSymbolIndex
        guard clamped != previousActive else {
            return
        }
        model = OutlinePopoverModel(
            symbols: model.symbols,
            activeSymbolIndex: clamped,
            lineCount: model.lineCount,
            lineEndingDisplay: model.lineEndingDisplay
        )
        applySelectionIndex(clamped)
        refreshRow(previousActive)
        refreshRow(clamped)
    }

    @discardableResult
    public func activateSymbol(at index: Int) -> Bool {
        guard model.symbols.indices.contains(index) else {
            return false
        }
        updateActiveSymbol(index: index)
        onSelectSymbol?(model.symbols[index])
        return true
    }

    public override func cancelOperation(_ sender: Any?) {
        onDismiss?()
    }

    public override func layout() {
        super.layout()
        contentContainerView.frame = bounds

        let width = bounds.width
        let height = bounds.height

        headerLabel.sizeToFit()
        let headerTextHeight = ceil(headerLabel.frame.height)
        headerLabel.frame = NSRect(
            x: 14,
            y: floor((Self.headerHeight - headerTextHeight) * 0.5),
            width: max(0, width - 80),
            height: headerTextHeight
        )

        let keycapSize = keycapView.preferredSize()
        keycapView.frame = NSRect(
            x: width - 14 - keycapSize.width,
            y: floor((Self.headerHeight - keycapSize.height) * 0.5),
            width: keycapSize.width,
            height: keycapSize.height
        )

        topDividerView.frame = NSRect(x: 0, y: Self.headerHeight, width: width, height: 1)

        let footerY = max(Self.headerHeight + 2, height - Self.footerHeight)
        bottomDividerView.frame = NSRect(x: 0, y: footerY - 1, width: width, height: 1)

        footerLabel.sizeToFit()
        let footerTextHeight = ceil(footerLabel.frame.height)
        footerLabel.frame = NSRect(
            x: 14,
            y: footerY + floor((Self.footerHeight - footerTextHeight) * 0.5),
            width: max(0, width - 28),
            height: footerTextHeight
        )

        let listTop = Self.headerHeight + 1 + Self.listVerticalPadding
        let listBottom = max(listTop, footerY - 1 - Self.listVerticalPadding)
        scrollView.frame = NSRect(
            x: 0,
            y: listTop,
            width: width,
            height: max(0, listBottom - listTop)
        )
        if let column = outlineTableView.tableColumns.first {
            column.width = max(40, width)
        }

        emptyLabel.sizeToFit()
        emptyLabel.frame = NSRect(
            x: 14,
            y: listTop + 4,
            width: max(0, width - 28),
            height: ceil(emptyLabel.frame.height)
        )
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        model.symbols.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        PopoverPillRowView()
    }

    public func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        guard model.symbols.indices.contains(row) else {
            return nil
        }
        let cell: PopoverSymbolCellView
        if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? PopoverSymbolCellView {
            cell = reused
        } else {
            cell = PopoverSymbolCellView(frame: .zero)
            cell.identifier = Self.cellIdentifier
        }
        cell.configure(symbol: model.symbols[row], isActive: row == model.activeSymbolIndex)
        return cell
    }

    @objc private func handleTableClick(_ sender: Any?) {
        let clickedRow = outlineTableView.clickedRow
        let row = clickedRow >= 0 ? clickedRow : outlineTableView.selectedRow
        activateRow(at: row)
    }

    private func activateRow(at row: Int) {
        guard model.symbols.indices.contains(row) else {
            return
        }
        updateActiveSymbol(index: row)
        onSelectSymbol?(model.symbols[row])
    }

    private func applySelectionIndex(_ index: Int?) {
        if let index, model.symbols.indices.contains(index) {
            outlineTableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else {
            outlineTableView.deselectAll(nil)
        }
    }

    private func refreshRow(_ row: Int?) {
        guard let row, model.symbols.indices.contains(row) else {
            return
        }
        if let cell = outlineTableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? PopoverSymbolCellView {
            cell.configure(symbol: model.symbols[row], isActive: row == model.activeSymbolIndex)
        }
    }

    private func updateEmptyState() {
        let isEmpty = model.symbols.isEmpty
        emptyLabel.isHidden = !isEmpty
        scrollView.isHidden = isEmpty
    }

    private static func makeRoundedMaskImage(cornerRadius: CGFloat) -> NSImage {
        let side = cornerRadius * 2 + 2
        let size = NSSize(width: side, height: side)
        let image = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.capInsets = NSEdgeInsets(
            top: cornerRadius,
            left: cornerRadius,
            bottom: cornerRadius,
            right: cornerRadius
        )
        image.resizingMode = .stretch
        return image
    }
}
