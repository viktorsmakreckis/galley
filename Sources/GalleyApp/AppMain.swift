import AppKit
import Darwin
import Foundation
import GalleyCore

public struct LaunchConfiguration: Sendable, Equatable {
    public let smokeExit: Bool
    public let printLaunchMilliseconds: Bool
    public let openFilePath: String?
    public let initialFilePath: String?
    public let chromeMode: EditorChromeMode?
    public let caretOffset: Int?
    public let selectText: String?
    public let screenshotPath: String?
    public let liveProbe: Bool
    public let chromeLiveProbe: Bool
    public let showOutline: Bool
    public let holdSeconds: Double?
    public let sessionFilePath: String?
    public let restoreSession: Bool
    public let workspaceLiveProbe: Bool
    public let workspaceRelaunchProbePath: String?
    public let writeRelaunchExpectationPath: String?

    public init(
        smokeExit: Bool = false,
        printLaunchMilliseconds: Bool = false,
        openFilePath: String? = nil,
        initialFilePath: String? = nil,
        chromeMode: EditorChromeMode? = nil,
        caretOffset: Int? = nil,
        selectText: String? = nil,
        screenshotPath: String? = nil,
        liveProbe: Bool = false,
        chromeLiveProbe: Bool = false,
        showOutline: Bool = false,
        holdSeconds: Double? = nil,
        sessionFilePath: String? = nil,
        restoreSession: Bool = false,
        workspaceLiveProbe: Bool = false,
        workspaceRelaunchProbePath: String? = nil,
        writeRelaunchExpectationPath: String? = nil
    ) {
        self.smokeExit = smokeExit
        self.printLaunchMilliseconds = printLaunchMilliseconds
        self.openFilePath = openFilePath
        self.initialFilePath = initialFilePath
        self.chromeMode = chromeMode
        self.caretOffset = caretOffset
        self.selectText = selectText
        self.screenshotPath = screenshotPath
        self.liveProbe = liveProbe
        self.chromeLiveProbe = chromeLiveProbe
        self.showOutline = showOutline
        self.holdSeconds = holdSeconds
        self.sessionFilePath = sessionFilePath
        self.restoreSession = restoreSession
        self.workspaceLiveProbe = workspaceLiveProbe
        self.workspaceRelaunchProbePath = workspaceRelaunchProbePath
        self.writeRelaunchExpectationPath = writeRelaunchExpectationPath
    }

    public static func parse(arguments: [String]) -> LaunchConfiguration {
        var smokeExit = false
        var printLaunchMilliseconds = false
        var openFilePath: String?
        var initialFilePath: String?
        var chromeMode: EditorChromeMode?
        var caretOffset: Int?
        var selectText: String?
        var screenshotPath: String?
        var liveProbe = false
        var chromeLiveProbe = false
        var showOutline = false
        var holdSeconds: Double?
        var sessionFilePath: String?
        var restoreSession = false
        var workspaceLiveProbe = false
        var workspaceRelaunchProbePath: String?
        var writeRelaunchExpectationPath: String?

        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if index == 0, !argument.hasPrefix("-") {
                index += 1
                continue
            }

            switch argument {
            case "--smoke-exit":
                smokeExit = true
            case "--print-launch-ms":
                printLaunchMilliseconds = true
            case "--live-probe":
                liveProbe = true
            case "--chrome-live-probe":
                chromeLiveProbe = true
            case "--show-outline":
                showOutline = true
            case "--restore-session":
                restoreSession = true
            case "--workspace-live-probe":
                workspaceLiveProbe = true
            case "--session-file":
                if index + 1 < arguments.count {
                    index += 1
                    sessionFilePath = arguments[index]
                }
            case "--workspace-relaunch-probe":
                if index + 1 < arguments.count {
                    index += 1
                    workspaceRelaunchProbePath = arguments[index]
                }
            case "--write-relaunch-expectation":
                if index + 1 < arguments.count {
                    index += 1
                    writeRelaunchExpectationPath = arguments[index]
                }
            case "--open":
                if index + 1 < arguments.count {
                    index += 1
                    openFilePath = arguments[index]
                }
            case "--open-file":
                if index + 1 < arguments.count {
                    index += 1
                    initialFilePath = arguments[index]
                }
            case "--mode":
                if index + 1 < arguments.count {
                    index += 1
                    switch arguments[index].lowercased() {
                    case "ide", "technicalide", "technical-ide":
                        chromeMode = .technicalIDE
                    case "mono", "monospacewriter", "monospace-writer":
                        chromeMode = .monospaceWriter
                    default:
                        break
                    }
                }
            case "--caret":
                if index + 1 < arguments.count {
                    index += 1
                    if let parsed = Int(arguments[index]), parsed >= 0 {
                        caretOffset = parsed
                    }
                }
            case "--select-text":
                if index + 1 < arguments.count {
                    index += 1
                    selectText = arguments[index]
                }
            case "--screenshot":
                if index + 1 < arguments.count {
                    index += 1
                    screenshotPath = arguments[index]
                }
            case "--hold-seconds":
                if index + 1 < arguments.count {
                    index += 1
                    if let parsed = Double(arguments[index]), parsed >= 0 {
                        holdSeconds = parsed
                    }
                }
            default:
                if !argument.hasPrefix("-"), openFilePath == nil {
                    openFilePath = argument
                }
            }

            index += 1
        }

        return LaunchConfiguration(
            smokeExit: smokeExit,
            printLaunchMilliseconds: printLaunchMilliseconds,
            openFilePath: openFilePath,
            initialFilePath: initialFilePath,
            chromeMode: chromeMode,
            caretOffset: caretOffset,
            selectText: selectText,
            screenshotPath: screenshotPath,
            liveProbe: liveProbe,
            chromeLiveProbe: chromeLiveProbe,
            showOutline: showOutline,
            holdSeconds: holdSeconds,
            sessionFilePath: sessionFilePath,
            restoreSession: restoreSession,
            workspaceLiveProbe: workspaceLiveProbe,
            workspaceRelaunchProbePath: workspaceRelaunchProbePath,
            writeRelaunchExpectationPath: writeRelaunchExpectationPath
        )
    }
}

private struct WorkspaceRelaunchExpectation: Codable, Sendable {
    struct Entry: Codable, Sendable {
        let id: String
        let rootPath: String
        let activeFilePath: String
        let expectedScrollY: Double
        let chromeMode: String
    }

    let activeWorkspaceId: String
    let workspaces: [Entry]
}

@MainActor
final class GalleyAppDelegate: NSObject, NSApplicationDelegate {
    private let configuration: LaunchConfiguration
    private let launchStart: ContinuousClock.Instant
    private var windowController: MainWindowController?
    private var pendingOpenURL: URL?
    private var shouldPersistSessionOnTerminate = false

    init(configuration: LaunchConfiguration, launchStart: ContinuousClock.Instant) {
        self.configuration = configuration
        self.launchStart = launchStart
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: { $0.isFileURL }) else {
            return
        }
        if let windowController {
            openURLFromFinderOrPanel(url, in: windowController)
        } else {
            pendingOpenURL = url
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()

        let sessionStore: SessionStore
        if let explicitSessionPath = configuration.sessionFilePath {
            let expanded = (explicitSessionPath as NSString).expandingTildeInPath
            sessionStore = SessionStore(fileURL: URL(fileURLWithPath: expanded).standardizedFileURL)
        } else {
            sessionStore = SessionStore()
        }

        let isWorkspaceRelaunchProbe = !configuration.workspaceLiveProbe
            && configuration.workspaceRelaunchProbePath != nil
        let isSmokeOnly = configuration.smokeExit
            && !configuration.workspaceLiveProbe
            && !isWorkspaceRelaunchProbe

        shouldPersistSessionOnTerminate = !isSmokeOnly
            && !configuration.liveProbe
            && !configuration.chromeLiveProbe
            && !isWorkspaceRelaunchProbe
            && (configuration.sessionFilePath != nil || configuration.holdSeconds == nil)

        let startupPath = configuration.openFilePath ?? pendingOpenURL?.path(percentEncoded: false)
        pendingOpenURL = nil
        let target = StartupTarget.resolve(
            path: startupPath,
            explicitInitialFile: configuration.initialFilePath
        )
        let resolvedMode = configuration.chromeMode ?? target.defaultChromeMode

        let controller = MainWindowController(
            contentRect: MainWindowController.defaultWindowRect,
            initialMode: resolvedMode,
            autoWatchFiles: !isSmokeOnly,
            sessionStore: sessionStore
        )
        controller.onError = { [weak controller] error in
            guard let window = controller?.window else {
                return
            }
            let alert = NSAlert(error: error)
            alert.beginSheetModal(for: window)
        }
        windowController = controller

        guard let window = controller.window else {
            exit(1)
        }
        window.center()

        if configuration.workspaceLiveProbe {
            controller.showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            window.layoutIfNeeded()
            let probeOK = runWorkspaceLiveProbe(on: controller, sessionStore: sessionStore)
            if !probeOK {
                controller.shutdownWorkspaces()
                exit(1)
            }
            DispatchQueue.main.async {
                NSApplication.shared.terminate(nil)
            }
            return
        }

        if isWorkspaceRelaunchProbe, let expectedPath = configuration.workspaceRelaunchProbePath {
            controller.showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            window.layoutIfNeeded()
            let probeOK = runWorkspaceRelaunchProbe(
                on: controller,
                sessionStore: sessionStore,
                expectedJSONPath: expectedPath
            )
            if !probeOK {
                controller.shutdownWorkspaces()
                exit(1)
            }
            DispatchQueue.main.async {
                NSApplication.shared.terminate(nil)
            }
            return
        }

        let shouldAttemptRestore = configuration.restoreSession
            || (!isSmokeOnly && startupPath == nil && configuration.initialFilePath == nil)

        var restoredAnyWorkspace = false
        if shouldAttemptRestore {
            do {
                let outcome = try controller.restoreSession()
                restoredAnyWorkspace = !outcome.restoredWorkspaceIDs.isEmpty
            } catch {
                fputs("warning: session restore failed: \(error)\n", stderr)
                fflush(stderr)
            }
        }

        if !restoredAnyWorkspace
            && (!isSmokeOnly || startupPath != nil || configuration.initialFilePath != nil)
        {
            do {
                try controller.openStartupTarget(target, overrideChromeMode: configuration.chromeMode)
            } catch {
                fputs("error: failed to open startup target: \(error)\n", stderr)
                fflush(stderr)
                exit(1)
            }
        } else if restoredAnyWorkspace, startupPath != nil || configuration.initialFilePath != nil {
            do {
                try controller.openStartupTarget(target, overrideChromeMode: configuration.chromeMode)
            } catch {
                fputs("error: failed to open startup target: \(error)\n", stderr)
                fflush(stderr)
                exit(1)
            }
        }

        if configuration.showOutline {
            controller.setOutlineVisible(true)
        }

        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(controller.editorController.textView)
        if !configuration.smokeExit || configuration.screenshotPath != nil {
            NSApplication.shared.activate()
        }
        window.layoutIfNeeded()
        controller.editorController.layoutVisibleViewport()
        window.displayIfNeeded()

        let elapsed = launchStart.duration(to: ContinuousClock.now)
        let launchMilliseconds =
            Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1e15

        if configuration.printLaunchMilliseconds {
            print(String(format: "launch_ms=%.3f", launchMilliseconds))
            fflush(stdout)
        }

        var probeFailed = false
        if configuration.liveProbe {
            probeFailed = !runEditorLiveProbe(on: controller.editorController, window: window)
        }
        if configuration.chromeLiveProbe {
            let chromeOK = runChromeLiveProbe(on: controller, target: target)
            probeFailed = probeFailed || !chromeOK
        }

        applyRequestedSelection(on: controller)
        window.layoutIfNeeded()
        controller.editorController.layoutVisibleViewport()
        window.displayIfNeeded()

        if let screenshotPath = configuration.screenshotPath {
            let targetView = window.contentView?.superview ?? window.contentView
            if let targetView, !saveScreenshot(of: targetView, window: window, to: screenshotPath) {
                fputs("error: failed to save screenshot to \(screenshotPath)\n", stderr)
                fflush(stderr)
                exit(1)
            }
        }

        if probeFailed {
            exit(1)
        }

        if let holdSeconds = configuration.holdSeconds {
            print("ready pid=\(getpid())")
            fflush(stdout)
            DispatchQueue.main.asyncAfter(deadline: .now() + holdSeconds) {
                NSApplication.shared.terminate(nil)
            }
            return
        }

        if configuration.smokeExit {
            DispatchQueue.main.async {
                NSApplication.shared.terminate(nil)
            }
        } else if configuration.openFilePath != nil || configuration.initialFilePath != nil {
            print("ready pid=\(getpid())")
            fflush(stdout)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if shouldPersistSessionOnTerminate {
            _ = try? windowController?.saveSession()
        }
        windowController?.shutdownWorkspaces()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    @objc private func openFilePanel(_ sender: Any?) {
        guard let controller = windowController, let window = controller.window else {
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else {
                return
            }
            Task { @MainActor in
                self?.openURLFromFinderOrPanel(url, in: controller)
            }
        }
    }

    @objc private func openFolderPanel(_ sender: Any?) {
        guard let controller = windowController, let window = controller.window else {
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else {
                return
            }
            Task { @MainActor in
                self?.openURLFromFinderOrPanel(url, in: controller)
            }
        }
    }

    private func openURLFromFinderOrPanel(_ url: URL, in controller: MainWindowController) {
        let target = StartupTarget.resolve(path: url.path(percentEncoded: false))
        do {
            try controller.openStartupTarget(target)
            controller.window?.layoutIfNeeded()
            controller.editorController.layoutVisibleViewport()
            controller.window?.displayIfNeeded()
        } catch {
            if let window = controller.window {
                let alert = NSAlert(error: error)
                alert.beginSheetModal(for: window)
            }
        }
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Galley")
        appMenu.addItem(
            withTitle: "Quit Galley",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")

        let openFileItem = NSMenuItem(
            title: "Open File…",
            action: #selector(openFilePanel(_:)),
            keyEquivalent: "o"
        )
        openFileItem.target = self
        fileMenu.addItem(openFileItem)

        let openFolderItem = NSMenuItem(
            title: "Open Folder…",
            action: #selector(openFolderPanel(_:)),
            keyEquivalent: "O"
        )
        openFolderItem.keyEquivalentModifierMask = [.command, .shift]
        openFolderItem.target = self
        fileMenu.addItem(openFolderItem)

        fileMenu.addItem(.separator())

        let saveItem = NSMenuItem(
            title: "Save",
            action: #selector(MainWindowController.saveDocument(_:)),
            keyEquivalent: "s"
        )
        fileMenu.addItem(saveItem)

        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")

        let toggleModeItem = NSMenuItem(
            title: "Toggle View Mode",
            action: #selector(MainWindowController.toggleViewMode(_:)),
            keyEquivalent: "M"
        )
        toggleModeItem.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(toggleModeItem)

        let toggleOutlineItem = NSMenuItem(
            title: "Toggle Outline",
            action: #selector(MainWindowController.toggleOutline(_:)),
            keyEquivalent: "\\"
        )
        toggleOutlineItem.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(toggleOutlineItem)

        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        let workspaceMenuItem = NSMenuItem()
        let workspaceMenu = NSMenu(title: "Workspace")

        let prevWorkspaceItem = NSMenuItem(
            title: "Previous Workspace",
            action: #selector(MainWindowController.previousWorkspace(_:)),
            keyEquivalent: "["
        )
        prevWorkspaceItem.keyEquivalentModifierMask = [.command, .shift]
        workspaceMenu.addItem(prevWorkspaceItem)

        let nextWorkspaceItem = NSMenuItem(
            title: "Next Workspace",
            action: #selector(MainWindowController.nextWorkspace(_:)),
            keyEquivalent: "]"
        )
        nextWorkspaceItem.keyEquivalentModifierMask = [.command, .shift]
        workspaceMenu.addItem(nextWorkspaceItem)

        workspaceMenu.addItem(.separator())

        let selectSelectors: [Selector] = [
            #selector(MainWindowController.selectWorkspace1(_:)),
            #selector(MainWindowController.selectWorkspace2(_:)),
            #selector(MainWindowController.selectWorkspace3(_:)),
            #selector(MainWindowController.selectWorkspace4(_:)),
            #selector(MainWindowController.selectWorkspace5(_:)),
            #selector(MainWindowController.selectWorkspace6(_:)),
            #selector(MainWindowController.selectWorkspace7(_:)),
            #selector(MainWindowController.selectWorkspace8(_:)),
            #selector(MainWindowController.selectWorkspace9(_:))
        ]
        for (idx, selector) in selectSelectors.enumerated() {
            let number = idx + 1
            let item = NSMenuItem(
                title: "Select Workspace \(number)",
                action: selector,
                keyEquivalent: "\(number)"
            )
            item.keyEquivalentModifierMask = [.command]
            workspaceMenu.addItem(item)
        }

        workspaceMenu.addItem(.separator())

        let closeWorkspaceItem = NSMenuItem(
            title: "Close Workspace",
            action: #selector(MainWindowController.closeWorkspace(_:)),
            keyEquivalent: "w"
        )
        closeWorkspaceItem.keyEquivalentModifierMask = [.command]
        workspaceMenu.addItem(closeWorkspaceItem)

        workspaceMenuItem.submenu = workspaceMenu
        mainMenu.addItem(workspaceMenuItem)

        NSApplication.shared.mainMenu = mainMenu
    }

    private func applyRequestedSelection(on controller: MainWindowController) {
        let editor = controller.editorController
        let backing = editor.textView.galleyTextStorage.string as NSString
        if let caretOffset = configuration.caretOffset {
            let clamped = min(max(0, caretOffset), backing.length)
            editor.setSelection(NSRange(location: clamped, length: 0))
            editor.textView.scrollRangeToVisible(NSRange(location: clamped, length: 0))
            return
        }

        if let query = configuration.selectText, !query.isEmpty {
            let match = backing.range(of: query)
            if match.location != NSNotFound {
                let midpoint = match.location + match.length / 2
                let caret = NSRange(location: midpoint, length: 0)
                editor.setSelection(caret)
                editor.textView.scrollRangeToVisible(match)
            }
        }
    }

    private func resolveHostile50kCorpusURL() -> URL? {
        if let explicit = configuration.openFilePath {
            let expanded = (explicit as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded).standardizedFileURL
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let candidate = cwd
            .appendingPathComponent(".build")
            .appendingPathComponent("test-corpus")
            .appendingPathComponent("markdown")
            .appendingPathComponent("hostile_50k.md")
        if FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        return nil
    }

    private func runWorkspaceLiveProbe(
        on controller: MainWindowController,
        sessionStore: SessionStore
    ) -> Bool {
        guard let window = controller.window else {
            fputs("error: missing main window\n", stderr)
            return false
        }
        guard let corpusURL = resolveHostile50kCorpusURL() else {
            fputs("error: missing hostile_50k.md corpus (pass --open <path> or run from repo root)\n", stderr)
            return false
        }

        let expectationOutputPath = configuration.writeRelaunchExpectationPath
            ?? configuration.workspaceRelaunchProbePath

        let probeRootDir: URL
        if let outputPath = expectationOutputPath {
            let expanded = (outputPath as NSString).expandingTildeInPath
            probeRootDir = URL(fileURLWithPath: expanded)
                .deletingLastPathComponent()
                .appendingPathComponent("galley-workspace-probe-dirs", isDirectory: true)
        } else {
            probeRootDir = sessionStore.fileURL
                .deletingLastPathComponent()
                .appendingPathComponent("galley-workspace-probe-dirs", isDirectory: true)
        }

        do {
            if FileManager.default.fileExists(atPath: probeRootDir.path) {
                try FileManager.default.removeItem(at: probeRootDir)
            }
            try FileManager.default.createDirectory(at: probeRootDir, withIntermediateDirectories: true)
        } catch {
            fputs("error: failed to prepare probe workspace root: \(error)\n", stderr)
            return false
        }

        let targetLines = [10_000, 15_000, 20_000, 25_000, 30_000, 35_000, 40_000, 45_000]
        var workspaceIDs: [WorkspaceID] = []
        var expectedScrollYs: [WorkspaceID: CGFloat] = [:]
        var expectedSelections: [WorkspaceID: NSRange] = [:]
        var expectedTokens: [WorkspaceID: String] = [:]
        var originalPrefixSamples: [WorkspaceID: (range: NSRange, original: String)] = [:]

        for (idx, lineNumber) in targetLines.enumerated() {
            let wsDir = probeRootDir.appendingPathComponent("ws-\(idx + 1)", isDirectory: true)
            let fileURL = wsDir.appendingPathComponent("hostile_50k.md")
            do {
                try FileManager.default.createDirectory(at: wsDir, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: corpusURL, to: fileURL)
                let session = try controller.openWorkspace(at: wsDir, initialFileURL: fileURL)
                let editor = controller.editorController
                let bridge = editor.documentState.engine.bridge
                guard let lineIdx = DocumentLineIndex(oneBased: lineNumber),
                      let lineRange = bridge.lineUTF16Range(for: lineIdx)
                else {
                    fputs("error: failed to resolve line \(lineNumber)\n", stderr)
                    return false
                }
                let editLoc = lineRange.lowerBound.rawValue + 6
                editor.setSelection(NSRange(location: editLoc, length: 0))
                editor.textView.scrollRangeToVisible(NSRange(location: editLoc, length: 0))
                window.layoutIfNeeded()
                editor.layoutVisibleViewport()
                window.displayIfNeeded()
                CATransaction.flush()

                let token = "[LIVE_WS\(idx + 1)_EDIT] "
                let snippetBefore = (editor.textView.galleyTextStorage.string as NSString).substring(
                    with: NSRange(location: editLoc, length: min(24, editor.textView.galleyTextStorage.length - editLoc))
                )
                editor.textView.insertText(token, replacementRange: NSRange(location: editLoc, length: 0))
                editor.textView.breakUndoCoalescing()
                window.layoutIfNeeded()
                editor.layoutVisibleViewport()
                window.displayIfNeeded()
                CATransaction.flush()

                let scrollY = editor.scrollView.contentView.bounds.origin.y
                let selection = editor.textView.selectedRange()
                workspaceIDs.append(session.id)
                expectedScrollYs[session.id] = scrollY
                expectedSelections[session.id] = selection
                expectedTokens[session.id] = token
                originalPrefixSamples[session.id] = (
                    range: NSRange(location: editLoc, length: snippetBefore.utf16.count),
                    original: snippetBefore
                )
            } catch {
                fputs("error: failed to open probe workspace \(idx + 1): \(error)\n", stderr)
                return false
            }
        }

        controller.workspaceCoordinator.waitForPendingWatcherStartups()

        // Warmup: rehydrate ws1 & ws2 and render all 6 warm workspaces so CoreAnimation backing stores settle before baseline capture
        do {
            for idx in 0..<6 {
                try autoreleasepool {
                    _ = try controller.selectWorkspace(id: workspaceIDs[idx])
                    window.layoutIfNeeded()
                    window.displayIfNeeded()
                    CATransaction.flush()
                }
            }
        } catch {
            fputs("error: warmup switch failed: \(error)\n", stderr)
            return false
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let baselineResources = ProcessResourceSnapshot.capture()
        let warmHitsBefore = controller.warmCacheStats.warmHits

        var warmLatenciesMs: [Double] = []
        warmLatenciesMs.reserveCapacity(50)
        var maxWarmScrollDelta: CGFloat = 0
        var warmStateOK = true
        var tk1Switches = 0
        var unsupportedAttrs = 0

        for step in 0..<50 {
            autoreleasepool {
                let targetIndex: Int
                let t0 = ContinuousClock.now
                if step % 10 == 8 {
                    let currentIdx = controller.workspaceCoordinator.activeWorkspaceIndex ?? 0
                    if currentIdx > 0 {
                        controller.previousWorkspace(nil)
                        targetIndex = currentIdx - 1
                    } else {
                        controller.selectWorkspace2(nil)
                        targetIndex = 1
                    }
                } else if step % 10 == 9 {
                    let currentIdx = controller.workspaceCoordinator.activeWorkspaceIndex ?? 0
                    if currentIdx < 5 {
                        controller.nextWorkspace(nil)
                        targetIndex = currentIdx + 1
                    } else {
                        controller.selectWorkspace1(nil)
                        targetIndex = 0
                    }
                } else {
                    targetIndex = step % 6
                    switch targetIndex {
                    case 0: controller.selectWorkspace1(nil)
                    case 1: controller.selectWorkspace2(nil)
                    case 2: controller.selectWorkspace3(nil)
                    case 3: controller.selectWorkspace4(nil)
                    case 4: controller.selectWorkspace5(nil)
                    default: controller.selectWorkspace6(nil)
                    }
                }
                window.layoutIfNeeded()
                window.displayIfNeeded()
                CATransaction.flush()
                let elapsedMs = Self.elapsedMilliseconds(since: t0)
                warmLatenciesMs.append(elapsedMs)

                let expectedId = workspaceIDs[targetIndex]
                let editor = controller.editorController
                let observedY = editor.scrollView.contentView.bounds.origin.y
                let delta = abs(observedY - (expectedScrollYs[expectedId] ?? 0))
                maxWarmScrollDelta = max(maxWarmScrollDelta, delta)
                tk1Switches += editor.textView.willSwitchToNSLayoutManagerCount
                unsupportedAttrs += editor.textView.unsupportedAttributeAddedCount

                if controller.activeWorkspaceId != expectedId
                    || !(controller.lastWorkspaceSwitchMetrics?.wasWarmHit ?? false)
                    || delta > 0.5
                    || editor.textView.selectedRange() != expectedSelections[expectedId]
                    || !(editor.undoManager(for: editor.textView)?.canUndo ?? false)
                {
                    warmStateOK = false
                }
            }
        }

        let warmHitsDelta = controller.warmCacheStats.warmHits - warmHitsBefore

        let rehydrationSchedule = [6, 7, 0, 1, 2, 3, 4, 5, 6, 7]
        var rehydrationLatenciesMs: [Double] = []
        rehydrationLatenciesMs.reserveCapacity(rehydrationSchedule.count)
        var maxRehydrationScrollDelta: CGFloat = 0
        var rehydrationOK = true
        var ws7Rehydrations = 0
        var ws8Rehydrations = 0
        var rehydratedDistinctIndices = Set<Int>()

        for targetIndex in rehydrationSchedule {
            let keepGoing: Bool = autoreleasepool {
                let targetId = workspaceIDs[targetIndex]
                guard controller.workspaceCoordinator.workspace(for: targetId)?.isDehydrated == true else {
                    rehydrationOK = false
                    return false
                }
                if targetIndex == 6 {
                    ws7Rehydrations += 1
                } else if targetIndex == 7 {
                    ws8Rehydrations += 1
                }
                rehydratedDistinctIndices.insert(targetIndex)
                let expectedY = expectedScrollYs[targetId] ?? 0
                let expectedSel = expectedSelections[targetId] ?? NSRange(location: 0, length: 0)
                let expectedToken = expectedTokens[targetId] ?? ""

                let t0 = ContinuousClock.now
                do {
                    let metrics = try controller.selectWorkspace(id: targetId)
                    window.layoutIfNeeded()
                    window.displayIfNeeded()
                    CATransaction.flush()
                    let elapsedMs = Self.elapsedMilliseconds(since: t0)
                    rehydrationLatenciesMs.append(elapsedMs)

                    let editor = controller.editorController
                    let observedY = editor.scrollView.contentView.bounds.origin.y
                    let delta = abs(observedY - expectedY)
                    maxRehydrationScrollDelta = max(maxRehydrationScrollDelta, delta)
                    tk1Switches += editor.textView.willSwitchToNSLayoutManagerCount
                    unsupportedAttrs += editor.textView.unsupportedAttributeAddedCount

                    let backing = editor.textView.galleyTextStorage.string as NSString
                    let tokenStart = max(0, expectedSel.location - expectedToken.utf16.count)
                    let tokenMatches = tokenStart + expectedToken.utf16.count <= backing.length
                        && backing.substring(with: NSRange(location: tokenStart, length: expectedToken.utf16.count)) == expectedToken

                    let undoManager = editor.undoManager(for: editor.textView)
                    var undoRedoOK = false
                    if let undoManager, undoManager.canUndo,
                       let originalSample = originalPrefixSamples[targetId]
                    {
                        undoManager.undo()
                        let revertedClean = !controller.isDocumentDirty
                        let postUndoBacking = editor.textView.galleyTextStorage.string as NSString
                        let revertedTextOK = originalSample.range.location + originalSample.range.length <= postUndoBacking.length
                            && postUndoBacking.substring(with: originalSample.range) == originalSample.original
                        undoManager.redo()
                        let restoredDirty = controller.isDocumentDirty
                        let postRedoBacking = editor.textView.galleyTextStorage.string as NSString
                        let restoredTokenOK = tokenStart + expectedToken.utf16.count <= postRedoBacking.length
                            && postRedoBacking.substring(with: NSRange(location: tokenStart, length: expectedToken.utf16.count)) == expectedToken
                        undoRedoOK = revertedClean && revertedTextOK && restoredDirty && restoredTokenOK

                        _ = WorkspaceScrollRestorer.restore(
                            editorController: editor,
                            window: window,
                            targetScrollY: expectedY,
                            selectionUTF16Range: expectedSel
                        )
                    }

                    if metrics.wasWarmHit
                        || !metrics.reusedPooledShell
                        || delta > 0.5
                        || editor.textView.selectedRange() != expectedSel
                        || !tokenMatches
                        || !undoRedoOK
                        || !editor.textView.hasEmptyRenderingAttributes()
                    {
                        rehydrationOK = false
                    }
                    return true
                } catch {
                    fputs("error: eviction-rehydration failed: \(error)\n", stderr)
                    rehydrationOK = false
                    return false
                }
            }
            if !keepGoing {
                break
            }
        }

        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let finalResources = ProcessResourceSnapshot.capture()
        let footprintDriftMiB = finalResources.physFootprintMiB - baselineResources.physFootprintMiB
        let fdDelta = finalResources.openFileDescriptorCount - baselineResources.openFileDescriptorCount
        let cacheStats = controller.warmCacheStats

        controller.setChromeMode(.monospaceWriter)
        controller.setOutlineVisible(true)
        let overlayOpenBeforeQuit = !controller.floatingOutlinePopoverView.isHidden

        var savedOK = false
        do {
            let snapshot = try controller.saveSession()
            if let activeId = snapshot.activeWorkspaceId {
                let entries: [WorkspaceRelaunchExpectation.Entry] = snapshot.workspaces.compactMap { persisted in
                    guard let activeFile = persisted.activeFile,
                          let ws = controller.workspaceCoordinator.workspace(for: persisted.id)
                    else {
                        return nil
                    }
                    return WorkspaceRelaunchExpectation.Entry(
                        id: persisted.id.rawValue,
                        rootPath: persisted.rootPath,
                        activeFilePath: activeFile.path,
                        expectedScrollY: activeFile.verticalScrollOffset,
                        chromeMode: ws.kind.defaultChromeMode.rawValue
                    )
                }
                if let outputPath = expectationOutputPath {
                    let expectation = WorkspaceRelaunchExpectation(
                        activeWorkspaceId: activeId.rawValue,
                        workspaces: entries
                    )
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                    let data = try encoder.encode(expectation)
                    let outURL = URL(fileURLWithPath: (outputPath as NSString).expandingTildeInPath)
                    try FileManager.default.createDirectory(
                        at: outURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try data.write(to: outURL, options: .atomic)
                }
                savedOK = entries.count == 8
            }
        } catch {
            fputs("error: failed to save session or relaunch expectation: \(error)\n", stderr)
            savedOK = false
        }

        let warmSorted = warmLatenciesMs.sorted()
        let rehydrateSorted = rehydrationLatenciesMs.sorted()
        let warmP50 = Self.percentile(warmSorted, 0.50)
        let warmP99 = Self.percentile(warmSorted, 0.99)
        let rehydrateP50 = Self.percentile(rehydrateSorted, 0.50)
        let rehydrateP99 = Self.percentile(rehydrateSorted, 0.99)
        let rehydrateMax = rehydrateSorted.last ?? 0

        let allOK = warmStateOK
            && warmHitsDelta == 50
            && maxWarmScrollDelta <= 0.5
            && warmP99 <= 8.33
            && rehydrationOK
            && ws7Rehydrations == 2
            && ws8Rehydrations == 2
            && rehydratedDistinctIndices.count == 8
            && maxRehydrationScrollDelta <= 0.5
            && rehydrateMax <= 50.0
            && cacheStats.shellRecycles > 0
            && footprintDriftMiB <= 15.0
            && fdDelta <= 0
            && tk1Switches == 0
            && unsupportedAttrs == 0
            && overlayOpenBeforeQuit
            && savedOK

        print(
            String(
                format: "workspace_live_probe_summary warm_hits=%d warm_p50_ms=%.3f warm_p99_ms=%.3f warm_max_scroll_delta=%.4f rehydrate_p50_ms=%.3f rehydrate_p99_ms=%.3f rehydrate_max_ms=%.3f rehydrate_max_scroll_delta=%.4f ws7_rehydrates=%d ws8_rehydrates=%d distinct_rehydrates=%d shell_allocs=%d shell_recycles=%d phys_baseline_mib=%.2f phys_final_mib=%.2f phys_drift_mib=%+.2f fds_baseline=%d fds_final=%d fds_delta=%+d tk1=%d unsupported=%d overlay_open=%@ saved_ok=%@ ok=%@",
                warmHitsDelta,
                warmP50,
                warmP99,
                maxWarmScrollDelta,
                rehydrateP50,
                rehydrateP99,
                rehydrateMax,
                maxRehydrationScrollDelta,
                ws7Rehydrations,
                ws8Rehydrations,
                rehydratedDistinctIndices.count,
                cacheStats.shellAllocations,
                cacheStats.shellRecycles,
                baselineResources.physFootprintMiB,
                finalResources.physFootprintMiB,
                footprintDriftMiB,
                baselineResources.openFileDescriptorCount,
                finalResources.openFileDescriptorCount,
                fdDelta,
                tk1Switches,
                unsupportedAttrs,
                overlayOpenBeforeQuit ? "true" : "false",
                savedOK ? "true" : "false",
                allOK ? "true" : "false"
            )
        )
        fflush(stdout)
        return allOK
    }

    private func runWorkspaceRelaunchProbe(
        on controller: MainWindowController,
        sessionStore: SessionStore,
        expectedJSONPath: String
    ) -> Bool {
        guard let window = controller.window else {
            return false
        }

        let expandedPath = (expectedJSONPath as NSString).expandingTildeInPath
        let expectation: WorkspaceRelaunchExpectation
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: expandedPath))
            expectation = try JSONDecoder().decode(WorkspaceRelaunchExpectation.self, from: data)
        } catch {
            fputs("error: failed to read expected relaunch JSON at \(expandedPath): \(error)\n", stderr)
            return false
        }

        var strictSchemaOK = false
        do {
            let rawSessionData = try Data(contentsOf: sessionStore.fileURL)
            if let rootObj = try JSONSerialization.jsonObject(with: rawSessionData) as? [String: Any],
               Set(rootObj.keys) == Set(["workspaces", "activeWorkspaceId"]),
               let wsArray = rootObj["workspaces"] as? [[String: Any]],
               wsArray.count == expectation.workspaces.count
            {
                strictSchemaOK = wsArray.allSatisfy { wsObj in
                    guard Set(wsObj.keys) == Set(["id", "rootPath", "activeFile"]),
                          let afObj = wsObj["activeFile"] as? [String: Any]
                    else {
                        return false
                    }
                    return Set(afObj.keys) == Set(["path", "verticalScrollOffset"])
                }
            }
        } catch {
            fputs("error: failed to inspect session.json schema: \(error)\n", stderr)
            return false
        }

        let outcome: SessionRestoreOutcome
        do {
            outcome = try controller.restoreSession()
        } catch {
            fputs("error: restoreSession failed: \(error)\n", stderr)
            return false
        }

        window.layoutIfNeeded()
        controller.editorController.layoutVisibleViewport()
        window.displayIfNeeded()
        CATransaction.flush()

        let orderMatches = controller.workspaces.map(\.id.rawValue) == expectation.workspaces.map(\.id)
        let activeMatches = outcome.activeWorkspaceId?.rawValue == expectation.activeWorkspaceId
            && controller.activeWorkspaceId?.rawValue == expectation.activeWorkspaceId
        let overlaysClosedInitial = controller.floatingOutlinePopoverView.isHidden
            && controller.editorController.conflictBannerView.isHidden
            && controller.editorController.activeDiffSheet == nil

        controller.workspaceCoordinator.waitForPendingWatcherStartups()
        let fdsBeforeSweep = ProcessResourceSnapshot.capture().openFileDescriptorCount

        var maxScrollDelta: CGFloat = 0
        var allFilesAndScrollsOK = true
        var allOverlaysClosed = overlaysClosedInitial
        var tk1Switches = 0
        var unsupportedAttrs = 0

        for entry in expectation.workspaces {
            guard let wsId = WorkspaceID(rawValue: entry.id) else {
                allFilesAndScrollsOK = false
                continue
            }
            do {
                _ = try controller.selectWorkspace(id: wsId)
                window.layoutIfNeeded()
                controller.editorController.layoutVisibleViewport()
                window.displayIfNeeded()
                CATransaction.flush()

                let editor = controller.editorController
                let observedY = editor.scrollView.contentView.bounds.origin.y
                let delta = abs(observedY - CGFloat(entry.expectedScrollY))
                maxScrollDelta = max(maxScrollDelta, delta)

                let observedFilePath = controller.activeFileURL.map { CanonicalFilePath(url: $0).path }
                if observedFilePath != entry.activeFilePath || delta > 0.5 {
                    allFilesAndScrollsOK = false
                }
                if !controller.floatingOutlinePopoverView.isHidden
                    || !editor.conflictBannerView.isHidden
                    || editor.activeDiffSheet != nil
                {
                    allOverlaysClosed = false
                }
                tk1Switches += editor.textView.willSwitchToNSLayoutManagerCount
                unsupportedAttrs += editor.textView.unsupportedAttributeAddedCount
            } catch {
                fputs("error: failed switching to restored workspace \(entry.id): \(error)\n", stderr)
                allFilesAndScrollsOK = false
            }
        }

        controller.workspaceCoordinator.waitForPendingWatcherStartups()
        let fdsAfterHydration = ProcessResourceSnapshot.capture().openFileDescriptorCount
        for ws in controller.workspaces.prefix(6) {
            if ws.isWarm {
                _ = try? controller.selectWorkspace(id: ws.id)
            }
        }
        let fdsAfterWarmSweep = ProcessResourceSnapshot.capture().openFileDescriptorCount
        let fdSweepDelta = fdsAfterWarmSweep - fdsAfterHydration

        let allOK = strictSchemaOK
            && orderMatches
            && activeMatches
            && allFilesAndScrollsOK
            && maxScrollDelta <= 0.5
            && allOverlaysClosed
            && tk1Switches == 0
            && unsupportedAttrs == 0
            && fdSweepDelta <= 0

        print(
            String(
                format: "workspace_relaunch_probe_summary workspaces=%d order_ok=%@ active_ok=%@ files_scrolls_ok=%@ max_scroll_delta=%.4f overlays_closed=%@ strict_schema=%@ tk1=%d unsupported=%d fds_before=%d fds_after_hydrate=%d fds_sweep_delta=%+d ok=%@",
                controller.workspaces.count,
                orderMatches ? "true" : "false",
                activeMatches ? "true" : "false",
                allFilesAndScrollsOK ? "true" : "false",
                maxScrollDelta,
                allOverlaysClosed ? "true" : "false",
                strictSchemaOK ? "true" : "false",
                tk1Switches,
                unsupportedAttrs,
                fdsBeforeSweep,
                fdsAfterHydration,
                fdSweepDelta,
                allOK ? "true" : "false"
            )
        )
        fflush(stdout)
        return allOK
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: ContinuousClock.now)
        return Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1e15
    }

    private static func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
        guard !sorted.isEmpty else {
            return 0
        }
        if sorted.count == 1 {
            return sorted[0]
        }
        let rank = min(max(fraction, 0), 1) * Double(sorted.count - 1)
        let lower = Int(rank.rounded(.down))
        let upper = Int(rank.rounded(.up))
        if lower == upper {
            return sorted[lower]
        }
        let weight = rank - Double(lower)
        return sorted[lower] + weight * (sorted[upper] - sorted[lower])
    }

    private func runChromeLiveProbe(
        on controller: MainWindowController,
        target: StartupTarget
    ) -> Bool {
        guard let window = controller.window else {
            return false
        }

        let expectedInitialMode = configuration.chromeMode ?? target.defaultChromeMode
        let startupModeOK = controller.layoutState.mode == expectedInitialMode

        var sidebarNavOK = true
        if case .workspace = target, let snapshot = controller.worktreeSnapshot {
            let originalFileURL = controller.activeFileURL
            if let secondFile = snapshot.relativePaths.first(where: { $0 != controller.activeRelativePath }) {
                let activated = controller.worktreeSidebarView.activateItem(atRelativePath: secondFile)
                sidebarNavOK = activated && controller.activeRelativePath == secondFile
                if let restoreURL = originalFileURL ?? StartupTarget.selectInitialFile(in: snapshot) {
                    try? controller.openFile(at: restoreURL)
                }
            }
        }

        let outlineBefore = controller.layoutState.isOutlineVisibleForCurrentMode
        controller.toggleOutline(nil)
        let outlineToggledOK = controller.layoutState.isOutlineVisibleForCurrentMode != outlineBefore
        controller.toggleOutline(nil)
        let outlineRestoredOK = controller.layoutState.isOutlineVisibleForCurrentMode == outlineBefore

        var symbolJumpOK = true
        if let targetSymbol = controller.symbols.last, controller.symbols.count > 1 {
            controller.jumpToSymbol(targetSymbol)
            symbolJumpOK = controller.cursorCoordinates.line == targetSymbol.line.oneBased
        }

        let editor = controller.editorController
        let textView = editor.textView
        let bridge = editor.documentState.engine.bridge
        let desiredLine = min(200, max(1, bridge.lineCount))
        if let lineIdx = DocumentLineIndex(oneBased: desiredLine),
           let lineUTF16 = bridge.lineUTF16Range(for: lineIdx)
        {
            let targetLoc = lineUTF16.lowerBound.rawValue
            editor.setSelection(NSRange(location: targetLoc, length: 0))
            textView.scrollRangeToVisible(NSRange(location: targetLoc, length: 0))
            window.layoutIfNeeded()
            editor.layoutVisibleViewport()
            window.displayIfNeeded()
        }

        let originalText = textView.galleyTextStorage.string
        let editOffset = textView.selectedRange().location
        let insertedToken = "[galley-probe]"
        textView.insertText(insertedToken, replacementRange: NSRange(location: editOffset, length: 0))
        window.layoutIfNeeded()
        editor.layoutVisibleViewport()
        window.displayIfNeeded()

        let dirtyBeforeToggle = controller.isDocumentDirty
            && controller.breadcrumbBar.isDirtyIndicatorVisible
            && window.isDocumentEdited
            && !controller.statusStripView.model.formattedDirtyIndicator.isEmpty

        let scrollBefore = editor.scrollView.contentView.bounds.origin.y
        let selectionBefore = textView.selectedRange()

        controller.toggleViewMode(nil)
        window.layoutIfNeeded()
        window.displayIfNeeded()
        let scrollAfterFirst = editor.scrollView.contentView.bounds.origin.y
        let selectionAfterFirst = textView.selectedRange()
        let dirtyAfterFirst = controller.isDocumentDirty
            && controller.breadcrumbBar.isDirtyIndicatorVisible
            && window.isDocumentEdited

        controller.toggleViewMode(nil)
        window.layoutIfNeeded()
        window.displayIfNeeded()
        let scrollAfterSecond = editor.scrollView.contentView.bounds.origin.y
        let selectionAfterSecond = textView.selectedRange()
        let dirtyAfterSecond = controller.isDocumentDirty
            && controller.breadcrumbBar.isDirtyIndicatorVisible
            && window.isDocumentEdited

        let scrollDelta = max(
            abs(scrollAfterFirst - scrollBefore),
            abs(scrollAfterSecond - scrollBefore)
        )
        let scrollPreservedOK = scrollDelta <= 0.001
        let selectionPreservedOK = selectionAfterFirst == selectionBefore
            && selectionAfterSecond == selectionBefore
        let dirtyPreservedOK = dirtyBeforeToggle && dirtyAfterFirst && dirtyAfterSecond

        editor.undoManager(for: textView)?.undo()
        window.layoutIfNeeded()
        editor.layoutVisibleViewport()
        let undoRestoredTextOK = textView.galleyTextStorage.string == originalText

        let diagnostics = editor.diagnosticsSnapshot()
        let tk2CleanOK = diagnostics.willSwitchToNSLayoutManagerCount == 0
            && diagnostics.unsupportedAttributeAddedCount == 0
            && textView.hasEmptyRenderingAttributes()

        let allOK = startupModeOK
            && sidebarNavOK
            && outlineToggledOK
            && outlineRestoredOK
            && symbolJumpOK
            && scrollPreservedOK
            && selectionPreservedOK
            && dirtyPreservedOK
            && undoRestoredTextOK
            && tk2CleanOK

        print(
            String(
                format: "chrome_live_probe_summary mode=%@ startup_ok=%@ sidebar_ok=%@ outline_ok=%@ jump_ok=%@ edit_line=%d scroll_y=%.2f scroll_delta=%.4f selection_ok=%@ dirty_ok=%@ undo_ok=%@ tk1=%d unsupported=%d ok=%@",
                controller.layoutState.mode.rawValue,
                startupModeOK ? "true" : "false",
                sidebarNavOK ? "true" : "false",
                (outlineToggledOK && outlineRestoredOK) ? "true" : "false",
                symbolJumpOK ? "true" : "false",
                desiredLine,
                scrollBefore,
                scrollDelta,
                selectionPreservedOK ? "true" : "false",
                dirtyPreservedOK ? "true" : "false",
                undoRestoredTextOK ? "true" : "false",
                diagnostics.willSwitchToNSLayoutManagerCount,
                diagnostics.unsupportedAttributeAddedCount,
                allOK ? "true" : "false"
            )
        )
        fflush(stdout)
        return allOK
    }

    private func runEditorLiveProbe(on controller: GalleyEditorController, window: NSWindow) -> Bool {
        let initialUTF8 = Array(controller.textView.galleyTextStorage.string.utf8)

        controller.setSelection(NSRange(location: 0, length: 0))
        window.layoutIfNeeded()
        controller.layoutVisibleViewport()
        window.displayIfNeeded()

        let baselinePlan = controller.documentState.currentPlan
        var maxConcealedPerCharWidth: CGFloat = 0
        var maxShortDelimiterWidth: CGFloat = 0
        for span in baselinePlan.concealedSpans {
            let width = controller.concealedWidth(for: span.range.nsRange)
            let charCount = max(1, span.range.length)
            maxConcealedPerCharWidth = max(maxConcealedPerCharWidth, width / CGFloat(charCount))
            if span.range.length <= 2 {
                maxShortDelimiterWidth = max(maxShortDelimiterWidth, width)
            }
        }

        let probeKinds: [(label: String, kind: ConcealedDelimiterKind)] = [
            ("bold", .strongEmphasis),
            ("link", .linkClosing),
            ("inline_code", .codeSpan)
        ]

        var revealPassedCount = 0
        var revealTotalCount = 0
        var hitTestPassedCount = 0
        var hitTestTotalCount = 0

        for probe in probeKinds {
            guard let span = baselinePlan.concealedSpans.first(where: { $0.kind == probe.kind }) else {
                continue
            }
            revealTotalCount += 1

            let collapsedWidth = controller.concealedWidth(for: span.range.nsRange)
            let collapsedLimit = max(0.05, 0.01 * CGFloat(span.range.length))
            let ownerMid = span.ownerNodeRange.lowerBound.rawValue + span.ownerNodeRange.length / 2

            let ownerFrames = controller.selectionFrames(for: NSRange(location: ownerMid, length: 1))
            if let rect = ownerFrames.first {
                hitTestTotalCount += 1
                let midPoint = NSPoint(x: rect.midX, y: rect.midY)
                if let hitOffset = controller.hitTestUTF16Offset(atViewPoint: midPoint),
                   hitOffset >= span.ownerNodeRange.lowerBound.rawValue,
                   hitOffset <= span.ownerNodeRange.upperBound.rawValue
                {
                    hitTestPassedCount += 1
                }
            }

            controller.setSelection(NSRange(location: ownerMid, length: 0))
            window.layoutIfNeeded()
            controller.layoutVisibleViewport()
            let revealedWidth = controller.concealedWidth(for: span.range.nsRange)
            let isRevealed = controller.documentState.currentPlan.revealedDelimiterSpans.contains {
                $0.range == span.range
            }

            controller.setSelection(NSRange(location: 0, length: 0))
            window.layoutIfNeeded()
            controller.layoutVisibleViewport()
            let recollapsedWidth = controller.concealedWidth(for: span.range.nsRange)

            let ok = collapsedWidth <= collapsedLimit
                && revealedWidth > 1.0
                && isRevealed
                && recollapsedWidth <= collapsedLimit
            if ok {
                revealPassedCount += 1
            }
            print(
                String(
                    format: "live_probe_span kind=%@ collapsed=%.4f revealed=%.2f recollapsed=%.4f ok=%@",
                    probe.label,
                    collapsedWidth,
                    revealedWidth,
                    recollapsedWidth,
                    ok ? "true" : "false"
                )
            )
        }

        let backing = controller.textView.galleyTextStorage.string as NSString
        let zwjRange = backing.range(of: "👩‍👩‍👧‍👦")
        if zwjRange.location != NSNotFound {
            let frames = controller.selectionFrames(for: zwjRange)
            if let rect = frames.first {
                hitTestTotalCount += 1
                if let hitOffset = controller.hitTestUTF16Offset(atViewPoint: NSPoint(x: rect.midX, y: rect.midY)),
                   hitOffset >= zwjRange.location,
                   hitOffset <= NSMaxRange(zwjRange)
                {
                    hitTestPassedCount += 1
                }
            }
        }

        let finalUTF8 = Array(controller.textView.galleyTextStorage.string.utf8)
        let byteIdentical = initialUTF8 == finalUTF8
        let diagnostics = controller.diagnosticsSnapshot()
        let emptyRenderingAttrs = controller.textView.hasEmptyRenderingAttributes()
        let axProse = controller.textView.accessibilityValue() ?? ""
        let axCount = controller.textView.accessibilityNumberOfCharacters()
        let expectedProjection = controller.documentState.accessibilityProseProjection()
        let concealedTotalLength = expectedProjection.hiddenRanges.reduce(0) { $0 + $1.length }
        let axClean = axProse == expectedProjection.proseText
            && axCount == axProse.utf16.count
            && axCount == backing.length - concealedTotalLength
            && !axProse.contains("**")

        let allOK = maxShortDelimiterWidth <= 0.05
            && maxConcealedPerCharWidth <= 0.01
            && revealPassedCount == revealTotalCount
            && hitTestPassedCount == hitTestTotalCount
            && byteIdentical
            && diagnostics.willSwitchToNSLayoutManagerCount == 0
            && diagnostics.unsupportedAttributeAddedCount == 0
            && emptyRenderingAttrs
            && axClean

        print(
            String(
                format: "live_probe_summary max_short_delim_pt=%.4f max_per_char_pt=%.4f reveals=%d/%d hits=%d/%d byte_identical=%@ tk1_switches=%d unsupported_attrs=%d empty_rendering_attrs=%@ ax_clean=%@ ax_chars=%d ok=%@",
                maxShortDelimiterWidth,
                maxConcealedPerCharWidth,
                revealPassedCount,
                revealTotalCount,
                hitTestPassedCount,
                hitTestTotalCount,
                byteIdentical ? "true" : "false",
                diagnostics.willSwitchToNSLayoutManagerCount,
                diagnostics.unsupportedAttributeAddedCount,
                emptyRenderingAttrs ? "true" : "false",
                axClean ? "true" : "false",
                axCount,
                allOK ? "true" : "false"
            )
        )
        fflush(stdout)
        return allOK
    }

    private func saveScreenshot(of view: NSView, window: NSWindow, to path: String) -> Bool {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else {
            return false
        }

        let scale = max(window.backingScaleFactor, 2.0)
        let pixelsWide = max(1, Int(ceil(bounds.width * scale)))
        let pixelsHigh = max(1, Int(ceil(bounds.height * scale)))

        guard let bitmapRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsWide,
            pixelsHigh: pixelsHigh,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return false
        }
        bitmapRep.size = bounds.size
        view.cacheDisplay(in: bounds, to: bitmapRep)

        guard let pngData = bitmapRep.representation(using: .png, properties: [:]) else {
            return false
        }

        let outputURL = URL(fileURLWithPath: path)
        do {
            try FileManager.default.createDirectory(
                at: outputURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try pngData.write(to: outputURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

@main
@MainActor
enum GalleyApplication {
    static func main() {
        let launchStart = ContinuousClock.now
        let configuration = LaunchConfiguration.parse(arguments: CommandLine.arguments)
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)

        let delegate = GalleyAppDelegate(
            configuration: configuration,
            launchStart: launchStart
        )
        application.delegate = delegate
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}
