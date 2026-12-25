import AppKit
import Foundation
import GalleyCore

@MainActor
public final class PanelCoordinator: NSObject, GalleyPaletteFocusSource {
    public weak var windowController: MainWindowController?
    public weak var inputCoordinator: GalleyInputCoordinator?

    public let searchStore: WorkspaceFuzzySearchStore
    public let validationEngine: CommandPaletteValidationEngine
    public let quickSwitcherPanel: QuickSwitcherPanel
    public let commandPalettePanel: CommandPalettePanel

    public private(set) var sessionState: PanelSessionState = .closed

    private var paletteCommandGate: GalleyPaletteCommandGate
    private var fallbackBuiltMainMenu: BuiltMainMenu?
    private var isUsingOverrideQuickSwitcherIndex = false
    nonisolated(unsafe) private var outsideClickMonitor: Any?

    public var isPaletteActive: Bool {
        sessionState.isOpen
    }

    public var paletteWindow: NSWindow? {
        switch sessionState {
        case .closed:
            return nil
        case .open(let kind, _):
            switch kind {
            case .quickSwitcher:
                return quickSwitcherPanel.window
            case .commandPalette:
                return commandPalettePanel.window
            }
        }
    }

    public var activeBuiltMainMenu: BuiltMainMenu {
        if let inputCoordinator {
            return inputCoordinator.builtMainMenu
        }
        if let fallbackBuiltMainMenu {
            return fallbackBuiltMainMenu
        }
        let built = MainMenuBuilder.build(registry: .default)
        fallbackBuiltMainMenu = built
        return built
    }

    public init(
        windowController: MainWindowController? = nil,
        searchStore: WorkspaceFuzzySearchStore = WorkspaceFuzzySearchStore(),
        validationEngine: CommandPaletteValidationEngine = CommandPaletteValidationEngine()
    ) {
        self.windowController = windowController
        self.searchStore = searchStore
        self.validationEngine = validationEngine
        self.quickSwitcherPanel = QuickSwitcherPanel(searchStore: searchStore)
        self.commandPalettePanel = CommandPalettePanel()
        self.paletteCommandGate = GalleyPaletteCommandGate(registry: .default)

        super.init()

        quickSwitcherPanel.window.delegate = paletteCommandGate
        commandPalettePanel.window.delegate = paletteCommandGate

        quickSwitcherPanel.onSelectRow = { [weak self] row in
            self?.handleQuickSwitcherSelection(row)
        }
        quickSwitcherPanel.onDismiss = { [weak self] in
            self?.dismissActivePanel(restoreFocus: true)
        }

        commandPalettePanel.onExecuteCommand = { [weak self] descriptor in
            self?.handleCommandPaletteExecution(descriptor)
        }
        commandPalettePanel.onDismiss = { [weak self] in
            self?.dismissActivePanel(restoreFocus: true)
        }
    }

    deinit {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    public func attachInputCoordinator(_ coordinator: GalleyInputCoordinator) {
        inputCoordinator = coordinator
        paletteCommandGate = GalleyPaletteCommandGate(registry: coordinator.registry)
        quickSwitcherPanel.window.delegate = paletteCommandGate
        commandPalettePanel.window.delegate = paletteCommandGate

        if coordinator.paletteFocusSource == nil {
            coordinator.paletteFocusSource = self
        }
        if coordinator.onOpenQuickSwitcher == nil {
            coordinator.onOpenQuickSwitcher = { [weak self] in
                self?.windowController?.openQuickSwitcher(nil)
            }
        }
        if coordinator.onOpenCommandPalette == nil {
            coordinator.onOpenCommandPalette = { [weak self] in
                self?.windowController?.openCommandPalette(nil)
            }
        }
    }

    public func detachInputCoordinator(ifMatches candidate: GalleyInputCoordinator? = nil) {
        if let candidate, inputCoordinator !== candidate {
            return
        }
        if let coordinator = inputCoordinator, coordinator.paletteFocusSource === self {
            coordinator.paletteFocusSource = nil
        }
        inputCoordinator = nil
        paletteCommandGate = GalleyPaletteCommandGate(registry: .default)
        quickSwitcherPanel.window.delegate = paletteCommandGate
        commandPalettePanel.window.delegate = paletteCommandGate
    }

    public func presentQuickSwitcher(
        now: TimeInterval = Date().timeIntervalSinceReferenceDate,
        overrideIndex: FuzzyIndex? = nil
    ) {
        guard let controller = windowController else {
            return
        }
        if overrideIndex == nil && controller.workspaces.isEmpty {
            return
        }

        let priorFocus = captureOrReusePriorFocus()
        hideOpenPanelWindowIfNeeded(keeping: .quickSwitcher)

        isUsingOverrideQuickSwitcherIndex = overrideIndex != nil
        let registry = activeBuiltMainMenu.registry
        quickSwitcherPanel.configureShortcutBadge(
            chord: registry.effectiveChord(for: .openQuickSwitcher)
        )

        if let overrideIndex {
            let workspaceId = controller.activeWorkspaceId
            let frecency = workspaceId.map { searchStore.frecencyTracker(for: $0) } ?? FrecencyTracker()
            let metadata = workspaceId.map { searchStore.visitMetadata(for: $0) } ?? [:]
            quickSwitcherPanel.configureSearchSource(
                .directIndex(index: overrideIndex, frecency: frecency, visitMetadata: metadata)
            )
        } else if let workspaceId = controller.activeWorkspaceId,
                  let snapshot = controller.worktreeSnapshot
        {
            quickSwitcherPanel.configureSearchSource(
                .workspace(workspaceId: workspaceId, snapshot: snapshot)
            )
        } else if controller.activeWorkspace?.isReadingTree == true {
            quickSwitcherPanel.configureSearchSource(.unreadFolder)
        } else if let fileURL = controller.activeFileURL {
            let singleIndex = FuzzyIndex(paths: [fileURL.lastPathComponent])
            let workspaceId = controller.activeWorkspaceId
            let frecency = workspaceId.map { searchStore.frecencyTracker(for: $0) } ?? FrecencyTracker()
            let metadata = workspaceId.map { searchStore.visitMetadata(for: $0) } ?? [:]
            quickSwitcherPanel.configureSearchSource(
                .directIndex(index: singleIndex, frecency: frecency, visitMetadata: metadata)
            )
        } else {
            quickSwitcherPanel.configureSearchSource(.none)
        }

        sessionState = .open(kind: .quickSwitcher, priorFocus: priorFocus)
        quickSwitcherPanel.resetTransientQuery()
        presentPanelWindow(quickSwitcherPanel.window, over: controller.window)
        quickSwitcherPanel.updateQuery("", now: now)
        quickSwitcherPanel.window.makeFirstResponder(quickSwitcherPanel.searchField)
        installOutsideClickMonitor()
    }

    public func presentCommandPalette(evaluateCurrentActiveContext: Bool = false) {
        guard let controller = windowController else {
            return
        }

        let wasAlreadyOpen = sessionState.isOpen
        let priorFocus = captureOrReusePriorFocus()

        let snapshot: CommandPaletteValidationSnapshot
        if wasAlreadyOpen {
            snapshot = evaluateCurrentCommandPaletteSnapshot()
            hideOpenPanelWindowIfNeeded(keeping: .commandPalette)
            sessionState = .open(kind: .commandPalette, priorFocus: priorFocus)
            commandPalettePanel.resetTransientQuery()
            commandPalettePanel.applyValidationSnapshot(snapshot)
            presentPanelWindow(commandPalettePanel.window, over: controller.window)
        } else if evaluateCurrentActiveContext {
            sessionState = .open(kind: .commandPalette, priorFocus: priorFocus)
            commandPalettePanel.resetTransientQuery()
            presentPanelWindow(commandPalettePanel.window, over: controller.window)
            snapshot = evaluateCurrentCommandPaletteSnapshot()
            commandPalettePanel.applyValidationSnapshot(snapshot)
        } else {
            snapshot = evaluateCurrentCommandPaletteSnapshot()
            sessionState = .open(kind: .commandPalette, priorFocus: priorFocus)
            commandPalettePanel.resetTransientQuery()
            commandPalettePanel.applyValidationSnapshot(snapshot)
            presentPanelWindow(commandPalettePanel.window, over: controller.window)
        }

        commandPalettePanel.window.makeFirstResponder(commandPalettePanel.searchField)
        installOutsideClickMonitor()
    }

    public func evaluateCurrentCommandPaletteSnapshot(
        application: NSApplication = .shared
    ) -> CommandPaletteValidationSnapshot {
        let controller = windowController
        let indexedCount = searchStore.indexedPathCount(
            for: controller?.activeWorkspaceId,
            snapshot: controller?.worktreeSnapshot
        )
        return validationEngine.evaluate(
            builtMainMenu: activeBuiltMainMenu,
            windowController: controller,
            inputCoordinator: inputCoordinator,
            paletteWindow: paletteWindow,
            isPaletteActive: isPaletteActive,
            indexedPathCount: indexedCount,
            application: application
        )
    }

    public func dismissActivePanel(restoreFocus: Bool = true) {
        removeOutsideClickMonitor()

        guard case .open(let kind, let priorFocus) = sessionState else {
            return
        }

        let closingWindow: FloatingPanelWindow
        switch kind {
        case .quickSwitcher:
            quickSwitcherPanel.resetTransientQuery()
            closingWindow = quickSwitcherPanel.window
        case .commandPalette:
            commandPalettePanel.resetTransientQuery()
            closingWindow = commandPalettePanel.window
        }

        if let parent = closingWindow.parent {
            parent.removeChildWindow(closingWindow)
        }
        closingWindow.orderOut(nil)
        sessionState = .closed

        if restoreFocus {
            restorePriorFocus(priorFocus)
        }
    }

    public func closePanels() {
        dismissActivePanel(restoreFocus: false)
        quickSwitcherPanel.window.close()
        commandPalettePanel.window.close()
    }

    public func recordFileVisit(
        relativePath: String,
        workspaceId: WorkspaceID,
        at timestamp: TimeInterval = Date().timeIntervalSinceReferenceDate
    ) {
        searchStore.recordVisit(path: relativePath, workspaceId: workspaceId, at: timestamp)
    }

    public func invalidateSearchIndex(for workspaceId: WorkspaceID) {
        searchStore.invalidate(workspaceId: workspaceId)
    }

    /// Fills a Quick Switcher that was opened before the folder was read.
    func treeWasRead() {
        guard case .open(.quickSwitcher, _) = sessionState,
              case .unreadFolder = quickSwitcherPanel.searchSource,
              let workspaceId = windowController?.activeWorkspaceId,
              let snapshot = windowController?.worktreeSnapshot
        else {
            return
        }
        quickSwitcherPanel.configureSearchSource(.workspace(workspaceId: workspaceId, snapshot: snapshot))
        quickSwitcherPanel.updateQuery(quickSwitcherPanel.searchField.stringValue)
    }

    public func removeWorkspaceState(for workspaceId: WorkspaceID) {
        searchStore.remove(workspaceId: workspaceId)
    }

    private func handleQuickSwitcherSelection(_ row: QuickSwitcherRowModel) {
        guard let controller = windowController else {
            dismissActivePanel(restoreFocus: false)
            return
        }

        let visitTimestamp = quickSwitcherPanel.lastQueryTimestamp
        let workspaceId = controller.activeWorkspaceId
        let rootURL = controller.workspaceRootURL
        let usedOverrideIndex = isUsingOverrideQuickSwitcherIndex
        isUsingOverrideQuickSwitcherIndex = false

        dismissActivePanel(restoreFocus: false)

        if let rootURL {
            let targetURL = rootURL.appendingPathComponent(row.relativePath).standardizedFileURL
            if !usedOverrideIndex || FileManager.default.fileExists(atPath: targetURL.path(percentEncoded: false)) {
                do {
                    try controller.openFile(
                        atRelativePath: row.relativePath,
                        visitTimestamp: visitTimestamp
                    )
                    return
                } catch {
                    if let workspaceId {
                        searchStore.recordVisit(
                            path: row.relativePath,
                            workspaceId: workspaceId,
                            at: visitTimestamp
                        )
                    }
                    controller.onError?(error)
                    return
                }
            }
        }

        if let workspaceId {
            searchStore.recordVisit(
                path: row.relativePath,
                workspaceId: workspaceId,
                at: visitTimestamp
            )
        }
    }

    private func handleCommandPaletteExecution(_ descriptor: CommandDescriptor) {
        guard commandPalettePanel.validationSnapshot.isEnabled(descriptor.id) else {
            return
        }

        let builtMenu = activeBuiltMainMenu
        dismissActivePanel(restoreFocus: true)

        let action = Selector(descriptor.selectorName)
        let menuItem = builtMenu.menuItem(for: descriptor.id)
            ?? NSMenuItem(title: descriptor.title, action: action, keyEquivalent: "")

        guard let target = validationEngine.resolveTarget(
            for: action,
            explicitTarget: menuItem.target,
            sender: menuItem,
            mainWindow: windowController?.window,
            paletteWindow: nil,
            isPaletteActive: false,
            application: .shared
        ),
              validationEngine.validate(target: target, for: menuItem)
        else {
            return
        }

        _ = NSApplication.shared.sendAction(action, to: target, from: menuItem)
    }

    private func captureOrReusePriorFocus() -> FocusRestoreSnapshot {
        if case .open(_, let existingPrior) = sessionState {
            return existingPrior
        }
        let mainWindow = windowController?.window
        let focusContext: FocusContext
        if let inputCoordinator {
            focusContext = inputCoordinator.currentFocusContext()
        } else if windowController?.workspaces.isEmpty != false {
            focusContext = .emptyWorkspace
        } else {
            focusContext = .editor
        }
        return FocusRestoreSnapshot(
            window: mainWindow,
            firstResponder: mainWindow?.firstResponder,
            focusContext: focusContext
        )
    }

    private func hideOpenPanelWindowIfNeeded(keeping nextKind: ActivePanelKind) {
        guard case .open(let currentKind, _) = sessionState, currentKind != nextKind else {
            return
        }
        let outgoingWindow: FloatingPanelWindow
        switch currentKind {
        case .quickSwitcher:
            quickSwitcherPanel.resetTransientQuery()
            outgoingWindow = quickSwitcherPanel.window
        case .commandPalette:
            commandPalettePanel.resetTransientQuery()
            outgoingWindow = commandPalettePanel.window
        }
        if let parent = outgoingWindow.parent {
            parent.removeChildWindow(outgoingWindow)
        }
        outgoingWindow.orderOut(nil)
    }

    private func presentPanelWindow(_ panelWindow: FloatingPanelWindow, over parentWindow: NSWindow?) {
        let parentFrame = parentWindow?.frame ?? MainWindowController.defaultWindowRect
        if panelWindow === quickSwitcherPanel.window {
            quickSwitcherPanel.configureLayout(forParentFrame: parentFrame)
        } else {
            commandPalettePanel.configureLayout(forParentFrame: parentFrame)
        }

        if let parentWindow {
            if panelWindow.parent !== parentWindow {
                panelWindow.parent?.removeChildWindow(panelWindow)
                parentWindow.addChildWindow(panelWindow, ordered: .above)
            }
        }
        panelWindow.makeKeyAndOrderFront(nil)
    }

    private func restorePriorFocus(_ priorFocus: FocusRestoreSnapshot) {
        guard let targetWindow = priorFocus.window ?? windowController?.window else {
            return
        }
        targetWindow.makeKey()

        if let responder = priorFocus.firstResponder {
            if let view = responder as? NSView {
                if view.window === targetWindow && !view.isHiddenOrHasHiddenAncestor {
                    targetWindow.makeFirstResponder(view)
                    return
                }
            } else if responder === targetWindow {
                targetWindow.makeFirstResponder(targetWindow)
                return
            }
        }

        if let controller = windowController, !controller.workspaces.isEmpty {
            targetWindow.makeFirstResponder(controller.editorController.textView)
        } else {
            targetWindow.makeFirstResponder(targetWindow)
        }
    }

    private func installOutsideClickMonitor() {
        guard outsideClickMonitor == nil else {
            return
        }
        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleMouseDownEvent(event)
            }
            return event
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    private func handleMouseDownEvent(_ event: NSEvent) {
        guard let activeWindow = paletteWindow else {
            return
        }
        if event.window === activeWindow {
            return
        }
        dismissActivePanel(restoreFocus: true)
    }
}
