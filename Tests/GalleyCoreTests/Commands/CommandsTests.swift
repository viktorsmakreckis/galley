import Foundation
import XCTest
@testable import GalleyCore

final class CommandsTests: XCTestCase {
    private func assertInjective(_ registry: CommandRegistry, file: StaticString = #filePath, line: UInt = #line) {
        var seenChords: [KeyChord: CommandId] = [:]
        var seenSelectors: Set<String> = []
        XCTAssertEqual(registry.allDescriptors.map(\.id), CommandId.allCases, file: file, line: line)

        for descriptor in registry.allDescriptors {
            XCTAssertTrue(
                seenSelectors.insert(descriptor.selectorName).inserted,
                "Duplicate selector \(descriptor.selectorName)",
                file: file,
                line: line
            )
            XCTAssertEqual(registry.descriptor(for: descriptor.id), descriptor, file: file, line: line)
            XCTAssertEqual(registry.descriptor(forSelector: descriptor.selectorName), descriptor, file: file, line: line)
            XCTAssertEqual(registry.effectiveChord(for: descriptor.id), descriptor.effectiveChord, file: file, line: line)

            if let chord = descriptor.effectiveChord {
                XCTAssertNil(
                    seenChords[chord],
                    "Chord \(chord) assigned to both \(seenChords[chord]!) and \(descriptor.id)",
                    file: file,
                    line: line
                )
                seenChords[chord] = descriptor.id
                XCTAssertEqual(registry.descriptor(forChord: chord), descriptor, file: file, line: line)
            }
        }
    }

    private func chord(_ raw: String, file: StaticString = #filePath, line: UInt = #line) -> KeyChord {
        switch KeyChord.parse(raw) {
        case .success(let parsed):
            return parsed
        case .failure(let error):
            XCTFail("Expected valid chord '\(raw)', got \(error)", file: file, line: line)
            fatalError("Unreachable test failure")
        }
    }

    func testKeyModifiersCanonicalTokensAndMacOSSymbols() {
        XCTAssertEqual(KeyModifiers().canonicalTokens, [])
        XCTAssertEqual(KeyModifiers().macOSSymbols, "")

        let all: KeyModifiers = [.control, .option, .shift, .command]
        XCTAssertEqual(all.canonicalTokens, ["Cmd", "Shift", "Opt", "Ctrl"])
        XCTAssertEqual(all.macOSSymbols, "⌃⌥⇧⌘")

        let copyRef: KeyModifiers = [.command, .shift, .option]
        XCTAssertEqual(copyRef.canonicalTokens, ["Cmd", "Shift", "Opt"])
        XCTAssertEqual(copyRef.macOSSymbols, "⌥⇧⌘")
    }

    func testKeyChordParsingCanonicalRoundTripAndDisplay() throws {
        let cases: [(raw: String, canonical: String, display: String, key: String, keyEquivalent: String)] = [
            ("Cmd+T", "Cmd+T", "⌘T", "t", "t"),
            ("cmd+shift+p", "Cmd+Shift+P", "⇧⌘P", "p", "p"),
            ("Command+Option+Shift+C", "Cmd+Shift+Opt+C", "⌥⇧⌘C", "c", "c"),
            ("Super+Alt+Control+Shift+Z", "Cmd+Shift+Opt+Ctrl+Z", "⌃⌥⇧⌘Z", "z", "z"),
            ("Meta+S", "Cmd+S", "⌘S", "s", "s"),
            ("⌘⇧P", "Cmd+Shift+P", "⇧⌘P", "p", "p"),
            ("⌘⇧⌥C", "Cmd+Shift+Opt+C", "⌥⇧⌘C", "c", "c"),
            ("⌥⇧⌘C", "Cmd+Shift+Opt+C", "⌥⇧⌘C", "c", "c"),
            ("⌘+⇧+P", "Cmd+Shift+P", "⇧⌘P", "p", "p"),
            ("Cmd + Shift + \\", "Cmd+Shift+\\", "⇧⌘\\", "\\", "\\"),
            ("⌘⇧\\", "Cmd+Shift+\\", "⇧⌘\\", "\\", "\\"),
            ("Cmd+Shift+leftbracket", "Cmd+Shift+[", "⇧⌘[", "[", "["),
            ("Cmd+Shift+rightbracket", "Cmd+Shift+]", "⇧⌘]", "]", "]"),
            ("Cmd+backslash", "Cmd+\\", "⌘\\", "\\", "\\"),
            ("Cmd+minus", "Cmd+-", "⌘-", "-", "-"),
            ("Cmd+plus", "Cmd++", "⌘+", "+", "+"),
            ("Cmd++", "Cmd++", "⌘+", "+", "+"),
            ("Cmd+Shift++", "Cmd+Shift++", "⇧⌘+", "+", "+"),
            ("Cmd + +", "Cmd++", "⌘+", "+", "+"),
            ("⌘+", "Cmd++", "⌘+", "+", "+"),
            ("⌘⇧+", "Cmd+Shift++", "⇧⌘+", "+", "+"),
            ("⌘++", "Cmd++", "⌘+", "+", "+"),
            ("Cmd+0", "Cmd+0", "⌘0", "0", "0"),
            ("Cmd+9", "Cmd+9", "⌘9", "9", "9"),
            ("Cmd+/", "Cmd+/", "⌘/", "/", "/"),
            ("Cmd+,", "Cmd+,", "⌘,", ",", ","),
            ("Cmd+.", "Cmd+.", "⌘.", ".", "."),
            ("Cmd+;", "Cmd+;", "⌘;", ";", ";"),
            ("Cmd+'", "Cmd+'", "⌘'", "'", "'"),
            ("Cmd+=", "Cmd+=", "⌘=", "=", "="),
            ("Cmd+`", "Cmd+`", "⌘`", "`", "`"),
            ("Cmd+Return", "Cmd+Return", "⌘↩", "return", "\r"),
            ("Cmd+Enter", "Cmd+Return", "⌘↩", "return", "\r"),
            ("Cmd+Escape", "Cmd+Escape", "⌘⎋", "escape", "\u{001B}"),
            ("Cmd+Esc", "Cmd+Escape", "⌘⎋", "escape", "\u{001B}"),
            ("Cmd+Tab", "Cmd+Tab", "⌘⇥", "tab", "\t"),
            ("Cmd+Space", "Cmd+Space", "⌘Space", "space", " "),
            ("Cmd+Delete", "Cmd+Delete", "⌘⌫", "delete", "\u{0008}"),
            ("Cmd+Backspace", "Cmd+Delete", "⌘⌫", "delete", "\u{0008}"),
            ("Cmd+Up", "Cmd+Up", "⌘↑", "up", "\u{F700}"),
            ("Cmd+Down", "Cmd+Down", "⌘↓", "down", "\u{F701}"),
            ("Cmd+Left", "Cmd+Left", "⌘←", "left", "\u{F702}"),
            ("Cmd+Right", "Cmd+Right", "⌘→", "right", "\u{F703}"),
            ("Cmd+F1", "Cmd+F1", "⌘F1", "f1", "\u{F704}"),
            ("Cmd+F12", "Cmd+F12", "⌘F12", "f12", "\u{F70F}"),
            ("⌘F5", "Cmd+F5", "⌘F5", "f5", "\u{F708}")
        ]

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for item in cases {
            let parsed = try KeyChord.parse(item.raw).get()
            XCTAssertEqual(parsed.canonicalString, item.canonical, "raw: \(item.raw)")
            XCTAssertEqual(parsed.description, item.canonical, "raw: \(item.raw)")
            XCTAssertEqual(parsed.displayString, item.display, "raw: \(item.raw)")
            XCTAssertEqual(parsed.key, item.key, "raw: \(item.raw)")
            XCTAssertEqual(parsed.keyEquivalent, item.keyEquivalent, "raw: \(item.raw)")
            XCTAssertTrue(parsed.modifiers.contains(.command))

            XCTAssertEqual(KeyChord.parse(parsed.canonicalString), .success(parsed))

            let encoded = try encoder.encode(parsed)
            let encodedString = try decoder.decode(String.self, from: encoded)
            XCTAssertEqual(encodedString, item.canonical, "raw: \(item.raw)")
            let decoded = try decoder.decode(KeyChord.self, from: encoded)
            XCTAssertEqual(decoded, parsed)
        }

        for ascii in UInt8(ascii: "a")...UInt8(ascii: "z") {
            let letter = String(UnicodeScalar(ascii))
            let lower = try KeyChord.parse("Cmd+\(letter)").get()
            let upper = try KeyChord.parse("Cmd+\(letter.uppercased())").get()
            XCTAssertEqual(lower, upper)
            XCTAssertEqual(lower.key, letter)
            XCTAssertEqual(lower.keyEquivalent, letter)
            XCTAssertEqual(lower.canonicalString, "Cmd+\(letter.uppercased())")
        }

        for digit in 0...9 {
            let parsed = try KeyChord.parse("Cmd+\(digit)").get()
            XCTAssertEqual(parsed.key, "\(digit)")
            XCTAssertEqual(parsed.keyEquivalent, "\(digit)")
            XCTAssertEqual(parsed.canonicalString, "Cmd+\(digit)")
        }

        for fn in 1...12 {
            let parsed = try KeyChord.parse("Cmd+F\(fn)").get()
            XCTAssertEqual(parsed.key, "f\(fn)")
            XCTAssertEqual(parsed.canonicalString, "Cmd+F\(fn)")
            XCTAssertEqual(parsed.displayString, "⌘F\(fn)")
        }
    }

    func testKeyChordDirectInitializerEnforcesInvariants() throws {
        let valid = try KeyChord(key: "C", modifiers: [.command, .shift, .option])
        XCTAssertEqual(valid.key, "c")
        XCTAssertEqual(valid.canonicalString, "Cmd+Shift+Opt+C")

        let aliased = try KeyChord(key: "Enter", modifiers: [.command])
        XCTAssertEqual(aliased.key, "return")

        XCTAssertThrowsError(try KeyChord(key: "3", modifiers: [.option])) { error in
            XCTAssertEqual(error as? KeyChordParseError, .missingCommandModifier(modifiers: [.option], key: "3"))
        }
        XCTAssertThrowsError(try KeyChord(key: "a", modifiers: [])) { error in
            XCTAssertEqual(error as? KeyChordParseError, .missingCommandModifier(modifiers: [], key: "a"))
        }
        XCTAssertThrowsError(try KeyChord(key: "   ", modifiers: [.command])) { error in
            XCTAssertEqual(error as? KeyChordParseError, .missingKey)
        }
        XCTAssertThrowsError(try KeyChord(key: "f13", modifiers: [.command])) { error in
            XCTAssertEqual(error as? KeyChordParseError, .unsupportedKey("f13"))
        }

        let invalidJSON = Data(#""Opt+3""#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(KeyChord.self, from: invalidJSON))
    }

    func testKeyChordRejectsNonCommandChordsInternationalOptionAndDeadKeys() {
        let nonCommandCases: [(raw: String, modifiers: KeyModifiers, key: String)] = [
            ("a", [], "a"),
            ("3", [], "3"),
            ("return", [], "return"),
            ("+", [], "+"),
            ("\\", [], "\\"),
            ("Shift+A", [.shift], "a"),
            ("⇧A", [.shift], "a"),
            ("Ctrl+C", [.control], "c"),
            ("⌃C", [.control], "c"),
            ("Opt+Ctrl+K", [.option, .control], "k"),
            ("Opt+3", [.option], "3"),
            ("⌥3", [.option], "3"),
            ("Alt+3", [.option], "3"),
            ("Opt+5", [.option], "5"),
            ("⌥5", [.option], "5"),
            ("Opt+7", [.option], "7"),
            ("⌥7", [.option], "7"),
            ("Opt+Shift+7", [.option, .shift], "7"),
            ("⌥⇧7", [.option, .shift], "7"),
            ("Opt+e", [.option], "e"),
            ("⌥e", [.option], "e"),
            ("Opt+u", [.option], "u"),
            ("⌥u", [.option], "u"),
            ("Opt+i", [.option], "i"),
            ("⌥i", [.option], "i"),
            ("Opt+n", [.option], "n"),
            ("⌥n", [.option], "n"),
            ("Opt+`", [.option], "`"),
            ("⌥`", [.option], "`"),
            ("⌥+", [.option], "+")
        ]

        for item in nonCommandCases {
            XCTAssertEqual(
                KeyChord.parse(item.raw),
                .failure(.missingCommandModifier(modifiers: item.modifiers, key: item.key)),
                "Expected non-Cmd rejection for '\(item.raw)'"
            )
        }
    }

    func testKeyChordRejectsMalformedSyntax() {
        XCTAssertEqual(KeyChord.parse(""), .failure(.emptyInput))
        XCTAssertEqual(KeyChord.parse("   \t\n "), .failure(.emptyInput))

        for missingKeyInput in ["Cmd", "Cmd+", "Cmd+Shift", "Cmd+Shift+", "⌘", "⌘⇧", "⌥", "⌘+Shift+"] {
            XCTAssertEqual(
                KeyChord.parse(missingKeyInput),
                .failure(.missingKey),
                "Expected missingKey for '\(missingKeyInput)'"
            )
        }

        XCTAssertEqual(KeyChord.parse("Hyper+A"), .failure(.unknownModifier("Hyper")))
        XCTAssertEqual(KeyChord.parse("Cmd+Hyper+A"), .failure(.unknownModifier("Hyper")))
        XCTAssertEqual(KeyChord.parse("+A"), .failure(.unknownModifier("")))
        XCTAssertEqual(KeyChord.parse("Cmd++A"), .failure(.unknownModifier("")))
        XCTAssertEqual(KeyChord.parse("++"), .failure(.unknownModifier("")))
        XCTAssertEqual(KeyChord.parse("Cmd+++"), .failure(.unknownModifier("")))
        XCTAssertEqual(KeyChord.parse("⌘⇧+P"), .failure(.unknownModifier("⌘⇧")))

        XCTAssertEqual(KeyChord.parse("Cmd+Cmd+S"), .failure(.duplicateModifier(.command)))
        XCTAssertEqual(KeyChord.parse("Cmd+Command+S"), .failure(.duplicateModifier(.command)))
        XCTAssertEqual(KeyChord.parse("Cmd+⌘+S"), .failure(.duplicateModifier(.command)))
        XCTAssertEqual(KeyChord.parse("Opt+Alt+Cmd+C"), .failure(.duplicateModifier(.option)))
        XCTAssertEqual(KeyChord.parse("⌘⌘P"), .failure(.duplicateModifier(.command)))
        XCTAssertEqual(KeyChord.parse("⌘⌘"), .failure(.duplicateModifier(.command)))
        XCTAssertEqual(KeyChord.parse("Cmd+Cmd"), .failure(.duplicateModifier(.command)))

        for unsupported in ["Cmd+F0", "Cmd+F13", "Cmd+Unknown", "Cmd+£", "Cmd+é", "Cmd+e\u{0301}", "Cmd+@", "Cmd+!"] {
            guard case .failure(.unsupportedKey) = KeyChord.parse(unsupported) else {
                XCTFail("Expected unsupportedKey for '\(unsupported)', got \(KeyChord.parse(unsupported))")
                continue
            }
        }
    }

    func testDefaultRegistryCoversEveryCommandWithUniqueChordsAndSelectors() {
        let registry = CommandRegistry.default
        XCTAssertEqual(registry.allDescriptors.count, CommandId.allCases.count)
        assertInjective(registry)

        let expected: [(id: CommandId, title: String, category: CommandCategory, chord: String?)] = [
            (.openQuickSwitcher, "Quick Switcher", .navigation, "Cmd+T"),
            (.openCommandPalette, "Command Palette", .navigation, "Cmd+Shift+P"),
            (.followLink, "Follow Link", .navigation, "Cmd+Return"),
            (.findInDocument, "Find…", .navigation, "Cmd+F"),
            (.findAndReplaceInDocument, "Find and Replace…", .navigation, "Cmd+Opt+F"),
            (.findNextMatch, "Find Next", .navigation, "Cmd+G"),
            (.findPreviousMatch, "Find Previous", .navigation, "Cmd+Shift+G"),
            (.newFile, "New File", .file, "Cmd+N"),
            (.saveDocument, "Save", .file, "Cmd+S"),
            (.saveDocumentAs, "Save As…", .file, "Cmd+Shift+S"),
            (.copyMarkdown, "Copy Markdown", .clipboard, "Cmd+C"),
            (.copyRenderedRichText, "Copy Rendered Rich Text", .clipboard, "Cmd+Shift+C"),
            (.copyPathAndHeadingReference, "Copy Path and Heading Reference", .clipboard, "Cmd+Shift+Opt+C"),
            (.pasteAsIs, "Paste as Is", .clipboard, "Cmd+Shift+Opt+V"),
            (.toggleBold, "Bold", .editing, "Cmd+B"),
            (.toggleItalic, "Italic", .editing, "Cmd+I"),
            (.toggleStrikethrough, "Strikethrough", .editing, "Cmd+Shift+X"),
            (.toggleInlineCode, "Inline Code", .editing, "Cmd+E"),
            (.insertLink, "Insert Link", .editing, "Cmd+K"),
            (.toggleTaskCheckbox, "Toggle Task Checkbox", .editing, "Cmd+L"),
            (.toggleOutline, "Toggle Outline", .view, "Cmd+Shift+\\"),
            (.toggleViewMode, "Toggle View Mode", .view, "Cmd+Shift+M"),
            (.setAppearanceSystem, "Appearance: System", .view, nil),
            (.setAppearanceLight, "Appearance: Light", .view, nil),
            (.setAppearanceDark, "Appearance: Dark", .view, nil),
            (.selectWorkspace1, "Select Workspace 1", .workspace, "Cmd+1"),
            (.selectWorkspace2, "Select Workspace 2", .workspace, "Cmd+2"),
            (.selectWorkspace3, "Select Workspace 3", .workspace, "Cmd+3"),
            (.selectWorkspace4, "Select Workspace 4", .workspace, "Cmd+4"),
            (.selectWorkspace5, "Select Workspace 5", .workspace, "Cmd+5"),
            (.selectWorkspace6, "Select Workspace 6", .workspace, "Cmd+6"),
            (.selectWorkspace7, "Select Workspace 7", .workspace, "Cmd+7"),
            (.selectWorkspace8, "Select Workspace 8", .workspace, "Cmd+8"),
            (.selectWorkspace9, "Select Workspace 9", .workspace, "Cmd+9"),
            (.previousWorkspace, "Previous Workspace", .workspace, "Cmd+Shift+["),
            (.nextWorkspace, "Next Workspace", .workspace, "Cmd+Shift+]"),
            (.reloadFromDisk, "Reload from Disk", .conflict, nil),
            (.keepMyEdits, "Keep My Edits", .conflict, nil),
            (.viewConflictDiff, "View Diff", .conflict, nil),
            (.openFolder, "Open Folder", .file, "Cmd+Shift+O"),
            (.openFile, "Open File", .file, "Cmd+O"),
            (.closeWorkspace, "Close Workspace", .workspace, "Cmd+W")
        ]

        XCTAssertEqual(expected.count, CommandId.allCases.count)

        for entry in expected {
            let descriptor = registry.descriptor(for: entry.id)
            XCTAssertEqual(descriptor.title, entry.title)
            XCTAssertEqual(descriptor.category, entry.category)
            XCTAssertEqual(descriptor.selectorName, "\(entry.id.rawValue):")
            let expectedChord = entry.chord.map { chord($0) }
            XCTAssertEqual(descriptor.defaultChord, expectedChord)
            XCTAssertEqual(descriptor.effectiveChord, expectedChord)
        }

        XCTAssertNil(registry.descriptor(forSelector: "unknownSelector:"))
        XCTAssertNil(registry.descriptor(forChord: chord("Cmd+Opt+Ctrl+Q")))
    }

    func testFocusContextEnablementMatrix() {
        let registry = CommandRegistry.default

        let paletteEnabled = Set(registry.enabledCommands(in: .palette).map(\.id))
        XCTAssertEqual(paletteEnabled, [.openFolder, .openFile])

        let emptyWorkspaceEnabled = Set(registry.enabledCommands(in: .emptyWorkspace).map(\.id))
        XCTAssertEqual(
            emptyWorkspaceEnabled,
            [
                .newFile,
                .openFolder,
                .openFile,
                .openCommandPalette,
                .setAppearanceSystem,
                .setAppearanceLight,
                .setAppearanceDark
            ]
        )

        let outlineEnabled = Set(registry.enabledCommands(in: .outline).map(\.id))
        XCTAssertEqual(
            outlineEnabled,
            Set(CommandId.allCases).subtracting([
                .followLink,
                .copyMarkdown,
                .copyRenderedRichText,
                .copyPathAndHeadingReference,
                .pasteAsIs,
                .toggleBold,
                .toggleItalic,
                .toggleStrikethrough,
                .toggleInlineCode,
                .insertLink,
                .toggleTaskCheckbox
            ])
        )

        let editorEnabled = Set(registry.enabledCommands(in: .editor).map(\.id))
        XCTAssertEqual(editorEnabled, Set(CommandId.allCases))

        XCTAssertTrue(registry.isEnabled(.copyMarkdown, in: .editor))
        XCTAssertFalse(registry.isEnabled(.copyMarkdown, in: .outline))
        XCTAssertFalse(registry.isEnabled(.copyMarkdown, in: .palette))
        XCTAssertFalse(registry.isEnabled(.copyMarkdown, in: .emptyWorkspace))
        XCTAssertFalse(registry.isEnabled(.openCommandPalette, in: .palette))
        XCTAssertTrue(registry.isEnabled(.openCommandPalette, in: .emptyWorkspace))
        for appearanceCommand in [CommandId.setAppearanceSystem, .setAppearanceLight, .setAppearanceDark] {
            XCTAssertTrue(registry.isEnabled(appearanceCommand, in: .editor))
            XCTAssertTrue(registry.isEnabled(appearanceCommand, in: .outline))
            XCTAssertTrue(registry.isEnabled(appearanceCommand, in: .emptyWorkspace))
            XCTAssertFalse(registry.isEnabled(appearanceCommand, in: .palette))
        }
    }

    func testRuntimeStateEnablementPredicates() {
        let registry = CommandRegistry.default

        let noDocSingleWorkspace = CommandRuntimeState(
            focusContext: .editor,
            hasActiveDocument: false,
            hasConflict: false,
            hasMarkedText: false,
            openWorkspaceCount: 1
        )
        XCTAssertTrue(registry.isEnabled(.openQuickSwitcher, in: noDocSingleWorkspace))
        XCTAssertTrue(registry.isEnabled(.toggleViewMode, in: noDocSingleWorkspace))
        XCTAssertTrue(registry.isEnabled(.closeWorkspace, in: noDocSingleWorkspace))
        XCTAssertTrue(registry.isEnabled(.selectWorkspace1, in: noDocSingleWorkspace))
        XCTAssertFalse(registry.isEnabled(.selectWorkspace2, in: noDocSingleWorkspace))
        XCTAssertFalse(registry.isEnabled(.previousWorkspace, in: noDocSingleWorkspace))
        XCTAssertFalse(registry.isEnabled(.nextWorkspace, in: noDocSingleWorkspace))
        XCTAssertFalse(registry.isEnabled(.saveDocument, in: noDocSingleWorkspace))
        XCTAssertFalse(registry.isEnabled(.toggleOutline, in: noDocSingleWorkspace))
        XCTAssertFalse(registry.isEnabled(.copyMarkdown, in: noDocSingleWorkspace))
        XCTAssertFalse(registry.isEnabled(.reloadFromDisk, in: noDocSingleWorkspace))

        let activeDocMarkedIME = CommandRuntimeState(
            focusContext: .editor,
            hasActiveDocument: true,
            hasConflict: false,
            hasMarkedText: true,
            openWorkspaceCount: 2
        )
        XCTAssertFalse(registry.isEnabled(.saveDocument, in: activeDocMarkedIME))
        XCTAssertFalse(registry.isEnabled(.saveDocumentAs, in: activeDocMarkedIME))
        XCTAssertTrue(registry.isEnabled(.toggleOutline, in: activeDocMarkedIME))
        XCTAssertTrue(registry.isEnabled(.previousWorkspace, in: activeDocMarkedIME))
        XCTAssertTrue(registry.isEnabled(.nextWorkspace, in: activeDocMarkedIME))
        XCTAssertFalse(registry.isEnabled(.copyMarkdown, in: activeDocMarkedIME))
        XCTAssertFalse(registry.isEnabled(.copyRenderedRichText, in: activeDocMarkedIME))
        XCTAssertFalse(registry.isEnabled(.copyPathAndHeadingReference, in: activeDocMarkedIME))
        XCTAssertFalse(registry.isEnabled(.followLink, in: activeDocMarkedIME))
        for command in [CommandId.findInDocument, .findAndReplaceInDocument, .findNextMatch, .findPreviousMatch] {
            XCTAssertFalse(registry.isEnabled(command, in: activeDocMarkedIME))
            XCTAssertFalse(registry.isEnabled(command, in: noDocSingleWorkspace))
        }
        for command in registry.allDescriptors.filter({ $0.category == .editing }).map(\.id) {
            XCTAssertFalse(registry.isEnabled(command, in: activeDocMarkedIME))
            XCTAssertFalse(registry.isEnabled(command, in: noDocSingleWorkspace))
        }
        XCTAssertFalse(registry.isEnabled(.reloadFromDisk, in: activeDocMarkedIME))
        XCTAssertFalse(registry.isEnabled(.keepMyEdits, in: activeDocMarkedIME))
        XCTAssertFalse(registry.isEnabled(.viewConflictDiff, in: activeDocMarkedIME))

        let activeDocWithConflict = CommandRuntimeState(
            focusContext: .editor,
            hasActiveDocument: true,
            hasConflict: true,
            hasMarkedText: false,
            openWorkspaceCount: 5
        )
        XCTAssertTrue(registry.isEnabled(.copyMarkdown, in: activeDocWithConflict))
        XCTAssertTrue(registry.isEnabled(.copyRenderedRichText, in: activeDocWithConflict))
        XCTAssertTrue(registry.isEnabled(.copyPathAndHeadingReference, in: activeDocWithConflict))
        XCTAssertTrue(registry.isEnabled(.reloadFromDisk, in: activeDocWithConflict))
        XCTAssertTrue(registry.isEnabled(.keepMyEdits, in: activeDocWithConflict))
        XCTAssertTrue(registry.isEnabled(.viewConflictDiff, in: activeDocWithConflict))

        for index in 1...9 {
            let command = CommandId.selectWorkspace(index: index)!
            XCTAssertEqual(
                registry.isEnabled(command, in: activeDocWithConflict),
                index <= 5,
                "selectWorkspace\(index) with 5 open workspaces"
            )
        }

        let conflictWithoutDoc = CommandRuntimeState(
            focusContext: .editor,
            hasActiveDocument: false,
            hasConflict: true,
            hasMarkedText: false,
            openWorkspaceCount: 1
        )
        XCTAssertFalse(registry.isEnabled(.reloadFromDisk, in: conflictWithoutDoc))
        XCTAssertFalse(registry.isEnabled(.keepMyEdits, in: conflictWithoutDoc))
        XCTAssertFalse(registry.isEnabled(.viewConflictDiff, in: conflictWithoutDoc))

        let fullEditorState = CommandRuntimeState(
            focusContext: .editor,
            hasActiveDocument: true,
            hasConflict: true,
            hasMarkedText: false,
            openWorkspaceCount: 9
        )
        XCTAssertEqual(registry.enabledCommands(in: fullEditorState).map(\.id), CommandId.allCases)

        let zeroWorkspaceEditor = CommandRuntimeState(
            focusContext: .editor,
            hasActiveDocument: false,
            hasConflict: false,
            hasMarkedText: false,
            openWorkspaceCount: 0
        )
        XCTAssertEqual(
            Set(registry.enabledCommands(in: zeroWorkspaceEditor).map(\.id)),
            [
                .newFile,
                .openFolder,
                .openFile,
                .openCommandPalette,
                .setAppearanceSystem,
                .setAppearanceLight,
                .setAppearanceDark
            ]
        )
    }

    func testApplyingOverridesSupportsSwapsUnbindsDisplacementsAndDuplicateProtection() {
        let base = CommandRegistry.default

        let swapResult = base.applying(overrides: [
            .openQuickSwitcher: chord("Cmd+Shift+P"),
            .openCommandPalette: chord("Cmd+T")
        ])
        XCTAssertTrue(swapResult.diagnostics.isEmpty)
        XCTAssertEqual(swapResult.registry.effectiveChord(for: .openQuickSwitcher), chord("Cmd+Shift+P"))
        XCTAssertEqual(swapResult.registry.effectiveChord(for: .openCommandPalette), chord("Cmd+T"))
        XCTAssertEqual(swapResult.registry.descriptor(for: .openQuickSwitcher).defaultChord, chord("Cmd+T"))
        assertInjective(swapResult.registry)

        let rotationResult = base.applying(overrides: [
            .openQuickSwitcher: chord("Cmd+Shift+P"),
            .openCommandPalette: chord("Cmd+S"),
            .saveDocument: chord("Cmd+T")
        ])
        XCTAssertTrue(rotationResult.diagnostics.isEmpty)
        XCTAssertEqual(rotationResult.registry.effectiveChord(for: .openQuickSwitcher), chord("Cmd+Shift+P"))
        XCTAssertEqual(rotationResult.registry.effectiveChord(for: .openCommandPalette), chord("Cmd+S"))
        XCTAssertEqual(rotationResult.registry.effectiveChord(for: .saveDocument), chord("Cmd+T"))
        assertInjective(rotationResult.registry)

        let unbindAndReassign = base.applying(overrides: [
            .saveDocument: nil,
            .toggleOutline: chord("Cmd+S")
        ])
        XCTAssertTrue(unbindAndReassign.diagnostics.isEmpty)
        XCTAssertNil(unbindAndReassign.registry.effectiveChord(for: .saveDocument))
        XCTAssertEqual(unbindAndReassign.registry.descriptor(for: .saveDocument).defaultChord, chord("Cmd+S"))
        XCTAssertEqual(unbindAndReassign.registry.effectiveChord(for: .toggleOutline), chord("Cmd+S"))
        assertInjective(unbindAndReassign.registry)

        let displaceResult = base.applying(overrides: [
            .toggleOutline: chord("Cmd+S")
        ])
        XCTAssertEqual(displaceResult.registry.effectiveChord(for: .toggleOutline), chord("Cmd+S"))
        XCTAssertNil(displaceResult.registry.effectiveChord(for: .saveDocument))
        XCTAssertEqual(
            displaceResult.diagnostics,
            [
                KeymapDiagnostic(
                    severity: .warning,
                    reason: .displacedDefaultChord(
                        displacedCommand: .saveDocument,
                        claimedBy: .toggleOutline,
                        chord: chord("Cmd+S")
                    )
                )
            ]
        )
        assertInjective(displaceResult.registry)

        let dupUnclaimedDefault = base.applying(overrides: [
            .openQuickSwitcher: chord("Cmd+U"),
            .toggleOutline: chord("Cmd+U")
        ])
        XCTAssertEqual(dupUnclaimedDefault.registry.effectiveChord(for: .openQuickSwitcher), chord("Cmd+U"))
        XCTAssertEqual(dupUnclaimedDefault.registry.effectiveChord(for: .toggleOutline), chord("Cmd+Shift+\\"))
        XCTAssertEqual(
            dupUnclaimedDefault.diagnostics,
            [
                KeymapDiagnostic(
                    severity: .warning,
                    reason: .duplicateChordOverride(
                        command: .toggleOutline,
                        existingCommand: .openQuickSwitcher,
                        chord: chord("Cmd+U")
                    )
                )
            ]
        )
        assertInjective(dupUnclaimedDefault.registry)

        let dupClaimedDefault = base.applying(overrides: [
            .openQuickSwitcher: chord("Cmd+Shift+\\"),
            .toggleOutline: chord("Cmd+Shift+\\")
        ])
        XCTAssertEqual(dupClaimedDefault.registry.effectiveChord(for: .openQuickSwitcher), chord("Cmd+Shift+\\"))
        XCTAssertNil(dupClaimedDefault.registry.effectiveChord(for: .toggleOutline))
        XCTAssertEqual(
            dupClaimedDefault.diagnostics,
            [
                KeymapDiagnostic(
                    severity: .warning,
                    reason: .duplicateChordOverride(
                        command: .toggleOutline,
                        existingCommand: .openQuickSwitcher,
                        chord: chord("Cmd+Shift+\\")
                    )
                )
            ]
        )
        assertInjective(dupClaimedDefault.registry)
    }

    func testKeymapLoaderDefaultPathMissingFileAndIOFailure() throws {
        let defaultURL = KeymapOverrideLoader.defaultFileURL
        XCTAssertTrue(defaultURL.path.hasSuffix("/.config/galley/keymap.json"))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-keymap-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let missingURL = tempDir.appendingPathComponent("nonexistent/keymap.json")
        let missingResult = KeymapOverrideLoader(fileURL: missingURL).load()
        XCTAssertEqual(missingResult.source, .defaultMissingFile)
        XCTAssertEqual(missingResult.registry, .default)
        XCTAssertTrue(missingResult.diagnostics.isEmpty)

        let directoryAsFileResult = KeymapOverrideLoader(fileURL: tempDir).load()
        XCTAssertEqual(directoryAsFileResult.source, .fallbackToDefaults)
        XCTAssertEqual(directoryAsFileResult.registry, .default)
        XCTAssertEqual(directoryAsFileResult.diagnostics.count, 1)
        XCTAssertEqual(directoryAsFileResult.diagnostics.first?.severity, .error)
        guard case .ioFailure = directoryAsFileResult.diagnostics.first?.reason else {
            XCTFail("Expected ioFailure, got \(String(describing: directoryAsFileResult.diagnostics.first))")
            return
        }

        let validFileURL = tempDir.appendingPathComponent("keymap.json")
        let validJSON = Data(#"{"openQuickSwitcher":"Cmd+P","reloadFromDisk":"Cmd+R"}"#.utf8)
        try validJSON.write(to: validFileURL)

        let fileResult = KeymapOverrideLoader(fileURL: validFileURL).load()
        XCTAssertEqual(fileResult.source, .loadedFile(processedEntries: 2, appliedOverrides: 2))
        XCTAssertTrue(fileResult.diagnostics.isEmpty)
        XCTAssertEqual(fileResult.registry.effectiveChord(for: .openQuickSwitcher), chord("Cmd+P"))
        XCTAssertEqual(fileResult.registry.effectiveChord(for: .reloadFromDisk), chord("Cmd+R"))
        XCTAssertNil(fileResult.registry.descriptor(for: .reloadFromDisk).defaultChord)
        assertInjective(fileResult.registry)
    }

    func testKeymapLoaderHandlesValidOverridesSwapsUnbindsAndBadSiblings() {
        let loader = KeymapOverrideLoader()

        let emptyResult = loader.load(data: Data("{}".utf8))
        XCTAssertEqual(emptyResult.source, .loadedFile(processedEntries: 0, appliedOverrides: 0))
        XCTAssertEqual(emptyResult.registry, .default)
        XCTAssertTrue(emptyResult.diagnostics.isEmpty)

        let mixedJSON = Data(
            """
            {
              "openQuickSwitcher": "Cmd+Shift+P",
              "openCommandPalette": "Cmd+T",
              "closeWorkspace": null,
              "reloadFromDisk": "Cmd+R",
              "unknownCommandName": "Cmd+K",
              "saveDocument": 42,
              "toggleOutline": ["Cmd+L"],
              "toggleViewMode": {"chord": "Cmd+M"},
              "openFile": true,
              "copyMarkdown": "Opt+3",
              "copyRenderedRichText": "Opt+Shift+7",
              "copyPathAndHeadingReference": "Opt+e",
              "previousWorkspace": "Opt+`",
              "nextWorkspace": "Cmd+F99"
            }
            """.utf8
        )

        let result = loader.load(data: mixedJSON)
        XCTAssertEqual(result.source, .loadedFile(processedEntries: 14, appliedOverrides: 4))
        assertInjective(result.registry)

        XCTAssertEqual(result.registry.effectiveChord(for: .openQuickSwitcher), chord("Cmd+Shift+P"))
        XCTAssertEqual(result.registry.effectiveChord(for: .openCommandPalette), chord("Cmd+T"))
        XCTAssertNil(result.registry.effectiveChord(for: .closeWorkspace))
        XCTAssertEqual(result.registry.effectiveChord(for: .reloadFromDisk), chord("Cmd+R"))

        XCTAssertEqual(result.registry.effectiveChord(for: .saveDocument), chord("Cmd+S"))
        XCTAssertEqual(result.registry.effectiveChord(for: .toggleOutline), chord("Cmd+Shift+\\"))
        XCTAssertEqual(result.registry.effectiveChord(for: .toggleViewMode), chord("Cmd+Shift+M"))
        XCTAssertEqual(result.registry.effectiveChord(for: .openFile), chord("Cmd+O"))
        XCTAssertEqual(result.registry.effectiveChord(for: .copyMarkdown), chord("Cmd+C"))
        XCTAssertEqual(result.registry.effectiveChord(for: .copyRenderedRichText), chord("Cmd+Shift+C"))
        XCTAssertEqual(result.registry.effectiveChord(for: .copyPathAndHeadingReference), chord("Cmd+Shift+Opt+C"))
        XCTAssertEqual(result.registry.effectiveChord(for: .previousWorkspace), chord("Cmd+Shift+["))
        XCTAssertEqual(result.registry.effectiveChord(for: .nextWorkspace), chord("Cmd+Shift+]"))

        let reasons = result.diagnostics.map(\.reason)
        XCTAssertTrue(result.diagnostics.allSatisfy { $0.severity == .warning })
        XCTAssertEqual(reasons.count, 10)
        XCTAssertTrue(reasons.contains(.unknownCommand(key: "unknownCommandName")))
        XCTAssertTrue(reasons.contains(.invalidBindingValue(command: .saveDocument)))
        XCTAssertTrue(reasons.contains(.invalidBindingValue(command: .toggleOutline)))
        XCTAssertTrue(reasons.contains(.invalidBindingValue(command: .toggleViewMode)))
        XCTAssertTrue(reasons.contains(.invalidBindingValue(command: .openFile)))
        XCTAssertTrue(reasons.contains(.nonCommandChordRejected(command: .copyMarkdown, rawChord: "Opt+3")))
        XCTAssertTrue(reasons.contains(.nonCommandChordRejected(command: .copyRenderedRichText, rawChord: "Opt+Shift+7")))
        XCTAssertTrue(reasons.contains(.nonCommandChordRejected(command: .copyPathAndHeadingReference, rawChord: "Opt+e")))
        XCTAssertTrue(reasons.contains(.nonCommandChordRejected(command: .previousWorkspace, rawChord: "Opt+`")))
        XCTAssertTrue(reasons.contains(.invalidChordSyntax(command: .nextWorkspace, rawChord: "Cmd+F99", error: .unsupportedKey("F99"))))
    }

    func testKeymapLoaderRejectsAllInternationalOptionAndDeadKeyOverrides() {
        let loader = KeymapOverrideLoader()
        let json = Data(
            """
            {
              "selectWorkspace1": "Opt+3",
              "selectWorkspace2": "Opt+5",
              "selectWorkspace3": "Opt+7",
              "selectWorkspace4": "Opt+Shift+7",
              "selectWorkspace5": "Opt+e",
              "selectWorkspace6": "Opt+u",
              "selectWorkspace7": "Opt+i",
              "selectWorkspace8": "Opt+n",
              "selectWorkspace9": "Opt+`",
              "reloadFromDisk": "Cmd+R"
            }
            """.utf8
        )

        let result = loader.load(data: json)
        XCTAssertEqual(result.source, .loadedFile(processedEntries: 10, appliedOverrides: 1))
        XCTAssertEqual(result.registry.effectiveChord(for: .reloadFromDisk), chord("Cmd+R"))
        XCTAssertEqual(result.diagnostics.count, 9)
        for index in 1...9 {
            let command = CommandId.selectWorkspace(index: index)!
            XCTAssertEqual(result.registry.effectiveChord(for: command), chord("Cmd+\(index)"))
            XCTAssertTrue(result.diagnostics.contains {
                if case .nonCommandChordRejected(let rejectedCommand, _) = $0.reason {
                    return rejectedCommand == command && $0.severity == .warning
                }
                return false
            })
        }
        assertInjective(result.registry)
    }

    func testKeymapLoaderReportsDuplicateAndDisplacedOverrides() {
        let loader = KeymapOverrideLoader()
        let json = Data(
            """
            {
              "openQuickSwitcher": "Cmd+S",
              "toggleOutline": "Cmd+S"
            }
            """.utf8
        )

        let result = loader.load(data: json)
        XCTAssertEqual(result.source, .loadedFile(processedEntries: 2, appliedOverrides: 1))
        XCTAssertEqual(result.registry.effectiveChord(for: .openQuickSwitcher), chord("Cmd+S"))
        XCTAssertEqual(result.registry.effectiveChord(for: .toggleOutline), chord("Cmd+Shift+\\"))
        XCTAssertNil(result.registry.effectiveChord(for: .saveDocument))
        XCTAssertEqual(
            result.diagnostics,
            [
                KeymapDiagnostic(
                    severity: .warning,
                    reason: .duplicateChordOverride(
                        command: .toggleOutline,
                        existingCommand: .openQuickSwitcher,
                        chord: chord("Cmd+S")
                    )
                ),
                KeymapDiagnostic(
                    severity: .warning,
                    reason: .displacedDefaultChord(
                        displacedCommand: .saveDocument,
                        claimedBy: .openQuickSwitcher,
                        chord: chord("Cmd+S")
                    )
                )
            ]
        )
        assertInjective(result.registry)
    }

    func testKeymapLoaderFallsBackCleanlyOnMalformedJSONAndNonObjectTopLevel() {
        let loader = KeymapOverrideLoader()
        let brokenInputs = [
            "",
            "{invalid json",
            "[\"Cmd+T\"]",
            "\"Cmd+T\"",
            "123",
            "true",
            "null"
        ]

        for raw in brokenInputs {
            let result = loader.load(data: Data(raw.utf8))
            XCTAssertEqual(result.source, .fallbackToDefaults, "raw: \(raw)")
            XCTAssertEqual(result.registry, .default, "raw: \(raw)")
            XCTAssertEqual(result.diagnostics.count, 1, "raw: \(raw)")
            XCTAssertEqual(result.diagnostics.first?.severity, .error, "raw: \(raw)")
            guard case .malformedJSON = result.diagnostics.first?.reason else {
                XCTFail("Expected malformedJSON for '\(raw)', got \(String(describing: result.diagnostics.first))")
                continue
            }
        }
    }
}
