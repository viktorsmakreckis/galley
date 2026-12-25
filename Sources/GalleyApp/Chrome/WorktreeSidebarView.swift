import AppKit
import GalleyCore

private final class OutlineNodeItem: NSObject {
    let node: WorktreeNode
    let children: [OutlineNodeItem]

    init(node: WorktreeNode, children: [OutlineNodeItem]) {
        self.node = node
        self.children = children
        super.init()
    }
}

@MainActor
private final class SidebarPillRowView: NSTableRowView {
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

private enum SidebarFileGlyphKind {
    case none
    case markdownSquare
    case genericDiamond
}

@MainActor
private final class SidebarFileGlyphView: NSView {
    var glyphKind: SidebarFileGlyphKind = .none {
        didSet {
            needsDisplay = true
        }
    }
    var isActive: Bool = false {
        didSet {
            needsDisplay = true
        }
    }

    override var isFlipped: Bool {
        true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard glyphKind != .none, let context = NSGraphicsContext.current?.cgContext else {
            return
        }

        let color = isActive ? ChromePalette.accentBlue : ChromePalette.dimText
        let resolvedColor = color.resolvedCGColor(for: effectiveAppearance)
        let centerX = bounds.midX
        let centerY = bounds.midY

        context.saveGState()
        switch glyphKind {
        case .none:
            break
        case .markdownSquare:
            let size: CGFloat = 6.0
            let rect = CGRect(
                x: floor(centerX - size * 0.5),
                y: floor(centerY - size * 0.5),
                width: size,
                height: size
            )
            let path = CGPath(roundedRect: rect, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
            context.setFillColor(resolvedColor)
            context.addPath(path)
            context.fillPath()

        case .genericDiamond:
            let r: CGFloat = 3.2
            let path = CGMutablePath()
            path.move(to: CGPoint(x: centerX, y: centerY - r))
            path.addLine(to: CGPoint(x: centerX + r, y: centerY))
            path.addLine(to: CGPoint(x: centerX, y: centerY + r))
            path.addLine(to: CGPoint(x: centerX - r, y: centerY))
            path.closeSubpath()
            context.setStrokeColor(resolvedColor)
            context.setLineWidth(1.1)
            context.addPath(path)
            context.strokePath()
        }
        context.restoreGState()
    }
}

@MainActor
private final class SidebarItemCellView: NSTableCellView {
    private let glyphView = SidebarFileGlyphView(frame: .zero)
    private let nameLabel = NSTextField(labelWithString: "")
    private var isDirectoryItem = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1
        addSubview(glyphView)
        addSubview(nameLabel)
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
        glyphView.needsDisplay = true
        needsDisplay = true
    }

    func configure(node: WorktreeNode, isActive: Bool) {
        isDirectoryItem = node.kind != .file
        nameLabel.stringValue = node.name
        nameLabel.toolTip = nil
        nameLabel.setAccessibilityLabel(nil)

        if case .directorySymlink(let target) = node.kind {
            glyphView.isHidden = true
            glyphView.glyphKind = .none
            nameLabel.attributedStringValue = Self.linkTitle(name: node.name, target: target)
            nameLabel.toolTip = "Link to \(target)"
            nameLabel.setAccessibilityLabel("\(node.name), link to \(target)")
        } else if node.isDirectory {
            glyphView.isHidden = true
            glyphView.glyphKind = .none
            nameLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
            nameLabel.textColor = ChromePalette.primaryText
        } else {
            glyphView.isHidden = false
            let lower = node.name.lowercased()
            let isMarkdown = lower.hasSuffix(".md") || lower.hasSuffix(".markdown")
            glyphView.glyphKind = isMarkdown ? .markdownSquare : .genericDiamond
            glyphView.isActive = isActive
            nameLabel.font = NSFont.systemFont(ofSize: 12.5, weight: isActive ? .semibold : .regular)
            nameLabel.textColor = isActive ? ChromePalette.primaryText : ChromePalette.sidebarItemText
        }

        needsLayout = true
    }

    private static func linkTitle(name: String, target: String) -> NSAttributedString {
        let title = NSMutableAttributedString(
            string: name,
            attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
                .foregroundColor: ChromePalette.primaryText
            ]
        )
        title.append(
            NSAttributedString(
                string: "  → \(target)",
                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: ChromePalette.mutedText]
            )
        )
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        title.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: title.length))
        return title
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        nameLabel.sizeToFit()
        let labelHeight = ceil(nameLabel.frame.height)
        let labelY = floor((height - labelHeight) * 0.5)

        if isDirectoryItem {
            nameLabel.frame = NSRect(
                x: 2,
                y: labelY,
                width: max(0, bounds.width - 14),
                height: labelHeight
            )
        } else {
            let glyphSize: CGFloat = 12
            glyphView.frame = NSRect(
                x: 2,
                y: floor((height - glyphSize) * 0.5),
                width: glyphSize,
                height: glyphSize
            )
            let labelX = glyphView.frame.maxX + 6
            nameLabel.frame = NSRect(
                x: labelX,
                y: labelY,
                width: max(0, bounds.width - labelX - 12),
                height: labelHeight
            )
        }
    }
}

@MainActor
private final class WorktreeOutlineView: NSOutlineView {
    var onActivateSelectedRow: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            onActivateSelectedRow?()
            return
        }
        super.keyDown(with: event)
    }
}

/// Why the sidebar has no tree.
enum MissingTree: Equatable {
    case noFolder
    case reading
    case unreadable(String)
}

@MainActor
public final class WorktreeSidebarView: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("WorktreeSidebarCell")

    public var onSelectFile: ((String) -> Void)?
    public private(set) var snapshot: WorktreeSnapshot?
    public private(set) var activeRelativePath: String?
    var missingTree = MissingTree.noFolder {
        didSet {
            if missingTree != oldValue {
                updateEmptyState()
            }
        }
    }
    public let outlineView: NSOutlineView

    private let headerLabel: NSTextField
    private let emptyLabel: NSTextField
    private let scrollView: NSScrollView
    private let treeOutlineView: WorktreeOutlineView

    private var rootItems: [OutlineNodeItem] = []
    private var itemsByRelativePath: [String: OutlineNodeItem] = [:]
    private var expandedDirectoryPaths: Set<String> = []
    private var isApplyingSelectionProgrammatically = false

    public override init(frame frameRect: NSRect) {
        let header = NSTextField(labelWithString: "")
        header.attributedStringValue = Self.makeHeaderAttributedString()

        let empty = NSTextField(labelWithString: "No folder open")
        empty.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        empty.textColor = ChromePalette.dimText
        empty.lineBreakMode = .byTruncatingTail

        let outline = WorktreeOutlineView(frame: .zero)
        outline.headerView = nil
        outline.autoresizesOutlineColumn = false
        outline.style = .plain
        outline.backgroundColor = .clear
        outline.rowHeight = 24
        outline.indentationPerLevel = 14
        outline.intercellSpacing = NSSize(width: 0, height: 1)
        outline.selectionHighlightStyle = .regular
        outline.allowsMultipleSelection = false
        outline.allowsEmptySelection = true
        outline.floatsGroupRows = false
        outline.setAccessibilityIdentifier("galley.chrome.worktreeOutlineView")

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("WorktreeTreeColumn"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column

        let scroll = NSScrollView(frame: .zero)
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.documentView = outline

        self.headerLabel = header
        self.emptyLabel = empty
        self.scrollView = scroll
        self.treeOutlineView = outline
        self.outlineView = outline

        super.init(frame: frameRect)

        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("galley.chrome.worktreeSidebar")

        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(handleOutlineClick(_:))
        outline.onActivateSelectedRow = { [weak self] in
            self?.activateCurrentlySelectedRow()
        }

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
        layer?.backgroundColor = ChromePalette.chromeSurface.resolvedCGColor(for: effectiveAppearance)
        headerLabel.needsDisplay = true
        emptyLabel.needsDisplay = true
        treeOutlineView.enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
            if let cell = rowView.view(atColumn: 0) as? SidebarItemCellView {
                cell.needsDisplay = true
            }
        }
        treeOutlineView.needsDisplay = true
    }

    private static func makeHeaderAttributedString() -> NSAttributedString {
        NSAttributedString(
            string: "WORKSPACE",
            attributes: [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: ChromePalette.mutedText,
                .kern: 0.9
            ]
        )
    }

    public func apply(snapshot: WorktreeSnapshot?, activeRelativePath: String?) {
        let isNewWorkspace = self.snapshot?.rootPath != snapshot?.rootPath
        if isNewWorkspace {
            expandedDirectoryPaths.removeAll()
        }

        self.snapshot = snapshot
        self.activeRelativePath = activeRelativePath

        var lookup: [String: OutlineNodeItem] = [:]
        if let snapshot {
            var foldersWithFiles: Set<String> = []
            Self.collectFoldersWithFiles(in: snapshot.root, into: &foldersWithFiles)
            rootItems = snapshot.root.children.compactMap {
                buildItem(from: $0, foldersWithFiles: foldersWithFiles, into: &lookup)
            }
        } else {
            rootItems = []
        }
        itemsByRelativePath = lookup

        isApplyingSelectionProgrammatically = true
        treeOutlineView.reloadData()

        if isNewWorkspace, let snapshot, snapshot.root.children.count <= 8 {
            for child in rootItems where child.node.isDirectory {
                if child.children.count <= 8 {
                    expandedDirectoryPaths.insert(child.node.relativePath)
                }
            }
        }

        if let activeRelativePath {
            recordAncestorsExpanded(forRelativePath: activeRelativePath)
        }
        restoreExpandedDirectories()
        selectActiveFileRow()
        isApplyingSelectionProgrammatically = false

        updateEmptyState()
        needsLayout = true
    }

    public func setActiveFile(relativePath: String?) {
        let previousPath = activeRelativePath
        activeRelativePath = relativePath

        isApplyingSelectionProgrammatically = true
        if let relativePath {
            recordAncestorsExpanded(forRelativePath: relativePath)
            restoreExpandedDirectories()
        }
        selectActiveFileRow()
        isApplyingSelectionProgrammatically = false

        refreshRow(forRelativePath: previousPath)
        refreshRow(forRelativePath: relativePath)
    }

    @discardableResult
    public func activateItem(atRelativePath relativePath: String) -> Bool {
        guard let item = itemsByRelativePath[relativePath] else {
            return false
        }
        activate(item)
        return true
    }

    public func containsDisplayedRelativePath(_ relativePath: String) -> Bool {
        itemsByRelativePath[relativePath] != nil
    }

    public override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height

        headerLabel.sizeToFit()
        let headerHeight: CGFloat = 30
        let labelHeight = ceil(headerLabel.frame.height)
        headerLabel.frame = NSRect(
            x: 14,
            y: floor((headerHeight - labelHeight) * 0.5) + 2,
            width: max(0, width - 28),
            height: labelHeight
        )

        scrollView.frame = NSRect(
            x: 0,
            y: headerHeight,
            width: width,
            height: max(0, height - headerHeight)
        )
        if let column = treeOutlineView.tableColumns.first {
            column.width = max(40, width)
        }

        emptyLabel.sizeToFit()
        emptyLabel.frame = NSRect(
            x: 14,
            y: headerHeight + 8,
            width: max(0, width - 28),
            height: ceil(emptyLabel.frame.height)
        )
    }

    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let nodeItem = item as? OutlineNodeItem {
            return nodeItem.children.count
        }
        return rootItems.count
    }

    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let nodeItem = item as? OutlineNodeItem {
            return nodeItem.children[index]
        }
        return rootItems[index]
    }

    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let nodeItem = item as? OutlineNodeItem else {
            return false
        }
        return nodeItem.node.isDirectory
    }

    public func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        SidebarPillRowView()
    }

    public func outlineView(
        _ outlineView: NSOutlineView,
        viewFor tableColumn: NSTableColumn?,
        item: Any
    ) -> NSView? {
        guard let nodeItem = item as? OutlineNodeItem else {
            return nil
        }
        let cell: SidebarItemCellView
        if let reused = outlineView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? SidebarItemCellView {
            cell = reused
        } else {
            cell = SidebarItemCellView(frame: .zero)
            cell.identifier = Self.cellIdentifier
        }
        let isActive = nodeItem.node.kind == .file && nodeItem.node.relativePath == activeRelativePath
        cell.configure(node: nodeItem.node, isActive: isActive)
        return cell
    }

    /// A click opens the file, and only a file that is open gets the highlight.
    public func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        switch NSApplication.shared.currentEvent?.type {
        case .leftMouseDown, .leftMouseUp:
            return false
        default:
            return true
        }
    }

    public func outlineViewItemDidExpand(_ notification: Notification) {
        if let item = notification.userInfo?["NSObject"] as? OutlineNodeItem {
            expandedDirectoryPaths.insert(item.node.relativePath)
        }
    }

    public func outlineViewItemDidCollapse(_ notification: Notification) {
        if let item = notification.userInfo?["NSObject"] as? OutlineNodeItem {
            expandedDirectoryPaths.remove(item.node.relativePath)
        }
    }

    @objc private func handleOutlineClick(_ sender: Any?) {
        guard !isApplyingSelectionProgrammatically else {
            return
        }
        let clickedRow = treeOutlineView.clickedRow
        let row = clickedRow >= 0 ? clickedRow : treeOutlineView.selectedRow
        activateRow(at: row)
    }

    private func activateCurrentlySelectedRow() {
        activateRow(at: treeOutlineView.selectedRow)
    }

    private func activateRow(at row: Int) {
        guard row >= 0, let item = treeOutlineView.item(atRow: row) as? OutlineNodeItem else {
            return
        }
        activate(item)
        if case .directorySymlink = item.node.kind {
            return
        }
        // The file may not have opened, or only opens after an answer about unsaved edits.
        isApplyingSelectionProgrammatically = true
        selectActiveFileRow()
        isApplyingSelectionProgrammatically = false
    }

    private func activate(_ item: OutlineNodeItem) {
        switch item.node.kind {
        case .file:
            onSelectFile?(item.node.relativePath)
        case .directory:
            toggleExpansion(of: item)
        case .directorySymlink(let target):
            showFolder(target)
        }
    }

    /// Opens the folder a link stands for, and selects it.
    private func showFolder(_ relativePath: String) {
        guard let item = itemsByRelativePath[relativePath] else {
            return
        }
        recordAncestorsExpanded(forRelativePath: relativePath)
        expandedDirectoryPaths.insert(relativePath)
        restoreExpandedDirectories()
        let row = treeOutlineView.row(forItem: item)
        treeOutlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        treeOutlineView.scrollRowToVisible(row)
    }

    private func toggleExpansion(of item: OutlineNodeItem) {
        if treeOutlineView.isItemExpanded(item) {
            expandedDirectoryPaths.remove(item.node.relativePath)
            treeOutlineView.collapseItem(item)
        } else {
            expandedDirectoryPaths.insert(item.node.relativePath)
            treeOutlineView.expandItem(item)
        }
    }

    /// Without links. Returns whether `node` has a file that is shown.
    @discardableResult
    private static func collectFoldersWithFiles(in node: WorktreeNode, into folders: inout Set<String>) -> Bool {
        var hasFiles = false
        for child in node.children {
            let isShown = child.isDirectory
                ? collectFoldersWithFiles(in: child, into: &folders)
                : child.kind == .file && WorktreeSidebarFilter.isDisplayableFile(name: child.name)
            hasFiles = hasFiles || isShown
        }
        if hasFiles {
            folders.insert(node.relativePath)
        }
        return hasFiles
    }

    private func buildItem(
        from node: WorktreeNode,
        foldersWithFiles: Set<String>,
        into lookup: inout [String: OutlineNodeItem]
    ) -> OutlineNodeItem? {
        if case .directorySymlink(let target) = node.kind {
            // A click has to lead to a row.
            guard foldersWithFiles.contains(target) else {
                return nil
            }
            let item = OutlineNodeItem(node: node, children: [])
            lookup[node.relativePath] = item
            return item
        }
        if node.isDirectory {
            let childItems = node.children.compactMap {
                buildItem(from: $0, foldersWithFiles: foldersWithFiles, into: &lookup)
            }
            guard !childItems.isEmpty else {
                return nil
            }
            let item = OutlineNodeItem(node: node, children: childItems)
            lookup[node.relativePath] = item
            return item
        }
        guard WorktreeSidebarFilter.isDisplayableFile(name: node.name) else {
            return nil
        }
        let item = OutlineNodeItem(node: node, children: [])
        lookup[node.relativePath] = item
        return item
    }

    private func recordAncestorsExpanded(forRelativePath relativePath: String) {
        let components = relativePath.split(separator: "/")
        guard components.count > 1 else {
            return
        }
        var current = ""
        for index in 0..<(components.count - 1) {
            let segment = String(components[index])
            current = current.isEmpty ? segment : "\(current)/\(segment)"
            expandedDirectoryPaths.insert(current)
        }
    }

    private func restoreExpandedDirectories() {
        let orderedPaths = expandedDirectoryPaths.sorted { lhs, rhs in
            let lhsDepth = lhs.utf8.filter { $0 == 0x2F }.count
            let rhsDepth = rhs.utf8.filter { $0 == 0x2F }.count
            if lhsDepth != rhsDepth {
                return lhsDepth < rhsDepth
            }
            return lhs < rhs
        }
        for path in orderedPaths {
            if let item = itemsByRelativePath[path], item.node.isDirectory {
                treeOutlineView.expandItem(item)
            }
        }
    }

    private func selectActiveFileRow() {
        guard let activeRelativePath,
              let item = itemsByRelativePath[activeRelativePath]
        else {
            treeOutlineView.deselectAll(nil)
            return
        }
        let row = treeOutlineView.row(forItem: item)
        if row >= 0 {
            treeOutlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            treeOutlineView.deselectAll(nil)
        }
    }

    private func refreshRow(forRelativePath relativePath: String?) {
        guard let relativePath, let item = itemsByRelativePath[relativePath] else {
            return
        }
        let row = treeOutlineView.row(forItem: item)
        guard row >= 0 else {
            return
        }
        if let cell = treeOutlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarItemCellView {
            let isActive = item.node.kind == .file && item.node.relativePath == activeRelativePath
            cell.configure(node: item.node, isActive: isActive)
        }
    }

    private func updateEmptyState() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(showReading), object: nil)
        emptyLabel.toolTip = nil
        if snapshot == nil {
            switch missingTree {
            case .noFolder:
                emptyLabel.stringValue = "No folder open"
            case .reading:
                // Most folders are read before anyone could read this.
                emptyLabel.stringValue = ""
                perform(#selector(showReading), with: nil, afterDelay: 0.5)
            case .unreadable(let title):
                emptyLabel.stringValue = title
                emptyLabel.toolTip = title
            }
            emptyLabel.isHidden = false
            scrollView.isHidden = true
            needsLayout = true
        } else if rootItems.isEmpty {
            emptyLabel.stringValue = "Empty workspace"
            emptyLabel.isHidden = false
            scrollView.isHidden = true
        } else {
            emptyLabel.isHidden = true
            scrollView.isHidden = false
        }
    }

    @objc private func showReading() {
        emptyLabel.stringValue = "Reading the folder…"
        needsLayout = true
    }
}
