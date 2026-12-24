public enum CommandCategory: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case file
    case navigation
    case clipboard
    case editing
    case view
    case workspace
    case conflict
}

public struct CommandRuntimeState: Sendable, Equatable, Hashable {
    public var focusContext: FocusContext
    public var hasActiveDocument: Bool
    public var hasConflict: Bool
    public var hasMarkedText: Bool
    public var openWorkspaceCount: Int

    public init(
        focusContext: FocusContext,
        hasActiveDocument: Bool = false,
        hasConflict: Bool = false,
        hasMarkedText: Bool = false,
        openWorkspaceCount: Int = 0
    ) {
        self.focusContext = focusContext
        self.hasActiveDocument = hasActiveDocument
        self.hasConflict = hasConflict
        self.hasMarkedText = hasMarkedText
        self.openWorkspaceCount = openWorkspaceCount
    }
}

public struct CommandEnablementRule: Sendable, Equatable, Hashable {
    public let allowedFocusContexts: Set<FocusContext>
    public let requiresActiveDocument: Bool
    public let requiresConflict: Bool
    public let requiresUnmarkedIME: Bool
    public let minimumOpenWorkspaces: Int

    public init(
        allowedFocusContexts: Set<FocusContext>,
        requiresActiveDocument: Bool = false,
        requiresConflict: Bool = false,
        requiresUnmarkedIME: Bool = false,
        minimumOpenWorkspaces: Int = 0
    ) {
        self.allowedFocusContexts = allowedFocusContexts
        self.requiresActiveDocument = requiresActiveDocument
        self.requiresConflict = requiresConflict
        self.requiresUnmarkedIME = requiresUnmarkedIME
        self.minimumOpenWorkspaces = max(0, minimumOpenWorkspaces)
    }

    public func isSatisfied(in focusContext: FocusContext) -> Bool {
        allowedFocusContexts.contains(focusContext)
    }

    public func isSatisfied(in state: CommandRuntimeState) -> Bool {
        guard allowedFocusContexts.contains(state.focusContext) else {
            return false
        }
        if requiresActiveDocument && !state.hasActiveDocument {
            return false
        }
        if requiresConflict && !state.hasConflict {
            return false
        }
        if requiresUnmarkedIME && state.hasMarkedText {
            return false
        }
        if minimumOpenWorkspaces > 0 && state.openWorkspaceCount < minimumOpenWorkspaces {
            return false
        }
        return true
    }
}

public struct CommandDescriptor: Sendable, Equatable, Hashable {
    public let id: CommandId
    public let title: String
    public let category: CommandCategory
    public let selectorName: String
    public let defaultChord: KeyChord?
    public let effectiveChord: KeyChord?
    public let enablementRule: CommandEnablementRule

    public init(
        id: CommandId,
        title: String,
        category: CommandCategory,
        selectorName: String,
        defaultChord: KeyChord?,
        effectiveChord: KeyChord?,
        enablementRule: CommandEnablementRule
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.selectorName = selectorName
        self.defaultChord = defaultChord
        self.effectiveChord = effectiveChord
        self.enablementRule = enablementRule
    }
}

public struct CommandRegistry: Sendable, Equatable {
    public let allDescriptors: [CommandDescriptor]

    private let descriptorsById: [CommandId: CommandDescriptor]
    private let commandIdBySelector: [String: CommandId]
    private let commandIdByChord: [KeyChord: CommandId]

    public static let `default`: CommandRegistry = CommandRegistry(
        descriptors: defaultDescriptors()
    )

    private init(descriptors: [CommandDescriptor]) {
        var byId: [CommandId: CommandDescriptor] = [:]
        var bySelector: [String: CommandId] = [:]
        var byChord: [KeyChord: CommandId] = [:]

        for descriptor in descriptors {
            precondition(byId[descriptor.id] == nil)
            precondition(bySelector[descriptor.selectorName] == nil)
            byId[descriptor.id] = descriptor
            bySelector[descriptor.selectorName] = descriptor.id
            if let chord = descriptor.effectiveChord {
                precondition(byChord[chord] == nil)
                byChord[chord] = descriptor.id
            }
        }

        precondition(byId.count == CommandId.allCases.count)

        self.allDescriptors = CommandId.allCases.map { byId[$0]! }
        self.descriptorsById = byId
        self.commandIdBySelector = bySelector
        self.commandIdByChord = byChord
    }

    public static func == (lhs: CommandRegistry, rhs: CommandRegistry) -> Bool {
        lhs.allDescriptors == rhs.allDescriptors
    }

    public func descriptor(for id: CommandId) -> CommandDescriptor {
        descriptorsById[id]!
    }

    public func descriptor(forSelector selectorName: String) -> CommandDescriptor? {
        guard let id = commandIdBySelector[selectorName] else {
            return nil
        }
        return descriptorsById[id]
    }

    public func descriptor(forChord chord: KeyChord) -> CommandDescriptor? {
        guard let id = commandIdByChord[chord] else {
            return nil
        }
        return descriptorsById[id]
    }

    public func effectiveChord(for id: CommandId) -> KeyChord? {
        descriptor(for: id).effectiveChord
    }

    public func isEnabled(_ id: CommandId, in focusContext: FocusContext) -> Bool {
        descriptor(for: id).enablementRule.isSatisfied(in: focusContext)
    }

    public func isEnabled(_ id: CommandId, in state: CommandRuntimeState) -> Bool {
        descriptor(for: id).enablementRule.isSatisfied(in: state)
    }

    public func enabledCommands(in focusContext: FocusContext) -> [CommandDescriptor] {
        allDescriptors.filter { $0.enablementRule.isSatisfied(in: focusContext) }
    }

    public func enabledCommands(in state: CommandRuntimeState) -> [CommandDescriptor] {
        allDescriptors.filter { $0.enablementRule.isSatisfied(in: state) }
    }

    public func applying(
        overrides: [CommandId: KeyChord?]
    ) -> (registry: CommandRegistry, diagnostics: [KeymapDiagnostic]) {
        var resolvedChords: [CommandId: KeyChord?] = [:]
        var claimedBy: [KeyChord: CommandId] = [:]
        var diagnostics: [KeymapDiagnostic] = []

        for id in CommandId.allCases {
            guard let overrideEntry = overrides[id] else {
                continue
            }
            guard let desiredChord = overrideEntry else {
                resolvedChords[id] = .some(nil)
                continue
            }
            if let existingCommand = claimedBy[desiredChord] {
                diagnostics.append(
                    KeymapDiagnostic(
                        severity: .warning,
                        reason: .duplicateChordOverride(
                            command: id,
                            existingCommand: existingCommand,
                            chord: desiredChord
                        )
                    )
                )
            } else {
                resolvedChords[id] = desiredChord
                claimedBy[desiredChord] = id
            }
        }

        for id in CommandId.allCases where resolvedChords[id] == nil {
            guard let inheritedChord = descriptor(for: id).effectiveChord else {
                resolvedChords[id] = .some(nil)
                continue
            }
            if let winner = claimedBy[inheritedChord] {
                resolvedChords[id] = .some(nil)
                if overrides[id] == nil {
                    diagnostics.append(
                        KeymapDiagnostic(
                            severity: .warning,
                            reason: .displacedDefaultChord(
                                displacedCommand: id,
                                claimedBy: winner,
                                chord: inheritedChord
                            )
                        )
                    )
                }
            } else {
                resolvedChords[id] = inheritedChord
                claimedBy[inheritedChord] = id
            }
        }

        let updatedDescriptors = CommandId.allCases.map { id -> CommandDescriptor in
            let base = descriptor(for: id)
            let effective = resolvedChords[id] ?? nil
            return CommandDescriptor(
                id: base.id,
                title: base.title,
                category: base.category,
                selectorName: base.selectorName,
                defaultChord: base.defaultChord,
                effectiveChord: effective,
                enablementRule: base.enablementRule
            )
        }

        return (CommandRegistry(descriptors: updatedDescriptors), diagnostics)
    }

    private static func makeChord(_ key: String, _ modifiers: KeyModifiers) -> KeyChord {
        do {
            return try KeyChord(key: key, modifiers: modifiers)
        } catch {
            preconditionFailure("Invalid default chord for key '\(key)': \(error)")
        }
    }

    private static func makeDescriptor(
        id: CommandId,
        title: String,
        category: CommandCategory,
        defaultChord: KeyChord?,
        enablementRule: CommandEnablementRule
    ) -> CommandDescriptor {
        CommandDescriptor(
            id: id,
            title: title,
            category: category,
            selectorName: "\(id.rawValue):",
            defaultChord: defaultChord,
            effectiveChord: defaultChord,
            enablementRule: enablementRule
        )
    }

    private static func defaultDescriptors() -> [CommandDescriptor] {
        let allContexts: Set<FocusContext> = [.editor, .outline, .palette, .emptyWorkspace]
        let nonPaletteContexts: Set<FocusContext> = [.editor, .outline, .emptyWorkspace]
        let workspaceContexts: Set<FocusContext> = [.editor, .outline]
        let editorOnly: Set<FocusContext> = [.editor]
        let editing = CommandEnablementRule(
            allowedFocusContexts: editorOnly,
            requiresActiveDocument: true,
            requiresUnmarkedIME: true
        )

        let finding = CommandEnablementRule(
            allowedFocusContexts: workspaceContexts,
            requiresActiveDocument: true,
            requiresUnmarkedIME: true
        )

        return [
            makeDescriptor(
                id: .openQuickSwitcher,
                title: "Quick Switcher",
                category: .navigation,
                defaultChord: makeChord("t", [.command]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    minimumOpenWorkspaces: 1
                )
            ),
            makeDescriptor(
                id: .openCommandPalette,
                title: "Command Palette",
                category: .navigation,
                defaultChord: makeChord("p", [.command, .shift]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: nonPaletteContexts
                )
            ),
            makeDescriptor(
                id: .followLink,
                title: "Follow Link",
                category: .navigation,
                defaultChord: makeChord("return", [.command]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: editorOnly,
                    requiresActiveDocument: true,
                    requiresUnmarkedIME: true
                )
            ),
            makeDescriptor(
                id: .findInDocument,
                title: "Find…",
                category: .navigation,
                defaultChord: makeChord("f", [.command]),
                enablementRule: finding
            ),
            makeDescriptor(
                id: .findAndReplaceInDocument,
                title: "Find and Replace…",
                category: .navigation,
                defaultChord: makeChord("f", [.command, .option]),
                enablementRule: finding
            ),
            makeDescriptor(
                id: .findNextMatch,
                title: "Find Next",
                category: .navigation,
                defaultChord: makeChord("g", [.command]),
                enablementRule: finding
            ),
            makeDescriptor(
                id: .findPreviousMatch,
                title: "Find Previous",
                category: .navigation,
                defaultChord: makeChord("g", [.command, .shift]),
                enablementRule: finding
            ),
            makeDescriptor(
                id: .newFile,
                title: "New File",
                category: .file,
                defaultChord: makeChord("n", [.command]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: nonPaletteContexts
                )
            ),
            makeDescriptor(
                id: .saveDocument,
                title: "Save",
                category: .file,
                defaultChord: makeChord("s", [.command]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    requiresActiveDocument: true,
                    requiresUnmarkedIME: true
                )
            ),
            makeDescriptor(
                id: .saveDocumentAs,
                title: "Save As…",
                category: .file,
                defaultChord: makeChord("s", [.command, .shift]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    requiresActiveDocument: true,
                    requiresUnmarkedIME: true
                )
            ),
            makeDescriptor(
                id: .copyMarkdown,
                title: "Copy Markdown",
                category: .clipboard,
                defaultChord: makeChord("c", [.command]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: editorOnly,
                    requiresActiveDocument: true,
                    requiresUnmarkedIME: true
                )
            ),
            makeDescriptor(
                id: .copyRenderedRichText,
                title: "Copy Rendered Rich Text",
                category: .clipboard,
                defaultChord: makeChord("c", [.command, .shift]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: editorOnly,
                    requiresActiveDocument: true,
                    requiresUnmarkedIME: true
                )
            ),
            makeDescriptor(
                id: .copyPathAndHeadingReference,
                title: "Copy Path and Heading Reference",
                category: .clipboard,
                defaultChord: makeChord("c", [.command, .shift, .option]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: editorOnly,
                    requiresActiveDocument: true,
                    requiresUnmarkedIME: true
                )
            ),
            makeDescriptor(
                id: .pasteAsIs,
                title: "Paste as Is",
                category: .clipboard,
                defaultChord: makeChord("v", [.command, .shift, .option]),
                enablementRule: editing
            ),
            makeDescriptor(
                id: .toggleBold,
                title: "Bold",
                category: .editing,
                defaultChord: makeChord("b", [.command]),
                enablementRule: editing
            ),
            makeDescriptor(
                id: .toggleItalic,
                title: "Italic",
                category: .editing,
                defaultChord: makeChord("i", [.command]),
                enablementRule: editing
            ),
            makeDescriptor(
                id: .toggleStrikethrough,
                title: "Strikethrough",
                category: .editing,
                defaultChord: makeChord("x", [.command, .shift]),
                enablementRule: editing
            ),
            makeDescriptor(
                id: .toggleInlineCode,
                title: "Inline Code",
                category: .editing,
                defaultChord: makeChord("e", [.command]),
                enablementRule: editing
            ),
            makeDescriptor(
                id: .insertLink,
                title: "Insert Link",
                category: .editing,
                defaultChord: makeChord("k", [.command]),
                enablementRule: editing
            ),
            makeDescriptor(
                id: .toggleTaskCheckbox,
                title: "Toggle Task Checkbox",
                category: .editing,
                defaultChord: makeChord("l", [.command]),
                enablementRule: editing
            ),
            makeDescriptor(
                id: .toggleOutline,
                title: "Toggle Outline",
                category: .view,
                defaultChord: makeChord("\\", [.command, .shift]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    requiresActiveDocument: true
                )
            ),
            makeDescriptor(
                id: .toggleViewMode,
                title: "Toggle View Mode",
                category: .view,
                defaultChord: makeChord("m", [.command, .shift]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    minimumOpenWorkspaces: 1
                )
            ),
            makeDescriptor(
                id: .setAppearanceSystem,
                title: "Appearance: System",
                category: .view,
                defaultChord: nil,
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: nonPaletteContexts
                )
            ),
            makeDescriptor(
                id: .setAppearanceLight,
                title: "Appearance: Light",
                category: .view,
                defaultChord: nil,
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: nonPaletteContexts
                )
            ),
            makeDescriptor(
                id: .setAppearanceDark,
                title: "Appearance: Dark",
                category: .view,
                defaultChord: nil,
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: nonPaletteContexts
                )
            ),
            makeDescriptor(
                id: .selectWorkspace1,
                title: "Select Workspace 1",
                category: .workspace,
                defaultChord: makeChord("1", [.command]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    minimumOpenWorkspaces: 1
                )
            ),
            makeDescriptor(
                id: .selectWorkspace2,
                title: "Select Workspace 2",
                category: .workspace,
                defaultChord: makeChord("2", [.command]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    minimumOpenWorkspaces: 2
                )
            ),
            makeDescriptor(
                id: .selectWorkspace3,
                title: "Select Workspace 3",
                category: .workspace,
                defaultChord: makeChord("3", [.command]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    minimumOpenWorkspaces: 3
                )
            ),
            makeDescriptor(
                id: .selectWorkspace4,
                title: "Select Workspace 4",
                category: .workspace,
                defaultChord: makeChord("4", [.command]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    minimumOpenWorkspaces: 4
                )
            ),
            makeDescriptor(
                id: .selectWorkspace5,
                title: "Select Workspace 5",
                category: .workspace,
                defaultChord: makeChord("5", [.command]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    minimumOpenWorkspaces: 5
                )
            ),
            makeDescriptor(
                id: .selectWorkspace6,
                title: "Select Workspace 6",
                category: .workspace,
                defaultChord: makeChord("6", [.command]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    minimumOpenWorkspaces: 6
                )
            ),
            makeDescriptor(
                id: .selectWorkspace7,
                title: "Select Workspace 7",
                category: .workspace,
                defaultChord: makeChord("7", [.command]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    minimumOpenWorkspaces: 7
                )
            ),
            makeDescriptor(
                id: .selectWorkspace8,
                title: "Select Workspace 8",
                category: .workspace,
                defaultChord: makeChord("8", [.command]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    minimumOpenWorkspaces: 8
                )
            ),
            makeDescriptor(
                id: .selectWorkspace9,
                title: "Select Workspace 9",
                category: .workspace,
                defaultChord: makeChord("9", [.command]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    minimumOpenWorkspaces: 9
                )
            ),
            makeDescriptor(
                id: .previousWorkspace,
                title: "Previous Workspace",
                category: .workspace,
                defaultChord: makeChord("[", [.command, .shift]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    minimumOpenWorkspaces: 2
                )
            ),
            makeDescriptor(
                id: .nextWorkspace,
                title: "Next Workspace",
                category: .workspace,
                defaultChord: makeChord("]", [.command, .shift]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    minimumOpenWorkspaces: 2
                )
            ),
            makeDescriptor(
                id: .reloadFromDisk,
                title: "Reload from Disk",
                category: .conflict,
                defaultChord: nil,
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    requiresActiveDocument: true,
                    requiresConflict: true
                )
            ),
            makeDescriptor(
                id: .keepMyEdits,
                title: "Keep My Edits",
                category: .conflict,
                defaultChord: nil,
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    requiresActiveDocument: true,
                    requiresConflict: true
                )
            ),
            makeDescriptor(
                id: .viewConflictDiff,
                title: "View Diff",
                category: .conflict,
                defaultChord: nil,
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    requiresActiveDocument: true,
                    requiresConflict: true
                )
            ),
            makeDescriptor(
                id: .openFolder,
                title: "Open Folder",
                category: .file,
                defaultChord: makeChord("o", [.command, .shift]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: allContexts
                )
            ),
            makeDescriptor(
                id: .openFile,
                title: "Open File",
                category: .file,
                defaultChord: makeChord("o", [.command]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: allContexts
                )
            ),
            makeDescriptor(
                id: .closeWorkspace,
                title: "Close Workspace",
                category: .workspace,
                defaultChord: makeChord("w", [.command]),
                enablementRule: CommandEnablementRule(
                    allowedFocusContexts: workspaceContexts,
                    minimumOpenWorkspaces: 1
                )
            )
        ]
    }
}
