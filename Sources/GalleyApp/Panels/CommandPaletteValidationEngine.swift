import AppKit
import Foundation
import GalleyCore

@MainActor
public final class CommandPaletteValidationEngine {
    public init() {}

    public func evaluate(
        builtMainMenu: BuiltMainMenu,
        windowController: MainWindowController?,
        inputCoordinator: GalleyInputCoordinator?,
        paletteWindow: NSWindow?,
        isPaletteActive: Bool,
        indexedPathCount: Int = 0,
        application: NSApplication = .shared
    ) -> CommandPaletteValidationSnapshot {
        let mainWindow = windowController?.window
        let focusContext = resolvedFocusContext(
            windowController: windowController,
            inputCoordinator: inputCoordinator,
            isPaletteActive: isPaletteActive
        )
        let textView = windowController?.editorController.textView
        let hasMarkedText = textView?.hasMarkedText() ?? false
        let hasSelection = (textView?.selectedRange().length ?? 0) > 0
        let hasLinkAtCaret = textView?.linkAtCaret != nil
        let hasConflict = windowController?.hasDocumentConflict ?? false
        let openWorkspaceCount = windowController?.workspaces.count ?? 0
        let hasActiveDocument = windowController?.hasOpenDocument ?? false
        let chromeMode = windowController?.layoutState.mode ?? .technicalIDE
        let livePathReferencePreview = Self.computePathReferencePreview(
            windowController: windowController,
            focusContext: focusContext,
            hasActiveDocument: hasActiveDocument
        )

        let workspaceTitles = Dictionary(
            uniqueKeysWithValues: zip(CommandId.workspaceSlots, windowController?.workspaceCoordinator.titles ?? [])
        )
        let descriptors = builtMainMenu.registry.allDescriptors
        var rows: [CommandPaletteRowModel] = []
        rows.reserveCapacity(descriptors.count)

        for descriptor in descriptors {
            let isEnabled = validateCommandItem(
                commandId: descriptor.id,
                builtMainMenu: builtMainMenu,
                mainWindow: mainWindow,
                paletteWindow: paletteWindow,
                isPaletteActive: isPaletteActive,
                application: application
            )
            let disabledReason = isEnabled
                ? nil
                : Self.disabledReason(
                    for: descriptor,
                    focusContext: focusContext,
                    hasActiveDocument: hasActiveDocument,
                    hasSelection: hasSelection,
                    hasLinkAtCaret: hasLinkAtCaret,
                    hasConflict: hasConflict,
                    hasMarkedText: hasMarkedText,
                    openWorkspaceCount: openWorkspaceCount
                )
            let subtitle = Self.subtitle(
                for: descriptor,
                windowController: windowController,
                chromeMode: chromeMode,
                indexedPathCount: indexedPathCount,
                livePathReferencePreview: livePathReferencePreview
            )
            let showChangedBadge = isEnabled && hasConflict && descriptor.id == .reloadFromDisk

            rows.append(
                CommandPaletteRowModel(
                    descriptor: descriptor,
                    title: workspaceTitles[descriptor.id],
                    isEnabled: isEnabled,
                    disabledReason: disabledReason,
                    subtitle: subtitle,
                    showChangedBadge: showChangedBadge
                )
            )
        }

        return CommandPaletteValidationSnapshot(
            focusContext: focusContext,
            items: rows
        )
    }

    public func validateMenuItems(
        _ builtMainMenu: BuiltMainMenu,
        mainWindow: NSWindow?,
        paletteWindow: NSWindow?,
        isPaletteActive: Bool,
        application: NSApplication = .shared
    ) -> [CommandId: Bool] {
        var states: [CommandId: Bool] = [:]
        states.reserveCapacity(builtMainMenu.registry.allDescriptors.count)

        if Self.canUseLiveAppKitMenuValidation(
            mainWindow: mainWindow,
            paletteWindow: paletteWindow,
            isPaletteActive: isPaletteActive,
            application: application
        ) {
            Self.updateMenuRecursively(builtMainMenu.mainMenu)
            for descriptor in builtMainMenu.registry.allDescriptors {
                states[descriptor.id] = builtMainMenu.menuItem(for: descriptor.id)?.isEnabled ?? false
            }
            return states
        }

        for descriptor in builtMainMenu.registry.allDescriptors {
            states[descriptor.id] = validateCommandItem(
                commandId: descriptor.id,
                builtMainMenu: builtMainMenu,
                mainWindow: mainWindow,
                paletteWindow: paletteWindow,
                isPaletteActive: isPaletteActive,
                application: application
            )
        }
        return states
    }

    public func validateCommandItem(
        commandId: CommandId,
        builtMainMenu: BuiltMainMenu,
        mainWindow: NSWindow?,
        paletteWindow: NSWindow?,
        isPaletteActive: Bool,
        application: NSApplication = .shared
    ) -> Bool {
        guard let item = builtMainMenu.menuItem(for: commandId),
              let action = item.action
        else {
            return false
        }
        guard let target = resolveTarget(
            for: action,
            explicitTarget: item.target,
            sender: item,
            mainWindow: mainWindow,
            paletteWindow: paletteWindow,
            isPaletteActive: isPaletteActive,
            application: application
        ) else {
            return false
        }
        return validate(target: target, for: item)
    }

    public func resolveTarget(
        for action: Selector,
        explicitTarget: Any?,
        sender: Any?,
        mainWindow: NSWindow?,
        paletteWindow: NSWindow?,
        isPaletteActive: Bool,
        application: NSApplication = .shared
    ) -> Any? {
        if Self.canUseLiveAppKitMenuValidation(
            mainWindow: mainWindow,
            paletteWindow: paletteWindow,
            isPaletteActive: isPaletteActive,
            application: application
        ) {
            return application.target(forAction: action, to: explicitTarget, from: sender)
        }

        if let explicitTarget {
            return (explicitTarget as AnyObject).responds(to: action) ? explicitTarget : nil
        }

        if isPaletteActive,
           let paletteWindow,
           let found = Self.findResponder(in: paletteWindow, respondingTo: action)
        {
            return found
        }

        if let mainWindow,
           let found = Self.findResponder(in: mainWindow, respondingTo: action)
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

    public func validate(target: Any, for item: NSMenuItem) -> Bool {
        if let validator = target as? any NSUserInterfaceValidations {
            return validator.validateUserInterfaceItem(item)
        }
        if let menuValidator = target as? any NSMenuItemValidation {
            return menuValidator.validateMenuItem(item)
        }
        return true
    }

    public static func filter(
        snapshot: CommandPaletteValidationSnapshot,
        query: String
    ) -> [CommandPaletteRowModel] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let enabled = snapshot.items.filter(\.isEnabled)
            let disabled = snapshot.items.filter { !$0.isEnabled }
            return enabled + disabled
        }

        struct ScoredCommand {
            let row: CommandPaletteRowModel
            let score: Int
            let originalIndex: Int
        }

        var scored: [ScoredCommand] = []
        scored.reserveCapacity(snapshot.items.count)

        for (index, item) in snapshot.items.enumerated() {
            if let match = scoreRow(item, query: trimmed) {
                scored.append(
                    ScoredCommand(
                        row: item.withTitleHighlights(match.titleHighlights),
                        score: match.score,
                        originalIndex: index
                    )
                )
            }
        }

        scored.sort { lhs, rhs in
            if lhs.row.isEnabled != rhs.row.isEnabled {
                return lhs.row.isEnabled && !rhs.row.isEnabled
            }
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.originalIndex < rhs.originalIndex
        }

        return scored.map(\.row)
    }

    private struct CommandMatchScore {
        let score: Int
        let titleHighlights: [NSRange]
    }

    private static func scoreRow(_ row: CommandPaletteRowModel, query: String) -> CommandMatchScore? {
        let title = row.title
        let lowerQuery = query.lowercased()
        let lowerTitle = title.lowercased()

        if let exactRange = rangeOfSubstring(lowerQuery, in: title) {
            let bonus: Int
            if exactRange.location == 0 {
                bonus = lowerTitle == lowerQuery ? 1_000 : 850
            } else if isWordBoundary(atUTF16Offset: exactRange.location, in: title) {
                bonus = 700
            } else {
                bonus = 550
            }
            let lengthPenalty = max(0, title.utf16.count - exactRange.length)
            return CommandMatchScore(score: bonus - lengthPenalty, titleHighlights: [exactRange])
        }

        if let fuzzy = fuzzyMatchTitle(title: title, query: lowerQuery) {
            return CommandMatchScore(score: 300 + fuzzy.score, titleHighlights: fuzzy.ranges)
        }

        let lowerCategory = row.categoryDisplayName.lowercased()
        if lowerCategory.contains(lowerQuery) {
            return CommandMatchScore(score: 180, titleHighlights: [])
        }

        let lowerSubtitle = row.subtitle.lowercased()
        if lowerSubtitle.contains(lowerQuery) {
            return CommandMatchScore(score: 120, titleHighlights: [])
        }

        return nil
    }

    private static func rangeOfSubstring(_ lowerNeedle: String, in haystack: String) -> NSRange? {
        guard !lowerNeedle.isEmpty else {
            return nil
        }
        let nsHaystack = haystack as NSString
        let found = nsHaystack.range(
            of: lowerNeedle,
            options: [.caseInsensitive, .diacriticInsensitive]
        )
        guard found.location != NSNotFound, found.length > 0 else {
            return nil
        }
        return found
    }

    private static func isWordBoundary(atUTF16Offset offset: Int, in text: String) -> Bool {
        guard offset > 0 else {
            return true
        }
        let nsText = text as NSString
        let prev = nsText.character(at: offset - 1)
        return prev == 0x20 || prev == 0x2D || prev == 0x5F || prev == 0x2F
    }

    private static func fuzzyMatchTitle(
        title: String,
        query lowerQuery: String
    ) -> (score: Int, ranges: [NSRange])? {
        let queryScalars = Array(lowerQuery.unicodeScalars.filter { !CharacterSet.whitespaces.contains($0) })
        guard !queryScalars.isEmpty else {
            return nil
        }

        struct TitleScalar {
            let lowerScalar: UnicodeScalar
            let utf16Location: Int
            let utf16Length: Int
            let isWordStart: Bool
        }

        var titleScalars: [TitleScalar] = []
        titleScalars.reserveCapacity(title.unicodeScalars.count)
        var utf16Offset = 0
        var prevWasBoundary = true

        for scalar in title.unicodeScalars {
            let lower = String(scalar).lowercased().unicodeScalars.first ?? scalar
            let utf16Len = scalar.utf16.count
            let isUpper = CharacterSet.uppercaseLetters.contains(scalar)
            let isStart = prevWasBoundary || isUpper
            titleScalars.append(
                TitleScalar(
                    lowerScalar: lower,
                    utf16Location: utf16Offset,
                    utf16Length: utf16Len,
                    isWordStart: isStart
                )
            )
            utf16Offset += utf16Len
            prevWasBoundary = scalar == " " || scalar == "-" || scalar == "_" || scalar == "/"
        }

        var matchedIndices: [Int] = []
        matchedIndices.reserveCapacity(queryScalars.count)

        var searchFrom = 0
        for qScalar in queryScalars {
            var foundBoundaryIndex: Int?
            var foundAnyIndex: Int?
            var i = searchFrom
            while i < titleScalars.count {
                if titleScalars[i].lowerScalar == qScalar {
                    if foundAnyIndex == nil {
                        foundAnyIndex = i
                    }
                    if titleScalars[i].isWordStart {
                        foundBoundaryIndex = i
                        break
                    }
                }
                i += 1
            }

            let chosen = foundBoundaryIndex ?? foundAnyIndex
            guard let matchedIndex = chosen else {
                return nil
            }
            matchedIndices.append(matchedIndex)
            searchFrom = matchedIndex + 1
        }

        var score = 0
        var ranges: [NSRange] = []
        ranges.reserveCapacity(matchedIndices.count)

        var previousIndex: Int?
        for idx in matchedIndices {
            let entry = titleScalars[idx]
            score += 12
            if entry.isWordStart {
                score += 24
            }
            if let prev = previousIndex {
                if idx == prev + 1 {
                    score += 18
                } else {
                    score -= min(10, idx - prev - 1)
                }
            } else if idx == 0 {
                score += 20
            }
            previousIndex = idx

            if let last = ranges.last, last.location + last.length == entry.utf16Location {
                ranges[ranges.count - 1] = NSRange(
                    location: last.location,
                    length: last.length + entry.utf16Length
                )
            } else {
                ranges.append(NSRange(location: entry.utf16Location, length: entry.utf16Length))
            }
        }

        return (score, ranges)
    }

    private func resolvedFocusContext(
        windowController: MainWindowController?,
        inputCoordinator: GalleyInputCoordinator?,
        isPaletteActive: Bool
    ) -> FocusContext {
        if let inputCoordinator {
            if inputCoordinator.hasExplicitFocusContextOverride() {
                return inputCoordinator.currentFocusContext()
            }
            if isPaletteActive {
                return .palette
            }
            return inputCoordinator.currentFocusContext()
        }

        if isPaletteActive {
            return .palette
        }

        guard let controller = windowController, !controller.workspaces.isEmpty else {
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

    private static func updateMenuRecursively(_ menu: NSMenu) {
        menu.update()
        for item in menu.items {
            if let submenu = item.submenu {
                updateMenuRecursively(submenu)
            }
        }
    }

    private static func canUseLiveAppKitMenuValidation(
        mainWindow: NSWindow?,
        paletteWindow: NSWindow?,
        isPaletteActive: Bool,
        application: NSApplication
    ) -> Bool {
        if isPaletteActive {
            guard let paletteWindow, application.keyWindow === paletteWindow else {
                return false
            }
            if let mainWindow {
                return application.mainWindow === mainWindow
            }
            return true
        }

        guard let mainWindow else {
            return application.keyWindow != nil || application.mainWindow != nil
        }
        return application.keyWindow === mainWindow || application.mainWindow === mainWindow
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
        if let controller = window.windowController, controller.responds(to: action) {
            return controller
        }
        if let delegate = window.delegate, (delegate as AnyObject).responds(to: action) {
            return delegate
        }
        return nil
    }

    private static func computePathReferencePreview(
        windowController: MainWindowController?,
        focusContext: FocusContext,
        hasActiveDocument: Bool
    ) -> String? {
        guard focusContext == .editor,
              hasActiveDocument,
              let controller = windowController
        else {
            return nil
        }
        let location: ClipboardDocumentLocation
        if let fileURL = controller.activeFileURL {
            location = ClipboardDocumentLocation.resolve(
                fileURL: fileURL,
                worktreeRootURL: controller.workspaceRootURL
            )
        } else {
            location = .standaloneFile(name: controller.fallbackDocumentTitle)
        }
        let engine = controller.editorController.documentState.engine
        let caret = controller.editorController.textView.selectedRange().location
        let clampedCaret = min(max(0, caret), engine.bridge.utf16CodeUnitCount)
        guard let caretUTF16 = UTF16CodeUnitOffset(exact: clampedCaret),
              let caretUTF8 = engine.bridge.utf8Offset(for: caretUTF16, in: engine.buffer)
        else {
            return nil
        }
        return ClipboardFormatter.formatPathAndHeadingReference(
            location: location,
            caretUTF8Offset: caretUTF8,
            symbols: controller.symbols
        )
    }

    private static func disabledReason(
        for descriptor: CommandDescriptor,
        focusContext: FocusContext,
        hasActiveDocument: Bool,
        hasSelection: Bool,
        hasLinkAtCaret: Bool,
        hasConflict: Bool,
        hasMarkedText: Bool,
        openWorkspaceCount: Int
    ) -> String {
        let rule = descriptor.enablementRule
        if !rule.allowedFocusContexts.contains(focusContext) {
            switch focusContext {
            case .palette:
                return "Disabled · palette focus"
            case .outline:
                return "Disabled · outline focus"
            case .emptyWorkspace:
                return "Disabled · empty workspace"
            case .editor:
                return "Disabled · editor focus"
            }
        }
        if rule.requiresUnmarkedIME && hasMarkedText {
            return "Disabled · IME active"
        }
        if (descriptor.id == .copyMarkdown || descriptor.id == .copyRenderedRichText) && !hasSelection {
            return "Disabled · no selection"
        }
        if descriptor.id == .followLink && !hasLinkAtCaret {
            return "Disabled · no link at caret"
        }
        if rule.requiresConflict && !hasConflict {
            return "Disabled · no conflict"
        }
        if rule.requiresActiveDocument && !hasActiveDocument {
            return "Disabled · no active document"
        }
        if rule.minimumOpenWorkspaces > 0 && openWorkspaceCount < rule.minimumOpenWorkspaces {
            if rule.minimumOpenWorkspaces == 1 {
                return "Disabled · empty workspace"
            }
            return "Disabled · requires \(rule.minimumOpenWorkspaces) workspaces"
        }
        return "Disabled"
    }

    private static let integerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        return formatter
    }()

    private static func subtitle(
        for descriptor: CommandDescriptor,
        windowController: MainWindowController?,
        chromeMode: EditorChromeMode,
        indexedPathCount: Int,
        livePathReferencePreview: String?
    ) -> String {
        switch descriptor.id {
        case .openQuickSwitcher:
            if indexedPathCount > 0 {
                let countString = integerFormatter.string(from: NSNumber(value: indexedPathCount))
                    ?? "\(indexedPathCount)"
                let pathWord = indexedPathCount == 1 ? "path" : "paths"
                return "Fuzzy jump across \(countString) indexed repo \(pathWord)"
            }
            return "Fuzzy jump across indexed workspace paths"
        case .openCommandPalette:
            return "Search and run commands"
        case .followLink:
            return "Open the link at the caret"
        case .findInDocument:
            return "Search this document"
        case .findAndReplaceInDocument:
            return "Search this document and replace matches"
        case .findNextMatch:
            return "Select the next match"
        case .findPreviousMatch:
            return "Select the previous match"
        case .newFile:
            return "Start an untitled Markdown document"
        case .saveDocument:
            if let fileName = windowController?.activeFileURL?.lastPathComponent, !fileName.isEmpty {
                return "Save \(fileName) losslessly to disk"
            }
            return "Choose where to save this document"
        case .saveDocumentAs:
            return "Save under a new name or in another folder"
        case .copyMarkdown:
            return "Copy raw Markdown source of current selection"
        case .copyRenderedRichText:
            return "Copy styled RTF + HTML for email or Docs"
        case .copyPathAndHeadingReference:
            if let livePathReferencePreview, !livePathReferencePreview.isEmpty {
                return livePathReferencePreview
            }
            return "Copy repo-relative path and active heading anchor"
        case .pasteAsIs:
            return "Paste without fitting the text into the list, quote or code block"
        case .toggleBold:
            return "Turn ** on or off for the selection or at the caret"
        case .toggleItalic:
            return "Turn * on or off for the selection or at the caret"
        case .toggleStrikethrough:
            return "Turn ~~ on or off for the selection or at the caret"
        case .toggleInlineCode:
            return "Turn backticks on or off for the selection or at the caret"
        case .insertLink:
            return "Link the selection, to the copied URL if there is one"
        case .toggleTaskCheckbox:
            return "Check or uncheck the task, or make the line a task"
        case .toggleOutline:
            switch chromeMode {
            case .technicalIDE:
                return "Show or hide the document outline sidebar"
            case .monospaceWriter:
                return "Show or hide the floating document outline popover"
            }
        case .toggleViewMode:
            switch chromeMode {
            case .technicalIDE:
                return "Switch to Monospace Writer mode"
            case .monospaceWriter:
                return "Switch to Technical IDE mode"
            }
        case .setAppearanceSystem:
            return "Follow macOS Light or Dark appearance automatically"
        case .setAppearanceLight:
            return "Use Light appearance across editor, chrome, and panels"
        case .setAppearanceDark:
            return "Use Dark appearance across editor, chrome, and panels"
        case .selectWorkspace1, .selectWorkspace2, .selectWorkspace3,
             .selectWorkspace4, .selectWorkspace5, .selectWorkspace6,
             .selectWorkspace7, .selectWorkspace8, .selectWorkspace9:
            let slot = workspaceSlot(for: descriptor.id)
            if let slot,
               let workspaces = windowController?.workspaces,
               workspaces.indices.contains(slot - 1)
            {
                let name = workspaces[slot - 1].workspaceRootURL?.lastPathComponent
                    ?? workspaces[slot - 1].activeFileURL?.lastPathComponent
                    ?? workspaces[slot - 1].fallbackDocumentTitle
                return "Switch to workspace \(slot) (\(name))"
            }
            return "Switch to workspace slot \(slot ?? 1)"
        case .previousWorkspace:
            return "Switch to previous open workspace"
        case .nextWorkspace:
            return "Switch to next open workspace"
        case .closeWorkspace:
            return "Close active workspace session"
        case .reloadFromDisk:
            return "Replace dirty buffer with external file changes"
        case .keepMyEdits:
            return "Dismiss disk conflict and keep in-memory edits"
        case .viewConflictDiff:
            return "Inspect unified diff between disk and in-memory buffer"
        case .openFolder:
            return "Open a repository or folder workspace"
        case .openFile:
            return "Open a Markdown or plain-text file"
        }
    }

    private static func workspaceSlot(for id: CommandId) -> Int? {
        switch id {
        case .selectWorkspace1: return 1
        case .selectWorkspace2: return 2
        case .selectWorkspace3: return 3
        case .selectWorkspace4: return 4
        case .selectWorkspace5: return 5
        case .selectWorkspace6: return 6
        case .selectWorkspace7: return 7
        case .selectWorkspace8: return 8
        case .selectWorkspace9: return 9
        default: return nil
        }
    }
}
