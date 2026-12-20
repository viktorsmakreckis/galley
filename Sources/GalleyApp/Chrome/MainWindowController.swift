import AppKit
import Dispatch
import Foundation
import GalleyCore
import os
import QuartzCore

private final class MainWindowWatcherBox: Sendable {
    private struct State: Sendable {
        var watcher: WorktreeFSEventsWatcher?
        var generation: UInt64 = 0
        var isDeallocated = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func beginNewGeneration() -> UInt64 {
        let (oldWatcher, generation) = lock.withLock { state -> (WorktreeFSEventsWatcher?, UInt64) in
            state.generation &+= 1
            let old = state.watcher
            state.watcher = nil
            return (old, state.generation)
        }
        oldWatcher?.stop()
        return generation
    }

    func installIfCurrent(_ watcher: WorktreeFSEventsWatcher, generation: UInt64) -> Bool {
        let outcome = lock.withLock { state -> (installed: Bool, displaced: WorktreeFSEventsWatcher?) in
            guard !state.isDeallocated, state.generation == generation else {
                return (false, nil)
            }
            let previous = state.watcher
            state.watcher = watcher
            return (true, previous)
        }
        outcome.displaced?.stop()
        if !outcome.installed {
            watcher.stop()
        }
        return outcome.installed
    }

    func isCurrent(generation: UInt64) -> Bool {
        lock.withLock { !$0.isDeallocated && $0.generation == generation }
    }

    func stopCurrent() {
        let old = lock.withLock { state -> WorktreeFSEventsWatcher? in
            state.generation &+= 1
            let previous = state.watcher
            state.watcher = nil
            return previous
        }
        old?.stop()
    }

    func shutdownForDeinit() -> WorktreeFSEventsWatcher? {
        lock.withLock { state in
            state.isDeallocated = true
            state.generation &+= 1
            let previous = state.watcher
            state.watcher = nil
            return previous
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
        layer?.backgroundColor = ChromePalette.chromeSurface.cgColor
        autoresizesSubviews = false

        addSubview(worktreeSidebarView)
        addSubview(documentSymbolsView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool {
        true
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

    let editorScrollView: NSScrollView
    let lineNumberGutterView: LineNumberGutterView
    weak var editorTextView: GalleyTextView?

    private var currentMode: EditorChromeMode = .monospaceWriter
    private var floatingPopoverMinXInStage: CGFloat?

    init(
        frame frameRect: NSRect,
        editorController: GalleyEditorController
    ) {
        self.editorScrollView = editorController.scrollView
        self.lineNumberGutterView = LineNumberGutterView(frame: .zero, editorController: editorController)
        self.editorTextView = editorController.textView

        super.init(frame: frameRect)

        wantsLayer = true
        layer?.backgroundColor = ChromePalette.canvasBackground.cgColor
        autoresizesSubviews = false

        editorScrollView.translatesAutoresizingMaskIntoConstraints = true
        editorScrollView.autoresizingMask = []

        addSubview(editorScrollView)
        addSubview(lineNumberGutterView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool {
        true
    }

    func applyVisibility(
        _ visibility: ChromeVisibility,
        mode: EditorChromeMode,
        floatingPopoverMinX: CGFloat? = nil
    ) {
        currentMode = mode
        floatingPopoverMinXInStage = visibility.showsFloatingOutlinePopover ? floatingPopoverMinX : nil
        lineNumberGutterView.isHidden = !visibility.showsLineNumberGutter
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
        if let textView = editorTextView, window?.firstResponder !== textView {
            window?.makeFirstResponder(textView)
        }
        super.mouseDown(with: event)
    }

    private func layoutStageFrames() {
        let width = bounds.width
        let height = bounds.height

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

    private var currentState: ChromeLayoutState

    init(
        frame frameRect: NSRect,
        editorController: GalleyEditorController,
        initialState: ChromeLayoutState
    ) {
        self.currentState = initialState
        self.breadcrumbBar = PathBreadcrumbBar(frame: .zero)
        let split = ChromeSplitView(frame: .zero)
        split.isVertical = true
        split.dividerStyle = .thin
        self.splitView = split

        let sidebar = SidebarContainerView(frame: .zero)
        let stage = EditorStageView(frame: .zero, editorController: editorController)
        split.addSubview(sidebar)
        split.addSubview(stage)

        self.sidebarContainerView = sidebar
        self.editorStageView = stage
        self.statusStripView = StatusStripView(frame: .zero)
        self.floatingOutlinePopoverView = FloatingOutlinePopoverView(frame: .zero)

        super.init(frame: frameRect)

        wantsLayer = true
        layer?.backgroundColor = ChromePalette.canvasBackground.cgColor
        autoresizesSubviews = false

        addSubview(split)
        addSubview(breadcrumbBar)
        addSubview(statusStripView)
        addSubview(floatingOutlinePopoverView)

        applyLayout(state: initialState)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool {
        true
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
        let targetFrame = NSRect(
            x: x,
            y: FloatingOutlinePopoverView.topInset,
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
            if modifiers == [.command, .shift],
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

    public let editorController: GalleyEditorController
    public private(set) var layoutState: ChromeLayoutState
    public private(set) var workspaceRootURL: URL?
    public private(set) var worktreeSnapshot: WorktreeSnapshot?
    public private(set) var activeFileURL: URL?
    public private(set) var activeRelativePath: String?
    public private(set) var symbols: [DocumentSymbol] = []
    public private(set) var wordCount: Int = 0
    public private(set) var cursorCoordinates: CursorCoordinates = CursorCoordinates(line: 1, column: 1)
    public private(set) var activeSymbolIndex: Int?
    public private(set) var gitBranch: String?
    public private(set) var fallbackDocumentTitle: String = "Untitled"

    public var onError: ((Error) -> Void)?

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
            return editorController.bufferSyncState?.isDirty ?? false
        }
        return scratchDirty
    }

    public var hasDocumentConflict: Bool {
        editorController.bufferSyncState?.hasConflict ?? false
    }

    internal let chromeRootView: ChromeRootView

    private let autoWatchFiles: Bool
    private let watcherBox = MainWindowWatcherBox()
    private let watcherStartupQueue = DispatchQueue(
        label: "com.galley.chrome.watcher-startup",
        qos: .userInitiated
    )

    private var isUpdatingSplitViewProgrammatically = false
    private var scratchDirty = false
    private var symbolsGeneration: UInt64 = 0
    private var appliedSidebarSymbolsGeneration: UInt64 = 0
    private var appliedPopoverSymbolsGeneration: UInt64 = 0
    private var pendingMetadataWorkItem: DispatchWorkItem?
    nonisolated(unsafe) private var notificationTokens: [NSObjectProtocol] = []
    nonisolated(unsafe) private var outsideClickMonitor: Any?

    public init(
        contentRect: NSRect = MainWindowController.defaultWindowRect,
        initialMode: EditorChromeMode = .monospaceWriter,
        documentIO: CoordinatedDocumentIO = CoordinatedDocumentIO(),
        autoWatchFiles: Bool = true
    ) {
        let window = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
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

        let initialState = ChromeLayoutState(mode: initialMode)
        let editor = GalleyEditorController(
            frame: NSRect(origin: .zero, size: contentRect.size),
            chromeMode: initialMode,
            documentIO: documentIO,
            autoWatchOpenedFiles: false
        )
        let rootView = ChromeRootView(
            frame: NSRect(origin: .zero, size: contentRect.size),
            editorController: editor,
            initialState: initialState
        )

        self.editorController = editor
        self.layoutState = initialState
        self.chromeRootView = rootView
        self.autoWatchFiles = autoWatchFiles

        super.init(window: window)

        window.contentView = rootView
        rootView.splitView.delegate = self

        wireCallbacksAndObservers()
        refreshMetadataImmediately()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
        watcherBox.shutdownForDeinit()?.stop()
    }

    public func stopWatching() {
        pendingMetadataWorkItem?.cancel()
        pendingMetadataWorkItem = nil
        watcherBox.stopCurrent()
    }

    public func openStartupTarget(
        _ target: StartupTarget,
        overrideChromeMode: EditorChromeMode? = nil
    ) throws {
        let targetMode = overrideChromeMode ?? target.defaultChromeMode

        switch target {
        case .workspace(let directoryURL, let initialFileURL):
            try openWorkspace(
                at: directoryURL,
                initialFileURL: initialFileURL,
                chromeMode: targetMode
            )

        case .standaloneFile(let fileURL):
            try openStandaloneFile(
                at: fileURL,
                chromeMode: targetMode
            )

        case .scratchDocument:
            openScratchDocument(
                text: "# Untitled\n\nStart typing Markdown (**bold**, *italic*, `code`, [link](https://example.com)) or press Cmd+O to open a file.\n",
                title: "Untitled",
                chromeMode: targetMode
            )
        }
    }

    public func openWorkspace(
        at directoryURL: URL,
        initialFileURL: URL? = nil,
        chromeMode: EditorChromeMode? = .technicalIDE
    ) throws {
        let snapshot = try WorktreeWalker.walk(rootURL: directoryURL)
        let canonicalRootURL = URL(fileURLWithPath: snapshot.rootPath, isDirectory: true)

        workspaceRootURL = canonicalRootURL
        worktreeSnapshot = snapshot
        gitBranch = StatusStripModel.readGitBranch(workspaceRootURL: canonicalRootURL)

        let selectedFileURL = initialFileURL ?? StartupTarget.selectInitialFile(in: snapshot)
        if let selectedFileURL {
            try loadFileIntoEditor(selectedFileURL, watchRootURL: canonicalRootURL)
        } else {
            activeFileURL = nil
            activeRelativePath = nil
            fallbackDocumentTitle = "Untitled"
            scratchDirty = false
            editorController.loadDocument(text: "", stabilize: true)
            if autoWatchFiles {
                startWatchingInBackground(rootURL: canonicalRootURL, activeFileURL: nil)
            }
        }

        worktreeSidebarView.apply(snapshot: snapshot, activeRelativePath: activeRelativePath)

        if let chromeMode {
            setChromeMode(chromeMode)
        } else {
            syncChromeModels(refreshDirtyWindow: true)
        }
        refreshMetadataImmediately()
        focusEditor()
    }

    public func openStandaloneFile(
        at fileURL: URL,
        chromeMode: EditorChromeMode? = .monospaceWriter
    ) throws {
        workspaceRootURL = nil
        worktreeSnapshot = nil
        gitBranch = nil
        worktreeSidebarView.apply(snapshot: nil, activeRelativePath: nil)

        try loadFileIntoEditor(fileURL, watchRootURL: fileURL.deletingLastPathComponent())

        if let chromeMode {
            setChromeMode(chromeMode)
        } else {
            syncChromeModels(refreshDirtyWindow: true)
        }
        refreshMetadataImmediately()
        focusEditor()
    }

    public func openFile(at fileURL: URL) throws {
        if let workspaceRootURL {
            let relative = relativePath(for: fileURL, under: workspaceRootURL)
            if relative != nil {
                try loadFileIntoEditor(fileURL, watchRootURL: workspaceRootURL)
                worktreeSidebarView.setActiveFile(relativePath: activeRelativePath)
                refreshMetadataImmediately()
                focusEditor()
                return
            }
        }
        try openStandaloneFile(at: fileURL, chromeMode: nil)
    }

    public func openFile(atRelativePath relativePath: String) throws {
        guard let workspaceRootURL else {
            return
        }
        let targetURL = workspaceRootURL.appendingPathComponent(relativePath).standardizedFileURL
        try loadFileIntoEditor(targetURL, watchRootURL: workspaceRootURL)
        worktreeSidebarView.setActiveFile(relativePath: activeRelativePath)
        refreshMetadataImmediately()
        focusEditor()
    }

    public func openScratchDocument(
        text: String,
        metadata: DocumentMetadata = DocumentMetadata(),
        title: String = "Untitled",
        chromeMode: EditorChromeMode? = nil
    ) {
        stopWatching()
        workspaceRootURL = nil
        worktreeSnapshot = nil
        gitBranch = nil
        activeFileURL = nil
        activeRelativePath = nil
        fallbackDocumentTitle = title.isEmpty ? "Untitled" : title
        scratchDirty = false

        worktreeSidebarView.apply(snapshot: nil, activeRelativePath: nil)
        editorController.loadDocument(text: text, metadata: metadata, stabilize: true)

        if let chromeMode {
            setChromeMode(chromeMode)
        }
        refreshMetadataImmediately()
        focusEditor()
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

        let clipView = editorController.scrollView.contentView
        let savedScrollY = clipView.bounds.origin.y
        let savedSelection = editorController.textView.selectedRange()
        let savedFirstResponder = window?.firstResponder

        let t0 = ContinuousClock.now
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        layoutState.mode = newMode
        isUpdatingSplitViewProgrammatically = true
        chromeRootView.applyLayout(state: layoutState)
        isUpdatingSplitViewProgrammatically = false

        if abs(clipView.bounds.origin.y - savedScrollY) > 0.0001 {
            clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: savedScrollY))
            editorController.scrollView.reflectScrolledClipView(clipView)
        }
        let t1 = ContinuousClock.now

        editorController.setChromeMode(newMode)
        let t2 = ContinuousClock.now

        restoreExactScrollYIfNeeded(savedScrollY)

        let storageLength = editorController.textView.galleyTextStorage.length
        let clampedLoc = min(max(0, savedSelection.location), storageLength)
        let clampedLen = min(max(0, savedSelection.length), storageLength - clampedLoc)
        let clampedSelection = NSRange(location: clampedLoc, length: clampedLen)
        if editorController.textView.selectedRange() != clampedSelection {
            editorController.setSelection(clampedSelection)
            restoreExactScrollYIfNeeded(savedScrollY)
        }
        let t3 = ContinuousClock.now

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
        isUpdatingSplitViewProgrammatically = true
        chromeRootView.applyLayout(state: layoutState)
        isUpdatingSplitViewProgrammatically = false
        syncVisibleOutlineViewsIfNeeded()
        syncOutsideClickMonitorForPopover()
        CATransaction.commit()
    }

    @objc public func toggleViewMode(_ sender: Any?) {
        setChromeMode(layoutState.mode.toggled)
    }

    @objc public func toggleOutline(_ sender: Any?) {
        let nextVisible = !layoutState.isOutlineVisibleForCurrentMode
        setOutlineVisible(nextVisible)
    }

    @objc public func saveDocument(_ sender: Any?) {
        editorController.saveDocumentAction(sender)
    }

    public func jumpToSymbol(_ symbol: DocumentSymbol) {
        let storageLength = editorController.textView.galleyTextStorage.length
        let targetLocation = min(max(0, symbol.contentUTF16Range.lowerBound.rawValue), storageLength)
        let targetRange = NSRange(location: targetLocation, length: 0)

        let contentStorage = editorController.textView.galleyContentStorage
        let layoutManager = editorController.textView.galleyTextLayoutManager
        let docStart = contentStorage.documentRange.location
        if let startLoc = contentStorage.location(docStart, offsetBy: targetLocation),
           let endLoc = contentStorage.location(
               docStart,
               offsetBy: min(storageLength, max(targetLocation, symbol.utf16Range.upperBound.rawValue))
           ),
           let textRange = NSTextRange(location: startLoc, end: endLoc)
        {
            layoutManager.ensureLayout(for: textRange)
        }

        editorController.setSelection(targetRange)
        editorController.textView.scrollRangeToVisible(targetRange)
        editorController.layoutVisibleViewport()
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
        updateCursorAndActiveSymbol(forceOutlineReload: true)
        syncChromeModels(refreshDirtyWindow: true)
        lineNumberGutterView.needsDisplay = true
    }

    public func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard let action = item.action else {
            return false
        }
        if action == #selector(toggleViewMode(_:)) {
            return true
        }
        if action == #selector(toggleOutline(_:)) {
            return true
        }
        if action == #selector(saveDocument(_:)) {
            return !editorController.textView.hasMarkedText() && activeFileURL != nil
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

    private func loadFileIntoEditor(_ fileURL: URL, watchRootURL: URL?) throws {
        try editorController.loadFile(at: fileURL)
        activeFileURL = fileURL.standardizedFileURL
        fallbackDocumentTitle = fileURL.lastPathComponent
        scratchDirty = false

        if let workspaceRootURL {
            activeRelativePath = relativePath(for: fileURL, under: workspaceRootURL)
        } else {
            activeRelativePath = nil
        }

        if autoWatchFiles, let watchRootURL {
            startWatchingInBackground(rootURL: watchRootURL, activeFileURL: fileURL)
        }
    }

    private func startWatchingInBackground(rootURL: URL, activeFileURL: URL?) {
        let generation = watcherBox.beginNewGeneration()
        let io = editorController.documentIO
        let box = watcherBox

        watcherStartupQueue.async { [weak self] in
            guard box.isCurrent(generation: generation) else {
                return
            }
            do {
                let watcher = try WorktreeFSEventsWatcher(
                    rootURL: rootURL,
                    documentIO: io,
                    deliveryQueue: .main
                ) { [weak self] event in
                    MainActor.assumeIsolated {
                        self?.handleWatcherEvent(event)
                    }
                }
                guard box.isCurrent(generation: generation) else {
                    return
                }
                try watcher.start()
                guard box.installIfCurrent(watcher, generation: generation) else {
                    return
                }
                if let activeFileURL {
                    Task { [weak self] in
                        guard box.isCurrent(generation: generation) else {
                            return
                        }
                        if let evaluated = try? await io.evaluateExternalChange(at: activeFileURL),
                           evaluated.outcome != .echoIgnored
                        {
                            await MainActor.run { [weak self] in
                                guard let self, box.isCurrent(generation: generation) else {
                                    return
                                }
                                self.handleWatcherEvent(
                                    .documentReloaded(
                                        url: activeFileURL,
                                        outcome: evaluated.outcome,
                                        state: evaluated.state
                                    )
                                )
                            }
                        }
                    }
                }
            } catch {
                Task { @MainActor [weak self] in
                    guard let self, box.isCurrent(generation: generation) else {
                        return
                    }
                    self.onError?(error)
                }
            }
        }
    }

    private func handleWatcherEvent(_ event: WorktreeWatcherEvent) {
        switch event {
        case .worktreeUpdated(let snapshot, _):
            if let workspaceRootURL,
               BreadcrumbModel.canonicalPath(for: workspaceRootURL) == snapshot.rootPath
            {
                worktreeSnapshot = snapshot
                gitBranch = StatusStripModel.readGitBranch(workspaceRootURL: workspaceRootURL)
                worktreeSidebarView.apply(snapshot: snapshot, activeRelativePath: activeRelativePath)
                syncStatusStrip()
            }
        case .documentReloaded, .documentMissing, .watcherError:
            editorController.handleWatcherEvent(event)
        }
    }

    private func wireCallbacksAndObservers() {
        breadcrumbBar.onToggleMode = { [weak self] in
            self?.toggleViewMode(nil)
        }

        chromeRootView.onToggleModeShortcut = { [weak self] in
            self?.toggleViewMode(nil)
        }

        chromeRootView.onToggleOutlineShortcut = { [weak self] in
            self?.toggleOutline(nil)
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

        editorController.onSyncStateChange = { [weak self] _ in
            guard let self else {
                return
            }
            self.syncChromeModels(refreshDirtyWindow: true)
        }

        editorController.onSaveError = { [weak self] error in
            self?.onError?(error)
        }

        editorController.onReloadError = { [weak self] error in
            self?.onError?(error)
        }

        let center = NotificationCenter.default
        let textView = editorController.textView
        let storage = textView.galleyTextStorage
        let clipView = editorController.scrollView.contentView
        clipView.postsFrameChangedNotifications = true
        clipView.postsBoundsChangedNotifications = true

        let selectionToken = center.addObserver(
            forName: NSTextView.didChangeSelectionNotification,
            object: textView,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSelectionDidChange()
            }
        }

        let editToken = center.addObserver(
            forName: NSTextStorage.didProcessEditingNotification,
            object: storage,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleTextStorageDidProcessEditing()
            }
        }

        let clipBoundsToken = center.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clipView,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else {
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
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.chromeRootView.syncLineNumberGutter()
            }
        }

        var tokens: [NSObjectProtocol] = [
            selectionToken,
            editToken,
            clipBoundsToken,
            clipFrameToken
        ]

        if let undoManager = editorController.undoManager(for: textView) {
            let undoToken = center.addObserver(
                forName: .NSUndoManagerDidUndoChange,
                object: undoManager,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleUndoOrRedoForScratchState()
                }
            }
            let redoToken = center.addObserver(
                forName: .NSUndoManagerDidRedoChange,
                object: undoManager,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleUndoOrRedoForScratchState()
                }
            }
            tokens.append(undoToken)
            tokens.append(redoToken)
        }

        notificationTokens = tokens
    }

    private func handleSelectionDidChange() {
        updateCursorAndActiveSymbol(forceOutlineReload: false)
        if layoutState.visibility.showsLineNumberGutter {
            lineNumberGutterView.needsDisplay = true
        }
    }

    private func handleTextStorageDidProcessEditing() {
        let storage = editorController.textView.galleyTextStorage
        guard storage.editedMask.contains(.editedCharacters),
              editorController.syncPhase != .refreshingAttributes
        else {
            return
        }

        if editorController.syncPhase == .replacingDocument {
            refreshMetadataImmediately()
            return
        }

        if activeFileURL == nil {
            let undoManager = editorController.undoManager(for: editorController.textView)
            scratchDirty = (undoManager?.isUndoing == true) ? (undoManager?.canUndo ?? false) : true
            syncChromeModels(refreshDirtyWindow: true)
        }

        let byteCount = editorController.documentState.engine.buffer.byteCount
        if byteCount <= Self.synchronousMetadataByteThreshold {
            refreshMetadataImmediately()
        } else {
            updateCursorAndActiveSymbol(forceOutlineReload: false)
            if layoutState.visibility.showsLineNumberGutter {
                lineNumberGutterView.needsDisplay = true
            }
            scheduleDebouncedMetadataRefresh()
        }
    }

    private func handleUndoOrRedoForScratchState() {
        guard activeFileURL == nil else {
            return
        }
        let canUndo = editorController.undoManager(for: editorController.textView)?.canUndo ?? false
        if scratchDirty != canUndo {
            scratchDirty = canUndo
            syncChromeModels(refreshDirtyWindow: true)
        }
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
        let nextActiveIndex = OutlinePopoverModel.activeIndex(
            forLine: nextCursor.line - 1,
            in: symbols
        )

        let cursorChanged = nextCursor != cursorCoordinates
        let activeChanged = nextActiveIndex != activeSymbolIndex
        cursorCoordinates = nextCursor
        activeSymbolIndex = nextActiveIndex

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

    private func syncChromeModels(refreshDirtyWindow: Bool) {
        let crumbModel = BreadcrumbModel.make(
            workspaceRootURL: workspaceRootURL,
            activeFileURL: activeFileURL,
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

    private func restoreExactScrollYIfNeeded(_ savedScrollY: CGFloat) {
        let clipView = editorController.scrollView.contentView
        guard abs(clipView.bounds.origin.y - savedScrollY) > 0.0001 else {
            return
        }

        let textView = editorController.textView
        let requiredHeight = savedScrollY + clipView.bounds.height
        if textView.frame.height < requiredHeight {
            let layoutManager = textView.galleyTextLayoutManager
            let origin = textView.textContainerOrigin
            let targetRect = CGRect(
                x: 0,
                y: max(0, savedScrollY - origin.y),
                width: max(textView.galleyTextContainer.size.width, 100),
                height: max(clipView.bounds.height, 100)
            )
            layoutManager.ensureLayout(for: targetRect)
            let usageHeight = layoutManager.usageBoundsForTextContainer.maxY
                + textView.textContainerInset.height * 2
            let targetDocHeight = max(requiredHeight, usageHeight)
            if textView.frame.height < targetDocHeight {
                textView.setFrameSize(NSSize(width: textView.frame.width, height: targetDocHeight))
            }
        }

        clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: savedScrollY))
        editorController.scrollView.reflectScrolledClipView(clipView)
        editorController.layoutVisibleViewport()

        if abs(clipView.bounds.origin.y - savedScrollY) > 0.0001 {
            clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: savedScrollY))
            editorController.scrollView.reflectScrolledClipView(clipView)
        }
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

    private func focusEditor() {
        if let window {
            window.makeFirstResponder(editorController.textView)
        }
    }
}
