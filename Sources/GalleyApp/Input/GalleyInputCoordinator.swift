import AppKit
import Foundation
import GalleyCore

@MainActor
public final class GalleyPaletteCommandGate: NSObject, NSWindowDelegate, NSUserInterfaceValidations {
    public let registry: CommandRegistry

    public init(registry: CommandRegistry = .default) {
        self.registry = registry
        super.init()
    }

    public func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard let action = item.action,
              let descriptor = registry.descriptor(forSelector: NSStringFromSelector(action))
        else {
            return false
        }
        return registry.isEnabled(descriptor.id, in: .palette)
    }

    @objc public func openQuickSwitcher(_ sender: Any?) {}
    @objc public func openCommandPalette(_ sender: Any?) {}
    @objc public func followLink(_ sender: Any?) {}
    @objc public func findInDocument(_ sender: Any?) {}
    @objc public func findAndReplaceInDocument(_ sender: Any?) {}
    @objc public func findNextMatch(_ sender: Any?) {}
    @objc public func findPreviousMatch(_ sender: Any?) {}
    @objc public func newFile(_ sender: Any?) {}
    @objc public func saveDocument(_ sender: Any?) {}
    @objc public func saveDocumentAs(_ sender: Any?) {}
    @objc public func copyMarkdown(_ sender: Any?) {}
    @objc public func copyRenderedRichText(_ sender: Any?) {}
    @objc public func copyPathAndHeadingReference(_ sender: Any?) {}
    @objc public func pasteAsIs(_ sender: Any?) {}
    @objc public func toggleBold(_ sender: Any?) {}
    @objc public func toggleItalic(_ sender: Any?) {}
    @objc public func toggleStrikethrough(_ sender: Any?) {}
    @objc public func toggleInlineCode(_ sender: Any?) {}
    @objc public func insertLink(_ sender: Any?) {}
    @objc public func toggleTaskCheckbox(_ sender: Any?) {}
    @objc public func toggleOutline(_ sender: Any?) {}
    @objc public func toggleViewMode(_ sender: Any?) {}
    @objc public func setAppearanceSystem(_ sender: Any?) {}
    @objc public func setAppearanceLight(_ sender: Any?) {}
    @objc public func setAppearanceDark(_ sender: Any?) {}
    @objc public func selectWorkspace1(_ sender: Any?) {}
    @objc public func selectWorkspace2(_ sender: Any?) {}
    @objc public func selectWorkspace3(_ sender: Any?) {}
    @objc public func selectWorkspace4(_ sender: Any?) {}
    @objc public func selectWorkspace5(_ sender: Any?) {}
    @objc public func selectWorkspace6(_ sender: Any?) {}
    @objc public func selectWorkspace7(_ sender: Any?) {}
    @objc public func selectWorkspace8(_ sender: Any?) {}
    @objc public func selectWorkspace9(_ sender: Any?) {}
    @objc public func previousWorkspace(_ sender: Any?) {}
    @objc public func nextWorkspace(_ sender: Any?) {}
    @objc public func closeWorkspace(_ sender: Any?) {}
    @objc public func reloadFromDisk(_ sender: Any?) {}
    @objc public func keepMyEdits(_ sender: Any?) {}
    @objc public func viewConflictDiff(_ sender: Any?) {}
}

@MainActor
public final class GalleyInputCoordinator: NSObject, NSWindowDelegate, NSMenuDelegate, NSUserInterfaceValidations,
    GalleyInputContextProviding
{
    public weak var windowController: MainWindowController?
    public let builtMainMenu: BuiltMainMenu
    public let router: OptionCInputRouter
    public let appearanceController: AppearanceController

    public var registry: CommandRegistry {
        builtMainMenu.registry
    }

    public var mainMenu: NSMenu {
        builtMainMenu.mainMenu
    }

    public weak var paletteFocusSource: (any GalleyPaletteFocusSource)?
    public var focusContextOverride: FocusContext?

    public var onOpenQuickSwitcher: (() -> Void)?
    public var onOpenCommandPalette: (() -> Void)?
    public var onOpenFile: (() -> Void)?
    public var onOpenFolder: (() -> Void)?
    /// Runs instead of closing the window when the user clicks its close button.
    public var onCloseWindow: (() -> Void)?

    nonisolated(unsafe) private var keyDownMonitor: Any?

    public init(
        builtMainMenu: BuiltMainMenu,
        defaultRegistry: CommandRegistry = .default,
        appearanceController: AppearanceController = .shared
    ) {
        self.builtMainMenu = builtMainMenu
        self.router = OptionCInputRouter(
            activeRegistry: builtMainMenu.registry,
            defaultRegistry: defaultRegistry
        )
        self.appearanceController = appearanceController
        super.init()
        syncAppearanceMenuItemStates()
    }

    deinit {
        if let monitor = keyDownMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    public func attach(to windowController: MainWindowController, installEventMonitor: Bool = true) {
        detach()
        self.windowController = windowController
        windowController.window?.delegate = self
        syncAppearanceMenuItemStates()
        builtMainMenu.workspaceMenu?.delegate = self
        syncWorkspaceMenu()

        if installEventMonitor {
            keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let consumed = MainActor.assumeIsolated {
                    self?.handleLocalKeyDownEvent(event) == nil
                }
                return consumed ? nil : event
            }
        }
    }

    public func detach() {
        if let monitor = keyDownMonitor {
            NSEvent.removeMonitor(monitor)
            keyDownMonitor = nil
        }
        if windowController?.window?.delegate === self {
            windowController?.window?.delegate = nil
        }
        windowController = nil
    }

    public func hasExplicitFocusContextOverride() -> Bool {
        focusContextOverride != nil
    }

    public func currentFocusContext() -> FocusContext {
        if let focusContextOverride {
            return focusContextOverride
        }
        if paletteFocusSource?.isPaletteActive == true {
            return .palette
        }
        if let keyWindow = NSApplication.shared.keyWindow,
           let attachedWindow = windowController?.window,
           keyWindow !== attachedWindow,
           keyWindow is NSPanel
        {
            return .palette
        }
        guard let controller = windowController else {
            return .emptyWorkspace
        }
        if controller.workspaces.isEmpty {
            return .emptyWorkspace
        }
        if let responderView = controller.window?.firstResponder as? NSView {
            let textView = controller.editorController.textView
            if responderView === textView || responderView.isDescendant(of: textView) {
                return .editor
            }
            if responderView.isDescendant(of: controller.documentSymbolsView)
                || responderView.isDescendant(of: controller.floatingOutlinePopoverView)
                || responderView.isDescendant(of: controller.worktreeSidebarView)
            {
                return .outline
            }
        }
        return .editor
    }

    public func currentClipboardDocumentContext() -> ClipboardDocumentContext {
        guard let controller = windowController else {
            return ClipboardDocumentContext(
                fileURL: nil,
                worktreeRootURL: nil,
                fallbackTitle: "Untitled",
                hasActiveDocument: false
            )
        }
        return ClipboardDocumentContext(
            fileURL: controller.activeFileURL,
            worktreeRootURL: controller.workspaceRootURL,
            fallbackTitle: controller.fallbackDocumentTitle,
            hasActiveDocument: controller.hasOpenDocument
        )
    }

    public func currentRuntimeState() -> CommandRuntimeState {
        let focusContext = currentFocusContext()
        guard let controller = windowController else {
            return CommandRuntimeState(
                focusContext: focusContext,
                hasActiveDocument: false,
                hasConflict: false,
                hasMarkedText: false,
                openWorkspaceCount: 0
            )
        }
        return CommandRuntimeState(
            focusContext: focusContext,
            hasActiveDocument: controller.hasOpenDocument,
            hasConflict: controller.hasDocumentConflict,
            hasMarkedText: controller.editorController.textView.hasMarkedText(),
            openWorkspaceCount: controller.workspaces.count
        )
    }

    public func validateCommand(_ commandId: CommandId) -> Bool {
        registry.isEnabled(commandId, in: currentRuntimeState())
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let onCloseWindow else {
            return true
        }
        onCloseWindow()
        return false
    }

    public func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard let action = item.action else {
            return false
        }
        if action == #selector(selectWorkspaceWithoutShortcut(_:)) {
            // Being in the second or a later place takes as many Workspaces as switching to the next one.
            return validateCommand(.nextWorkspace)
        }
        guard let descriptor = registry.descriptor(forSelector: NSStringFromSelector(action)) else {
            return false
        }
        if let menuItem = item as? NSMenuItem,
           let appearancePreference = AppearancePreference(commandId: descriptor.id)
        {
            menuItem.state = (appearanceController.preference == appearancePreference) ? .on : .off
        }
        return validateCommand(descriptor.id)
    }

    public func syncAppearanceMenuItemStates() {
        let activePreference = appearanceController.preference
        for preference in AppearancePreference.allCases {
            builtMainMenu.menuItem(for: preference.commandId)?.state =
                (preference == activePreference) ? .on : .off
        }
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === builtMainMenu.workspaceMenu {
            syncWorkspaceMenu()
        }
    }

    /// Gives every open Workspace an item with its name. Only the first nine have a shortcut.
    func syncWorkspaceMenu() {
        guard let menu = builtMainMenu.workspaceMenu, let controller = windowController else {
            return
        }
        let titles = controller.workspaceCoordinator.titles
        let activeIndex = controller.workspaceCoordinator.activeWorkspaceIndex
        let slots = CommandId.workspaceSlots.compactMap(builtMainMenu.menuItem(for:))
        for (index, item) in slots.enumerated() {
            item.isHidden = index >= titles.count
            item.title = index < titles.count ? titles[index] : registry.descriptor(for: CommandId.workspaceSlots[index]).title
            item.state = index == activeIndex ? .on : .off
        }
        // Two lines with nothing between them would look broken.
        if let first = slots.first, menu.index(of: first) > 0 {
            menu.items[menu.index(of: first) - 1].isHidden = titles.isEmpty
        }

        let withoutShortcut = menu.items.filter { $0.action == #selector(selectWorkspaceWithoutShortcut(_:)) }
        withoutShortcut.forEach(menu.removeItem)
        guard titles.count > slots.count, let last = slots.last else {
            return
        }
        for index in slots.count..<titles.count {
            let item = NSMenuItem(title: titles[index], action: #selector(selectWorkspaceWithoutShortcut(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = index == activeIndex ? .on : .off
            menu.insertItem(item, at: menu.index(of: last) + 1 + index - slots.count)
        }
    }

    @objc func selectWorkspaceWithoutShortcut(_ sender: NSMenuItem) {
        windowController?.selectWorkspaceAtIndexAction(sender.tag)
    }

    public func validateCommandViaResponderChain(
        _ commandId: CommandId,
        application: NSApplication = .shared
    ) -> Bool {
        guard let item = builtMainMenu.menuItem(for: commandId),
              let action = item.action
        else {
            return false
        }
        guard let target = resolveValidatedTarget(
            for: action,
            explicitTarget: item.target,
            sender: item,
            application: application
        ) else {
            return false
        }
        return Self.validate(target: target, for: item)
    }

    @discardableResult
    public func dispatchKeyEvent(
        _ event: NSEvent,
        menu overrideMenu: NSMenu? = nil,
        application: NSApplication = .shared
    ) -> Bool {
        let targetMenu = overrideMenu ?? mainMenu
        switch router.route(event: event) {
        case .passThroughToTextInputContext, .passThroughToAppKit:
            return false
        case .consumeSupersededDefaultChord:
            return true
        case .dispatchMenuCommand(let descriptor, let normalizedEvent):
            if event.isARepeat {
                return true
            }
            if isAttachedHierarchyActive(in: application) {
                _ = targetMenu.performKeyEquivalent(with: normalizedEvent)
                return true
            }
            dispatchHeadlessMenuCommand(
                descriptor: descriptor,
                normalizedEvent: normalizedEvent,
                in: targetMenu,
                application: application
            )
            return true
        }
    }

    public func handleLocalKeyDownEvent(_ event: NSEvent) -> NSEvent? {
        guard event.modifierFlags.contains(.command) else {
            return event
        }
        if let eventWindow = event.window {
            let matchesMain = eventWindow === windowController?.window
            let matchesPalette = paletteFocusSource?.paletteWindow != nil
                && eventWindow === paletteFocusSource?.paletteWindow
            guard matchesMain || matchesPalette else {
                return event
            }
        }
        return dispatchKeyEvent(event) ? nil : event
    }

    @objc public func openQuickSwitcher(_ sender: Any?) {
        guard validateCommand(.openQuickSwitcher) else {
            return
        }
        onOpenQuickSwitcher?()
    }

    @objc public func openCommandPalette(_ sender: Any?) {
        guard validateCommand(.openCommandPalette) else {
            return
        }
        onOpenCommandPalette?()
    }

    @objc public func newFile(_ sender: Any?) {
        guard validateCommand(.newFile) else {
            return
        }
        windowController?.newFile(sender)
    }

    @objc public func saveDocument(_ sender: Any?) {
        guard validateCommand(.saveDocument) else {
            return
        }
        windowController?.saveDocument(sender)
    }

    @objc public func saveDocumentAs(_ sender: Any?) {
        guard validateCommand(.saveDocumentAs) else {
            return
        }
        windowController?.saveDocumentAs(sender)
    }

    @objc public func findInDocument(_ sender: Any?) {
        guard validateCommand(.findInDocument) else {
            return
        }
        windowController?.editorController.find.open()
    }

    @objc public func findAndReplaceInDocument(_ sender: Any?) {
        guard validateCommand(.findAndReplaceInDocument) else {
            return
        }
        windowController?.editorController.find.open(showingReplace: true)
    }

    @objc public func findNextMatch(_ sender: Any?) {
        guard validateCommand(.findNextMatch) else {
            return
        }
        windowController?.editorController.find.step(.forward)
    }

    @objc public func findPreviousMatch(_ sender: Any?) {
        guard validateCommand(.findPreviousMatch) else {
            return
        }
        windowController?.editorController.find.step(.backward)
    }

    @objc public func toggleOutline(_ sender: Any?) {
        guard validateCommand(.toggleOutline) else {
            return
        }
        windowController?.toggleOutline(sender)
    }

    @objc public func toggleViewMode(_ sender: Any?) {
        guard validateCommand(.toggleViewMode) else {
            return
        }
        windowController?.toggleViewMode(sender)
    }

    @objc public func setAppearanceSystem(_ sender: Any?) {
        guard validateCommand(.setAppearanceSystem) else {
            return
        }
        appearanceController.setPreference(.system)
        syncAppearanceMenuItemStates()
    }

    @objc public func setAppearanceLight(_ sender: Any?) {
        guard validateCommand(.setAppearanceLight) else {
            return
        }
        appearanceController.setPreference(.light)
        syncAppearanceMenuItemStates()
    }

    @objc public func setAppearanceDark(_ sender: Any?) {
        guard validateCommand(.setAppearanceDark) else {
            return
        }
        appearanceController.setPreference(.dark)
        syncAppearanceMenuItemStates()
    }

    @objc public func selectWorkspace1(_ sender: Any?) {
        guard validateCommand(.selectWorkspace1) else {
            return
        }
        windowController?.selectWorkspace1(sender)
    }

    @objc public func selectWorkspace2(_ sender: Any?) {
        guard validateCommand(.selectWorkspace2) else {
            return
        }
        windowController?.selectWorkspace2(sender)
    }

    @objc public func selectWorkspace3(_ sender: Any?) {
        guard validateCommand(.selectWorkspace3) else {
            return
        }
        windowController?.selectWorkspace3(sender)
    }

    @objc public func selectWorkspace4(_ sender: Any?) {
        guard validateCommand(.selectWorkspace4) else {
            return
        }
        windowController?.selectWorkspace4(sender)
    }

    @objc public func selectWorkspace5(_ sender: Any?) {
        guard validateCommand(.selectWorkspace5) else {
            return
        }
        windowController?.selectWorkspace5(sender)
    }

    @objc public func selectWorkspace6(_ sender: Any?) {
        guard validateCommand(.selectWorkspace6) else {
            return
        }
        windowController?.selectWorkspace6(sender)
    }

    @objc public func selectWorkspace7(_ sender: Any?) {
        guard validateCommand(.selectWorkspace7) else {
            return
        }
        windowController?.selectWorkspace7(sender)
    }

    @objc public func selectWorkspace8(_ sender: Any?) {
        guard validateCommand(.selectWorkspace8) else {
            return
        }
        windowController?.selectWorkspace8(sender)
    }

    @objc public func selectWorkspace9(_ sender: Any?) {
        guard validateCommand(.selectWorkspace9) else {
            return
        }
        windowController?.selectWorkspace9(sender)
    }

    @objc public func previousWorkspace(_ sender: Any?) {
        guard validateCommand(.previousWorkspace) else {
            return
        }
        windowController?.previousWorkspace(sender)
    }

    @objc public func nextWorkspace(_ sender: Any?) {
        guard validateCommand(.nextWorkspace) else {
            return
        }
        windowController?.nextWorkspace(sender)
    }

    @objc public func closeWorkspace(_ sender: Any?) {
        guard validateCommand(.closeWorkspace) else {
            return
        }
        windowController?.closeWorkspace(sender)
    }

    @objc public func reloadFromDisk(_ sender: Any?) {
        guard validateCommand(.reloadFromDisk),
              let controller = windowController
        else {
            return
        }
        let editor = controller.editorController
        Task { @MainActor [weak controller, weak editor] in
            guard let editor else {
                return
            }
            do {
                _ = try await editor.reloadFromDisk()
            } catch {
                controller?.reloadFailed(error, in: editor)
            }
        }
    }

    @objc public func keepMyEdits(_ sender: Any?) {
        guard validateCommand(.keepMyEdits) else {
            return
        }
        windowController?.editorController.keepMyEdits()
    }

    @objc public func viewConflictDiff(_ sender: Any?) {
        guard validateCommand(.viewConflictDiff) else {
            return
        }
        windowController?.editorController.presentConflictDiffSheet()
    }

    @objc public func openFolder(_ sender: Any?) {
        guard validateCommand(.openFolder) else {
            return
        }
        onOpenFolder?()
    }

    @objc public func openFile(_ sender: Any?) {
        guard validateCommand(.openFile) else {
            return
        }
        onOpenFile?()
    }

    private func isAttachedHierarchyActive(in application: NSApplication) -> Bool {
        if let attachedWindow = windowController?.window,
           application.keyWindow === attachedWindow || application.mainWindow === attachedWindow
        {
            return true
        }
        if let paletteWindow = paletteFocusSource?.paletteWindow,
           application.keyWindow === paletteWindow
        {
            return true
        }
        return false
    }

    private func dispatchHeadlessMenuCommand(
        descriptor: CommandDescriptor,
        normalizedEvent: NSEvent,
        in menu: NSMenu,
        application: NSApplication
    ) {
        guard let item = Self.findMatchingMenuItem(
            in: menu,
            for: normalizedEvent,
            fallbackItem: builtMainMenu.menuItem(for: descriptor.id)
        ),
              let action = item.action,
              let target = resolveValidatedTarget(
                  for: action,
                  explicitTarget: item.target,
                  sender: item,
                  application: application
              ),
              Self.validate(target: target, for: item)
        else {
            return
        }
        _ = application.sendAction(action, to: target, from: item)
    }

    private func resolveValidatedTarget(
        for action: Selector,
        explicitTarget: Any?,
        sender: Any?,
        application: NSApplication
    ) -> Any? {
        if isAttachedHierarchyActive(in: application) {
            return application.target(forAction: action, to: explicitTarget, from: sender)
        }
        if let explicitTarget {
            return (explicitTarget as AnyObject).responds(to: action) ? explicitTarget : nil
        }
        if let paletteWindow = paletteFocusSource?.paletteWindow,
           paletteFocusSource?.isPaletteActive == true,
           let found = Self.findResponder(in: paletteWindow, respondingTo: action)
        {
            return found
        }
        if let window = windowController?.window,
           let found = Self.findResponder(in: window, respondingTo: action)
        {
            return found
        }
        if application.responds(to: action) {
            return application
        }
        if let delegate = application.delegate, (delegate as AnyObject).responds(to: action) {
            return delegate
        }
        return nil
    }

    private static func findResponder(in window: NSWindow, respondingTo action: Selector) -> Any? {
        var responder: NSResponder? = window.firstResponder
        var visited = Set<ObjectIdentifier>()
        while let current = responder {
            if !visited.insert(ObjectIdentifier(current)).inserted {
                break
            }
            if current.responds(to: action) {
                return current
            }
            if current === window {
                break
            }
            responder = current.nextResponder
        }
        if window.responds(to: action) {
            return window
        }
        if let delegate = window.delegate, (delegate as AnyObject).responds(to: action) {
            return delegate
        }
        if let controller = window.windowController, controller.responds(to: action) {
            return controller
        }
        return nil
    }

    private static func findMatchingMenuItem(
        in menu: NSMenu,
        for event: NSEvent,
        fallbackItem: NSMenuItem?
    ) -> NSMenuItem? {
        let targetEquivalent = event.charactersIgnoringModifiers ?? event.characters ?? ""
        let targetModifiers = event.modifierFlags.intersection(KeyEventTranslator.relevantModifiers)
        if let fallbackItem,
           !fallbackItem.keyEquivalent.isEmpty,
           fallbackItem.keyEquivalent == targetEquivalent,
           fallbackItem.keyEquivalentModifierMask.intersection(KeyEventTranslator.relevantModifiers) == targetModifiers
        {
            return fallbackItem
        }
        for item in menu.items {
            if let submenu = item.submenu,
               let match = findMatchingMenuItem(in: submenu, for: event, fallbackItem: nil)
            {
                return match
            }
            if !item.keyEquivalent.isEmpty,
               item.keyEquivalent == targetEquivalent,
               item.keyEquivalentModifierMask.intersection(KeyEventTranslator.relevantModifiers) == targetModifiers
            {
                return item
            }
        }
        return nil
    }

    private static func validate(target: Any, for item: NSMenuItem) -> Bool {
        if let validator = target as? any NSUserInterfaceValidations {
            return validator.validateUserInterfaceItem(item)
        }
        if let menuValidator = target as? any NSMenuItemValidation {
            return menuValidator.validateMenuItem(item)
        }
        return true
    }
}
