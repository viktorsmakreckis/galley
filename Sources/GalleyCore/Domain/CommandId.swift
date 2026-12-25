public enum CommandId: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case openQuickSwitcher
    case openCommandPalette
    case followLink
    case findInDocument
    case findAndReplaceInDocument
    case findNextMatch
    case findPreviousMatch
    case newFile
    case saveDocument
    case saveDocumentAs
    case copyMarkdown
    case copyRenderedRichText
    case copyPathAndHeadingReference
    case pasteAsIs
    case toggleBold
    case toggleItalic
    case toggleStrikethrough
    case toggleInlineCode
    case insertLink
    case toggleTaskCheckbox
    case toggleOutline
    case toggleViewMode
    case setAppearanceSystem
    case setAppearanceLight
    case setAppearanceDark
    case selectWorkspace1
    case selectWorkspace2
    case selectWorkspace3
    case selectWorkspace4
    case selectWorkspace5
    case selectWorkspace6
    case selectWorkspace7
    case selectWorkspace8
    case selectWorkspace9
    case previousWorkspace
    case nextWorkspace
    case reloadFromDisk
    case keepMyEdits
    case viewConflictDiff
    case openFolder
    case openFile
    case closeWorkspace

    public static func selectWorkspace(index: Int) -> CommandId? {
        switch index {
        case 1: return .selectWorkspace1
        case 2: return .selectWorkspace2
        case 3: return .selectWorkspace3
        case 4: return .selectWorkspace4
        case 5: return .selectWorkspace5
        case 6: return .selectWorkspace6
        case 7: return .selectWorkspace7
        case 8: return .selectWorkspace8
        case 9: return .selectWorkspace9
        default: return nil
        }
    }
}
