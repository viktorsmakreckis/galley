import AppKit
import Foundation
import GalleyCore

@MainActor
public struct BuiltMainMenu {
    public let mainMenu: NSMenu
    public let registry: CommandRegistry
    public let loadSource: KeymapLoadSource
    public let diagnostics: [KeymapDiagnostic]
    public let itemsByCommandId: [CommandId: NSMenuItem]

    public init(
        mainMenu: NSMenu,
        registry: CommandRegistry,
        loadSource: KeymapLoadSource,
        diagnostics: [KeymapDiagnostic],
        itemsByCommandId: [CommandId: NSMenuItem]
    ) {
        self.mainMenu = mainMenu
        self.registry = registry
        self.loadSource = loadSource
        self.diagnostics = diagnostics
        self.itemsByCommandId = itemsByCommandId
    }

    public func menuItem(for commandId: CommandId) -> NSMenuItem? {
        itemsByCommandId[commandId]
    }

    var workspaceMenu: NSMenu? {
        menuItem(for: .selectWorkspace1)?.menu
    }
}

extension CommandId {
    /// The commands behind `Cmd+1` to `Cmd+9`.
    static let workspaceSlots = (1...9).compactMap(CommandId.selectWorkspace(index:))
}

@MainActor
public enum MainMenuBuilder {
    public static func loadAndBuild(
        keymapURL: URL = KeymapOverrideLoader.defaultFileURL,
        baseRegistry: CommandRegistry = .default
    ) -> BuiltMainMenu {
        let loader = KeymapOverrideLoader(fileURL: keymapURL, baseRegistry: baseRegistry)
        let loadResult = loader.load()
        return build(
            registry: loadResult.registry,
            loadSource: loadResult.source,
            diagnostics: loadResult.diagnostics
        )
    }

    public static func build(
        registry: CommandRegistry,
        loadSource: KeymapLoadSource = .defaultMissingFile,
        diagnostics: [KeymapDiagnostic] = []
    ) -> BuiltMainMenu {
        let mainMenu = NSMenu(title: "MainMenu")
        mainMenu.autoenablesItems = true

        var itemsByCommandId: [CommandId: NSMenuItem] = [:]
        itemsByCommandId.reserveCapacity(CommandId.allCases.count)

        func makeCommandItem(_ id: CommandId, titleOverride: String? = nil) -> NSMenuItem {
            let descriptor = registry.descriptor(for: id)
            let keyEquivalent = descriptor.effectiveChord?.menuKeyEquivalent ?? ""
            let item = NSMenuItem(
                title: titleOverride ?? descriptor.title,
                action: Selector(descriptor.selectorName),
                keyEquivalent: keyEquivalent
            )
            item.target = nil
            item.keyEquivalentModifierMask = descriptor.effectiveChord?.menuModifierMask ?? []
            item.representedObject = descriptor.id.rawValue
            itemsByCommandId[id] = item
            return item
        }

        func appendSubmenu(_ title: String, buildContents: (NSMenu) -> Void) {
            let topItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            submenu.autoenablesItems = true
            buildContents(submenu)
            topItem.submenu = submenu
            mainMenu.addItem(topItem)
        }

        appendSubmenu("Galley") { appMenu in
            let aboutItem = NSMenuItem(
                title: "About Galley",
                action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                keyEquivalent: ""
            )
            appMenu.addItem(aboutItem)
            appMenu.addItem(.separator())

            let hideItem = NSMenuItem(
                title: "Hide Galley",
                action: #selector(NSApplication.hide(_:)),
                keyEquivalent: "h"
            )
            hideItem.keyEquivalentModifierMask = [.command]
            appMenu.addItem(hideItem)

            let hideOthersItem = NSMenuItem(
                title: "Hide Others",
                action: #selector(NSApplication.hideOtherApplications(_:)),
                keyEquivalent: "h"
            )
            hideOthersItem.keyEquivalentModifierMask = [.command, .option]
            appMenu.addItem(hideOthersItem)

            let showAllItem = NSMenuItem(
                title: "Show All",
                action: #selector(NSApplication.unhideAllApplications(_:)),
                keyEquivalent: ""
            )
            appMenu.addItem(showAllItem)
            appMenu.addItem(.separator())

            let quitItem = NSMenuItem(
                title: "Quit Galley",
                action: #selector(NSApplication.terminate(_:)),
                keyEquivalent: "q"
            )
            quitItem.keyEquivalentModifierMask = [.command]
            appMenu.addItem(quitItem)
        }

        appendSubmenu("File") { fileMenu in
            fileMenu.addItem(makeCommandItem(.newFile))
            fileMenu.addItem(makeCommandItem(.openFile))
            fileMenu.addItem(makeCommandItem(.openFolder))
            fileMenu.addItem(.separator())
            fileMenu.addItem(makeCommandItem(.saveDocument))
            fileMenu.addItem(makeCommandItem(.saveDocumentAs))
            fileMenu.addItem(.separator())
            fileMenu.addItem(makeCommandItem(.reloadFromDisk))
            fileMenu.addItem(makeCommandItem(.keepMyEdits))
            fileMenu.addItem(makeCommandItem(.viewConflictDiff))
        }

        appendSubmenu("Edit") { editMenu in
            let undoItem = NSMenuItem(
                title: "Undo",
                action: Selector(("undo:")),
                keyEquivalent: "z"
            )
            undoItem.keyEquivalentModifierMask = [.command]
            editMenu.addItem(undoItem)

            let redoItem = NSMenuItem(
                title: "Redo",
                action: Selector(("redo:")),
                keyEquivalent: "Z"
            )
            redoItem.keyEquivalentModifierMask = [.command, .shift]
            editMenu.addItem(redoItem)

            editMenu.addItem(.separator())

            let cutItem = NSMenuItem(
                title: "Cut",
                action: #selector(NSText.cut(_:)),
                keyEquivalent: "x"
            )
            cutItem.keyEquivalentModifierMask = [.command]
            editMenu.addItem(cutItem)

            editMenu.addItem(makeCommandItem(.copyMarkdown))
            editMenu.addItem(makeCommandItem(.copyRenderedRichText))
            editMenu.addItem(makeCommandItem(.copyPathAndHeadingReference))

            let pasteItem = NSMenuItem(
                title: "Paste",
                action: #selector(NSText.paste(_:)),
                keyEquivalent: "v"
            )
            pasteItem.keyEquivalentModifierMask = [.command]
            editMenu.addItem(pasteItem)
            editMenu.addItem(makeCommandItem(.pasteAsIs))

            let selectAllItem = NSMenuItem(
                title: "Select All",
                action: #selector(NSText.selectAll(_:)),
                keyEquivalent: "a"
            )
            selectAllItem.keyEquivalentModifierMask = [.command]
            editMenu.addItem(selectAllItem)
            editMenu.addItem(.separator())

            let findItem = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
            let findMenu = NSMenu(title: "Find")
            findMenu.autoenablesItems = true
            findMenu.addItem(makeCommandItem(.findInDocument))
            findMenu.addItem(makeCommandItem(.findAndReplaceInDocument))
            findMenu.addItem(makeCommandItem(.findNextMatch))
            findMenu.addItem(makeCommandItem(.findPreviousMatch))
            findItem.submenu = findMenu
            editMenu.addItem(findItem)

            let formatItem = NSMenuItem(title: "Format", action: nil, keyEquivalent: "")
            let formatMenu = NSMenu(title: "Format")
            formatMenu.autoenablesItems = true
            formatMenu.addItem(makeCommandItem(.toggleBold))
            formatMenu.addItem(makeCommandItem(.toggleItalic))
            formatMenu.addItem(makeCommandItem(.toggleStrikethrough))
            formatMenu.addItem(makeCommandItem(.toggleInlineCode))
            formatMenu.addItem(.separator())
            formatMenu.addItem(makeCommandItem(.insertLink))
            formatMenu.addItem(makeCommandItem(.toggleTaskCheckbox))
            formatItem.submenu = formatMenu
            editMenu.addItem(formatItem)
        }

        appendSubmenu("View") { viewMenu in
            viewMenu.addItem(makeCommandItem(.toggleViewMode))
            viewMenu.addItem(makeCommandItem(.toggleOutline))
            viewMenu.addItem(.separator())

            let appearanceItem = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
            let appearanceMenu = NSMenu(title: "Appearance")
            appearanceMenu.autoenablesItems = true
            for preference in AppearancePreference.allCases {
                appearanceMenu.addItem(
                    makeCommandItem(preference.commandId, titleOverride: preference.displayName)
                )
            }
            appearanceItem.submenu = appearanceMenu
            viewMenu.addItem(appearanceItem)
        }

        appendSubmenu("Navigate") { navigateMenu in
            navigateMenu.addItem(makeCommandItem(.openQuickSwitcher))
            navigateMenu.addItem(makeCommandItem(.openCommandPalette))
            navigateMenu.addItem(.separator())
            navigateMenu.addItem(makeCommandItem(.followLink))
        }

        appendSubmenu("Workspace") { workspaceMenu in
            workspaceMenu.addItem(makeCommandItem(.previousWorkspace))
            workspaceMenu.addItem(makeCommandItem(.nextWorkspace))
            workspaceMenu.addItem(.separator())
            // The names come from `GalleyInputCoordinator.syncWorkspaceMenu`.
            for selectCommand in CommandId.workspaceSlots {
                let item = makeCommandItem(selectCommand)
                // The menu learns of a new Workspace only when it opens.
                item.allowsKeyEquivalentWhenHidden = true
                workspaceMenu.addItem(item)
            }
            workspaceMenu.addItem(.separator())
            workspaceMenu.addItem(makeCommandItem(.closeWorkspace))
        }

        return BuiltMainMenu(
            mainMenu: mainMenu,
            registry: registry,
            loadSource: loadSource,
            diagnostics: diagnostics,
            itemsByCommandId: itemsByCommandId
        )
    }

    public static func formatDiagnostic(_ diagnostic: KeymapDiagnostic) -> String {
        let prefix = "[\(diagnostic.severity.rawValue)]"
        switch diagnostic.reason {
        case .ioFailure(let message):
            return "\(prefix) keymap I/O failure: \(message)"
        case .malformedJSON(let message):
            return "\(prefix) malformed keymap.json: \(message)"
        case .unknownCommand(let key):
            return "\(prefix) unknown command '\(key)' ignored"
        case .invalidBindingValue(let command):
            return "\(prefix) invalid binding value for '\(command.rawValue)' ignored"
        case .nonCommandChordRejected(let command, let rawChord):
            return "\(prefix) non-Cmd chord '\(rawChord)' rejected for '\(command.rawValue)'"
        case .invalidChordSyntax(let command, let rawChord, let error):
            return "\(prefix) invalid chord '\(rawChord)' for '\(command.rawValue)': \(error)"
        case .duplicateChordOverride(let command, let existingCommand, let chord):
            return "\(prefix) duplicate override '\(chord.canonicalString)' for '\(command.rawValue)' already claimed by '\(existingCommand.rawValue)'"
        case .displacedDefaultChord(let displacedCommand, let claimedBy, let chord):
            return "\(prefix) default chord '\(chord.canonicalString)' of '\(displacedCommand.rawValue)' displaced by '\(claimedBy.rawValue)'"
        }
    }
}
