import AppKit
import Foundation
import GalleyCore
import XCTest
@testable import GalleyApp

@MainActor
private final class SpyMenuTarget: NSObject, NSUserInterfaceValidations {
    var invokedSelectors: [String] = []

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        true
    }

    @objc func openQuickSwitcher(_ sender: Any?) { invokedSelectors.append("openQuickSwitcher:") }
    @objc func openCommandPalette(_ sender: Any?) { invokedSelectors.append("openCommandPalette:") }
    @objc func followLink(_ sender: Any?) { invokedSelectors.append("followLink:") }
    @objc func findInDocument(_ sender: Any?) { invokedSelectors.append("findInDocument:") }
    @objc func findAndReplaceInDocument(_ sender: Any?) { invokedSelectors.append("findAndReplaceInDocument:") }
    @objc func findNextMatch(_ sender: Any?) { invokedSelectors.append("findNextMatch:") }
    @objc func findPreviousMatch(_ sender: Any?) { invokedSelectors.append("findPreviousMatch:") }
    @objc func saveDocument(_ sender: Any?) { invokedSelectors.append("saveDocument:") }
    @objc func copyMarkdown(_ sender: Any?) { invokedSelectors.append("copyMarkdown:") }
    @objc func copyRenderedRichText(_ sender: Any?) { invokedSelectors.append("copyRenderedRichText:") }
    @objc func copyPathAndHeadingReference(_ sender: Any?) { invokedSelectors.append("copyPathAndHeadingReference:") }
    @objc func pasteAsIs(_ sender: Any?) { invokedSelectors.append("pasteAsIs:") }
    @objc func toggleBold(_ sender: Any?) { invokedSelectors.append("toggleBold:") }
    @objc func toggleItalic(_ sender: Any?) { invokedSelectors.append("toggleItalic:") }
    @objc func toggleStrikethrough(_ sender: Any?) { invokedSelectors.append("toggleStrikethrough:") }
    @objc func toggleInlineCode(_ sender: Any?) { invokedSelectors.append("toggleInlineCode:") }
    @objc func insertLink(_ sender: Any?) { invokedSelectors.append("insertLink:") }
    @objc func toggleTaskCheckbox(_ sender: Any?) { invokedSelectors.append("toggleTaskCheckbox:") }
    @objc func toggleOutline(_ sender: Any?) { invokedSelectors.append("toggleOutline:") }
    @objc func toggleViewMode(_ sender: Any?) { invokedSelectors.append("toggleViewMode:") }
    @objc func setAppearanceSystem(_ sender: Any?) { invokedSelectors.append("setAppearanceSystem:") }
    @objc func setAppearanceLight(_ sender: Any?) { invokedSelectors.append("setAppearanceLight:") }
    @objc func setAppearanceDark(_ sender: Any?) { invokedSelectors.append("setAppearanceDark:") }
    @objc func selectWorkspace1(_ sender: Any?) { invokedSelectors.append("selectWorkspace1:") }
    @objc func selectWorkspace2(_ sender: Any?) { invokedSelectors.append("selectWorkspace2:") }
    @objc func selectWorkspace3(_ sender: Any?) { invokedSelectors.append("selectWorkspace3:") }
    @objc func selectWorkspace4(_ sender: Any?) { invokedSelectors.append("selectWorkspace4:") }
    @objc func selectWorkspace5(_ sender: Any?) { invokedSelectors.append("selectWorkspace5:") }
    @objc func selectWorkspace6(_ sender: Any?) { invokedSelectors.append("selectWorkspace6:") }
    @objc func selectWorkspace7(_ sender: Any?) { invokedSelectors.append("selectWorkspace7:") }
    @objc func selectWorkspace8(_ sender: Any?) { invokedSelectors.append("selectWorkspace8:") }
    @objc func selectWorkspace9(_ sender: Any?) { invokedSelectors.append("selectWorkspace9:") }
    @objc func previousWorkspace(_ sender: Any?) { invokedSelectors.append("previousWorkspace:") }
    @objc func nextWorkspace(_ sender: Any?) { invokedSelectors.append("nextWorkspace:") }
    @objc func reloadFromDisk(_ sender: Any?) { invokedSelectors.append("reloadFromDisk:") }
    @objc func keepMyEdits(_ sender: Any?) { invokedSelectors.append("keepMyEdits:") }
    @objc func viewConflictDiff(_ sender: Any?) { invokedSelectors.append("viewConflictDiff:") }
    @objc func openFolder(_ sender: Any?) { invokedSelectors.append("openFolder:") }
    @objc func openFile(_ sender: Any?) { invokedSelectors.append("openFile:") }
    @objc func closeWorkspace(_ sender: Any?) { invokedSelectors.append("closeWorkspace:") }
}

@MainActor
private final class TestPaletteFocusSource: GalleyPaletteFocusSource {
    var isPaletteActive: Bool
    weak var paletteWindow: NSWindow?

    init(isPaletteActive: Bool, paletteWindow: NSWindow? = nil) {
        self.isPaletteActive = isPaletteActive
        self.paletteWindow = paletteWindow
    }
}

@MainActor
final class InputTests: XCTestCase {
    private func makeTempDirectory(prefix: String = "galley-input-tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeIsolatedPasteboard() -> NSPasteboard {
        let pb = NSPasteboard.withUniqueName()
        addTeardownBlock { @MainActor in
            pb.releaseGlobally()
        }
        return pb
    }

    private func makeWindowAndCoordinator(
        builtMenu: BuiltMainMenu = MainMenuBuilder.build(registry: .default),
        initialMode: EditorChromeMode = .technicalIDE,
        appearanceController: AppearanceController = .shared
    ) throws -> (controller: MainWindowController, coordinator: GalleyInputCoordinator) {
        TestApplication.start()
        let tempDir = try makeTempDirectory(prefix: "galley-input-session")
        let sessionStore = SessionStore(fileURL: tempDir.appendingPathComponent("session.json"))
        let controller = MainWindowController(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
            initialMode: initialMode,
            autoWatchFiles: false,
            sessionStore: sessionStore,
            appearanceController: appearanceController
        )
        let coordinator = GalleyInputCoordinator(
            builtMainMenu: builtMenu,
            appearanceController: appearanceController
        )
        coordinator.attach(to: controller, installEventMonitor: false)
        controller.window?.orderBack(nil)

        addTeardownBlock { @MainActor in
            coordinator.detach()
            controller.shutdownWorkspaces()
            controller.window?.orderOut(nil)
            controller.close()
        }
        return (controller, coordinator)
    }

    private func makeKeyEvent(
        characters: String,
        charactersIgnoringModifiers: String? = nil,
        modifiers: NSEvent.ModifierFlags,
        keyCode: UInt16 = 0,
        windowNumber: Int = 0
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: charactersIgnoringModifiers ?? characters,
                isARepeat: false,
                keyCode: keyCode
            )
        )
    }

    private func assertRichAttributedString(
        _ attributed: NSAttributedString,
        expectedLinkURL: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let fullText = attributed.string as NSString
        let boldRange = fullText.range(of: "bold text")
        let italicRange = fullText.range(of: "italic text")
        let linkRange = fullText.range(of: "Galley")

        XCTAssertNotEqual(boldRange.location, NSNotFound, "Missing bold prose in '\(attributed.string)'", file: file, line: line)
        XCTAssertNotEqual(italicRange.location, NSNotFound, "Missing italic prose in '\(attributed.string)'", file: file, line: line)
        XCTAssertNotEqual(linkRange.location, NSNotFound, "Missing link prose in '\(attributed.string)'", file: file, line: line)

        let boldFont = attributed.attribute(.font, at: boldRange.location, effectiveRange: nil) as? NSFont
        let italicFont = attributed.attribute(.font, at: italicRange.location, effectiveRange: nil) as? NSFont

        XCTAssertTrue(
            boldFont.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } ?? false,
            "Expected bold font trait on 'bold text'",
            file: file,
            line: line
        )
        XCTAssertTrue(
            italicFont.map { NSFontManager.shared.traits(of: $0).contains(.italicFontMask) } ?? false,
            "Expected italic font trait on 'italic text'",
            file: file,
            line: line
        )

        let rawLink = attributed.attribute(.link, at: linkRange.location, effectiveRange: nil)
        let resolvedLink: String?
        if let url = rawLink as? URL {
            resolvedLink = url.absoluteString
        } else if let str = rawLink as? String {
            resolvedLink = str
        } else {
            resolvedLink = nil
        }
        XCTAssertEqual(resolvedLink, expectedLinkURL, file: file, line: line)
    }

    func testAll15Spike6InternationalDeadKeyAndCJKIMECasesPassWithZeroStolenKeys() throws {
        let (controller, coordinator) = try makeWindowAndCoordinator(initialMode: .monospaceWriter)
        _ = controller.openScratchDocument(text: "", title: "IME", chromeMode: .monospaceWriter)

        let window = try XCTUnwrap(controller.window)
        let textView = controller.editorController.textView
        let pasteboard = makeIsolatedPasteboard()
        textView.pasteboard = pasteboard
        window.makeFirstResponder(textView)

        let internationalCases: [(label: String, chars: String, ign: String, mods: NSEvent.ModifierFlags, keyCode: UInt16)] = [
            ("UK Opt+3 (#)", "#", "3", [.option], 20),
            ("DE Opt+5 ([)", "[", "5", [.option], 23),
            ("DE Opt+6 (])", "]", "6", [.option], 22),
            ("DE Opt+7 (|)", "|", "7", [.option], 26),
            ("DE Opt+Shift+7 (\\)", "\\", "7", [.option, .shift], 26),
            ("DE Opt+8 ({)", "{", "8", [.option], 28),
            ("DE Opt+9 (})", "}", "9", [.option], 25)
        ]
        XCTAssertEqual(internationalCases.count, 7)

        for entry in internationalCases {
            controller.editorController.loadDocument(text: "", stabilize: true)
            window.makeFirstResponder(textView)
            let event = try makeKeyEvent(
                characters: entry.chars,
                charactersIgnoringModifiers: entry.ign,
                modifiers: entry.mods,
                keyCode: entry.keyCode,
                windowNumber: window.windowNumber
            )

            guard case .passThroughToTextInputContext = coordinator.router.route(event: event) else {
                XCTFail("Expected passThroughToTextInputContext for \(entry.label)")
                continue
            }
            XCTAssertNil(KeyEventTranslator.keyChord(from: event), entry.label)
            XCTAssertFalse(coordinator.dispatchKeyEvent(event), "Coordinator stole \(entry.label)")
            XCTAssertFalse(textView.performKeyEquivalent(with: event), "TextView stole \(entry.label)")
            XCTAssertNotNil(coordinator.handleLocalKeyDownEvent(event), "Local monitor stole \(entry.label)")

            let handled = textView.inputContext?.handleEvent(event) ?? false
            XCTAssertTrue(handled, "NSTextInputContext did not handle \(entry.label)")
            XCTAssertEqual(textView.galleyTextStorage.string, entry.chars, "Wrong character for \(entry.label)")
        }

        let deadKeyCases: [(label: String, deadKey: String, mark: String, vowel: String, expected: String)] = [
            ("Opt+e then e -> é", "e", "´", "e", "é"),
            ("Opt+u then u -> ü", "u", "¨", "u", "ü"),
            ("Opt+i then o -> ô", "i", "ˆ", "o", "ô"),
            ("Opt+n then n -> ñ", "n", "˜", "n", "ñ"),
            ("Opt+` then a -> à", "`", "`", "a", "à")
        ]
        XCTAssertEqual(deadKeyCases.count, 5)

        for entry in deadKeyCases {
            controller.editorController.loadDocument(text: "", stabilize: true)
            window.makeFirstResponder(textView)

            let deadEvent = try makeKeyEvent(
                characters: "",
                charactersIgnoringModifiers: entry.deadKey,
                modifiers: [.option],
                windowNumber: window.windowNumber
            )
            let vowelEvent = try makeKeyEvent(
                characters: entry.vowel,
                charactersIgnoringModifiers: entry.vowel,
                modifiers: [],
                windowNumber: window.windowNumber
            )

            guard case .passThroughToTextInputContext = coordinator.router.route(event: deadEvent),
                  case .passThroughToTextInputContext = coordinator.router.route(event: vowelEvent)
            else {
                XCTFail("Dead-key sequence \(entry.label) must pass through untouched")
                continue
            }
            XCTAssertFalse(coordinator.dispatchKeyEvent(deadEvent), entry.label)
            XCTAssertFalse(textView.performKeyEquivalent(with: deadEvent), entry.label)
            XCTAssertFalse(coordinator.dispatchKeyEvent(vowelEvent), entry.label)
            XCTAssertFalse(textView.performKeyEquivalent(with: vowelEvent), entry.label)

            textView.setMarkedText(
                entry.mark,
                selectedRange: NSRange(location: entry.mark.utf16.count, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
            XCTAssertTrue(textView.hasMarkedText(), entry.label)

            textView.insertText(entry.expected, replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertFalse(textView.hasMarkedText(), entry.label)
            XCTAssertEqual(textView.galleyTextStorage.string, entry.expected, entry.label)
            XCTAssertTrue(textView.hasEmptyRenderingAttributes(), "Leaked rendering attributes after \(entry.label)")
        }

        let tempDir = try makeTempDirectory(prefix: "galley-ime-file")
        let backedURL = tempDir.appendingPathComponent("ime.md")
        try Data("Base **bold** ".utf8).write(to: backedURL)
        _ = try controller.openStandaloneFile(at: backedURL, chromeMode: .monospaceWriter)
        let imeFileTextView = controller.editorController.textView
        imeFileTextView.pasteboard = pasteboard
        window.makeFirstResponder(imeFileTextView)
        controller.editorController.setSelection(NSRange(location: 0, length: 4))

        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.copyMarkdown))
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.copyRenderedRichText))
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.copyPathAndHeadingReference))
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.saveDocument))

        var atomicNavCallbacks = 0
        let originalAtomicCallback = imeFileTextView.onAtomicSelectionChange
        imeFileTextView.onAtomicSelectionChange = { range in
            atomicNavCallbacks += 1
            originalAtomicCallback?(range)
        }

        let endOffset = imeFileTextView.galleyTextStorage.length
        imeFileTextView.setSelectedRange(NSRange(location: endOffset, length: 0))
        imeFileTextView.setMarkedText(
            "かんじ",
            selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertTrue(imeFileTextView.hasMarkedText())

        let cjkEscape = try makeKeyEvent(
            characters: "\u{001B}",
            modifiers: [],
            keyCode: 53,
            windowNumber: window.windowNumber
        )
        let cjkReturn = try makeKeyEvent(
            characters: "\r",
            modifiers: [],
            keyCode: 36,
            windowNumber: window.windowNumber
        )
        let cjkArrows: [NSEvent] = try [
            ("\u{F702}", UInt16(123)),
            ("\u{F703}", UInt16(124)),
            ("\u{F700}", UInt16(126)),
            ("\u{F701}", UInt16(125))
        ].map { char, keyCode in
            try makeKeyEvent(
                characters: char,
                modifiers: [.numericPad, .function],
                keyCode: keyCode,
                windowNumber: window.windowNumber
            )
        }

        for event in [cjkEscape, cjkReturn] + cjkArrows {
            guard case .passThroughToTextInputContext = coordinator.router.route(event: event) else {
                XCTFail("Active IME navigation/commit key must pass through to NSTextInputContext")
                continue
            }
            XCTAssertFalse(coordinator.dispatchKeyEvent(event))
            XCTAssertFalse(imeFileTextView.performKeyEquivalent(with: event))
            XCTAssertNotNil(coordinator.handleLocalKeyDownEvent(event))
        }

        imeFileTextView.moveLeft(nil)
        imeFileTextView.moveRight(nil)
        XCTAssertEqual(atomicNavCallbacks, 0, "Arrows during active CJK IME must bypass GalleyAtomicNavigator")
        imeFileTextView.onAtomicSelectionChange = originalAtomicCallback

        GalleyPasteboardWriter.writeMarkdown("SENTINEL", to: pasteboard)
        XCTAssertEqual(imeFileTextView.performCopyMarkdown(), .blockedByMarkedText)
        XCTAssertEqual(imeFileTextView.performCopyRenderedRichText(), .blockedByMarkedText)
        XCTAssertEqual(imeFileTextView.performCopyPathAndHeadingReference(), .blockedByMarkedText)
        XCTAssertEqual(pasteboard.string(forType: .string), "SENTINEL")

        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.copyMarkdown))
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.copyRenderedRichText))
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.copyPathAndHeadingReference))
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.saveDocument))

        let cutItem = NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        let pasteItem = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        XCTAssertFalse(imeFileTextView.validateUserInterfaceItem(cutItem))
        XCTAssertFalse(imeFileTextView.validateUserInterfaceItem(pasteItem))

        imeFileTextView.cut(nil)
        imeFileTextView.paste(nil)
        XCTAssertEqual(pasteboard.string(forType: .string), "SENTINEL")

        imeFileTextView.insertText("漢字", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(imeFileTextView.hasMarkedText())
        XCTAssertEqual(imeFileTextView.galleyTextStorage.string, "Base **bold** 漢字")
        XCTAssertTrue(imeFileTextView.hasEmptyRenderingAttributes())

        controller.editorController.setSelection(NSRange(location: 0, length: 4))
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.copyMarkdown))
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.copyRenderedRichText))
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.copyPathAndHeadingReference))
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.saveDocument))

        imeFileTextView.setMarkedText(
            "仮",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertTrue(imeFileTextView.hasMarkedText())
        imeFileTextView.unmarkText()
        XCTAssertFalse(imeFileTextView.hasMarkedText())
        XCTAssertTrue(imeFileTextView.hasEmptyRenderingAttributes())
        XCTAssertEqual(textView.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(textView.unsupportedAttributeAddedCount, 0)
        XCTAssertEqual(imeFileTextView.willSwitchToNSLayoutManagerCount, 0)
        XCTAssertEqual(imeFileTextView.unsupportedAttributeAddedCount, 0)
    }

    func testMainMenuBuilderGeneratesAll6MenusAndAllCommandItems() throws {
        let built = MainMenuBuilder.build(registry: .default)
        let titles = built.mainMenu.items.compactMap { $0.submenu?.title }
        XCTAssertEqual(titles, ["Galley", "File", "Edit", "View", "Navigate", "Workspace"])
        XCTAssertEqual(built.itemsByCommandId.count, CommandId.allCases.count)

        let viewMenu = try XCTUnwrap(built.mainMenu.items.first(where: { $0.submenu?.title == "View" })?.submenu)
        let appearanceSubmenuItem = try XCTUnwrap(viewMenu.items.first(where: { $0.title == "Appearance" }))
        let appearanceSubmenu = try XCTUnwrap(appearanceSubmenuItem.submenu)
        XCTAssertEqual(appearanceSubmenu.items.map(\.title), ["System", "Light", "Dark"])
        XCTAssertEqual(
            appearanceSubmenu.items.map(\.action),
            [
                #selector(GalleyInputCoordinator.setAppearanceSystem(_:)),
                #selector(GalleyInputCoordinator.setAppearanceLight(_:)),
                #selector(GalleyInputCoordinator.setAppearanceDark(_:))
            ]
        )

        let editMenu = try XCTUnwrap(built.mainMenu.items.first(where: { $0.submenu?.title == "Edit" })?.submenu)
        let findMenu = try XCTUnwrap(editMenu.items.first(where: { $0.title == "Find" })?.submenu)
        XCTAssertEqual(
            findMenu.items.map(\.title), ["Find…", "Find and Replace…", "Find Next", "Find Previous"]
        )
        let formatMenu = try XCTUnwrap(editMenu.items.first(where: { $0.title == "Format" })?.submenu)
        XCTAssertEqual(
            formatMenu.items.map(\.title),
            ["Bold", "Italic", "Strikethrough", "Inline Code", "", "Insert Link", "Toggle Task Checkbox"]
        )

        for descriptor in CommandRegistry.default.allDescriptors {
            let item = built.menuItem(for: descriptor.id)
            XCTAssertNotNil(item, "Missing menu item for \(descriptor.id)")
            let expectedTitle = AppearancePreference(commandId: descriptor.id)?.displayName ?? descriptor.title
            XCTAssertEqual(item?.title, expectedTitle)
            XCTAssertEqual(item?.action, Selector(descriptor.selectorName))
            XCTAssertNil(item?.target, "Command items must dispatch through the responder chain (target == nil)")

            if let chord = descriptor.effectiveChord {
                XCTAssertEqual(item?.keyEquivalent, chord.menuKeyEquivalent)
                XCTAssertEqual(
                    item?.keyEquivalentModifierMask.intersection(KeyEventTranslator.relevantModifiers),
                    chord.menuModifierMask
                )
            } else {
                XCTAssertEqual(item?.keyEquivalent, "")
                XCTAssertEqual(item?.keyEquivalentModifierMask, [])
            }
        }
    }

    func testAppearanceMenuCheckmarksSyncWithAppearanceController() throws {
        let defaults = try makeTestDefaults()

        var appliedNames: [NSAppearance.Name?] = []
        let appearanceController = AppearanceController(userDefaults: defaults) { appearance in
            appliedNames.append(appearance?.name)
        }
        let built = MainMenuBuilder.build(registry: .default)
        let (_, coordinator) = try makeWindowAndCoordinator(
            builtMenu: built,
            initialMode: .technicalIDE,
            appearanceController: appearanceController
        )

        let systemItem = try XCTUnwrap(built.menuItem(for: .setAppearanceSystem))
        let lightItem = try XCTUnwrap(built.menuItem(for: .setAppearanceLight))
        let darkItem = try XCTUnwrap(built.menuItem(for: .setAppearanceDark))

        XCTAssertEqual(systemItem.state, .on)
        XCTAssertEqual(lightItem.state, .off)
        XCTAssertEqual(darkItem.state, .off)

        coordinator.setAppearanceLight(nil)
        XCTAssertEqual(appearanceController.preference, .light)
        XCTAssertEqual(appliedNames.last, .some(.aqua))
        XCTAssertTrue(coordinator.validateUserInterfaceItem(systemItem))
        XCTAssertTrue(coordinator.validateUserInterfaceItem(lightItem))
        XCTAssertTrue(coordinator.validateUserInterfaceItem(darkItem))
        XCTAssertEqual(systemItem.state, .off)
        XCTAssertEqual(lightItem.state, .on)
        XCTAssertEqual(darkItem.state, .off)

        coordinator.setAppearanceDark(nil)
        XCTAssertEqual(appearanceController.preference, .dark)
        XCTAssertEqual(appliedNames.last, .some(.darkAqua))
        XCTAssertEqual(systemItem.state, .off)
        XCTAssertEqual(lightItem.state, .off)
        XCTAssertEqual(darkItem.state, .on)

        coordinator.setAppearanceSystem(nil)
        XCTAssertEqual(appearanceController.preference, .system)
        XCTAssertEqual(appliedNames.last, .some(nil))
        XCTAssertEqual(systemItem.state, .on)
        XCTAssertEqual(lightItem.state, .off)
        XCTAssertEqual(darkItem.state, .off)
    }

    func testRealNSMenuPerformKeyEquivalentMatchesAllTrickyAndRemappedChords() throws {
        let tempDir = try makeTempDirectory(prefix: "galley-menu-equiv")
        let keymapURL = tempDir.appendingPathComponent("keymap.json")
        let json = """
        {
          "reloadFromDisk": "Cmd+R",
          "keepMyEdits": "Cmd+Delete",
          "viewConflictDiff": "Cmd+F5"
        }
        """
        try Data(json.utf8).write(to: keymapURL)

        let built = MainMenuBuilder.loadAndBuild(keymapURL: keymapURL)
        XCTAssertTrue(built.diagnostics.isEmpty)

        let spy = SpyMenuTarget()
        for item in built.itemsByCommandId.values {
            item.target = spy
        }

        let router = OptionCInputRouter(activeRegistry: built.registry)
        let cases: [(command: CommandId, chars: String, ign: String, mods: NSEvent.ModifierFlags, keyCode: UInt16)] = [
            (.copyMarkdown, "c", "c", [.command], 8),
            (.copyRenderedRichText, "C", "C", [.command, .shift], 8),
            (.copyPathAndHeadingReference, "Ç", "C", [.command, .shift, .option], 8),
            (.pasteAsIs, "◊", "V", [.command, .shift, .option], 9),
            (.previousWorkspace, "{", "{", [.command, .shift], 33),
            (.nextWorkspace, "}", "}", [.command, .shift], 30),
            (.toggleOutline, "|", "|", [.command, .shift], 42),
            (.toggleViewMode, "M", "M", [.command, .shift], 46),
            (.selectWorkspace1, "1", "1", [.command], 18),
            (.selectWorkspace9, "9", "9", [.command], 25),
            (.openQuickSwitcher, "t", "t", [.command], 17),
            (.openCommandPalette, "P", "P", [.command, .shift], 35),
            (.saveDocument, "s", "s", [.command], 1),
            (.openFile, "o", "o", [.command], 31),
            (.openFolder, "O", "O", [.command, .shift], 31),
            (.closeWorkspace, "w", "w", [.command], 13),
            (.followLink, "\r", "\r", [.command], 36),
            (.findInDocument, "f", "f", [.command], 3),
            (.findAndReplaceInDocument, "ƒ", "f", [.command, .option], 3),
            (.findNextMatch, "g", "g", [.command], 5),
            (.findPreviousMatch, "G", "G", [.command, .shift], 5),
            (.toggleBold, "b", "b", [.command], 11),
            (.toggleItalic, "i", "i", [.command], 34),
            (.toggleStrikethrough, "X", "X", [.command, .shift], 7),
            (.toggleInlineCode, "e", "e", [.command], 14),
            (.insertLink, "k", "k", [.command], 40),
            (.toggleTaskCheckbox, "l", "l", [.command], 37),
            (.reloadFromDisk, "r", "r", [.command], 15),
            (.keepMyEdits, "\u{007F}", "\u{007F}", [.command], 51),
            (.viewConflictDiff, "\u{F708}", "\u{F708}", [.command], 96)
        ]

        for entry in cases {
            spy.invokedSelectors.removeAll()
            let event = try makeKeyEvent(
                characters: entry.chars,
                charactersIgnoringModifiers: entry.ign,
                modifiers: entry.mods,
                keyCode: entry.keyCode
            )
            guard case .dispatchMenuCommand(let descriptor, let normalizedEvent) = router.route(event: event) else {
                XCTFail("Expected dispatchMenuCommand for \(entry.command)")
                continue
            }
            XCTAssertEqual(descriptor.id, entry.command)
            let matched = built.mainMenu.performKeyEquivalent(with: normalizedEvent)
            XCTAssertTrue(matched, "NSMenu.performKeyEquivalent failed to match \(entry.command)")
            XCTAssertEqual(
                spy.invokedSelectors,
                [descriptor.selectorName],
                "Expected exact selector \(descriptor.selectorName) for \(entry.command)"
            )
        }
    }

    func testKeymapOverridesSwapsUnbindsSupersededBlockingAndMalformedFallback() throws {
        let tempDir = try makeTempDirectory(prefix: "galley-keymap-override")

        let overrideURL = tempDir.appendingPathComponent("keymap.json")
        let overrideJSON = """
        {
          "toggleViewMode": "Cmd+Shift+K",
          "openQuickSwitcher": "Cmd+Shift+P",
          "openCommandPalette": "Cmd+T",
          "closeWorkspace": null,
          "saveDocument": null,
          "copyMarkdown": "Opt+3",
          "toggleOutline": "Opt+Shift+7"
        }
        """
        try Data(overrideJSON.utf8).write(to: overrideURL)

        let built = MainMenuBuilder.loadAndBuild(keymapURL: overrideURL)
        guard case .loadedFile(let processed, let applied) = built.loadSource else {
            XCTFail("Expected loadedFile, got \(built.loadSource)")
            return
        }
        XCTAssertEqual(processed, 7)
        XCTAssertEqual(applied, 5)
        XCTAssertEqual(built.diagnostics.count, 2)
        XCTAssertEqual(built.menuItem(for: .toggleViewMode)?.keyEquivalent, "K")
        XCTAssertEqual(built.menuItem(for: .openQuickSwitcher)?.keyEquivalent, "P")
        XCTAssertEqual(built.menuItem(for: .openCommandPalette)?.keyEquivalent, "t")
        XCTAssertEqual(built.menuItem(for: .closeWorkspace)?.keyEquivalent, "")
        XCTAssertEqual(built.menuItem(for: .saveDocument)?.keyEquivalent, "")

        let (controller, coordinator) = try makeWindowAndCoordinator(
            builtMenu: built,
            initialMode: .technicalIDE
        )
        _ = controller.openScratchDocument(text: "# Test\n", title: "Test", chromeMode: .technicalIDE)
        let window = try XCTUnwrap(controller.window)

        var switcherCount = 0
        var paletteCount = 0
        coordinator.onOpenQuickSwitcher = { switcherCount += 1 }
        coordinator.onOpenCommandPalette = { paletteCount += 1 }

        let cmdT = try makeKeyEvent(characters: "t", modifiers: [.command], keyCode: 17, windowNumber: window.windowNumber)
        let cmdShiftP = try makeKeyEvent(characters: "P", modifiers: [.command, .shift], keyCode: 35, windowNumber: window.windowNumber)
        XCTAssertTrue(coordinator.dispatchKeyEvent(cmdT))
        XCTAssertEqual(paletteCount, 1)
        XCTAssertEqual(switcherCount, 0)
        XCTAssertTrue(coordinator.dispatchKeyEvent(cmdShiftP))
        XCTAssertEqual(switcherCount, 1)

        XCTAssertEqual(controller.layoutState.mode, .technicalIDE)
        let remappedToggle = try makeKeyEvent(characters: "K", modifiers: [.command, .shift], keyCode: 40, windowNumber: window.windowNumber)
        XCTAssertTrue(coordinator.dispatchKeyEvent(remappedToggle))
        XCTAssertEqual(controller.layoutState.mode, .monospaceWriter)

        let repeatedRemappedToggle = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command, .shift],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "K",
                charactersIgnoringModifiers: "K",
                isARepeat: true,
                keyCode: 40
            )
        )
        XCTAssertTrue(coordinator.dispatchKeyEvent(repeatedRemappedToggle))
        XCTAssertEqual(controller.layoutState.mode, .monospaceWriter)

        let staleToggle = try makeKeyEvent(characters: "M", modifiers: [.command, .shift], keyCode: 46, windowNumber: window.windowNumber)
        guard case .consumeSupersededDefaultChord(.toggleViewMode) = coordinator.router.route(event: staleToggle) else {
            XCTFail("Expected consumeSupersededDefaultChord(.toggleViewMode) for stale Cmd+Shift+M")
            return
        }
        XCTAssertNil(coordinator.handleLocalKeyDownEvent(staleToggle))
        XCTAssertEqual(controller.layoutState.mode, .monospaceWriter)

        let staleClose = try makeKeyEvent(characters: "w", modifiers: [.command], keyCode: 13, windowNumber: window.windowNumber)
        let staleSave = try makeKeyEvent(characters: "s", modifiers: [.command], keyCode: 1, windowNumber: window.windowNumber)
        guard case .consumeSupersededDefaultChord(.closeWorkspace) = coordinator.router.route(event: staleClose),
              case .consumeSupersededDefaultChord(.saveDocument) = coordinator.router.route(event: staleSave)
        else {
            XCTFail("Expected unbound default chords to be consumed")
            return
        }
        XCTAssertNil(coordinator.handleLocalKeyDownEvent(staleClose))
        XCTAssertEqual(controller.workspaces.count, 1)

        for (ch, mods) in [("q", NSEvent.ModifierFlags.command), ("z", .command), ("Z", [.command, .shift]), ("x", .command), ("v", .command), ("a", .command)] {
            let ev = try makeKeyEvent(characters: ch, modifiers: mods, windowNumber: window.windowNumber)
            guard case .passThroughToAppKit = coordinator.router.route(event: ev) else {
                XCTFail("Expected passThroughToAppKit for Cmd+\(ch)")
                continue
            }
            XCTAssertFalse(coordinator.dispatchKeyEvent(ev))
        }

        let brokenURL = tempDir.appendingPathComponent("broken.json")
        try Data("{not valid json".utf8).write(to: brokenURL)
        let brokenBuilt = MainMenuBuilder.loadAndBuild(keymapURL: brokenURL)
        XCTAssertEqual(brokenBuilt.loadSource, .fallbackToDefaults)
        XCTAssertEqual(brokenBuilt.registry, .default)
        XCTAssertEqual(brokenBuilt.diagnostics.count, 1)
        XCTAssertEqual(brokenBuilt.diagnostics.first?.severity, .error)
        XCTAssertTrue(MainMenuBuilder.formatDiagnostic(brokenBuilt.diagnostics[0]).contains("malformed keymap.json"))
    }

    func testValidationParityAcrossAllFourFocusStatesWorkspaceCountsConflictAndSelection() throws {
        let tempDir = try makeTempDirectory(prefix: "galley-validation-parity")
        let repoDir = tempDir.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let fileURL = repoDir.appendingPathComponent("notes.md")
        try Data("# Heading\n\nSome **bold** [text](#heading).\n".utf8).write(to: fileURL)

        let (controller, coordinator) = try makeWindowAndCoordinator(initialMode: .technicalIDE)
        let window = try XCTUnwrap(controller.window)

        XCTAssertEqual(coordinator.currentFocusContext(), .emptyWorkspace)
        let emptyEnabled = Set(CommandId.allCases.filter { coordinator.validateCommandViaResponderChain($0) })
        XCTAssertEqual(
            emptyEnabled,
            [
                .newFile,
                .openFile,
                .openFolder,
                .openCommandPalette,
                .setAppearanceSystem,
                .setAppearanceLight,
                .setAppearanceDark
            ]
        )
        XCTAssertEqual(
            emptyEnabled,
            Set(CommandRegistry.default.enabledCommands(in: .emptyWorkspace).map(\.id))
        )

        _ = try controller.openWorkspace(at: repoDir, initialFileURL: fileURL)
        let textView = controller.editorController.textView
        window.makeFirstResponder(textView)
        XCTAssertEqual(coordinator.currentFocusContext(), .editor)

        controller.editorController.setSelection(NSRange(location: 0, length: 0))
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.copyMarkdown))
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.copyRenderedRichText))
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.copyPathAndHeadingReference))
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.saveDocument))
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.toggleOutline))
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.toggleViewMode))
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.selectWorkspace1))
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.selectWorkspace2))
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.previousWorkspace))
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.nextWorkspace))
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.reloadFromDisk))
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.keepMyEdits))
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.viewConflictDiff))

        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.followLink))
        controller.editorController.setSelection(
            (textView.galleyTextStorage.string as NSString).range(of: "[text](#heading)")
        )
        let editorState = coordinator.currentRuntimeState()
        for cmd in CommandId.allCases {
            XCTAssertEqual(
                coordinator.validateCommandViaResponderChain(cmd),
                coordinator.registry.isEnabled(cmd, in: editorState),
                "Editor parity mismatch for \(cmd)"
            )
        }

        textView.insertText(" dirty", replacementRange: NSRange(location: textView.galleyTextStorage.length, length: 0))
        let diskText = "# Heading\n\nExternal disk version.\n"
        let diskIdentity = FileIdentity(inode: 777_777, sha256: FileIdentity.sha256(of: Data(diskText.utf8)))
        controller.editorController.handleWatcherEvent(
            .documentReloaded(
                url: fileURL,
                outcome: .conflictDetected(
                    diskInode: diskIdentity.inode,
                    diskSHA256: diskIdentity.sha256,
                    diskText: diskText
                ),
                state: .conflict(
                    baseInode: 1,
                    diskInode: diskIdentity.inode,
                    diskSHA256: diskIdentity.sha256
                )
            )
        )
        XCTAssertTrue(controller.hasDocumentConflict)
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.reloadFromDisk))
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.keepMyEdits))
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.viewConflictDiff))

        coordinator.viewConflictDiff(nil)
        XCTAssertNotNil(controller.editorController.activeDiffSheet)
        coordinator.keepMyEdits(nil)
        XCTAssertNil(controller.editorController.activeDiffSheet)
        XCTAssertFalse(controller.hasDocumentConflict)
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.keepMyEdits))

        controller.setOutlineVisible(true)
        window.makeFirstResponder(controller.documentSymbolsView.tableView)
        XCTAssertEqual(coordinator.currentFocusContext(), .outline)
        let outlineState = coordinator.currentRuntimeState()
        for cmd in CommandId.allCases {
            XCTAssertEqual(
                coordinator.validateCommandViaResponderChain(cmd),
                coordinator.registry.isEnabled(cmd, in: outlineState),
                "Outline parity mismatch for \(cmd)"
            )
        }
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.copyMarkdown))
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.copyRenderedRichText))
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.copyPathAndHeadingReference))
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.saveDocument))

        window.makeFirstResponder(controller.worktreeSidebarView.outlineView)
        XCTAssertEqual(coordinator.currentFocusContext(), .outline)
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.copyMarkdown))

        controller.setChromeMode(.monospaceWriter)
        controller.setOutlineVisible(true)
        window.makeFirstResponder(controller.floatingOutlinePopoverView.tableView)
        XCTAssertEqual(coordinator.currentFocusContext(), .outline)
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.copyMarkdown))
        controller.setOutlineVisible(false)
        controller.setChromeMode(.technicalIDE)

        let unrelatedWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        unrelatedWindow.isReleasedWhenClosed = false
        defer {
            unrelatedWindow.orderOut(nil)
            unrelatedWindow.close()
        }
        let unrelatedEvent = try makeKeyEvent(
            characters: "M",
            modifiers: [.command, .shift],
            keyCode: 46,
            windowNumber: unrelatedWindow.windowNumber
        )
        XCTAssertNotNil(coordinator.handleLocalKeyDownEvent(unrelatedEvent))

        window.makeFirstResponder(textView)
        let panel = NSPanel(
            contentRect: NSRect(x: 100, y: 100, width: 420, height: 220),
            styleMask: [.titled, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        let gate = GalleyPaletteCommandGate(registry: coordinator.registry)
        panel.delegate = gate
        let paletteSource = TestPaletteFocusSource(isPaletteActive: true, paletteWindow: panel)
        coordinator.paletteFocusSource = paletteSource
        defer {
            coordinator.paletteFocusSource = nil
            panel.delegate = nil
            panel.orderOut(nil)
            panel.close()
        }

        XCTAssertEqual(coordinator.currentFocusContext(), .palette)
        let paletteEnabled = Set(CommandId.allCases.filter { coordinator.validateCommandViaResponderChain($0) })
        XCTAssertEqual(paletteEnabled, [.openFile, .openFolder])
        XCTAssertEqual(
            paletteEnabled,
            Set(CommandRegistry.default.enabledCommands(in: .palette).map(\.id))
        )

        coordinator.paletteFocusSource = nil
        coordinator.focusContextOverride = .palette
        let overridePaletteEnabled = Set(CommandId.allCases.filter { coordinator.validateCommandViaResponderChain($0) })
        XCTAssertEqual(overridePaletteEnabled, [.openFile, .openFolder])
        coordinator.focusContextOverride = nil

        for index in 2...9 {
            _ = controller.openScratchDocument(text: "# Scratch \(index)\n", title: "S\(index)")
            XCTAssertEqual(controller.workspaces.count, index)
            XCTAssertTrue(coordinator.validateCommandViaResponderChain(.previousWorkspace))
            XCTAssertTrue(coordinator.validateCommandViaResponderChain(.nextWorkspace))
            for slot in 1...9 {
                let cmd = try XCTUnwrap(CommandId.selectWorkspace(index: slot))
                XCTAssertEqual(
                    coordinator.validateCommandViaResponderChain(cmd),
                    slot <= index,
                    "selectWorkspace\(slot) with \(index) open workspaces"
                )
            }
        }
    }

    private static let editingCommands: [CommandId] = [
        .pasteAsIs, .toggleBold, .toggleItalic, .toggleStrikethrough, .toggleInlineCode, .insertLink, .toggleTaskCheckbox
    ]

    func testEditingCommandsAreEnabledOnlyInTheEditorOfAnOpenDocument() throws {
        let (controller, coordinator) = try makeWindowAndCoordinator(initialMode: .technicalIDE)
        let window = try XCTUnwrap(controller.window)
        func assertEnabled(_ expected: Bool, _ state: String) {
            for command in Self.editingCommands {
                XCTAssertEqual(coordinator.validateCommandViaResponderChain(command), expected, "\(command) \(state)")
            }
        }

        assertEnabled(false, "without a document")
        _ = controller.openScratchDocument(text: "", title: "Empty", chromeMode: .technicalIDE)
        let textView = controller.editorController.textView
        window.makeFirstResponder(textView)
        assertEnabled(true, "in an empty document")

        textView.setMarkedText(
            "かんじ",
            selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        assertEnabled(false, "during composition")
        textView.unmarkText()
        assertEnabled(true, "after composition")

        window.makeFirstResponder(controller.worktreeSidebarView.outlineView)
        assertEnabled(false, "in the sidebar")
        controller.setOutlineVisible(true)
        window.makeFirstResponder(controller.documentSymbolsView.tableView)
        assertEnabled(false, "in the outline")

        window.makeFirstResponder(textView)
        coordinator.focusContextOverride = .palette
        assertEnabled(false, "behind a panel")
        coordinator.focusContextOverride = nil
        assertEnabled(true, "back in the editor")
    }

    func testEditingChordsEditTheDocumentAndYieldToTheUsersKeymap() throws {
        let chords: [(command: CommandId, characters: String, modifiers: NSEvent.ModifierFlags, result: String)] = [
            (.pasteAsIs, "V", [.command, .shift, .option], "- a\n- b\n"),
            (.toggleBold, "b", [.command], "**word**\n"),
            (.toggleItalic, "i", [.command], "*word*\n"),
            (.toggleStrikethrough, "X", [.command, .shift], "~~word~~\n"),
            (.toggleInlineCode, "e", [.command], "`word`\n"),
            (.insertLink, "k", [.command], "[word]()\n"),
            (.toggleTaskCheckbox, "l", [.command], "- [ ] word\n")
        ]
        func run(
            _ registry: CommandRegistry,
            _ body: (GalleyInputCoordinator, GalleyEditorController, (String, NSEvent.ModifierFlags) throws -> Bool) throws -> Void
        ) throws {
            let (controller, coordinator) = try makeWindowAndCoordinator(
                builtMenu: MainMenuBuilder.build(registry: registry),
                initialMode: .technicalIDE
            )
            _ = controller.openScratchDocument(text: "word\n", title: "Word", chromeMode: .technicalIDE)
            let editor = controller.editorController
            let window = try XCTUnwrap(controller.window)
            editor.textView.pasteboard = makeIsolatedPasteboard()
            editor.textView.pasteboard.clearContents()
            editor.textView.pasteboard.setString("- a\n- b", forType: .string)
            window.makeFirstResponder(editor.textView)
            editor.setSelection(NSRange(location: 0, length: 4))
            try body(coordinator, editor) { characters, modifiers in
                coordinator.dispatchKeyEvent(
                    try self.makeKeyEvent(characters: characters, modifiers: modifiers, windowNumber: window.windowNumber)
                )
            }
        }

        for chord in chords {
            try run(.default) { _, editor, press in
                XCTAssertTrue(try press(chord.characters, chord.modifiers))
                XCTAssertEqual(editor.textView.galleyTextStorage.string, chord.result, "\(chord.command)")
            }

            let taken = try XCTUnwrap(CommandRegistry.default.effectiveChord(for: chord.command))
            try run(CommandRegistry.default.applying(overrides: [.openQuickSwitcher: taken]).registry) { coordinator, editor, press in
                var opened = 0
                coordinator.onOpenQuickSwitcher = { opened += 1 }
                XCTAssertTrue(try press(chord.characters, chord.modifiers))
                XCTAssertEqual(opened, 1, "\(chord.command)")
                XCTAssertEqual(editor.textView.galleyTextStorage.string, "word\n", "\(chord.command)")
            }

            let moved = try KeyChord.parse("Cmd+Opt+J").get()
            try run(CommandRegistry.default.applying(overrides: [chord.command: moved]).registry) { _, editor, press in
                XCTAssertTrue(try press(chord.characters, chord.modifiers))
                XCTAssertEqual(editor.textView.galleyTextStorage.string, "word\n", "\(chord.command) old chord")
                XCTAssertTrue(try press("j", [.command, .option]))
                XCTAssertEqual(editor.textView.galleyTextStorage.string, chord.result, "\(chord.command) new chord")
            }
        }
    }

    func testEveryRouteEndsAStyleTheSameWay() throws {
        let styles: [(command: CommandId, characters: String, modifiers: NSEvent.ModifierFlags, delimiter: String)] = [
            (.toggleBold, "b", [.command], "**"),
            (.toggleItalic, "i", [.command], "*"),
            (.toggleStrikethrough, "X", [.command, .shift], "~~"),
            (.toggleInlineCode, "e", [.command], "`")
        ]
        typealias Style = (command: CommandId, characters: String, modifiers: NSEvent.ModifierFlags, delimiter: String)
        let routes: [(name: String, run: (Style, MainWindowController, GalleyInputCoordinator) throws -> Bool)] = [
            ("key", { style, controller, coordinator in
                let window = try XCTUnwrap(controller.window)
                return coordinator.dispatchKeyEvent(
                    try self.makeKeyEvent(characters: style.characters, modifiers: style.modifiers, windowNumber: window.windowNumber)
                )
            }),
            ("menu", { style, controller, coordinator in
                let item = try XCTUnwrap(coordinator.builtMainMenu.menuItem(for: style.command))
                XCTAssertTrue(controller.editorController.textView.validateUserInterfaceItem(item))
                return NSApp.sendAction(try XCTUnwrap(item.action), to: controller.editorController.textView, from: item)
            }),
            ("palette", { style, controller, _ in
                controller.panelCoordinator.presentCommandPalette()
                return controller.panelCoordinator.commandPalettePanel.activateCommand(style.command)
            })
        ]
        for style in styles {
            for route in routes {
                let name = "\(style.command) from the \(route.name)"
                let (controller, coordinator) = try makeWindowAndCoordinator(initialMode: .technicalIDE)
                let editor = controller.editorController
                let text = "\(style.delimiter)word\(style.delimiter)"
                _ = controller.openScratchDocument(text: text, title: "Word", chromeMode: .technicalIDE)
                controller.window?.makeFirstResponder(editor.textView)
                editor.setSelection(NSRange(location: text.utf16.count - style.delimiter.utf16.count, length: 0))
                XCTAssertTrue(try route.run(style, controller, coordinator), name)
                XCTAssertEqual(editor.textView.galleyTextStorage.string, text, name)
                XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: text.utf16.count, length: 0), name)
            }
        }
    }

    func testAnOpenPaletteKeepsCommandsFromTheEditor() {
        let registry = CommandRegistry.default
        let gate = GalleyPaletteCommandGate(registry: registry)
        for command in CommandId.allCases where !registry.isEnabled(command, in: .palette) {
            let action = Selector(registry.descriptor(for: command).selectorName)
            XCTAssertTrue(gate.responds(to: action), "\(command)")
            XCTAssertFalse(gate.validateUserInterfaceItem(NSMenuItem(title: "", action: action, keyEquivalent: "")), "\(command)")
        }
    }

    private static let findCommands: [CommandId] = [
        .findInDocument, .findAndReplaceInDocument, .findNextMatch, .findPreviousMatch
    ]

    func testFindCommandsAreEnabledWhereverADocumentIsOnScreen() throws {
        let (controller, coordinator) = try makeWindowAndCoordinator(initialMode: .technicalIDE)
        let window = try XCTUnwrap(controller.window)
        func assertEnabled(_ expected: Bool, _ state: String) {
            for command in Self.findCommands {
                XCTAssertEqual(coordinator.validateCommandViaResponderChain(command), expected, "\(command) \(state)")
            }
        }

        assertEnabled(false, "without a document")
        _ = controller.openScratchDocument(text: "word\n", title: "Word", chromeMode: .technicalIDE)
        let editor = controller.editorController
        window.makeFirstResponder(editor.textView)
        assertEnabled(true, "in the editor")

        editor.textView.setMarkedText(
            "かんじ",
            selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        assertEnabled(false, "during composition")
        coordinator.findInDocument(nil)
        coordinator.findAndReplaceInDocument(nil)
        coordinator.findNextMatch(nil)
        coordinator.findPreviousMatch(nil)
        XCTAssertFalse(editor.find.isOpen)
        XCTAssertTrue(editor.textView.hasMarkedText())
        editor.textView.unmarkText()

        coordinator.findInDocument(nil)
        XCTAssertFalse(window.firstResponder === editor.textView)
        assertEnabled(true, "in the find field")
        for command in Self.editingCommands {
            XCTAssertFalse(coordinator.validateCommandViaResponderChain(command), "\(command) in the find field")
        }

        window.makeFirstResponder(controller.worktreeSidebarView.outlineView)
        assertEnabled(true, "in the sidebar")
        coordinator.focusContextOverride = .palette
        assertEnabled(false, "behind a panel")
    }

    func testFindChordsWorkInTheEditorAndTheFieldAndYieldToTheUsersKeymap() throws {
        func run(
            _ registry: CommandRegistry,
            _ body: (GalleyEditorController, NSWindow, (String, NSEvent.ModifierFlags) throws -> Void) throws -> Void
        ) throws {
            let (controller, coordinator) = try makeWindowAndCoordinator(
                builtMenu: MainMenuBuilder.build(registry: registry),
                initialMode: .technicalIDE
            )
            _ = controller.openScratchDocument(text: "word a\nword b\nword c\n", title: "Word", chromeMode: .technicalIDE)
            let window = try XCTUnwrap(controller.window)
            window.makeFirstResponder(controller.editorController.textView)
            controller.editorController.setSelection(NSRange(location: 0, length: 4))
            try body(controller.editorController, window) { characters, modifiers in
                let event = try self.makeKeyEvent(
                    characters: characters, modifiers: modifiers, windowNumber: window.windowNumber
                )
                XCTAssertTrue(coordinator.dispatchKeyEvent(event))
            }
        }

        try run(.default) { editor, window, press in
            let find = editor.find
            try press("f", [.command])
            XCTAssertTrue(find.isOpen)
            XCTAssertFalse(find.bar.showsReplaceRow)
            XCTAssertEqual(find.bar.query, "word")

            for (chord, modifiers, location) in [
                ("g", NSEvent.ModifierFlags.command, 7), ("G", [.command, .shift], 0), ("G", [.command, .shift], 14)
            ] {
                try press(chord, modifiers)
                XCTAssertEqual(editor.textView.selectedRange().location, location, "from the field")
            }
            window.makeFirstResponder(editor.textView)
            try press("g", [.command])
            XCTAssertEqual(editor.textView.selectedRange().location, 0, "from the editor")
            XCTAssertTrue(window.firstResponder === editor.textView)

            try press("f", [.command, .option])
            XCTAssertTrue(find.bar.showsReplaceRow)
            find.close()
            XCTAssertFalse(find.isOpen)
            try press("g", [.command])
            XCTAssertFalse(find.isOpen, "stepping does not need the bar")
            XCTAssertEqual(editor.textView.selectedRange().location, 7)
        }

        let moved = try KeyChord.parse("Cmd+Opt+J").get()
        try run(CommandRegistry.default.applying(overrides: [.findInDocument: moved]).registry) { editor, _, press in
            try press("f", [.command])
            XCTAssertFalse(editor.find.isOpen)
            try press("j", [.command, .option])
            XCTAssertTrue(editor.find.isOpen)
        }
    }

    func testMenuCommandsInTheFindFieldActOnTheField() throws {
        let (controller, coordinator) = try makeWindowAndCoordinator(initialMode: .technicalIDE)
        _ = controller.openScratchDocument(text: "word\n", title: "Word", chromeMode: .technicalIDE)
        let window = try XCTUnwrap(controller.window)
        let editor = controller.editorController
        window.makeFirstResponder(editor.textView)
        editor.textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        RunLoop.current.run(until: Date())
        coordinator.findInDocument(nil)

        let bar = editor.find.bar
        let field = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertTrue(field.isDescendant(of: bar.queryField))
        field.insertText("wor", replacementRange: NSRange(location: NSNotFound, length: 0))
        RunLoop.current.run(until: Date())

        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.copyMarkdown), "nothing is selected in the field")
        field.selectAll(nil)
        XCTAssertTrue(coordinator.validateCommandViaResponderChain(.copyMarkdown))

        XCTAssertTrue(field.tryToPerform(NSSelectorFromString("undo:"), with: nil))
        XCTAssertEqual(bar.query, "")
        XCTAssertEqual(editor.textView.galleyTextStorage.string, "xword\n", "typing in the field goes first")
        XCTAssertTrue(field.tryToPerform(NSSelectorFromString("undo:"), with: nil))
        XCTAssertEqual(editor.textView.galleyTextStorage.string, "word\n")
        XCTAssertTrue(field.tryToPerform(NSSelectorFromString("redo:"), with: nil))
        XCTAssertEqual(bar.query, "wor")
    }

    func testEachWorkspaceKeepsItsOwnFindBar() throws {
        let (controller, coordinator) = try makeWindowAndCoordinator(initialMode: .technicalIDE)
        let window = try XCTUnwrap(controller.window)
        func search(for query: String) {
            window.makeFirstResponder(controller.editorController.textView)
            coordinator.findInDocument(nil)
            (window.firstResponder as? NSTextView)?.insertText(query, replacementRange: NSRange(location: NSNotFound, length: 0))
        }

        _ = controller.openScratchDocument(text: "one one\n", title: "First", chromeMode: .technicalIDE)
        let first = controller.editorController
        search(for: "one")
        XCTAssertEqual(first.find.bar.status, .matches(current: 1, total: 2))

        _ = controller.openScratchDocument(text: "one two\n", title: "Second", chromeMode: .technicalIDE)
        let second = controller.editorController
        XCTAssertFalse(first === second)
        XCTAssertFalse(second.find.isOpen, "a new workspace starts without a bar")
        XCTAssertTrue(second.layoutManagerDelegate.matchHighlights.ranges.isEmpty)
        search(for: "two")
        XCTAssertEqual(second.find.bar.status, .matches(current: 1, total: 1))

        coordinator.selectWorkspace1(nil)
        XCTAssertTrue(controller.editorController === first)
        XCTAssertTrue(first.find.isOpen)
        XCTAssertEqual(first.find.bar.query, "one")
        XCTAssertEqual(first.layoutManagerDelegate.matchHighlights.ranges.count, 2)

        coordinator.closeWorkspace(nil)
        coordinator.closeWorkspace(nil)
        _ = controller.openScratchDocument(text: "one\n", title: "Third", chromeMode: .technicalIDE)
        let third = controller.editorController
        XCTAssertFalse(third.find.isOpen, "nothing is left of a closed workspace")
        XCTAssertEqual(third.find.bar.query, "")
        XCTAssertTrue(third.layoutManagerDelegate.matchHighlights.ranges.isEmpty)
    }

    func testAllThreePasteboardWritersAndWorkspaceContextSwitching() throws {
        let tempDir = try makeTempDirectory(prefix: "galley-pasteboard")
        let repoDir = tempDir.appendingPathComponent("repo", isDirectory: true)
        let docsDir = repoDir.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        let richLine = "Intro with **bold text**, *italic text*, `code_span`, and [Galley](https://example.com/galley)."
        let archMarkdown = """
        Preamble above all headings.

        # Architecture

        ## Layout

        \(richLine)

        ## Layout

        Duplicate heading section body.
        """
        let archURL = docsDir.appendingPathComponent("arch.md")
        try Data(archMarkdown.utf8).write(to: archURL)

        let standaloneMarkdown = """
        Standalone preamble.

        # Section

        Standalone content.
        """
        let standaloneURL = tempDir.appendingPathComponent("standalone.md")
        try Data(standaloneMarkdown.utf8).write(to: standaloneURL)

        let (controller, coordinator) = try makeWindowAndCoordinator(initialMode: .technicalIDE)
        let window = try XCTUnwrap(controller.window)
        let pasteboard = makeIsolatedPasteboard()

        _ = try controller.openWorkspace(at: repoDir, initialFileURL: archURL)
        let worktreeTextView = controller.editorController.textView
        worktreeTextView.pasteboard = pasteboard
        window.makeFirstResponder(worktreeTextView)

        let backing = worktreeTextView.galleyTextStorage.string as NSString
        let richRange = backing.range(of: richLine)
        XCTAssertNotEqual(richRange.location, NSNotFound)

        controller.editorController.setSelection(NSRange(location: richRange.location, length: 0))
        XCTAssertEqual(worktreeTextView.performCopyMarkdown(), .emptySelection)
        XCTAssertEqual(worktreeTextView.performCopyRenderedRichText(), .emptySelection)

        controller.editorController.setSelection(richRange)
        let cmdC = try makeKeyEvent(characters: "c", modifiers: [.command], keyCode: 8, windowNumber: window.windowNumber)
        XCTAssertTrue(coordinator.dispatchKeyEvent(cmdC))
        XCTAssertEqual(pasteboard.string(forType: .string), richLine)
        XCTAssertNil(pasteboard.data(forType: .html))
        XCTAssertNil(pasteboard.data(forType: .rtf))

        pasteboard.clearContents()
        worktreeTextView.copy(nil)
        XCTAssertEqual(pasteboard.string(forType: .string), richLine)

        let cmdShiftC = try makeKeyEvent(
            characters: "C",
            modifiers: [.command, .shift],
            keyCode: 8,
            windowNumber: window.windowNumber
        )
        XCTAssertTrue(coordinator.dispatchKeyEvent(cmdShiftC))
        XCTAssertEqual(pasteboard.pasteboardItems?.count, 1)

        let htmlData = try XCTUnwrap(pasteboard.data(forType: .html))
        let rtfData = try XCTUnwrap(pasteboard.data(forType: .rtf))
        let strippedPlain = try XCTUnwrap(pasteboard.string(forType: .string))

        XCTAssertEqual(strippedPlain, "Intro with bold text, italic text, code_span, and Galley.")
        XCTAssertFalse(strippedPlain.contains("**"))
        XCTAssertFalse(strippedPlain.contains("](https://"))

        let decodedHTML = try XCTUnwrap(
            NSAttributedString(
                html: htmlData,
                options: [.characterEncoding: String.Encoding.utf8.rawValue, .timeout: 20],
                documentAttributes: nil
            )
        )
        let decodedRTF = try XCTUnwrap(NSAttributedString(rtf: rtfData, documentAttributes: nil))
        assertRichAttributedString(decodedHTML, expectedLinkURL: "https://example.com/galley")
        assertRichAttributedString(decodedRTF, expectedLinkURL: "https://example.com/galley")

        let cmdShiftOptC = try makeKeyEvent(
            characters: "Ç",
            charactersIgnoringModifiers: "C",
            modifiers: [.command, .shift, .option],
            keyCode: 8,
            windowNumber: window.windowNumber
        )

        controller.editorController.setSelection(NSRange(location: richRange.location, length: 0))
        XCTAssertTrue(coordinator.dispatchKeyEvent(cmdShiftOptC))
        XCTAssertEqual(pasteboard.string(forType: .string), "docs/arch.md#layout")

        let dupRange = backing.range(of: "Duplicate heading section body.")
        XCTAssertNotEqual(dupRange.location, NSNotFound)
        controller.editorController.setSelection(NSRange(location: dupRange.location, length: 0))
        XCTAssertTrue(coordinator.dispatchKeyEvent(cmdShiftOptC))
        XCTAssertEqual(pasteboard.string(forType: .string), "docs/arch.md#layout-1")

        controller.editorController.setSelection(NSRange(location: 0, length: 0))
        XCTAssertTrue(coordinator.dispatchKeyEvent(cmdShiftOptC))
        XCTAssertEqual(pasteboard.string(forType: .string), "docs/arch.md")

        _ = try controller.openStandaloneFile(at: standaloneURL)
        let standaloneTextView = controller.editorController.textView
        standaloneTextView.pasteboard = pasteboard
        window.makeFirstResponder(standaloneTextView)

        let standaloneBacking = standaloneTextView.galleyTextStorage.string as NSString
        let standaloneBodyRange = standaloneBacking.range(of: "Standalone content.")
        XCTAssertNotEqual(standaloneBodyRange.location, NSNotFound)

        controller.editorController.setSelection(NSRange(location: standaloneBodyRange.location, length: 0))
        XCTAssertTrue(coordinator.dispatchKeyEvent(cmdShiftOptC))
        XCTAssertEqual(pasteboard.string(forType: .string), "standalone.md#section")

        controller.editorController.setSelection(NSRange(location: 0, length: 0))
        XCTAssertTrue(coordinator.dispatchKeyEvent(cmdShiftOptC))
        XCTAssertEqual(pasteboard.string(forType: .string), "standalone.md")
    }

    func testLaunchConfigurationParsesKeymapAndInputLiveProbeFlags() {
        let config = LaunchConfiguration.parse(arguments: [
            "GalleyApp",
            "--keymap-file", "/tmp/custom-keymap.json",
            "--input-live-probe"
        ])
        XCTAssertEqual(config.keymapFilePath, "/tmp/custom-keymap.json")
        XCTAssertTrue(config.inputLiveProbe)
    }

    func testPasteboardSnapshotCapturesAndRestoresMultiTypeContents() {
        let pasteboard = makeIsolatedPasteboard()
        let payload = RenderedRichTextPayload(
            html: "<p><strong>Hi</strong></p>",
            rtf: "{\\rtf1\\ansi Hi}",
            plainText: "Hi"
        )
        XCTAssertTrue(GalleyPasteboardWriter.writeRenderedRichText(payload, to: pasteboard))
        let snapshot = GalleyPasteboardSnapshot.capture(from: pasteboard)

        XCTAssertTrue(GalleyPasteboardWriter.writeMarkdown("OVERWRITTEN", to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "OVERWRITTEN")
        XCTAssertNil(pasteboard.data(forType: .html))

        snapshot.restore(to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "Hi")
        XCTAssertEqual(pasteboard.data(forType: .html), payload.htmlData)
        XCTAssertEqual(pasteboard.data(forType: .rtf), payload.rtfData)
    }
}
