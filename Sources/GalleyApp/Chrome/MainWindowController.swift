import AppKit
import Dispatch
import Foundation
import GalleyCore
import QuartzCore

@MainActor
private final class GalleyChromeWindow: NSWindow {
    var onDelegateChanged: (((any NSWindowDelegate)?) -> Void)?

    override var delegate: (any NSWindowDelegate)? {
        didSet {
            onDelegateChanged?(delegate)
        }
    }
}

@MainActor
private final class ChromeSplitView: NSSplitView {
    override var dividerColor: NSColor {
        ChromePalette.divider
    }

    override var dividerThickness: CGFloat {
        1.0
    }
}

@MainActor
internal final class SidebarContainerView: NSView {
    let worktreeSidebarView: WorktreeSidebarView
    let documentSymbolsView: DocumentSymbolsView

    private var showsOutline = true

    override init(frame frameRect: NSRect) {
        self.worktreeSidebarView = WorktreeSidebarView(frame: .zero)
        self.documentSymbolsView = DocumentSymbolsView(frame: .zero)
        super.init(frame: frameRect)

        wantsLayer = true
        autoresizesSubviews = false

        addSubview(worktreeSidebarView)
        addSubview(documentSymbolsView)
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
        layer?.backgroundColor = ChromePalette.chromeSurface.resolvedCGColor(for: effectiveAppearance)
    }

    func setShowsOutline(_ visible: Bool) {
        guard showsOutline != visible || documentSymbolsView.isHidden == visible else {
            return
        }
        showsOutline = visible
        documentSymbolsView.isHidden = !visible
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard !isHidden else {
            return
        }
        let width = bounds.width
        let height = bounds.height

        if !showsOutline {
            worktreeSidebarView.frame = NSRect(x: 0, y: 0, width: width, height: height)
            return
        }

        let desiredOutlineHeight = min(max(150, floor(height * 0.36)), 280)
        let outlineHeight = min(desiredOutlineHeight, max(0, height - 120))
        let treeHeight = max(0, height - outlineHeight)

        worktreeSidebarView.frame = NSRect(x: 0, y: 0, width: width, height: treeHeight)
        documentSymbolsView.frame = NSRect(x: 0, y: treeHeight, width: width, height: outlineHeight)
    }
}

@MainActor
internal final class EditorStageView: NSView {
    static let monospaceColumnMaxWidth: CGFloat = 900

    private(set) var editorScrollView: NSScrollView
    private(set) var lineNumberGutterView: LineNumberGutterView
    weak var editorTextView: GalleyTextView?
    let missingView = MissingWorkspaceView(frame: .zero)

    private var currentMode: EditorChromeMode = .monospaceWriter
    private var floatingPopoverMinXInStage: CGFloat?

    init(
        frame frameRect: NSRect,
        editorController: GalleyEditorController,
        lineNumberGutterView: LineNumberGutterView
    ) {
        self.editorScrollView = editorController.scrollView
        self.lineNumberGutterView = lineNumberGutterView
        self.editorTextView = editorController.textView

        super.init(frame: frameRect)

        wantsLayer = true
        autoresizesSubviews = false

        editorScrollView.translatesAutoresizingMaskIntoConstraints = true
        editorScrollView.autoresizingMask = []

        addSubview(editorScrollView)
        addSubview(lineNumberGutterView)
        addSubview(missingView)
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
        layer?.backgroundColor = ChromePalette.canvasBackground.resolvedCGColor(for: effectiveAppearance)
    }

    func mount(
        editorController: GalleyEditorController,
        lineNumberGutterView gutterView: LineNumberGutterView,
        visibility: ChromeVisibility,
        mode: EditorChromeMode,
        floatingPopoverMinX: CGFloat? = nil
    ) {
        if editorScrollView !== editorController.scrollView
            || lineNumberGutterView !== gutterView
            || editorScrollView.superview !== self
            || lineNumberGutterView.superview !== self
        {
            editorScrollView.removeFromSuperview()
            editorScrollView.isHidden = false
            lineNumberGutterView.removeFromSuperview()

            editorScrollView = editorController.scrollView
            lineNumberGutterView = gutterView
            editorTextView = editorController.textView

            editorScrollView.translatesAutoresizingMaskIntoConstraints = true
            editorScrollView.autoresizingMask = []

            addSubview(editorScrollView, positioned: .below, relativeTo: missingView)
            addSubview(lineNumberGutterView, positioned: .below, relativeTo: missingView)
        } else {
            editorTextView = editorController.textView
        }

        applyVisibility(
            visibility,
            mode: mode,
            floatingPopoverMinX: floatingPopoverMinX
        )
    }

    func applyVisibility(
        _ visibility: ChromeVisibility,
        mode: EditorChromeMode,
        floatingPopoverMinX: CGFloat? = nil
    ) {
        currentMode = mode
        floatingPopoverMinXInStage = visibility.showsFloatingOutlinePopover ? floatingPopoverMinX : nil
        editorScrollView.isHidden = !missingView.isHidden
        lineNumberGutterView.isHidden = !visibility.showsLineNumberGutter || !missingView.isHidden
        layoutStageFrames()
    }

    func updateFloatingPopoverAvoidance(minXInStage: CGFloat?) {
        guard floatingPopoverMinXInStage != minXInStage else {
            return
        }
        floatingPopoverMinXInStage = minXInStage
        layoutStageFrames()
    }

    var isProseOverlappedByFloatingPopover: Bool {
        guard currentMode == .monospaceWriter, let popoverMinX = floatingPopoverMinXInStage else {
            return false
        }
        let proseRightEdge = editorScrollView.frame.maxX - GalleyEditorTheme.monospaceWriter.leftGutterWidth
        return popoverMinX < proseRightEdge + 8
    }

    func syncLineNumberGutterFrame() {
        guard !lineNumberGutterView.isHidden else {
            return
        }
        let clipFrameInStage = convert(editorScrollView.contentView.frame, from: editorScrollView)
        let targetFrame = NSRect(
            x: clipFrameInStage.minX,
            y: clipFrameInStage.minY,
            width: LineNumberGutterView.gutterWidth,
            height: max(0, clipFrameInStage.height)
        )
        if lineNumberGutterView.frame != targetFrame {
            lineNumberGutterView.frame = targetFrame
        }
        lineNumberGutterView.needsDisplay = true
    }

    override func layout() {
        super.layout()
        layoutStageFrames()
    }

    override func scrollWheel(with event: NSEvent) {
        editorScrollView.scrollWheel(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if missingView.isHidden, let textView = editorTextView, window?.firstResponder !== textView {
            window?.makeFirstResponder(textView)
        }
        super.mouseDown(with: event)
    }

    private func layoutStageFrames() {
        let width = bounds.width
        let height = bounds.height
        missingView.frame = bounds

        let scrollFrame: NSRect
        switch currentMode {
        case .technicalIDE:
            scrollFrame = NSRect(x: 0, y: 0, width: width, height: height)
        case .monospaceWriter:
            let columnWidth = min(width, Self.monospaceColumnMaxWidth)
            let centeredX = floor((width - columnWidth) * 0.5)
            let columnX: CGFloat
            if let popoverMinX = floatingPopoverMinXInStage {
                let rightInset = GalleyEditorTheme.monospaceWriter.leftGutterWidth
                let maxScrollXWithoutOverlap = popoverMinX - 16 - (columnWidth - rightInset)
                columnX = max(0, min(centeredX, floor(maxScrollXWithoutOverlap)))
            } else {
                columnX = centeredX
            }
            scrollFrame = NSRect(x: columnX, y: 0, width: columnWidth, height: height)
        }

        if editorScrollView.frame != scrollFrame {
            editorScrollView.frame = scrollFrame
        }

        syncLineNumberGutterFrame()
    }
}

@MainActor
internal final class ChromeRootView: NSView {
    let breadcrumbBar: PathBreadcrumbBar
    let splitView: NSSplitView
    let sidebarContainerView: SidebarContainerView
    let editorStageView: EditorStageView
    let statusStripView: StatusStripView
    let floatingOutlinePopoverView: FloatingOutlinePopoverView

    var onToggleModeShortcut: (() -> Void)?
    var onToggleOutlineShortcut: (() -> Void)?
    var onSelectWorkspaceIndexShortcut: ((Int) -> Bool)?
    var onPreviousWorkspaceShortcut: (() -> Bool)?
    var onNextWorkspaceShortcut: (() -> Bool)?
    var onCloseWorkspaceShortcut: (() -> Bool)?

    private var currentState: ChromeLayoutState

    init(
        frame frameRect: NSRect,
        editorController: GalleyEditorController,
        lineNumberGutterView: LineNumberGutterView,
        initialState: ChromeLayoutState
    ) {
        self.currentState = initialState
        self.breadcrumbBar = PathBreadcrumbBar(frame: .zero)
        let split = ChromeSplitView(frame: .zero)
        split.isVertical = true
        split.dividerStyle = .thin
        self.splitView = split

        let sidebar = SidebarContainerView(frame: .zero)
        let stage = EditorStageView(
            frame: .zero,
            editorController: editorController,
            lineNumberGutterView: lineNumberGutterView
        )
        split.addSubview(sidebar)
        split.addSubview(stage)

        self.sidebarContainerView = sidebar
        self.editorStageView = stage
        self.statusStripView = StatusStripView(frame: .zero)
        self.floatingOutlinePopoverView = FloatingOutlinePopoverView(frame: .zero)

        super.init(frame: frameRect)

        wantsLayer = true
        autoresizesSubviews = false

        addSubview(split)
        addSubview(breadcrumbBar)
        addSubview(statusStripView)
        addSubview(floatingOutlinePopoverView)

        applyAppearanceColors()
        applyLayout(state: initialState)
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
        layer?.backgroundColor = ChromePalette.canvasBackground.resolvedCGColor(for: effectiveAppearance)
        splitView.needsDisplay = true
    }

    var worktreeSidebarView: WorktreeSidebarView {
        sidebarContainerView.worktreeSidebarView
    }

    var documentSymbolsView: DocumentSymbolsView {
        sidebarContainerView.documentSymbolsView
    }

    var lineNumberGutterView: LineNumberGutterView {
        editorStageView.lineNumberGutterView
    }

    func applyLayout(state: ChromeLayoutState) {
        currentState = state
        let visibility = state.visibility

        sidebarContainerView.isHidden = !visibility.showsSidebar
        sidebarContainerView.setShowsOutline(visibility.showsSidebarOutline)
        statusStripView.isHidden = !visibility.showsStatusStrip
        floatingOutlinePopoverView.isHidden = !visibility.showsFloatingOutlinePopover

        layoutChromeFrames()
        let popoverMinX = floatingOutlinePopoverView.isHidden ? nil : floatingOutlinePopoverView.frame.minX
        editorStageView.applyVisibility(
            visibility,
            mode: state.mode,
            floatingPopoverMinX: popoverMinX
        )
    }

    func mountEditor(
        _ editorController: GalleyEditorController,
        lineNumberGutterView gutterView: LineNumberGutterView,
        state: ChromeLayoutState
    ) {
        currentState = state
        let visibility = state.visibility

        sidebarContainerView.isHidden = !visibility.showsSidebar
        sidebarContainerView.setShowsOutline(visibility.showsSidebarOutline)
        statusStripView.isHidden = !visibility.showsStatusStrip
        floatingOutlinePopoverView.isHidden = !visibility.showsFloatingOutlinePopover

        layoutChromeFrames()
        let popoverMinX = floatingOutlinePopoverView.isHidden ? nil : floatingOutlinePopoverView.frame.minX
        editorStageView.mount(
            editorController: editorController,
            lineNumberGutterView: gutterView,
            visibility: visibility,
            mode: state.mode,
            floatingPopoverMinX: popoverMinX
        )
    }

    var isFloatingPopoverOverlappingProse: Bool {
        !floatingOutlinePopoverView.isHidden && editorStageView.isProseOverlappedByFloatingPopover
    }

    func updateFloatingOutlineFrame() {
        guard !floatingOutlinePopoverView.isHidden else {
            editorStageView.updateFloatingPopoverAvoidance(minXInStage: nil)
            return
        }
        let width = FloatingOutlinePopoverView.resolvedWidth(forWindowWidth: bounds.width)
        let maxHeight = FloatingOutlinePopoverView.maxAllowedHeight(forViewportHeight: bounds.height)
        let height = floatingOutlinePopoverView.preferredHeight(maxHeight: maxHeight)
        let x = max(16, bounds.width - FloatingOutlinePopoverView.rightInset - width)
        let scrollView = editorStageView.editorScrollView
        let belowBars = convert(scrollView.contentView.frame, from: scrollView).minY
        let lowest = bounds.height - FloatingOutlinePopoverView.rightInset - height
        let targetFrame = NSRect(
            x: x,
            y: max(FloatingOutlinePopoverView.topInset, min(belowBars, lowest)),
            width: width,
            height: height
        )
        if floatingOutlinePopoverView.frame != targetFrame {
            floatingOutlinePopoverView.frame = targetFrame
        }
        editorStageView.updateFloatingPopoverAvoidance(minXInStage: targetFrame.minX)
    }

    func syncLineNumberGutter() {
        editorStageView.syncLineNumberGutterFrame()
    }

    override func layout() {
        super.layout()
        layoutChromeFrames()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, !event.isARepeat {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if modifiers == [.command],
               let chars = event.charactersIgnoringModifiers,
               chars.count == 1
            {
                let lower = chars.lowercased()
                if let scalar = lower.unicodeScalars.first,
                   scalar.value >= 0x31,
                   scalar.value <= 0x39
                {
                    let zeroBasedIndex = Int(scalar.value - 0x31)
                    if onSelectWorkspaceIndexShortcut?(zeroBasedIndex) == true {
                        return true
                    }
                }
                if lower == "w", onCloseWorkspaceShortcut?() == true {
                    return true
                }
            } else if modifiers == [.command, .shift],
                      let chars = event.charactersIgnoringModifiers
            {
                let lower = chars.lowercased()
                if lower == "m", let onToggleModeShortcut {
                    onToggleModeShortcut()
                    return true
                }
                if (chars == "\\" || chars == "|"), let onToggleOutlineShortcut {
                    onToggleOutlineShortcut()
                    return true
                }
                if (chars == "[" || chars == "{"), onPreviousWorkspaceShortcut?() == true {
                    return true
                }
                if (chars == "]" || chars == "}"), onNextWorkspaceShortcut?() == true {
                    return true
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    private func layoutChromeFrames() {
        let width = bounds.width
        let height = bounds.height
        let visibility = currentState.visibility

        let topHeight = visibility.showsBreadcrumbBar
            ? PathBreadcrumbBar.ideHeight
            : PathBreadcrumbBar.monoHeight
        let bottomHeight = visibility.showsStatusStrip ? StatusStripView.preferredHeight : 0

        breadcrumbBar.frame = NSRect(x: 0, y: 0, width: width, height: topHeight)
        statusStripView.frame = NSRect(
            x: 0,
            y: max(topHeight, height - bottomHeight),
            width: width,
            height: bottomHeight
        )

        let splitY = topHeight
        let splitHeight = max(0, height - topHeight - bottomHeight)
        let splitFrame = NSRect(x: 0, y: splitY, width: width, height: splitHeight)
        if splitView.frame != splitFrame {
            splitView.frame = splitFrame
        }

        if visibility.showsSidebar {
            let maxSidebar = min(
                ChromeLayoutState.maximumSidebarWidth,
                max(ChromeLayoutState.minimumSidebarWidth, width - 320)
            )
            let clampedSidebar = min(
                max(currentState.sidebarWidth, ChromeLayoutState.minimumSidebarWidth),
                maxSidebar
            )
            let dividerThickness = splitView.dividerThickness
            sidebarContainerView.frame = NSRect(x: 0, y: 0, width: clampedSidebar, height: splitHeight)
            editorStageView.frame = NSRect(
                x: clampedSidebar + dividerThickness,
                y: 0,
                width: max(0, width - clampedSidebar - dividerThickness),
                height: splitHeight
            )
        } else {
            editorStageView.frame = NSRect(x: 0, y: 0, width: width, height: splitHeight)
        }

        updateFloatingOutlineFrame()
    }
}

@MainActor
public final class MainWindowController: NSWindowController, NSSplitViewDelegate, NSUserInterfaceValidations {
    public static let defaultWindowRect = NSRect(x: 0, y: 0, width: 1280, height: 800)
    private static let synchronousMetadataByteThreshold = 64_000
    private static let metadataDebounceInterval: TimeInterval = 0.25

    public let workspaceCoordinator: WorkspaceCoordinator
    public let panelCoordinator: PanelCoordinator
    public let appearanceController: AppearanceController
    public private(set) var editorController: GalleyEditorController
    public private(set) var layoutState: ChromeLayoutState
    public private(set) var workspaceRootURL: URL?
    public private(set) var worktreeSnapshot: WorktreeSnapshot?
    public private(set) var activeFileURL: URL? {
        didSet { updateRealPathToShow() }
    }
    /// Asks the disk, so it isn't looked up for every key.
    private var realPathToShow: String?
    public private(set) var activeRelativePath: String?
    public private(set) var symbols: [DocumentSymbol] = []
    public private(set) var wordCount: Int = 0
    public private(set) var cursorCoordinates: CursorCoordinates = CursorCoordinates(line: 1, column: 1)
    public private(set) var activeSymbolIndex: Int?
    public private(set) var gitBranch: String?
    public private(set) var fallbackDocumentTitle: String = "Untitled"

    public var onError: ((Error) -> Void)?
    /// Returns `false` when no app takes the URL. It looks for one first, because
    /// `NSWorkspace.open` puts up its own alert for a scheme that no app handles.
    public var openExternalURL: (URL) -> Bool = { url in
        NSWorkspace.shared.urlForApplication(toOpen: url) != nil && NSWorkspace.shared.open(url)
    }
    /// `nil` when no app takes the URL.
    public var nameOfAppOpening: @MainActor (URL) -> String? = ExternalLinkPrompt.nameOfApp
    public var askAboutExternalLink: ExternalLinkPrompt.Ask = ExternalLinkPrompt.showSheet
    public var askAboutUnsavedChanges: UnsavedChangesPrompt = SavePrompts.showUnsavedChangesSheet
    public var askWhereToSave: SaveLocationPrompt = SavePrompts.showSavePanel
    public var askAboutLink: LinkPrompt = SavePrompts.showLinkSheet
    public var askAboutLargeFile: LargeFilePrompt = UnopenedFilePrompts.showLargeFileSheet
    public var showInFinder: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    var askToConvert: ConversionPrompt = SavePrompts.showConversionSheet

    public var workspaces: [WorkspaceSession] {
        workspaceCoordinator.workspaces
    }

    public var activeWorkspaceId: WorkspaceID? {
        workspaceCoordinator.activeWorkspaceId
    }

    public var activeWorkspace: WorkspaceSession? {
        workspaceCoordinator.activeWorkspace
    }

    /// Whether there is a text that commands can work on.
    var hasOpenDocument: Bool {
        activeWorkspace.map { !$0.isPendingRestore } ?? false
    }

    var missingView: MissingWorkspaceView {
        chromeRootView.editorStageView.missingView
    }

    public var warmCacheStats: WarmWorkspaceCacheStats {
        workspaceCoordinator.warmCache.stats
    }

    public var lastWorkspaceSwitchMetrics: WorkspaceSwitchMetrics? {
        workspaceCoordinator.lastSwitchMetrics
    }

    public var breadcrumbBar: PathBreadcrumbBar {
        chromeRootView.breadcrumbBar
    }

    public var worktreeSidebarView: WorktreeSidebarView {
        chromeRootView.worktreeSidebarView
    }

    public var documentSymbolsView: DocumentSymbolsView {
        chromeRootView.documentSymbolsView
    }

    public var floatingOutlinePopoverView: FloatingOutlinePopoverView {
        chromeRootView.floatingOutlinePopoverView
    }

    public var lineNumberGutterView: LineNumberGutterView {
        chromeRootView.lineNumberGutterView
    }

    public var statusStripView: StatusStripView {
        chromeRootView.statusStripView
    }

    public var isDocumentDirty: Bool {
        if activeFileURL != nil {
            return editorController.isDirty ?? false
        }
        return scratchDirty
    }

    public var hasDocumentConflict: Bool {
        editorController.bufferSyncState?.hasConflict ?? false
    }

    internal let chromeRootView: ChromeRootView
    var largeFilesInQuestion: Set<String> = []
    private(set) lazy var fileLifecycle = FileLifecycleCoordinator(controller: self)

    /// The empty editor on screen when nothing is open, and under the page about a missing Workspace.
    private var unusedPlaceholderStack: WarmWorkspaceStack?
    private var mountedWorkspaceId: WorkspaceID?
    private var isUpdatingSplitViewProgrammatically = false
    private var scratchDirty = false
    private var symbolsGeneration: UInt64 = 0
    private var appliedSidebarSymbolsGeneration: UInt64 = 0
    private var appliedPopoverSymbolsGeneration: UInt64 = 0
    private(set) var pendingMetadataWorkItem: DispatchWorkItem?
    nonisolated(unsafe) private var editorNotificationTokens: [NSObjectProtocol] = []
    nonisolated(unsafe) private var outsideClickMonitor: Any?

    public init(
        contentRect: NSRect = MainWindowController.defaultWindowRect,
        initialMode: EditorChromeMode = .monospaceWriter,
        documentIO: CoordinatedDocumentIO = CoordinatedDocumentIO(),
        autoWatchFiles: Bool = true,
        sessionStore: SessionStore = SessionStore(),
        recoveryStore: RecoveryStore? = nil,
        warmCapacity: Int = WarmWorkspaceCache.defaultWarmCapacity,
        appearanceController: AppearanceController = .shared
    ) {
        let window = GalleyChromeWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.backgroundColor = ChromePalette.canvasBackground
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 420)
        window.title = "Galley"

        let titlebarToolbar = NSToolbar(identifier: NSToolbar.Identifier("GalleyUnifiedTitlebar"))
        titlebarToolbar.allowsUserCustomization = false
        titlebarToolbar.autosavesConfiguration = false
        titlebarToolbar.displayMode = .iconOnly
        window.toolbar = titlebarToolbar
        window.toolbarStyle = .unifiedCompact

        let coordinator = WorkspaceCoordinator(
            warmCapacity: warmCapacity,
            sessionStore: sessionStore,
            recoveryStore: recoveryStore,
            documentIO: documentIO,
            autoWatchFiles: autoWatchFiles
        )
        let initialState = ChromeLayoutState(mode: initialMode)
        let (initialEditor, initialGutter, _) = coordinator.warmCache.shellPool.acquire(
            frame: NSRect(origin: .zero, size: contentRect.size),
            chromeMode: initialMode,
            documentIO: documentIO
        )
        let initialPlaceholder = WarmWorkspaceStack(
            editorController: initialEditor,
            lineNumberGutterView: initialGutter,
            undoController: WorkspaceUndoController()
        )
        let rootView = ChromeRootView(
            frame: NSRect(origin: .zero, size: contentRect.size),
            editorController: initialEditor,
            lineNumberGutterView: initialGutter,
            initialState: initialState
        )

        self.workspaceCoordinator = coordinator
        self.panelCoordinator = PanelCoordinator()
        self.appearanceController = appearanceController
        self.editorController = initialEditor
        self.unusedPlaceholderStack = initialPlaceholder
        self.layoutState = initialState
        self.chromeRootView = rootView

        super.init(window: window)

        self.panelCoordinator.windowController = self
        window.onDelegateChanged = { [weak self] newDelegate in
            guard let self else {
                return
            }
            if let inputCoordinator = newDelegate as? GalleyInputCoordinator {
                self.panelCoordinator.attachInputCoordinator(inputCoordinator)
            } else {
                self.panelCoordinator.detachInputCoordinator()
            }
        }

        window.contentView = rootView
        rootView.splitView.delegate = self

        wirePermanentChromeCallbacks()
        bindActiveEditor(initialEditor)
        refreshMetadataImmediately()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        for token in editorNotificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    public func stopWatching() {
        pendingMetadataWorkItem?.cancel()
        pendingMetadataWorkItem = nil
        workspaceCoordinator.stopAllWatchers()
    }

    public func shutdownWorkspaces() {
        panelCoordinator.closePanels()
        pendingMetadataWorkItem?.cancel()
        pendingMetadataWorkItem = nil
        unbindActiveEditor()
        recyclePlaceholder()
        workspaceCoordinator.shutdown()
        mountedWorkspaceId = nil
    }

    public func openStartupTarget(
        _ target: StartupTarget,
        overrideChromeMode: EditorChromeMode? = nil
    ) throws {
        let targetMode = overrideChromeMode ?? target.defaultChromeMode

        switch target {
        case .workspace(let directoryURL, let initialFileURL):
            try askingAboutLargeFile { [weak self] allowsLargeFile in
                _ = try self?.openWorkspace(
                    at: directoryURL,
                    initialFileURL: initialFileURL,
                    allowsLargeFile: allowsLargeFile,
                    chromeMode: targetMode
                )
            }

        case .standaloneFile(let fileURL):
            try askingAboutLargeFile { [weak self] allowsLargeFile in
                _ = try self?.openStandaloneFile(
                    at: fileURL,
                    allowsLargeFile: allowsLargeFile,
                    chromeMode: targetMode
                )
            }

        case .scratchDocument:
            openScratchDocument(
                text: "# Untitled\n\nStart typing Markdown (**bold**, *italic*, `code`, [link](https://example.com)) or press Cmd+O to open a file.\n",
                title: "Untitled",
                chromeMode: targetMode
            )
        }
    }

    @discardableResult
    public func openWorkspace(
        at directoryURL: URL,
        initialFileURL: URL? = nil,
        allowsLargeFile: Bool = false,
        chromeMode: EditorChromeMode? = .technicalIDE
    ) throws -> WorkspaceSession {
        syncActiveSessionChromeState()
        let previous = activeWorkspace
        let placeholder = takeReusablePlaceholderIfAvailable()
        do {
            let outcome = try workspaceCoordinator.openDirectoryWorkspace(
                at: directoryURL,
                initialFileURL: initialFileURL,
                allowsLargeFile: allowsLargeFile,
                chromeMode: chromeMode,
                stageFrame: currentStageFrame,
                reusableEmptyStack: placeholder
            ) { [weak self] session, stack in
                self?.mountWorkspace(session, stack: stack)
            }
            syncCursorAndStatusFromActiveSession()
            closeIfEmptyUntitled(previous)
            if outcome.wasExisting, let initialFileURL,
               outcome.session.activeFileURL.map(CanonicalFilePath.init(url:)) != CanonicalFilePath(url: initialFileURL)
            {
                try openFile(at: initialFileURL)
            }
            return outcome.session
        } catch {
            restorePlaceholderIfEmpty()
            throw error
        }
    }

    @discardableResult
    public func openStandaloneFile(
        at fileURL: URL,
        allowsLargeFile: Bool = false,
        chromeMode: EditorChromeMode? = .monospaceWriter
    ) throws -> WorkspaceSession {
        syncActiveSessionChromeState()
        let previous = activeWorkspace
        let placeholder = takeReusablePlaceholderIfAvailable()
        do {
            let outcome = try workspaceCoordinator.openStandaloneFileWorkspace(
                at: fileURL,
                allowsLargeFile: allowsLargeFile,
                chromeMode: chromeMode,
                stageFrame: currentStageFrame,
                reusableEmptyStack: placeholder
            ) { [weak self] session, stack in
                self?.mountWorkspace(session, stack: stack)
            }
            syncCursorAndStatusFromActiveSession()
            closeIfEmptyUntitled(previous)
            return outcome.session
        } catch {
            restorePlaceholderIfEmpty()
            throw error
        }
    }

    /// `onOpened` runs before this returns, unless the file is very large or the open document has unsaved edits. Then
    /// it runs after the user answers, and not at all when they cancel.
    public func openFile(at fileURL: URL, onOpened: @escaping () -> Void = {}) throws {
        if let rootURL = activeWorkspace?.workspaceRootURL,
           let relativePath = relativePath(for: fileURL, under: rootURL)
               ?? WorkspaceCoordinator.writtenPath(for: fileURL, under: rootURL)
        {
            try loadAfterAskingAboutUnsavedEdits(
                fileURL,
                relativePath: relativePath,
                visitTimestamp: Date().timeIntervalSinceReferenceDate,
                onOpened: onOpened
            )
            return
        }
        try askingAboutLargeFile { [weak self] allowsLargeFile in
            _ = try self?.openStandaloneFile(at: fileURL, allowsLargeFile: allowsLargeFile, chromeMode: nil)
            onOpened()
        }
    }

    public func openFile(atRelativePath relativePath: String) throws {
        try openFile(
            atRelativePath: relativePath,
            visitTimestamp: Date().timeIntervalSinceReferenceDate
        )
    }

    internal func openFile(
        atRelativePath relativePath: String,
        visitTimestamp: TimeInterval
    ) throws {
        guard let rootURL = activeWorkspace?.workspaceRootURL else {
            return
        }
        try loadAfterAskingAboutUnsavedEdits(
            rootURL.appendingPathComponent(relativePath).standardizedFileURL,
            relativePath: relativePath,
            visitTimestamp: visitTimestamp,
            onOpened: {}
        )
    }

    private func loadAfterAskingAboutUnsavedEdits(
        _ fileURL: URL,
        relativePath: String,
        visitTimestamp: TimeInterval,
        onOpened: @escaping () -> Void
    ) throws {
        guard let session = activeWorkspace else {
            return
        }
        let loadNow = { [weak self] (allowsLargeFile: Bool) in
            guard let self, session === self.activeWorkspace else {
                return
            }
            if let stack = session.warmStack {
                try self.workspaceCoordinator.openFile(
                    fileURL,
                    allowsLargeFile: allowsLargeFile,
                    in: session,
                    stack: stack
                )
                self.applyLoadedFileStateFromSession(session)
                self.focusEditor()
            } else {
                try self.workspaceCoordinator.openFile(
                    fileURL,
                    allowsLargeFile: allowsLargeFile,
                    inPlaceOfMissingFileIn: session,
                    stageFrame: self.currentStageFrame
                ) { self.mountWorkspace($0, stack: $1) }
                self.syncCursorAndStatusFromActiveSession()
            }
            self.panelCoordinator.recordFileVisit(
                relativePath: relativePath,
                workspaceId: session.id,
                at: visitTimestamp
            )
            onOpened()
        }

        if activeFileURL.map(CanonicalFilePath.init(url:)) == CanonicalFilePath(url: fileURL) {
            focusEditor()
            onOpened()
            return
        }
        try askingAboutLargeFile { [weak self] allowsLargeFile in
            guard let self, session === activeWorkspace else {
                return
            }
            // First, so that nobody is asked about unsaved edits for a file that doesn't open.
            try TextFileCheck.check(fileURL, allowsLargeFile: allowsLargeFile)
            var failure: (any Error)?
            var isWaiting = false
            fileLifecycle.settleUnsavedWork(in: session) { [weak self] in
                do {
                    // The file can have passed the limit since the check above.
                    try self?.askingAboutLargeFile { try loadNow(allowsLargeFile || $0) }
                } catch where isWaiting {
                    self?.onError?(error)
                } catch {
                    failure = error
                }
            }
            isWaiting = true
            if let failure {
                throw failure
            }
        }
    }

    private func follow(_ link: ResolvedLink) {
        do {
            switch link.target {
            case .documentAnchor(let slug):
                try jumpToAnchor(slug)
            case .relativeFile(let path, let anchor):
                try openLinkedFile(path: path, anchor: anchor)
            case .externalURL(let url) where url.isFileURL:
                try openLinkedFile(path: url.path(percentEncoded: false), anchor: url.fragment(percentEncoded: false))
            case .externalURL(let url):
                try openOutsideGalley(url, displayText: link.displayText)
            }
        } catch {
            onError?(error)
        }
    }

    private func openLinkedFile(path: String, anchor: String?) throws {
        let fileURL = try LinkedFile.locate(path: path, from: activeFileURL, workspaceRoot: workspaceRootURL)
        let jump = { [weak self] in
            guard let self, let anchor else {
                return
            }
            do {
                try self.jumpToAnchor(anchor)
            } catch {
                self.onError?(error)
            }
        }
        if let activeFileURL, CanonicalFilePath(url: activeFileURL) == CanonicalFilePath(url: fileURL) {
            jump()
        } else {
            try openFile(at: fileURL, onOpened: jump)
        }
    }

    private func jumpToAnchor(_ anchor: String) throws {
        if anchor.isEmpty {
            jump(to: 0)
            return
        }
        refreshMetadataImmediately()
        guard let symbol = LinkTargetResolver.symbol(forAnchor: anchor, in: symbols) else {
            throw LinkFollowError.missingHeading(
                anchor: anchor,
                fileName: activeFileURL?.lastPathComponent ?? fallbackDocumentTitle
            )
        }
        jumpToSymbol(symbol)
    }

    @discardableResult
    public func openScratchDocument(
        text: String,
        metadata: DocumentMetadata = DocumentMetadata(),
        title: String = "Untitled",
        chromeMode: EditorChromeMode? = nil
    ) -> WorkspaceSession {
        syncActiveSessionChromeState()
        let placeholder = takeReusablePlaceholderIfAvailable()
        let resolvedMode = chromeMode ?? layoutState.mode
        let outcome = workspaceCoordinator.openScratchWorkspace(
            text: text,
            metadata: metadata,
            title: title,
            chromeMode: resolvedMode,
            stageFrame: currentStageFrame,
            reusableEmptyStack: placeholder
        ) { [weak self] session, stack in
            self?.mountWorkspace(session, stack: stack)
        }
        syncCursorAndStatusFromActiveSession()
        return outcome.session
    }

    @discardableResult
    public func selectWorkspace(id: WorkspaceID) throws -> WorkspaceSwitchMetrics {
        panelCoordinator.dismissActivePanel(restoreFocus: false)
        syncActiveSessionChromeState()
        let metrics = try workspaceCoordinator.selectWorkspace(
            id: id,
            stageFrame: currentStageFrame
        ) { [weak self] session, stack in
            self?.mountWorkspace(session, stack: stack)
        }
        syncCursorAndStatusFromActiveSession()
        return metrics
    }

    @discardableResult
    public func selectWorkspace(atZeroBasedIndex index: Int) throws -> WorkspaceSwitchMetrics {
        panelCoordinator.dismissActivePanel(restoreFocus: false)
        syncActiveSessionChromeState()
        let metrics = try workspaceCoordinator.selectWorkspace(
            atZeroBasedIndex: index,
            stageFrame: currentStageFrame
        ) { [weak self] session, stack in
            self?.mountWorkspace(session, stack: stack)
        }
        syncCursorAndStatusFromActiveSession()
        return metrics
    }

    @discardableResult
    public func selectPreviousWorkspace() throws -> WorkspaceSwitchMetrics? {
        panelCoordinator.dismissActivePanel(restoreFocus: false)
        syncActiveSessionChromeState()
        let metrics = try workspaceCoordinator.selectPreviousWorkspace(
            stageFrame: currentStageFrame
        ) { [weak self] session, stack in
            self?.mountWorkspace(session, stack: stack)
        }
        if metrics != nil {
            syncCursorAndStatusFromActiveSession()
        }
        return metrics
    }

    @discardableResult
    public func selectNextWorkspace() throws -> WorkspaceSwitchMetrics? {
        panelCoordinator.dismissActivePanel(restoreFocus: false)
        syncActiveSessionChromeState()
        let metrics = try workspaceCoordinator.selectNextWorkspace(
            stageFrame: currentStageFrame
        ) { [weak self] session, stack in
            self?.mountWorkspace(session, stack: stack)
        }
        if metrics != nil {
            syncCursorAndStatusFromActiveSession()
        }
        return metrics
    }

    @discardableResult
    public func closeWorkspace(id: WorkspaceID) throws -> WorkspaceSession? {
        panelCoordinator.dismissActivePanel(restoreFocus: false)
        syncActiveSessionChromeState()
        if mountedWorkspaceId == id {
            unbindActiveEditor()
            mountedWorkspaceId = nil
        }
        let closed = try workspaceCoordinator.closeWorkspace(
            id: id,
            stageFrame: currentStageFrame,
            mountAndLayout: { [weak self] session, stack in
                self?.mountWorkspace(session, stack: stack)
            },
            onEmptyWorkspaces: { [weak self] in
                self?.mountEmptyPlaceholderState()
            }
        )
        panelCoordinator.removeWorkspaceState(for: id)
        if activeWorkspace != nil {
            syncCursorAndStatusFromActiveSession()
        }
        return closed
    }

    @discardableResult
    public func closeActiveWorkspace() throws -> WorkspaceSession? {
        guard let activeWorkspaceId else {
            return nil
        }
        return try closeWorkspace(id: activeWorkspaceId)
    }

    @discardableResult
    public func saveSession() throws -> SessionSnapshot {
        syncActiveSessionChromeState()
        return try workspaceCoordinator.saveSession()
    }

    @discardableResult
    public func restoreSession() throws -> SessionRestoreOutcome {
        panelCoordinator.dismissActivePanel(restoreFocus: false)
        syncActiveSessionChromeState()
        unbindActiveEditor()
        mountedWorkspaceId = nil
        recyclePlaceholder()

        let outcome = try workspaceCoordinator.restoreSession(
            stageFrame: currentStageFrame
        ) { [weak self] session, stack in
            self?.mountWorkspace(session, stack: stack)
        }
        if outcome.restoredWorkspaceIDs.isEmpty {
            mountEmptyPlaceholderState()
        } else {
            syncCursorAndStatusFromActiveSession()
        }
        return outcome
    }

    /// For a start after two crashes. Lists the Workspaces and opens none of them, since one can be the reason.
    /// `startAsUsual` is what the user gets when they want everything after all.
    func startSafely(startAsUsual: @escaping () -> Void) {
        workspaceCoordinator.listSession()
        let note = openScratchDocument(text: "", chromeMode: .monospaceWriter)
        editorController.showRecoveryNotice(.safeStart)
        editorController.onOpenThemAgain = { [weak self, weak note] in
            guard let self else {
                return
            }
            note?.warmStack?.editorController.showRecoveryNotice(nil)
            workspaceCoordinator.recovery?.startAgain()
            startAsUsual()
            closeIfEmptyUntitled(note)
        }
    }

    func openWhatWasOpen() throws {
        syncActiveSessionChromeState()
        try workspaceCoordinator.openWhatWasOpen(stageFrame: currentStageFrame) { [weak self] session, stack in
            self?.mountWorkspace(session, stack: stack)
        }
        syncCursorAndStatusFromActiveSession()
    }

    public struct ModeTogglePhaseTimings: Sendable {
        public var applyLayoutMs: Double = 0
        public var editorSetModeMs: Double = 0
        public var restoreScrollMs: Double = 0
        public var syncModelsMs: Double = 0
        public var commitMs: Double = 0
    }

    internal var lastModeToggleTimings = ModeTogglePhaseTimings()

    public func setChromeMode(_ newMode: EditorChromeMode) {
        guard layoutState.mode != newMode || editorController.documentState.chromeMode != newMode else {
            return
        }

        let savedFirstResponder = window?.firstResponder

        var t1 = ContinuousClock.now
        var t2 = t1
        let t0 = t1
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        layoutState.mode = newMode
        activeWorkspace?.chromeMode = newMode
        editorController.keepingTextInPlace {
            isUpdatingSplitViewProgrammatically = true
            chromeRootView.applyLayout(state: layoutState)
            isUpdatingSplitViewProgrammatically = false
            t1 = .now
            editorController.setChromeMode(newMode)
            t2 = .now
        }
        let t3 = ContinuousClock.now

        syncSidebarIfVisible()
        syncChromeModels(refreshDirtyWindow: true)
        syncVisibleOutlineViewsIfNeeded()
        syncOutsideClickMonitorForPopover()
        chromeRootView.syncLineNumberGutter()

        if let window {
            if savedFirstResponder === editorController.textView {
                if window.firstResponder !== editorController.textView {
                    window.makeFirstResponder(editorController.textView)
                }
            } else if let responderView = savedFirstResponder as? NSView,
                      responderView.isHiddenOrHasHiddenAncestor
            {
                window.makeFirstResponder(editorController.textView)
            }
        }
        let t4 = ContinuousClock.now

        CATransaction.commit()
        let t5 = ContinuousClock.now

        func ms(_ d: Duration) -> Double {
            Double(d.components.seconds) * 1_000.0 + Double(d.components.attoseconds) / 1e15
        }
        lastModeToggleTimings = ModeTogglePhaseTimings(
            applyLayoutMs: ms(t0.duration(to: t1)),
            editorSetModeMs: ms(t1.duration(to: t2)),
            restoreScrollMs: ms(t2.duration(to: t3)),
            syncModelsMs: ms(t3.duration(to: t4)),
            commitMs: ms(t4.duration(to: t5))
        )
    }

    public func setOutlineVisible(_ visible: Bool) {
        guard layoutState.isOutlineVisibleForCurrentMode != visible else {
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutState.setOutlineVisible(visible)
        activeWorkspace?.isSidebarOutlineVisible = layoutState.isSidebarOutlineVisible
        activeWorkspace?.isFloatingOutlineVisible = layoutState.isFloatingOutlineVisible
        isUpdatingSplitViewProgrammatically = true
        chromeRootView.applyLayout(state: layoutState)
        isUpdatingSplitViewProgrammatically = false
        syncVisibleOutlineViewsIfNeeded()
        syncOutsideClickMonitorForPopover()
        CATransaction.commit()
    }

    @objc public func openQuickSwitcher(_ sender: Any?) {
        panelCoordinator.presentQuickSwitcher()
    }

    @objc public func openCommandPalette(_ sender: Any?) {
        panelCoordinator.presentCommandPalette()
    }

    @objc public func toggleViewMode(_ sender: Any?) {
        setChromeMode(layoutState.mode.toggled)
    }

    @objc public func toggleOutline(_ sender: Any?) {
        let nextVisible = !layoutState.isOutlineVisibleForCurrentMode
        setOutlineVisible(nextVisible)
    }

    @objc public func setAppearanceSystem(_ sender: Any?) {
        if let inputCoordinator = panelCoordinator.inputCoordinator {
            inputCoordinator.setAppearanceSystem(sender)
            return
        }
        appearanceController.setPreference(.system)
    }

    @objc public func setAppearanceLight(_ sender: Any?) {
        if let inputCoordinator = panelCoordinator.inputCoordinator {
            inputCoordinator.setAppearanceLight(sender)
            return
        }
        appearanceController.setPreference(.light)
    }

    @objc public func setAppearanceDark(_ sender: Any?) {
        if let inputCoordinator = panelCoordinator.inputCoordinator {
            inputCoordinator.setAppearanceDark(sender)
            return
        }
        appearanceController.setPreference(.dark)
    }

    @objc public func newFile(_ sender: Any?) {
        guard !fileLifecycle.isAsking else {
            fileLifecycle.signalIgnoredCommand()
            return
        }
        panelCoordinator.dismissActivePanel(restoreFocus: false)
        let previous = activeWorkspace
        let session = openScratchDocument(text: "", chromeMode: .monospaceWriter)
        session.untitledOriginFolder = previous?.workspaceRootURL ?? previous?.untitledOriginFolder
        closeIfEmptyUntitled(previous)
    }

    @objc public func saveDocument(_ sender: Any?) {
        if let activeWorkspace {
            fileLifecycle.save(activeWorkspace)
        }
    }

    @objc public func saveDocumentAs(_ sender: Any?) {
        if let activeWorkspace {
            fileLifecycle.saveAs(activeWorkspace)
        }
    }

    func documentWasSaved(_ session: WorkspaceSession, to fileURL: URL, mayChangeWorkspace: Bool) {
        guard workspaceCoordinator.workspace(for: session.id) === session else {
            return
        }
        syncActiveSessionChromeState()
        let wasActive = session === activeWorkspace
        let owner = workspaceCoordinator.rebind(session, to: fileURL, mayChangeWorkspace: mayChangeWorkspace)
        panelCoordinator.invalidateSearchIndex(for: owner.id)
        if owner !== session, workspaceCoordinator.workspace(for: session.id) == nil {
            panelCoordinator.removeWorkspaceState(for: session.id)
        }
        if wasActive, let stack = owner.warmStack {
            mountWorkspace(owner, stack: stack)
        }
    }

    /// Discards unsaved edits and never opens a sheet.
    public func answerPromptsWithoutAsking() {
        askAboutUnsavedChanges = { _, _, answer in answer(.discard) }
        askWhereToSave = { _, _, answer in answer(nil) }
        askAboutLink = { _, _, answer in answer(false) }
        askAboutLargeFile = { _, _, answer in answer(true) }
        askToConvert = { _, _, answer in answer(false) }
    }

    public func prepareToQuit(reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply {
        fileLifecycle.prepareToQuit(reply: reply)
    }

    @objc public func selectWorkspace1(_ sender: Any?) {
        selectWorkspaceAtIndexAction(0)
    }

    @objc public func selectWorkspace2(_ sender: Any?) {
        selectWorkspaceAtIndexAction(1)
    }

    @objc public func selectWorkspace3(_ sender: Any?) {
        selectWorkspaceAtIndexAction(2)
    }

    @objc public func selectWorkspace4(_ sender: Any?) {
        selectWorkspaceAtIndexAction(3)
    }

    @objc public func selectWorkspace5(_ sender: Any?) {
        selectWorkspaceAtIndexAction(4)
    }

    @objc public func selectWorkspace6(_ sender: Any?) {
        selectWorkspaceAtIndexAction(5)
    }

    @objc public func selectWorkspace7(_ sender: Any?) {
        selectWorkspaceAtIndexAction(6)
    }

    @objc public func selectWorkspace8(_ sender: Any?) {
        selectWorkspaceAtIndexAction(7)
    }

    @objc public func selectWorkspace9(_ sender: Any?) {
        selectWorkspaceAtIndexAction(8)
    }

    @objc public func previousWorkspace(_ sender: Any?) {
        do {
            _ = try selectPreviousWorkspace()
        } catch {
            onError?(error)
        }
    }

    @objc public func nextWorkspace(_ sender: Any?) {
        do {
            _ = try selectNextWorkspace()
        } catch {
            onError?(error)
        }
    }

    @objc public func closeWorkspace(_ sender: Any?) {
        guard let session = activeWorkspace else {
            return
        }
        fileLifecycle.settleUnsavedWork(in: session) { [weak self] in
            do {
                _ = try self?.closeWorkspace(id: session.id)
            } catch {
                self?.onError?(error)
            }
        }
    }

    public func jumpToSymbol(_ symbol: DocumentSymbol) {
        jump(to: symbol.contentUTF16Range.lowerBound.rawValue)
    }

    private func jump(to character: Int) {
        let caret = NSRange(location: character, length: 0)
        editorController.setSelection(caret)
        editorController.jump(to: caret, placing: .top)
        updateCursorAndActiveSymbol()
        lineNumberGutterView.needsDisplay = true
        focusEditor()
    }

    public func refreshMetadataImmediately() {
        pendingMetadataWorkItem?.cancel()
        pendingMetadataWorkItem = nil

        let engine = editorController.documentState.engine
        wordCount = WordCounter.countWords(in: engine.buffer)
        symbols = DocumentSymbolExtractor.extract(from: engine)
        symbolsGeneration &+= 1
        activeWorkspace?.wordCount = wordCount
        activeWorkspace?.symbols = symbols
        updateCursorAndActiveSymbol(forceOutlineReload: true)
        syncChromeModels(refreshDirtyWindow: true)
        lineNumberGutterView.needsDisplay = true
    }

    public func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if let inputCoordinator = panelCoordinator.inputCoordinator {
            return inputCoordinator.validateUserInterfaceItem(item)
        }
        guard let action = item.action else {
            return false
        }
        if action == #selector(openQuickSwitcher(_:)) {
            return !workspaces.isEmpty && !panelCoordinator.isPaletteActive
        }
        if action == #selector(openCommandPalette(_:)) {
            return !panelCoordinator.isPaletteActive
        }
        if action == #selector(toggleViewMode(_:)) {
            return true
        }
        if action == #selector(toggleOutline(_:)) {
            return true
        }
        if action == #selector(setAppearanceSystem(_:)) {
            (item as? NSMenuItem)?.state = (appearanceController.preference == .system) ? .on : .off
            return !panelCoordinator.isPaletteActive
        }
        if action == #selector(setAppearanceLight(_:)) {
            (item as? NSMenuItem)?.state = (appearanceController.preference == .light) ? .on : .off
            return !panelCoordinator.isPaletteActive
        }
        if action == #selector(setAppearanceDark(_:)) {
            (item as? NSMenuItem)?.state = (appearanceController.preference == .dark) ? .on : .off
            return !panelCoordinator.isPaletteActive
        }
        if action == #selector(newFile(_:)) {
            return !panelCoordinator.isPaletteActive
        }
        if action == #selector(saveDocument(_:)) || action == #selector(saveDocumentAs(_:)) {
            return !editorController.textView.hasMarkedText() && hasOpenDocument
        }
        if action == #selector(previousWorkspace(_:)) || action == #selector(nextWorkspace(_:)) {
            return workspaces.count >= 2
        }
        if action == #selector(closeWorkspace(_:)) {
            return !workspaces.isEmpty
        }
        if let requiredCount = Self.requiredWorkspaceCount(forSelectAction: action) {
            return workspaces.count >= requiredCount
        }
        return false
    }

    public func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        subview === chromeRootView.sidebarContainerView
    }

    public func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool {
        !layoutState.visibility.showsSidebar
    }

    public func splitView(
        _ splitView: NSSplitView,
        constrainMinCoordinate proposedMinimumPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        ChromeLayoutState.minimumSidebarWidth
    }

    public func splitView(
        _ splitView: NSSplitView,
        constrainMaxCoordinate proposedMaximumPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        min(
            ChromeLayoutState.maximumSidebarWidth,
            max(ChromeLayoutState.minimumSidebarWidth, splitView.bounds.width - 320)
        )
    }

    public func splitView(
        _ splitView: NSSplitView,
        resizeSubviewsWithOldSize oldSize: NSSize
    ) {
        let width = splitView.bounds.width
        let height = splitView.bounds.height
        if layoutState.visibility.showsSidebar {
            let maxSidebar = min(
                ChromeLayoutState.maximumSidebarWidth,
                max(ChromeLayoutState.minimumSidebarWidth, width - 320)
            )
            let sidebarWidth = min(
                max(layoutState.sidebarWidth, ChromeLayoutState.minimumSidebarWidth),
                maxSidebar
            )
            let dividerThickness = splitView.dividerThickness
            chromeRootView.sidebarContainerView.frame = NSRect(
                x: 0,
                y: 0,
                width: sidebarWidth,
                height: height
            )
            chromeRootView.editorStageView.frame = NSRect(
                x: sidebarWidth + dividerThickness,
                y: 0,
                width: max(0, width - sidebarWidth - dividerThickness),
                height: height
            )
        } else {
            chromeRootView.editorStageView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        }
    }

    public func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !isUpdatingSplitViewProgrammatically,
              layoutState.visibility.showsSidebar,
              !chromeRootView.sidebarContainerView.isHidden
        else {
            return
        }
        let width = chromeRootView.sidebarContainerView.frame.width
        if width >= ChromeLayoutState.minimumSidebarWidth {
            layoutState.sidebarWidth = min(width, ChromeLayoutState.maximumSidebarWidth)
        }
    }

    private var currentStageFrame: NSRect {
        let stageBounds = chromeRootView.editorStageView.bounds
        if stageBounds.width >= 320, stageBounds.height >= 240 {
            return NSRect(origin: .zero, size: stageBounds.size)
        }
        let rootBounds = chromeRootView.bounds
        return NSRect(
            origin: .zero,
            size: NSSize(width: max(rootBounds.width, 640), height: max(rootBounds.height, 420))
        )
    }

    private func takeReusablePlaceholderIfAvailable() -> WarmWorkspaceStack? {
        guard workspaces.isEmpty, let placeholder = unusedPlaceholderStack else {
            return nil
        }
        unusedPlaceholderStack = nil
        unbindActiveEditor()
        return placeholder
    }

    private func adoptPlaceholderAsUntitledDocument() {
        guard workspaces.isEmpty, let placeholder = unusedPlaceholderStack else {
            return
        }
        unusedPlaceholderStack = nil
        mountedWorkspaceId = workspaceCoordinator.adoptAsScratchWorkspace(placeholder, chromeMode: layoutState.mode).id
        syncActiveSessionChromeState()
        routeSaveRequests(of: editorController)
    }

    private func closeIfEmptyUntitled(_ session: WorkspaceSession?) {
        guard let session, session !== activeWorkspace, session.kind == .scratch,
              session.holdsNoText, !session.isBeingSaved,
              session.warmStack?.editorController.recoveryNotice != .safeStart
        else {
            return
        }
        _ = try? closeWorkspace(id: session.id)
    }

    private func restorePlaceholderIfEmpty() {
        guard workspaces.isEmpty, unusedPlaceholderStack == nil else {
            return
        }
        mountEmptyPlaceholderState()
    }

    private func acquirePlaceholder(mode: EditorChromeMode) -> WarmWorkspaceStack {
        let (editor, gutter, _) = workspaceCoordinator.warmCache.shellPool.acquire(
            frame: currentStageFrame,
            chromeMode: mode,
            documentIO: workspaceCoordinator.documentIO
        )
        let placeholder = WarmWorkspaceStack(
            editorController: editor,
            lineNumberGutterView: gutter,
            undoController: WorkspaceUndoController()
        )
        unusedPlaceholderStack = placeholder
        return placeholder
    }

    private func recyclePlaceholder() {
        guard let placeholder = unusedPlaceholderStack else {
            return
        }
        unusedPlaceholderStack = nil
        placeholder.editorController.textView.isEditable = true
        workspaceCoordinator.warmCache.shellPool.recycle(
            editorController: placeholder.editorController,
            lineNumberGutterView: placeholder.lineNumberGutterView,
            undoController: placeholder.undoController
        )
    }

    private func mountEmptyPlaceholderState() {
        unbindActiveEditor()
        mountedWorkspaceId = nil
        recyclePlaceholder()
        let placeholder = acquirePlaceholder(mode: .monospaceWriter)
        let editor = placeholder.editorController

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        layoutState.mode = .monospaceWriter
        layoutState.isFloatingOutlineVisible = false
        workspaceRootURL = nil
        worktreeSnapshot = nil
        activeFileURL = nil
        activeRelativePath = nil
        gitBranch = nil
        fallbackDocumentTitle = "Untitled"
        symbols = []
        wordCount = 0
        cursorCoordinates = CursorCoordinates(line: 1, column: 1)
        activeSymbolIndex = nil
        scratchDirty = false
        symbolsGeneration &+= 1

        isUpdatingSplitViewProgrammatically = true
        missingView.show(nil)
        chromeRootView.mountEditor(editor, lineNumberGutterView: placeholder.lineNumberGutterView, state: layoutState)
        isUpdatingSplitViewProgrammatically = false

        bindActiveEditor(editor)
        worktreeSidebarView.apply(snapshot: nil, activeRelativePath: nil)
        syncChromeModels(refreshDirtyWindow: true)
        syncVisibleOutlineViewsIfNeeded(force: true)
        syncOutsideClickMonitorForPopover()
        chromeRootView.syncLineNumberGutter()
        focusEditor()

        CATransaction.commit()
    }

    private func syncActiveSessionChromeState() {
        guard let mountedId = mountedWorkspaceId,
              let current = workspaceCoordinator.workspace(for: mountedId),
              !current.isPendingRestore
        else {
            return
        }
        current.chromeMode = layoutState.mode
        current.isSidebarOutlineVisible = layoutState.isSidebarOutlineVisible
        current.isFloatingOutlineVisible = layoutState.isFloatingOutlineVisible
        current.symbols = symbols
        current.wordCount = wordCount
        current.cursorCoordinates = cursorCoordinates
        current.activeSymbolIndex = activeSymbolIndex
        current.scratchDirty = scratchDirty
    }

    /// Without a stack, the page about what is missing takes the place of the text.
    private func mountWorkspace(_ session: WorkspaceSession, stack: WarmWorkspaceStack?) {
        if mountedWorkspaceId != session.id {
            syncActiveSessionChromeState()
        }
        let missing = stack == nil ? session.missing : nil
        let wasOnPage = mountedWorkspaceId == session.id && missing != nil && !missingView.isHidden

        unbindActiveEditor()
        mountedWorkspaceId = session.id

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        layoutState.mode = session.chromeMode
        layoutState.isSidebarOutlineVisible = session.isSidebarOutlineVisible
        layoutState.isFloatingOutlineVisible = session.isFloatingOutlineVisible && missing == nil

        workspaceRootURL = session.workspaceRootURL
        worktreeSnapshot = session.worktreeSnapshot
        activeFileURL = missing == nil ? session.activeFileURL : nil
        activeRelativePath = missing == nil ? session.activeRelativePath : nil
        gitBranch = session.gitBranch
        fallbackDocumentTitle = missing?.item.name ?? session.fallbackDocumentTitle
        if case .workspace = missing {
            // There is no tree to show.
            layoutState.mode = .monospaceWriter
            workspaceRootURL = nil
        }
        symbols = session.symbols
        wordCount = session.wordCount
        cursorCoordinates = session.cursorCoordinates
        activeSymbolIndex = session.activeSymbolIndex
        scratchDirty = session.scratchDirty
        symbolsGeneration &+= 1
        forgetMarkedRows()

        let shown = stack ?? unusedPlaceholderStack ?? acquirePlaceholder(mode: layoutState.mode)
        shown.editorController.textView.isEditable = missing == nil
        isUpdatingSplitViewProgrammatically = true
        missingView.show(missing)
        chromeRootView.mountEditor(
            shown.editorController,
            lineNumberGutterView: shown.lineNumberGutterView,
            state: layoutState
        )
        isUpdatingSplitViewProgrammatically = false

        bindActiveEditor(shown.editorController)
        if stack != nil {
            recyclePlaceholder()
        }
        syncSidebarIfVisible()
        syncChromeModels(refreshDirtyWindow: true)
        syncVisibleOutlineViewsIfNeeded()
        syncOutsideClickMonitorForPopover()
        chromeRootView.syncLineNumberGutter()
        // The user can be on one of its buttons.
        if !wasOnPage {
            focusEditor()
        }

        CATransaction.commit()
    }

    /// The button on the page. Selecting the Workspace again does the same, but opens no very large file.
    private func lookForMissingWorkspace() {
        guard let session = activeWorkspace, let missing = session.missing else {
            return
        }
        missingView.startWaiting()
        workspaceCoordinator.tryAgain(session, allowsLargeFile: missing.item.isTooLarge)
    }

    private func missingWorkspaceWasRead(_ session: WorkspaceSession, _ contents: WorkspaceContents) {
        workspaceCoordinator.show(contents, in: session, stageFrame: currentStageFrame) { [weak self] session, stack in
            self?.mountWorkspace(session, stack: stack)
        }
        panelCoordinator.invalidateSearchIndex(for: session.id)
        syncCursorAndStatusFromActiveSession()
        if let missing = session.missing {
            missingView.announce("\(missing.item.title). \(missing.item.explanation)")
        }
    }

    /// The folder was locked, or it went away before its tree was read.
    private func treeWasUnreadable(_ error: WorktreeError, in session: WorkspaceSession) {
        defer { readEndedWithoutTree(in: session) }
        let item = UnavailableItem(error)
        if let item, session.worktreeSnapshot == nil, workspaceCoordinator.canBecomeMissing(session) {
            let isActive = session === activeWorkspace
            if isActive {
                unbindActiveEditor()
                mountedWorkspaceId = nil
            }
            workspaceCoordinator.becomeMissing(session, item)
            if isActive {
                mountWorkspace(session, stack: nil)
            }
            return
        }
        // The bar about the open file says that a folder is gone.
        if case .rootNotFound = error {
            return
        }
        onError?(item ?? error)
    }

    private func readEndedWithoutTree(in session: WorkspaceSession) {
        if session === activeWorkspace {
            syncSidebarIfVisible()
            panelCoordinator.folderReadEnded()
        }
    }

    /// Unlike after Save As, the user didn't ask for this, so the focus stays where it is.
    private func fileWasMoved(in session: WorkspaceSession) {
        panelCoordinator.invalidateSearchIndex(for: session.id)
        guard session === activeWorkspace else {
            return
        }
        activeFileURL = session.activeFileURL
        activeRelativePath = session.activeRelativePath
        fallbackDocumentTitle = session.fallbackDocumentTitle
        worktreeSnapshot = session.worktreeSnapshot
        syncSidebarIfVisible()
        syncChromeModels(refreshDirtyWindow: true)
    }

    /// The button on the bar about a deleted file. A folder stays open without its file.
    private func closeDeletedFile() {
        guard let session = activeWorkspace, session.workspaceRootURL != nil else {
            closeWorkspace(nil)
            return
        }
        fileLifecycle.settleUnsavedWork(in: session) { [weak self] in
            guard let self, session === activeWorkspace, let stack = session.warmStack else {
                return
            }
            workspaceCoordinator.showNoFile(in: session, stack: stack)
            applyLoadedFileStateFromSession(session)
            focusEditor()
        }
    }

    private func applyLoadedFileStateFromSession(_ session: WorkspaceSession) {
        activeFileURL = session.activeFileURL
        activeRelativePath = session.activeRelativePath
        fallbackDocumentTitle = session.fallbackDocumentTitle
        scratchDirty = session.scratchDirty
        symbols = session.symbols
        wordCount = session.wordCount
        cursorCoordinates = session.cursorCoordinates
        activeSymbolIndex = session.activeSymbolIndex
        symbolsGeneration &+= 1
        forgetMarkedRows()

        worktreeSidebarView.setActiveFile(relativePath: activeRelativePath)
        syncVisibleOutlineViewsIfNeeded(force: true)
        syncChromeModels(refreshDirtyWindow: true)
        lineNumberGutterView.needsDisplay = true
    }

    private func syncCursorAndStatusFromActiveSession() {
        guard let session = activeWorkspace else {
            return
        }
        symbols = session.symbols
        wordCount = session.wordCount
        updateCursorAndActiveSymbol(forceOutlineReload: false)
        syncChromeModels(refreshDirtyWindow: true)
        chromeRootView.syncLineNumberGutter()
    }

    private func syncSidebarIfVisible() {
        guard layoutState.visibility.showsSidebar else {
            return
        }
        switch activeWorkspace?.folderTree {
        case .reading:
            worktreeSidebarView.missingTree = .reading
        case .unreadable(let item):
            worktreeSidebarView.missingTree = .unreadable(item.title)
        case .unknown, .read, nil:
            worktreeSidebarView.missingTree = .noFolder
        }
        if worktreeSidebarView.snapshot != worktreeSnapshot
            || worktreeSidebarView.activeRelativePath != activeRelativePath
        {
            worktreeSidebarView.apply(
                snapshot: worktreeSnapshot,
                activeRelativePath: activeRelativePath
            )
        }
    }

    func selectWorkspaceAtIndexAction(_ index: Int) {
        guard workspaces.indices.contains(index) else {
            return
        }
        do {
            _ = try selectWorkspace(atZeroBasedIndex: index)
        } catch {
            onError?(error)
        }
    }

    private static func requiredWorkspaceCount(forSelectAction action: Selector) -> Int? {
        switch action {
        case #selector(selectWorkspace1(_:)): return 1
        case #selector(selectWorkspace2(_:)): return 2
        case #selector(selectWorkspace3(_:)): return 3
        case #selector(selectWorkspace4(_:)): return 4
        case #selector(selectWorkspace5(_:)): return 5
        case #selector(selectWorkspace6(_:)): return 6
        case #selector(selectWorkspace7(_:)): return 7
        case #selector(selectWorkspace8(_:)): return 8
        case #selector(selectWorkspace9(_:)): return 9
        default: return nil
        }
    }

    private func wirePermanentChromeCallbacks() {
        workspaceCoordinator.onError = { [weak self] error in
            self?.onError?(error)
        }
        workspaceCoordinator.onMissingWorkspaceRead = { [weak self] session, contents in
            self?.missingWorkspaceWasRead(session, contents)
        }
        workspaceCoordinator.onFolderMissing = { [weak self] session in
            self?.readEndedWithoutTree(in: session)
        }
        workspaceCoordinator.onFileMoved = { [weak self] session in
            self?.fileWasMoved(in: session)
        }
        missingView.onTryAgain = { [weak self] in
            self?.lookForMissingWorkspace()
        }
        missingView.onCloseWorkspace = { [weak self] in
            self?.closeWorkspace(nil)
        }

        workspaceCoordinator.onWorkspaceWatcherEvent = { [weak self] workspaceId, event in
            guard let self else {
                return
            }
            if case .worktreeUpdated = event {
                self.panelCoordinator.invalidateSearchIndex(for: workspaceId)
                if workspaceId == self.activeWorkspaceId,
                   let session = self.workspaceCoordinator.workspace(for: workspaceId)
                {
                    self.worktreeSnapshot = session.worktreeSnapshot
                    self.gitBranch = session.gitBranch
                    if self.activeFileURL == nil, session.missing == nil, session.activeFileURL != nil {
                        self.applyLoadedFileStateFromSession(session)
                    }
                    self.syncSidebarIfVisible()
                    self.syncStatusStrip()
                    self.panelCoordinator.folderReadEnded()
                }
            }
            switch event {
            case .linkChanged, .documentReloaded:
                // The file can be a link now, also one with the same text, and the title says where that leads.
                if workspaceId == self.activeWorkspaceId {
                    self.updateRealPathToShow()
                    self.syncChromeModels(refreshDirtyWindow: true)
                }
            case .worktreeUpdated, .treeUnreadable, .documentMissing, .watcherError:
                break
            }
            if case .treeUnreadable(let error) = event, let session = self.workspaceCoordinator.workspace(for: workspaceId) {
                self.treeWasUnreadable(error, in: session)
            }
        }

        breadcrumbBar.onToggleMode = { [weak self] in
            self?.toggleViewMode(nil)
        }

        chromeRootView.onToggleModeShortcut = { [weak self] in
            self?.toggleViewMode(nil)
        }

        chromeRootView.onToggleOutlineShortcut = { [weak self] in
            self?.toggleOutline(nil)
        }

        chromeRootView.onSelectWorkspaceIndexShortcut = { [weak self] zeroBasedIndex in
            guard let self, self.workspaces.indices.contains(zeroBasedIndex) else {
                return false
            }
            self.selectWorkspaceAtIndexAction(zeroBasedIndex)
            return true
        }

        chromeRootView.onPreviousWorkspaceShortcut = { [weak self] in
            guard let self, self.workspaces.count >= 2 else {
                return false
            }
            self.previousWorkspace(nil)
            return true
        }

        chromeRootView.onNextWorkspaceShortcut = { [weak self] in
            guard let self, self.workspaces.count >= 2 else {
                return false
            }
            self.nextWorkspace(nil)
            return true
        }

        chromeRootView.onCloseWorkspaceShortcut = { [weak self] in
            guard let self, !self.workspaces.isEmpty else {
                return false
            }
            self.closeWorkspace(nil)
            return true
        }

        worktreeSidebarView.onSelectFile = { [weak self] relativePath in
            guard let self else {
                return
            }
            do {
                try self.openFile(atRelativePath: relativePath)
            } catch {
                self.onError?(error)
            }
        }

        documentSymbolsView.onSelectSymbol = { [weak self] symbol in
            self?.jumpToSymbol(symbol)
        }

        floatingOutlinePopoverView.onSelectSymbol = { [weak self] symbol in
            guard let self else {
                return
            }
            let shouldDismiss = self.chromeRootView.isFloatingPopoverOverlappingProse
            self.jumpToSymbol(symbol)
            if shouldDismiss {
                self.setOutlineVisible(false)
            }
        }

        floatingOutlinePopoverView.onDismiss = { [weak self] in
            guard let self else {
                return
            }
            self.setOutlineVisible(false)
            self.focusEditor()
        }
    }

    private func unbindActiveEditor() {
        pendingMetadataWorkItem?.cancel()
        pendingMetadataWorkItem = nil

        for token in editorNotificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        editorNotificationTokens.removeAll(keepingCapacity: false)

        editorController.onSyncStateChange = nil
        editorController.onSaveError = nil
        editorController.onSaveRequested = nil
        editorController.onReloadError = nil
        editorController.onCloseRequested = nil
        editorController.textView.onFollowLink = nil
        editorController.textView.addressOfLink = nil
        editorController.onDidScroll = nil
    }

    private func routeSaveRequests(of editor: GalleyEditorController) {
        editor.onSaveRequested = mountedWorkspaceId == nil ? nil : { [weak self] in
            self?.saveDocument(nil)
        }
    }

    private func bindActiveEditor(_ editor: GalleyEditorController) {
        editorController = editor
        editor.outlineDidChange(lastHeading: symbols.last?.utf16Range.lowerBound.rawValue)

        editor.onSyncStateChange = { [weak self, weak editor] _ in
            guard let self, editor === self.editorController else {
                return
            }
            self.syncChromeModels(refreshDirtyWindow: true)
        }

        editor.onSaveError = { [weak self, weak editor] error in
            guard let self, editor === self.editorController else {
                return
            }
            self.onError?(error)
        }

        routeSaveRequests(of: editor)

        editor.onReloadError = { [weak self, weak editor] error in
            guard let self, let editor, editor === self.editorController else {
                return
            }
            self.reloadFailed(error, in: editor)
        }

        editor.onCloseRequested = { [weak self] in
            self?.closeDeletedFile()
        }

        editor.textView.onFollowLink = { [weak self] link in
            self?.follow(link)
        }
        editor.textView.addressOfLink = { [weak self] target in
            self?.address(of: target) ?? ""
        }

        editor.onDidScroll = { [weak self, weak editor] in
            guard let self, editor === self.editorController else {
                return
            }
            self.updateCursorAndActiveSymbol()
        }

        let center = NotificationCenter.default
        let textView = editor.textView
        let storage = textView.galleyTextStorage
        let clipView = editor.scrollView.contentView
        clipView.postsFrameChangedNotifications = true
        clipView.postsBoundsChangedNotifications = true

        let selectionToken = center.addObserver(
            forName: NSTextView.didChangeSelectionNotification,
            object: textView,
            queue: nil
        ) { [weak self, weak editor] _ in
            MainActor.assumeIsolated {
                guard let self, editor === self.editorController else {
                    return
                }
                self.handleSelectionDidChange()
            }
        }

        let editToken = center.addObserver(
            forName: NSTextStorage.didProcessEditingNotification,
            object: storage,
            queue: nil
        ) { [weak self, weak editor] _ in
            MainActor.assumeIsolated {
                guard let self, editor === self.editorController else {
                    return
                }
                self.handleTextStorageDidProcessEditing()
            }
        }

        let clipBoundsToken = center.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clipView,
            queue: nil
        ) { [weak self, weak editor] _ in
            MainActor.assumeIsolated {
                guard let self, editor === self.editorController else {
                    return
                }
                if self.layoutState.visibility.showsLineNumberGutter {
                    self.lineNumberGutterView.needsDisplay = true
                }
            }
        }

        let clipFrameToken = center.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: clipView,
            queue: nil
        ) { [weak self, weak editor] _ in
            MainActor.assumeIsolated {
                guard let self, editor === self.editorController else {
                    return
                }
                self.chromeRootView.syncLineNumberGutter()
                self.chromeRootView.updateFloatingOutlineFrame()
            }
        }

        var tokens: [NSObjectProtocol] = [
            selectionToken,
            editToken,
            clipBoundsToken,
            clipFrameToken
        ]

        if let undoManager = editor.undoManager(for: textView) {
            let undoToken = center.addObserver(
                forName: .NSUndoManagerDidUndoChange,
                object: undoManager,
                queue: nil
            ) { [weak self, weak editor] _ in
                MainActor.assumeIsolated {
                    guard let self, editor === self.editorController else {
                        return
                    }
                    self.handleUndoOrRedoForScratchState()
                }
            }
            let redoToken = center.addObserver(
                forName: .NSUndoManagerDidRedoChange,
                object: undoManager,
                queue: nil
            ) { [weak self, weak editor] _ in
                MainActor.assumeIsolated {
                    guard let self, editor === self.editorController else {
                        return
                    }
                    self.handleUndoOrRedoForScratchState()
                }
            }
            tokens.append(undoToken)
            tokens.append(redoToken)
        }

        editorNotificationTokens = tokens
    }

    private func handleSelectionDidChange() {
        updateCursorAndActiveSymbol(forceOutlineReload: false)
        if layoutState.visibility.showsLineNumberGutter {
            lineNumberGutterView.needsDisplay = true
        }
    }

    private func handleTextStorageDidProcessEditing() {
        let storage = editorController.textView.galleyTextStorage
        let isBeingRecycled = storage.delegate == nil
        guard storage.editedMask.contains(.editedCharacters),
              editorController.syncPhase != .refreshingAttributes,
              !isBeingRecycled
        else {
            return
        }

        if editorController.syncPhase == .replacingDocument {
            refreshMetadataImmediately()
            return
        }

        adoptPlaceholderAsUntitledDocument()
        if activeFileURL == nil {
            let undoManager = editorController.undoManager(for: editorController.textView)
            let isBackAtStart = undoManager?.isUndoing == true && undoManager?.canUndo != true
            setScratchDirty(!isBackAtStart)
        }

        let byteCount = editorController.documentState.engine.buffer.byteCount
        if byteCount <= Self.synchronousMetadataByteThreshold {
            refreshMetadataImmediately()
        } else {
            scheduleDebouncedMetadataRefresh()
            updateCursorAndActiveSymbol(forceOutlineReload: false)
            if layoutState.visibility.showsLineNumberGutter {
                lineNumberGutterView.needsDisplay = true
            }
        }
    }

    private func handleUndoOrRedoForScratchState() {
        guard activeFileURL == nil else {
            return
        }
        setScratchDirty(editorController.undoManager(for: editorController.textView)?.canUndo ?? false)
    }

    private func setScratchDirty(_ isEdited: Bool) {
        let isDirty = (isEdited || activeWorkspace?.isRecoveredNote == true)
            && editorController.textView.galleyTextStorage.length > 0
        guard scratchDirty != isDirty else {
            return
        }
        scratchDirty = isDirty
        activeWorkspace?.scratchDirty = isDirty
        syncChromeModels(refreshDirtyWindow: true)
    }

    private func scheduleDebouncedMetadataRefresh() {
        pendingMetadataWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.refreshMetadataImmediately()
            }
        }
        pendingMetadataWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.metadataDebounceInterval,
            execute: workItem
        )
    }

    private func updateCursorAndActiveSymbol(forceOutlineReload: Bool = false) {
        let bridge = editorController.documentState.engine.bridge
        let caret = editorController.textView.selectedRange().location
        let nextCursor = CursorCoordinates.compute(utf16Offset: caret, bridge: bridge)
        if pendingMetadataWorkItem == nil {
            // Or the outline is older than the text.
            editorController.outlineDidChange(lastHeading: symbols.last?.utf16Range.lowerBound.rawValue)
        }
        let nextActiveIndex = editorController.markedLine.map {
            OutlinePopoverModel.activeIndex(forLine: $0.rawValue, in: symbols)
        } ?? activeSymbolIndex

        let cursorChanged = nextCursor != cursorCoordinates
        let activeChanged = nextActiveIndex != activeSymbolIndex
        cursorCoordinates = nextCursor
        activeSymbolIndex = nextActiveIndex
        activeWorkspace?.cursorCoordinates = nextCursor
        activeWorkspace?.activeSymbolIndex = nextActiveIndex

        if forceOutlineReload {
            syncVisibleOutlineViewsIfNeeded(force: true)
        } else if activeChanged {
            if layoutState.visibility.showsSidebarOutline {
                documentSymbolsView.updateActiveSymbol(index: nextActiveIndex)
            }
            if layoutState.visibility.showsFloatingOutlinePopover {
                floatingOutlinePopoverView.updateActiveSymbol(index: nextActiveIndex)
            }
        }

        if cursorChanged || forceOutlineReload {
            syncStatusStrip()
        }
    }

    private func syncVisibleOutlineViewsIfNeeded(force: Bool = false) {
        let visibility = layoutState.visibility
        if visibility.showsSidebarOutline && (force || appliedSidebarSymbolsGeneration != symbolsGeneration) {
            documentSymbolsView.apply(symbols: symbols, activeIndex: activeSymbolIndex)
            appliedSidebarSymbolsGeneration = symbolsGeneration
        } else if visibility.showsSidebarOutline {
            documentSymbolsView.updateActiveSymbol(index: activeSymbolIndex)
        }

        if visibility.showsFloatingOutlinePopover && (force || appliedPopoverSymbolsGeneration != symbolsGeneration) {
            floatingOutlinePopoverView.apply(model: makeOutlinePopoverModel())
            chromeRootView.updateFloatingOutlineFrame()
            appliedPopoverSymbolsGeneration = symbolsGeneration
        } else if visibility.showsFloatingOutlinePopover {
            floatingOutlinePopoverView.updateActiveSymbol(index: activeSymbolIndex)
            floatingOutlinePopoverView.updateFooter(
                lineCount: displayLineCount(),
                lineEndingDisplay: editorController.documentState.metadata.lineEndingProfile.displayName
            )
            chromeRootView.updateFloatingOutlineFrame()
        }
    }

    /// Another document can have the same row marked, and its outline still has to scroll there.
    private func forgetMarkedRows() {
        documentSymbolsView.updateActiveSymbol(index: nil)
        floatingOutlinePopoverView.updateActiveSymbol(index: nil)
    }

    private func updateRealPathToShow() {
        realPathToShow = activeWorkspace.flatMap(workspaceCoordinator.realPathToShow(for:))
    }

    private func syncChromeModels(refreshDirtyWindow: Bool) {
        let crumbModel = BreadcrumbModel.make(
            workspaceRootURL: workspaceRootURL,
            activeFileURL: activeFileURL,
            realPath: realPathToShow,
            fallbackTitle: fallbackDocumentTitle,
            isDirty: isDocumentDirty,
            chromeMode: layoutState.mode
        )
        breadcrumbBar.apply(model: crumbModel)

        syncStatusStrip()

        if layoutState.visibility.showsFloatingOutlinePopover {
            floatingOutlinePopoverView.updateFooter(
                lineCount: displayLineCount(),
                lineEndingDisplay: editorController.documentState.metadata.lineEndingProfile.displayName
            )
            chromeRootView.updateFloatingOutlineFrame()
        }

        if refreshDirtyWindow, let window {
            if window.isDocumentEdited != isDocumentDirty {
                window.isDocumentEdited = isDocumentDirty
            }
            if window.title != crumbModel.windowTitle {
                window.title = crumbModel.windowTitle
            }
        }
    }

    private func syncStatusStrip() {
        let statusModel = StatusStripModel.make(
            metadata: editorController.documentState.metadata,
            fileURL: activeFileURL,
            fallbackFileName: fallbackDocumentTitle,
            cursor: cursorCoordinates,
            wordCount: wordCount,
            isDirty: isDocumentDirty,
            hasConflict: hasDocumentConflict,
            workspaceName: workspaceRootURL?.lastPathComponent,
            gitBranch: gitBranch
        )
        statusStripView.apply(model: statusModel)
        statusStripView.showsFileDetails = hasOpenDocument
    }

    private func makeOutlinePopoverModel() -> OutlinePopoverModel {
        OutlinePopoverModel(
            symbols: symbols,
            activeSymbolIndex: activeSymbolIndex,
            lineCount: displayLineCount(),
            lineEndingDisplay: editorController.documentState.metadata.lineEndingProfile.displayName
        )
    }

    private func displayLineCount() -> Int {
        let engine = editorController.documentState.engine
        let rawCount = engine.bridge.lineCount
        if rawCount > 1,
           let lastOffset = UTF8ByteOffset(exact: engine.buffer.byteCount - 1),
           engine.buffer.byte(at: lastOffset) == 0x0A
        {
            return rawCount - 1
        }
        return max(1, rawCount)
    }

    private func relativePath(for fileURL: URL, under rootURL: URL) -> String? {
        let rootPath = BreadcrumbModel.canonicalPath(for: rootURL)
        let filePath = BreadcrumbModel.canonicalPath(for: fileURL)
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        guard filePath.hasPrefix(prefix) else {
            return nil
        }
        return String(filePath.dropFirst(prefix.count))
    }

    private func syncOutsideClickMonitorForPopover() {
        let shouldMonitor = layoutState.visibility.showsFloatingOutlinePopover
        if shouldMonitor, outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.handlePotentialOutsidePopoverClick(event)
                }
                return event
            }
        } else if !shouldMonitor, let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    private func handlePotentialOutsidePopoverClick(_ event: NSEvent) {
        guard let window,
              event.window === window,
              chromeRootView.isFloatingPopoverOverlappingProse
        else {
            return
        }
        let pointInRoot = chromeRootView.convert(event.locationInWindow, from: nil)
        if !chromeRootView.floatingOutlinePopoverView.frame.contains(pointInRoot) {
            setOutlineVisible(false)
        }
    }

    func focusEditor() {
        window?.makeFirstResponder(missingView.isHidden ? editorController.textView : missingView)
    }
}
