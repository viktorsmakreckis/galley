import AppKit
import CoreText
import GalleyCore

@MainActor
private final class SymbolPillRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else {
            return
        }
        let pillRect = bounds.insetBy(dx: 8, dy: 1)
        guard pillRect.width > 0, pillRect.height > 0 else {
            return
        }
        let path = NSBezierPath(roundedRect: pillRect, xRadius: 6, yRadius: 6)
        ChromePalette.selectionRowFill.setFill()
        path.fill()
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
private final class HeadingLevelBadgeView: NSView {
    private static let badgeFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
    private var attributedText = NSAttributedString(
        string: "H1",
        attributes: [
            .font: badgeFont,
            .foregroundColor: ChromePalette.headingBadgeText
        ]
    )

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 4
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
        layer?.backgroundColor = ChromePalette.headingBadgeFill.resolvedCGColor(for: effectiveAppearance)
        needsDisplay = true
    }

    func setLevel(_ level: Int) {
        let clamped = min(max(level, 1), 6)
        attributedText = NSAttributedString(
            string: "H\(clamped)",
            attributes: [
                .font: Self.badgeFont,
                .foregroundColor: ChromePalette.headingBadgeText
            ]
        )
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let line = CTLineCreateWithAttributedString(attributedText)
            let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            guard glyphBounds.width > 0 else {
                return
            }
            let drawX = (bounds.width - glyphBounds.width) * 0.5 - glyphBounds.origin.x
            let baselineY = (bounds.height + glyphBounds.height) * 0.5 + glyphBounds.origin.y
            context.saveGState()
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = CGPoint(x: round(drawX * 2) * 0.5, y: round(baselineY * 2) * 0.5)
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }
}

@MainActor
private final class SymbolRowCellView: NSTableCellView {
    private let badgeView = HeadingLevelBadgeView(frame: .zero)
    private let titleLabel = NSTextField(labelWithString: "")
    private let lineLabel = NSTextField(labelWithString: "")
    private var headingLevel: Int = 1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1

        lineLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        lineLabel.alignment = .right
        lineLabel.lineBreakMode = .byClipping

        addSubview(badgeView)
        addSubview(titleLabel)
        addSubview(lineLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool {
        true
    }

    func configure(symbol: DocumentSymbol, isActive: Bool) {
        headingLevel = symbol.level
        badgeView.setLevel(symbol.level)
        titleLabel.stringValue = symbol.title.isEmpty ? "(Untitled)" : symbol.title
        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: isActive ? .semibold : .regular)
        titleLabel.textColor = isActive ? ChromePalette.primaryText : ChromePalette.sidebarItemText
        lineLabel.stringValue = ":\(symbol.line.oneBased)"
        lineLabel.textColor = isActive ? ChromePalette.statusText : ChromePalette.dimText
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height

        let indent = CGFloat(min(max(headingLevel - 1, 0), 5)) * 10
        let badgeX = 14 + indent
        let badgeWidth: CGFloat = 22
        let badgeHeight: CGFloat = 16
        badgeView.frame = NSRect(
            x: badgeX,
            y: floor((height - badgeHeight) * 0.5),
            width: badgeWidth,
            height: badgeHeight
        )

        lineLabel.sizeToFit()
        let lineWidth = ceil(lineLabel.frame.width)
        let lineHeight = ceil(lineLabel.frame.height)
        let lineX = max(badgeView.frame.maxX + 8, width - 14 - lineWidth)
        lineLabel.frame = NSRect(
            x: lineX,
            y: floor((height - lineHeight) * 0.5),
            width: lineWidth,
            height: lineHeight
        )

        titleLabel.sizeToFit()
        let titleX = badgeView.frame.maxX + 8
        let titleHeight = ceil(titleLabel.frame.height)
        let titleWidth = max(0, lineX - titleX - 6)
        titleLabel.frame = NSRect(
            x: titleX,
            y: floor((height - titleHeight) * 0.5),
            width: titleWidth,
            height: titleHeight
        )
    }
}

@MainActor
private final class SymbolOutlineTableView: NSTableView {
    var onActivateSelectedRow: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            onActivateSelectedRow?()
            return
        }
        super.keyDown(with: event)
    }
}

@MainActor
public final class DocumentSymbolsView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("DocumentSymbolCell")

    public var onSelectSymbol: ((DocumentSymbol) -> Void)?
    public private(set) var symbols: [DocumentSymbol] = []
    public private(set) var activeSymbolIndex: Int?
    public let tableView: NSTableView

    private let topDividerView: NSView
    private let headerLabel: NSTextField
    private let emptyLabel: NSTextField
    private let scrollView: NSScrollView
    private let symbolsTableView: SymbolOutlineTableView

    public override init(frame frameRect: NSRect) {
        let divider = NSView(frame: .zero)
        divider.wantsLayer = true

        let header = NSTextField(labelWithString: "")
        header.attributedStringValue = Self.makeHeaderAttributedString()

        let empty = NSTextField(labelWithString: "No headings")
        empty.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        empty.textColor = ChromePalette.dimText

        let table = SymbolOutlineTableView(frame: .zero)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = 26
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.setAccessibilityIdentifier("galley.chrome.symbolOutlineTable")

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("SymbolColumn"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)

        let scroll = NSScrollView(frame: .zero)
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.documentView = table

        self.topDividerView = divider
        self.headerLabel = header
        self.emptyLabel = empty
        self.scrollView = scroll
        self.symbolsTableView = table
        self.tableView = table

        super.init(frame: frameRect)

        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("galley.chrome.symbolOutline")

        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(handleTableClick(_:))
        table.onActivateSelectedRow = { [weak self] in
            self?.activateRow(at: table.selectedRow)
        }

        addSubview(divider)
        addSubview(header)
        addSubview(scroll)
        addSubview(empty)

        applyAppearanceColors()
        updateEmptyState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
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
        let appearance = effectiveAppearance
        layer?.backgroundColor = ChromePalette.chromeSurface.resolvedCGColor(for: appearance)
        topDividerView.layer?.backgroundColor = ChromePalette.divider.resolvedCGColor(for: appearance)
        headerLabel.needsDisplay = true
        emptyLabel.needsDisplay = true
        symbolsTableView.enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
            if let cell = rowView.view(atColumn: 0) as? NSView {
                cell.needsDisplay = true
            }
        }
        symbolsTableView.needsDisplay = true
    }

    private static func makeHeaderAttributedString() -> NSAttributedString {
        NSAttributedString(
            string: "SYMBOL OUTLINE",
            attributes: [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: ChromePalette.mutedText,
                .kern: 0.9
            ]
        )
    }

    public func apply(symbols: [DocumentSymbol], activeIndex: Int?) {
        let clampedActive: Int?
        if let activeIndex, symbols.indices.contains(activeIndex) {
            clampedActive = activeIndex
        } else {
            clampedActive = nil
        }

        let symbolsChanged = self.symbols != symbols
        self.symbols = symbols

        if symbolsChanged {
            let previous = activeSymbolIndex
            self.activeSymbolIndex = clampedActive
            symbolsTableView.reloadData()
            applySelectionIndex(clampedActive)
            if clampedActive != previous {
                showRow(clampedActive)
            }
            updateEmptyState()
        } else {
            updateActiveSymbol(index: clampedActive)
        }
    }

    public func updateActiveSymbol(index: Int?) {
        let clamped: Int?
        if let index, symbols.indices.contains(index) {
            clamped = index
        } else {
            clamped = nil
        }
        guard clamped != activeSymbolIndex else {
            return
        }
        let previous = activeSymbolIndex
        activeSymbolIndex = clamped
        applySelectionIndex(clamped)
        showRow(clamped)
        refreshRow(previous)
        refreshRow(clamped)
    }

    @discardableResult
    public func activateSymbol(at index: Int) -> Bool {
        guard symbols.indices.contains(index) else {
            return false
        }
        updateActiveSymbol(index: index)
        onSelectSymbol?(symbols[index])
        return true
    }

    public override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height

        topDividerView.frame = NSRect(x: 0, y: 0, width: width, height: 1)

        headerLabel.sizeToFit()
        let headerHeight: CGFloat = 30
        let labelHeight = ceil(headerLabel.frame.height)
        headerLabel.frame = NSRect(
            x: 14,
            y: 1 + floor((headerHeight - labelHeight) * 0.5) + 1,
            width: max(0, width - 28),
            height: labelHeight
        )

        let bodyY = 1 + headerHeight
        scrollView.frame = NSRect(
            x: 0,
            y: bodyY,
            width: width,
            height: max(0, height - bodyY)
        )
        // Not to the full width. A permanent scroll bar takes a part of it.
        symbolsTableView.sizeLastColumnToFit()

        emptyLabel.sizeToFit()
        emptyLabel.frame = NSRect(
            x: 14,
            y: bodyY + 6,
            width: max(0, width - 28),
            height: ceil(emptyLabel.frame.height)
        )
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        symbols.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SymbolPillRowView()
    }

    public func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        guard symbols.indices.contains(row) else {
            return nil
        }
        let cell: SymbolRowCellView
        if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? SymbolRowCellView {
            cell = reused
        } else {
            cell = SymbolRowCellView(frame: .zero)
            cell.identifier = Self.cellIdentifier
        }
        cell.configure(symbol: symbols[row], isActive: row == activeSymbolIndex)
        return cell
    }

    @objc private func handleTableClick(_ sender: Any?) {
        let clickedRow = symbolsTableView.clickedRow
        let row = clickedRow >= 0 ? clickedRow : symbolsTableView.selectedRow
        activateRow(at: row)
    }

    private func activateRow(at row: Int) {
        guard symbols.indices.contains(row) else {
            return
        }
        updateActiveSymbol(index: row)
        onSelectSymbol?(symbols[row])
    }

    private func applySelectionIndex(_ index: Int?) {
        if let index, symbols.indices.contains(index) {
            symbolsTableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else {
            symbolsTableView.deselectAll(nil)
        }
    }

    /// Only for another row than before. Otherwise typing would undo the reader's own scrolling in the outline.
    private func showRow(_ index: Int?) {
        if let index {
            symbolsTableView.scrollRowToVisible(index)
        }
    }

    private func refreshRow(_ row: Int?) {
        guard let row, symbols.indices.contains(row) else {
            return
        }
        if let cell = symbolsTableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? SymbolRowCellView {
            cell.configure(symbol: symbols[row], isActive: row == activeSymbolIndex)
        }
    }

    private func updateEmptyState() {
        let isEmpty = symbols.isEmpty
        emptyLabel.isHidden = !isEmpty
        scrollView.isHidden = isEmpty
    }
}
