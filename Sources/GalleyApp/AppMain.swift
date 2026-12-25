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
    public let recoveryFolderPath: String?
    public let restoreSession: Bool
    public let workspaceLiveProbe: Bool
    public let workspaceRelaunchProbePath: String?
    public let writeRelaunchExpectationPath: String?
    public let keymapFilePath: String?
    public let inputLiveProbe: Bool
    public let appearancePreference: AppearancePreference?
    public let appearanceLiveProbe: Bool
    public let appearanceScreenshotsDir: String?

    var isProbe: Bool {
        smokeExit || liveProbe || chromeLiveProbe || workspaceLiveProbe || inputLiveProbe || appearanceLiveProbe
            || workspaceRelaunchProbePath != nil
    }

    public var isUnattended: Bool {
        isProbe || holdSeconds != nil
    }

    /// Whether this run writes down which Workspaces are open. Only a run for a person may do that in the usual file.
    var keepsSession: Bool {
        !isProbe && (sessionFilePath != nil || holdSeconds == nil)
    }

    /// `nil` when this run neither shows nor keeps unsaved text. Only a run for a person may use the real folder.
    var recoveryFolderURL: URL? {
        guard keepsSession else {
            return nil
        }
        if let recoveryFolderPath {
            return URL(fileURLWithPath: (recoveryFolderPath as NSString).expandingTildeInPath, isDirectory: true)
        }
        return sessionFilePath == nil && holdSeconds == nil ? RecoveryStore.defaultFolderURL : nil
    }

    /// Why Galley can't start with these arguments. The probe replaces the session with its own Workspaces.
    var mistake: String? {
        workspaceLiveProbe && sessionFilePath == nil ? "--workspace-live-probe needs --session-file" : nil
    }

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
        recoveryFolderPath: String? = nil,
        restoreSession: Bool = false,
        workspaceLiveProbe: Bool = false,
        workspaceRelaunchProbePath: String? = nil,
        writeRelaunchExpectationPath: String? = nil,
        keymapFilePath: String? = nil,
        inputLiveProbe: Bool = false,
        appearancePreference: AppearancePreference? = nil,
        appearanceLiveProbe: Bool = false,
        appearanceScreenshotsDir: String? = nil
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
        self.recoveryFolderPath = recoveryFolderPath
        self.restoreSession = restoreSession
        self.workspaceLiveProbe = workspaceLiveProbe
        self.workspaceRelaunchProbePath = workspaceRelaunchProbePath
        self.writeRelaunchExpectationPath = writeRelaunchExpectationPath
        self.keymapFilePath = keymapFilePath
        self.inputLiveProbe = inputLiveProbe
        self.appearancePreference = appearancePreference
        self.appearanceLiveProbe = appearanceLiveProbe
        self.appearanceScreenshotsDir = appearanceScreenshotsDir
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
        var recoveryFolderPath: String?
        var restoreSession = false
        var workspaceLiveProbe = false
        var workspaceRelaunchProbePath: String?
        var writeRelaunchExpectationPath: String?
        var keymapFilePath: String?
        var inputLiveProbe = false
        var appearancePreference: AppearancePreference?
        var appearanceLiveProbe = false
        var appearanceScreenshotsDir: String?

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
            case "--input-live-probe":
                inputLiveProbe = true
            case "--appearance-live-probe":
                appearanceLiveProbe = true
            case "--appearance":
                if index + 1 < arguments.count {
                    index += 1
                    appearancePreference = AppearancePreference(rawValue: arguments[index].lowercased())
                }
            case "--appearance-screenshots":
                if index + 1 < arguments.count {
                    index += 1
                    appearanceScreenshotsDir = arguments[index]
                }
            case "--keymap-file":
                if index + 1 < arguments.count {
                    index += 1
                    keymapFilePath = arguments[index]
                }
            case "--session-file":
                if index + 1 < arguments.count {
                    index += 1
                    sessionFilePath = arguments[index]
                }
            case "--recovery-dir":
                if index + 1 < arguments.count {
                    index += 1
                    recoveryFolderPath = arguments[index]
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
            recoveryFolderPath: recoveryFolderPath,
            restoreSession: restoreSession,
            workspaceLiveProbe: workspaceLiveProbe,
            workspaceRelaunchProbePath: workspaceRelaunchProbePath,
            writeRelaunchExpectationPath: writeRelaunchExpectationPath,
            keymapFilePath: keymapFilePath,
            inputLiveProbe: inputLiveProbe,
            appearancePreference: appearancePreference,
            appearanceLiveProbe: appearanceLiveProbe,
            appearanceScreenshotsDir: appearanceScreenshotsDir
        )
    }
}

private struct WorkspaceRelaunchExpectation: Codable, Sendable {
    struct Entry: Codable, Sendable {
        let id: String
        let rootPath: String
        let activeFilePath: String
        let place: DocumentPlace
        let chromeMode: String
    }

    let activeWorkspaceId: String
    let workspaces: [Entry]
}

@MainActor
private final class LiveProbePaletteFocusSource: GalleyPaletteFocusSource {
    var isPaletteActive: Bool
    weak var paletteWindow: NSWindow?

    init(isPaletteActive: Bool, paletteWindow: NSWindow? = nil) {
        self.isPaletteActive = isPaletteActive
        self.paletteWindow = paletteWindow
    }
}

@MainActor
final class GalleyAppDelegate: NSObject, NSApplicationDelegate, NSUserInterfaceValidations {
    private let configuration: LaunchConfiguration
    private let launchStart: ContinuousClock.Instant
    private(set) var windowController: MainWindowController?
    private var inputCoordinator: GalleyInputCoordinator?
    private var pendingOpenURL: URL?
    private var isQuitWaiting = false
    private var messagesOnScreen: [String] = []
    var terminate: @MainActor () -> Void = { NSApplication.shared.terminate(nil) }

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
        if let overridePreference = configuration.appearancePreference {
            NSApplication.shared.appearance = AppearanceController.nsAppearance(for: overridePreference)
        } else {
            AppearanceController.shared.applyCurrentPreference()
        }

        let keymapURL: URL
        if let explicitKeymapPath = configuration.keymapFilePath {
            let expanded = (explicitKeymapPath as NSString).expandingTildeInPath
            keymapURL = URL(fileURLWithPath: expanded).standardizedFileURL
        } else {
            keymapURL = KeymapOverrideLoader.defaultFileURL
        }
        let builtMainMenu = installMainMenu(keymapURL: keymapURL)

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
            && !configuration.inputLiveProbe
            && !configuration.appearanceLiveProbe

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
            autoWatchFiles: !isSmokeOnly && !configuration.inputLiveProbe && !configuration.appearanceLiveProbe,
            sessionStore: sessionStore,
            recoveryStore: configuration.recoveryFolderURL.map { RecoveryStore(folderURL: $0) }
        )
        controller.onError = { [weak self, weak controller] error in
            guard let window = controller?.window else {
                return
            }
            self?.show(error, on: window)
        }
        if configuration.isUnattended {
            controller.answerPromptsWithoutAsking()
        }
        windowController = controller

        let coordinator = GalleyInputCoordinator(builtMainMenu: builtMainMenu)
        coordinator.onOpenFile = { [weak self] in
            self?.openFile(nil)
        }
        coordinator.onOpenFolder = { [weak self] in
            self?.openFolder(nil)
        }
        coordinator.onCloseWindow = { [weak self] in
            // While a quit waits for its answer, another `terminate` exits without asking.
            guard let self, !self.isQuitWaiting else {
                return
            }
            self.terminate()
        }
        coordinator.attach(to: controller)
        inputCoordinator = coordinator

        guard let window = controller.window else {
            exit(1)
        }
        window.center()

        if configuration.appearanceLiveProbe {
            controller.showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            window.layoutIfNeeded()
            let probeOK = runAppearanceLiveProbe(
                on: controller,
                coordinator: coordinator,
                screenshotsDir: configuration.appearanceScreenshotsDir
            )
            coordinator.detach()
            controller.shutdownWorkspaces()
            if !probeOK {
                exit(1)
            }
            DispatchQueue.main.async {
                NSApplication.shared.terminate(nil)
            }
            return
        }

        if configuration.inputLiveProbe {
            controller.showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            window.layoutIfNeeded()
            let probeOK = runInputLiveProbe(
                on: controller,
                coordinator: coordinator,
                usedExplicitKeymapFile: configuration.keymapFilePath != nil
            )
            coordinator.detach()
            controller.shutdownWorkspaces()
            if !probeOK {
                exit(1)
            }
            DispatchQueue.main.async {
                NSApplication.shared.terminate(nil)
            }
            return
        }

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

        let hasPath = startupPath != nil || configuration.initialFilePath != nil
        let shouldAttemptRestore = configuration.restoreSession || configuration.keepsSession || (!isSmokeOnly && !hasPath)
        let isSafeStart = controller.workspaceCoordinator.recovery?.start() ?? false
        if isSafeStart {
            controller.startSafely { [weak self, weak controller, configuration] in
                do {
                    try controller?.openWhatWasOpen()
                    if hasPath {
                        try controller?.openStartupTarget(target, overrideChromeMode: configuration.chromeMode)
                    }
                } catch {
                    self?.show(error, on: window)
                }
            }
        }

        var restoredAnyWorkspace = false
        if shouldAttemptRestore, !isSafeStart {
            do {
                let outcome = try controller.restoreSession()
                restoredAnyWorkspace = !outcome.restoredWorkspaceIDs.isEmpty
            } catch {
                fputs("warning: session restore failed: \(error)\n", stderr)
                fflush(stderr)
            }
        }

        var openFailure: (any Error)?
        if !isSafeStart, hasPath || (!restoredAnyWorkspace && !isSmokeOnly) {
            do {
                try controller.openStartupTarget(target, overrideChromeMode: configuration.chromeMode)
            } catch {
                fputs("error: failed to open startup target: \(error)\n", stderr)
                fflush(stderr)
                guard !configuration.isProbe else {
                    exit(1)
                }
                openFailure = error
                if controller.workspaces.isEmpty {
                    try? controller.openStartupTarget(.scratchDocument, overrideChromeMode: configuration.chromeMode)
                }
            }
        }

        controller.workspaceCoordinator.keepsSession = configuration.keepsSession

        if configuration.showOutline {
            controller.setOutlineVisible(true)
        }

        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        controller.focusEditor()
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

        if configuration.isProbe || configuration.screenshotPath != nil {
            controller.workspaceCoordinator.waitForPendingWatcherStartups()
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

        if let openFailure {
            show(openFailure, on: window)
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

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let answer = windowController?.prepareToQuit { [weak self] mayQuit in
            self?.isQuitWaiting = false
            sender.reply(toApplicationShouldTerminate: mayQuit)
        } ?? .terminateNow
        if answer == .terminateLater {
            isQuitWaiting = true
        }
        return answer
    }

    func applicationWillTerminate(_ notification: Notification) {
        let recovery = windowController?.workspaceCoordinator.recovery
        if isQuitWaiting {
            // A second `terminate` doesn't wait for the answer. If this fails, the copies stay as they are.
            try? recovery?.leaveForNextStart(without: [])
        } else {
            recovery?.end()
        }
        // The rest asks the disk about open files, and could wait for the one that doesn't answer.
        guard windowController?.fileLifecycle.isQuittingAnyway != true else {
            return
        }
        if let windowController, windowController.workspaceCoordinator.keepsSession {
            _ = try? windowController.saveSession()
        }
        inputCoordinator?.detach()
        windowController?.shutdownWorkspaces()
    }

    func applicationDidResignActive(_ notification: Notification) {
        windowController?.workspaceCoordinator.sessionDidChange()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard let action = item.action else {
            return false
        }
        return action == #selector(openFile(_:)) || action == #selector(openFolder(_:))
    }

    @objc func openFile(_ sender: Any?) {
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

    @objc func openFolder(_ sender: Any?) {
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

    /// What fails again in the same way while its alert is still open doesn't get a second one.
    private func show(_ error: any Error, on window: NSWindow) {
        let (alert, fileToShow) = UnopenedFilePrompts.makeAlert(about: error)
        let message = alert.messageText + "\n" + alert.informativeText
        guard !messagesOnScreen.contains(message) else {
            return
        }
        messagesOnScreen.append(message)
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.messagesOnScreen.removeAll { $0 == message }
            if let fileToShow, response == .alertSecondButtonReturn {
                self?.windowController?.showInFinder(fileToShow)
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
                show(error, on: window)
            }
        }
    }

    private func installMainMenu(keymapURL: URL) -> BuiltMainMenu {
        let built = MainMenuBuilder.loadAndBuild(keymapURL: keymapURL)
        for diagnostic in built.diagnostics {
            fputs("warning: \(MainMenuBuilder.formatDiagnostic(diagnostic))\n", stderr)
        }
        if !built.diagnostics.isEmpty {
            fflush(stderr)
        }
        NSApplication.shared.mainMenu = built.mainMenu
        return built
    }

    private func runInputLiveProbe(
        on controller: MainWindowController,
        coordinator: GalleyInputCoordinator,
        usedExplicitKeymapFile: Bool
    ) -> Bool {
        guard let window = controller.window else {
            return false
        }

        let savedPasteboard = GalleyPasteboardSnapshot.capture(from: .general)
        defer {
            savedPasteboard.restore(to: .general)
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-input-live-probe-\(UUID().uuidString)", isDirectory: true)
        let worktreeDir = tempDir.appendingPathComponent("repo", isDirectory: true)
        let docsDir = worktreeDir.appendingPathComponent("docs", isDirectory: true)
        let archFileURL = docsDir.appendingPathComponent("arch.md")
        let standaloneURL = tempDir.appendingPathComponent("standalone.md")

        let richSelectionMarkdown = "Body with **bold text**, *italic text*, `inline_code`, and [Galley](https://example.com/galley)."
        let archMarkdown = """
        Preamble text above all headings.

        # Architecture

        Overview paragraph.

        ## Layout

        \(richSelectionMarkdown)
        """
        let standaloneMarkdown = """
        Standalone preamble above headings.

        # Section

        Standalone body line.
        """

        do {
            try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
            try Data(archMarkdown.utf8).write(to: archFileURL)
            try Data(standaloneMarkdown.utf8).write(to: standaloneURL)
        } catch {
            fputs("error: failed to create input live probe fixture files: \(error)\n", stderr)
            return false
        }
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        do {
            _ = try controller.openWorkspace(at: worktreeDir, initialFileURL: archFileURL)
        } catch {
            fputs("error: failed to open input live probe workspace: \(error)\n", stderr)
            return false
        }
        window.makeFirstResponder(controller.editorController.textView)
        window.layoutIfNeeded()
        controller.editorController.layoutVisibleViewport()
        window.displayIfNeeded()

        var keymapOK = true
        let probeBuiltMenu: BuiltMainMenu
        let probeCoordinator: GalleyInputCoordinator
        var temporaryProbeCoordinator: GalleyInputCoordinator?
        if usedExplicitKeymapFile {
            probeBuiltMenu = coordinator.builtMainMenu
            probeCoordinator = coordinator
            if case .loadedFile = probeBuiltMenu.loadSource {
                keymapOK = true
            } else {
                keymapOK = false
            }
        } else {
            let tempKeymapURL = tempDir.appendingPathComponent("keymap.json")
            let sampleKeymap = """
            {
              "toggleViewMode": "Cmd+Shift+K",
              "openQuickSwitcher": "Opt+3"
            }
            """
            do {
                try Data(sampleKeymap.utf8).write(to: tempKeymapURL)
            } catch {
                keymapOK = false
            }
            probeBuiltMenu = MainMenuBuilder.loadAndBuild(keymapURL: tempKeymapURL)
            let tempCoord = GalleyInputCoordinator(builtMainMenu: probeBuiltMenu)
            tempCoord.attach(to: controller, installEventMonitor: false)
            temporaryProbeCoordinator = tempCoord
            probeCoordinator = tempCoord
        }

        let remappedDescriptor = probeBuiltMenu.registry.allDescriptors.first(where: {
            $0.id == .toggleViewMode && $0.effectiveChord != $0.defaultChord && $0.effectiveChord != nil
        }) ?? probeBuiltMenu.registry.allDescriptors.first(where: {
            $0.effectiveChord != $0.defaultChord && $0.effectiveChord != nil
        })

        if let remapped = remappedDescriptor,
           let newChord = remapped.effectiveChord,
           let menuItem = probeBuiltMenu.menuItem(for: remapped.id)
        {
            let menuDisplaysOverride = menuItem.keyEquivalent == newChord.menuKeyEquivalent
                && menuItem.keyEquivalentModifierMask.intersection(KeyEventTranslator.relevantModifiers) == newChord.menuModifierMask
            keymapOK = keymapOK && menuDisplaysOverride

            let remappedEvent = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: newChord.appKitModifierMask,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: newChord.menuKeyEquivalent,
                charactersIgnoringModifiers: newChord.menuKeyEquivalent,
                isARepeat: false,
                keyCode: 0
            )
            if let remappedEvent {
                if remapped.id == .toggleViewMode {
                    let modeBefore = controller.layoutState.mode
                    let dispatched = probeCoordinator.dispatchKeyEvent(remappedEvent)
                    let modeAfter = controller.layoutState.mode
                    keymapOK = keymapOK && dispatched && modeAfter != modeBefore
                    controller.setChromeMode(modeBefore)
                } else if remapped.id == .toggleOutline {
                    let visBefore = controller.layoutState.isOutlineVisibleForCurrentMode
                    let dispatched = probeCoordinator.dispatchKeyEvent(remappedEvent)
                    let visAfter = controller.layoutState.isOutlineVisibleForCurrentMode
                    keymapOK = keymapOK && dispatched && visAfter != visBefore
                    controller.setOutlineVisible(visBefore)
                } else {
                    var callbackFired = false
                    if remapped.id == .openQuickSwitcher {
                        probeCoordinator.onOpenQuickSwitcher = { callbackFired = true }
                    } else if remapped.id == .openCommandPalette {
                        probeCoordinator.onOpenCommandPalette = { callbackFired = true }
                    }
                    let dispatched = probeCoordinator.dispatchKeyEvent(remappedEvent)
                    if remapped.id == .openQuickSwitcher || remapped.id == .openCommandPalette {
                        keymapOK = keymapOK && dispatched && callbackFired
                    } else {
                        keymapOK = keymapOK && dispatched
                    }
                }
            } else {
                keymapOK = false
            }

            if let oldDefault = remapped.defaultChord,
               probeBuiltMenu.registry.descriptor(forChord: oldDefault) == nil,
               let oldEvent = NSEvent.keyEvent(
                   with: .keyDown,
                   location: .zero,
                   modifierFlags: oldDefault.appKitModifierMask,
                   timestamp: ProcessInfo.processInfo.systemUptime,
                   windowNumber: window.windowNumber,
                   context: nil,
                   characters: oldDefault.menuKeyEquivalent,
                   charactersIgnoringModifiers: oldDefault.menuKeyEquivalent,
                   isARepeat: false,
                   keyCode: 0
               )
            {
                let routeDecision = probeCoordinator.router.route(event: oldEvent)
                if case .consumeSupersededDefaultChord(let supersededId) = routeDecision,
                   supersededId == remapped.id
                {
                    let modeBefore = controller.layoutState.mode
                    let outlineBefore = controller.layoutState.isOutlineVisibleForCurrentMode
                    let consumed = probeCoordinator.dispatchKeyEvent(oldEvent)
                    keymapOK = keymapOK
                        && consumed
                        && controller.layoutState.mode == modeBefore
                        && controller.layoutState.isOutlineVisibleForCurrentMode == outlineBefore
                } else {
                    keymapOK = false
                }
            }
        } else {
            keymapOK = false
        }

        let hasRejectedNonCmdInMain = probeBuiltMenu.diagnostics.contains {
            if case .nonCommandChordRejected = $0.reason { return true }
            return false
        }
        if !hasRejectedNonCmdInMain {
            let rejectURL = tempDir.appendingPathComponent("reject-non-cmd.json")
            try? Data(#"{"openQuickSwitcher":"Opt+3"}"#.utf8).write(to: rejectURL)
            let rejectBuilt = MainMenuBuilder.loadAndBuild(keymapURL: rejectURL)
            let rejected = rejectBuilt.diagnostics.contains {
                if case .nonCommandChordRejected(let cmd, let raw) = $0.reason {
                    return cmd == .openQuickSwitcher && raw == "Opt+3"
                }
                return false
            }
            keymapOK = keymapOK && rejected
        }

        if let tempCoord = temporaryProbeCoordinator {
            tempCoord.detach()
            coordinator.attach(to: controller)
        }

        _ = controller.openScratchDocument(text: "", title: "IME Probe", chromeMode: .monospaceWriter)
        let imeTextView = controller.editorController.textView
        window.makeFirstResponder(imeTextView)
        window.layoutIfNeeded()

        var imePassed = 0
        var stolenKeys = 0

        let internationalCases: [(chars: String, ign: String, mods: NSEvent.ModifierFlags, keyCode: UInt16)] = [
            ("#", "3", [.option], 20),
            ("[", "5", [.option], 23),
            ("]", "6", [.option], 22),
            ("|", "7", [.option], 26),
            ("\\", "7", [.option, .shift], 26),
            ("{", "8", [.option], 28),
            ("}", "9", [.option], 25)
        ]

        for entry in internationalCases {
            controller.editorController.loadDocument(text: "", stabilize: true)
            window.makeFirstResponder(imeTextView)
            guard let ev = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: entry.mods,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: entry.chars,
                charactersIgnoringModifiers: entry.ign,
                isARepeat: false,
                keyCode: entry.keyCode
            ) else {
                continue
            }
            let decision = coordinator.router.route(event: ev)
            let routerPass: Bool
            if case .passThroughToTextInputContext = decision {
                routerPass = true
            } else {
                routerPass = false
            }
            let monitorStolen = coordinator.dispatchKeyEvent(ev)
            let viewStolen = imeTextView.performKeyEquivalent(with: ev)
            if !routerPass || monitorStolen || viewStolen {
                stolenKeys += 1
                continue
            }
            let handled = imeTextView.inputContext?.handleEvent(ev) ?? false
            if handled && imeTextView.galleyTextStorage.string == entry.chars {
                imePassed += 1
            }
        }

        let deadKeyCases: [(deadKey: String, mark: String, base: String, composed: String)] = [
            ("e", "´", "e", "é"),
            ("u", "¨", "u", "ü"),
            ("i", "ˆ", "o", "ô"),
            ("n", "˜", "n", "ñ"),
            ("`", "`", "a", "à")
        ]

        for entry in deadKeyCases {
            controller.editorController.loadDocument(text: "", stabilize: true)
            window.makeFirstResponder(imeTextView)
            guard let deadEvent = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.option],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: entry.deadKey,
                isARepeat: false,
                keyCode: 0
            ),
                  let vowelEvent = NSEvent.keyEvent(
                      with: .keyDown,
                      location: .zero,
                      modifierFlags: [],
                      timestamp: ProcessInfo.processInfo.systemUptime,
                      windowNumber: window.windowNumber,
                      context: nil,
                      characters: entry.base,
                      charactersIgnoringModifiers: entry.base,
                      isARepeat: false,
                      keyCode: 0
                  )
            else {
                continue
            }
            let deadDecision = coordinator.router.route(event: deadEvent)
            let vowelDecision = coordinator.router.route(event: vowelEvent)
            let bothPass: Bool
            if case .passThroughToTextInputContext = deadDecision,
               case .passThroughToTextInputContext = vowelDecision
            {
                bothPass = true
            } else {
                bothPass = false
            }
            if !bothPass
                || coordinator.dispatchKeyEvent(deadEvent)
                || imeTextView.performKeyEquivalent(with: deadEvent)
                || coordinator.dispatchKeyEvent(vowelEvent)
                || imeTextView.performKeyEquivalent(with: vowelEvent)
            {
                stolenKeys += 1
                continue
            }
            imeTextView.setMarkedText(
                entry.mark,
                selectedRange: NSRange(location: entry.mark.utf16.count, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
            let hadMarked = imeTextView.hasMarkedText()
            imeTextView.insertText(entry.composed, replacementRange: NSRange(location: NSNotFound, length: 0))
            if hadMarked
                && !imeTextView.hasMarkedText()
                && imeTextView.galleyTextStorage.string == entry.composed
                && imeTextView.hasEmptyRenderingAttributes()
            {
                imePassed += 1
            }
        }

        let imeBackedURL = tempDir.appendingPathComponent("ime-probe.md")
        try? Data("Prefix **bold** ".utf8).write(to: imeBackedURL)
        _ = try? controller.openStandaloneFile(at: imeBackedURL, chromeMode: .monospaceWriter)
        let imeBackedTextView = controller.editorController.textView
        window.makeFirstResponder(imeBackedTextView)
        controller.editorController.setSelection(NSRange(location: 0, length: 6))

        let enabledBeforeMark = coordinator.validateCommandViaResponderChain(.copyMarkdown)
            && coordinator.validateCommandViaResponderChain(.copyRenderedRichText)
            && coordinator.validateCommandViaResponderChain(.copyPathAndHeadingReference)
            && coordinator.validateCommandViaResponderChain(.saveDocument)

        let backedEnd = imeBackedTextView.galleyTextStorage.length
        imeBackedTextView.setSelectedRange(NSRange(location: backedEnd, length: 0))
        imeBackedTextView.setMarkedText(
            "かんじ",
            selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )

        let editingCommands: Set<CommandId> = [
            .pasteAsIs, .toggleBold, .toggleItalic, .toggleStrikethrough, .toggleInlineCode, .insertLink, .toggleTaskCheckbox
        ]
        let findCommands: Set<CommandId> = [
            .findInDocument, .findAndReplaceInDocument, .findNextMatch, .findPreviousMatch
        ]
        var markedCmdGuardsOK = enabledBeforeMark
            && imeBackedTextView.hasMarkedText()
            && !editingCommands.contains(where: { coordinator.validateCommandViaResponderChain($0) })
            && !findCommands.contains(where: { coordinator.validateCommandViaResponderChain($0) })
            && !coordinator.validateCommandViaResponderChain(.copyMarkdown)
            && !coordinator.validateCommandViaResponderChain(.copyRenderedRichText)
            && !coordinator.validateCommandViaResponderChain(.copyPathAndHeadingReference)
            && !coordinator.validateCommandViaResponderChain(.saveDocument)
            && imeBackedTextView.performCopyMarkdown() == .blockedByMarkedText
            && imeBackedTextView.performCopyRenderedRichText() == .blockedByMarkedText
            && imeBackedTextView.performCopyPathAndHeadingReference() == .blockedByMarkedText

        let cutProbeItem = NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        let pasteProbeItem = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        markedCmdGuardsOK = markedCmdGuardsOK
            && !imeBackedTextView.validateUserInterfaceItem(cutProbeItem)
            && !imeBackedTextView.validateUserInterfaceItem(pasteProbeItem)

        let cjkEscape = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\u{001B}", charactersIgnoringModifiers: "\u{001B}",
            isARepeat: false, keyCode: 53
        )
        let cjkReturn = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36
        )
        let cjkArrows: [NSEvent] = [
            ("\u{F702}", 123),
            ("\u{F703}", 124),
            ("\u{F700}", 126),
            ("\u{F701}", 125)
        ].compactMap { char, keyCode in
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: char, charactersIgnoringModifiers: char,
                isARepeat: false, keyCode: keyCode
            )
        }

        if let cjkEscape {
            if case .passThroughToTextInputContext = coordinator.router.route(event: cjkEscape),
               !coordinator.dispatchKeyEvent(cjkEscape),
               !imeBackedTextView.performKeyEquivalent(with: cjkEscape)
            {
                imePassed += 1
            } else {
                stolenKeys += 1
            }
        }
        if let cjkReturn {
            if case .passThroughToTextInputContext = coordinator.router.route(event: cjkReturn),
               !coordinator.dispatchKeyEvent(cjkReturn),
               !imeBackedTextView.performKeyEquivalent(with: cjkReturn)
            {
                imePassed += 1
            } else {
                stolenKeys += 1
            }
        }
        if cjkArrows.count == 4 {
            let allArrowsPass = cjkArrows.allSatisfy { arrow in
                if case .passThroughToTextInputContext = coordinator.router.route(event: arrow),
                   !coordinator.dispatchKeyEvent(arrow),
                   !imeBackedTextView.performKeyEquivalent(with: arrow)
                {
                    return true
                }
                stolenKeys += 1
                return false
            }
            if allArrowsPass {
                imePassed += 1
            }
        }

        imeBackedTextView.insertText("漢字", replacementRange: NSRange(location: NSNotFound, length: 0))
        let committedOK = !imeBackedTextView.hasMarkedText()
            && imeBackedTextView.galleyTextStorage.string == "Prefix **bold** 漢字"
            && imeBackedTextView.hasEmptyRenderingAttributes()
        imeBackedTextView.setMarkedText(
            "仮",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        imeBackedTextView.unmarkText()
        controller.editorController.setSelection(NSRange(location: 0, length: 6))
        let reenabledAfterUnmark = coordinator.validateCommandViaResponderChain(.copyMarkdown)
            && coordinator.validateCommandViaResponderChain(.saveDocument)
        let unmarkCleanOK = committedOK
            && reenabledAfterUnmark
            && !imeBackedTextView.hasMarkedText()
            && imeBackedTextView.hasEmptyRenderingAttributes()
        let imeTK1 = imeTextView.willSwitchToNSLayoutManagerCount + imeBackedTextView.willSwitchToNSLayoutManagerCount
        let imeUnsupported = imeTextView.unsupportedAttributeAddedCount + imeBackedTextView.unsupportedAttributeAddedCount
        _ = try? controller.closeActiveWorkspace()
        _ = try? controller.closeActiveWorkspace()

        var clipboardMarkdownOK = false
        var clipboardRichOK = false
        var clipboardRefOK = false

        if let worktreeSession = controller.workspaces.first(where: { $0.workspaceRootURL != nil }) {
            _ = try? controller.selectWorkspace(id: worktreeSession.id)
        }
        let docTextView = controller.editorController.textView
        window.makeFirstResponder(docTextView)
        window.layoutIfNeeded()
        controller.editorController.layoutVisibleViewport()

        let docNSString = docTextView.galleyTextStorage.string as NSString
        let bodyRange = docNSString.range(of: richSelectionMarkdown)
        if bodyRange.location != NSNotFound {
            controller.editorController.setSelection(bodyRange)

            if let cmdCEvent = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "c", charactersIgnoringModifiers: "c",
                isARepeat: false, keyCode: 8
            ) {
                _ = coordinator.dispatchKeyEvent(cmdCEvent)
                clipboardMarkdownOK = NSPasteboard.general.string(forType: .string) == richSelectionMarkdown
            }

            if let cmdShiftCEvent = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "C", charactersIgnoringModifiers: "C",
                isARepeat: false, keyCode: 8
            ) {
                _ = coordinator.dispatchKeyEvent(cmdShiftCEvent)
                let htmlData = NSPasteboard.general.data(forType: .html)
                let rtfData = NSPasteboard.general.data(forType: .rtf)
                let plainText = NSPasteboard.general.string(forType: .string)

                if let htmlData, let rtfData, let plainText,
                   let htmlAttr = NSAttributedString(
                       html: htmlData,
                       options: [.characterEncoding: String.Encoding.utf8.rawValue],
                       documentAttributes: nil
                   ),
                   let rtfAttr = NSAttributedString(rtf: rtfData, documentAttributes: nil)
                {
                    let htmlOK = Self.verifyRichAttributedString(htmlAttr)
                    let rtfOK = Self.verifyRichAttributedString(rtfAttr)
                    let plainOK = plainText == "Body with bold text, italic text, inline_code, and Galley."
                        && !plainText.contains("**")
                        && !plainText.contains("](https://")
                    clipboardRichOK = htmlOK && rtfOK && plainOK
                }
            }

            controller.editorController.setSelection(NSRange(location: bodyRange.location + 2, length: 0))
            if let cmdShiftOptCEvent = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command, .shift, .option],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "Ç", charactersIgnoringModifiers: "C",
                isARepeat: false, keyCode: 8
            ) {
                _ = coordinator.dispatchKeyEvent(cmdShiftOptCEvent)
                let belowWorktree = NSPasteboard.general.string(forType: .string)

                controller.editorController.setSelection(NSRange(location: 0, length: 0))
                _ = coordinator.dispatchKeyEvent(cmdShiftOptCEvent)
                let aboveWorktree = NSPasteboard.general.string(forType: .string)

                var belowStandalone: String?
                var aboveStandalone: String?
                if (try? controller.openStandaloneFile(at: standaloneURL)) != nil {
                    let standaloneTextView = controller.editorController.textView
                    window.makeFirstResponder(standaloneTextView)
                    let standaloneNS = standaloneTextView.galleyTextStorage.string as NSString
                    let standaloneBody = standaloneNS.range(of: "Standalone body")
                    if standaloneBody.location != NSNotFound {
                        controller.editorController.setSelection(NSRange(location: standaloneBody.location, length: 0))
                        _ = coordinator.dispatchKeyEvent(cmdShiftOptCEvent)
                        belowStandalone = NSPasteboard.general.string(forType: .string)

                        controller.editorController.setSelection(NSRange(location: 0, length: 0))
                        _ = coordinator.dispatchKeyEvent(cmdShiftOptCEvent)
                        aboveStandalone = NSPasteboard.general.string(forType: .string)
                    }
                    _ = try? controller.closeActiveWorkspace()
                }

                clipboardRefOK = belowWorktree == "docs/arch.md#layout"
                    && aboveWorktree == "docs/arch.md"
                    && belowStandalone == "standalone.md#section"
                    && aboveStandalone == "standalone.md"
            }
        }

        // What each caret position allows is stated from the document above, because comparing the app with its
        // own answer could never fail. A command listed anywhere here must be disabled at the other positions.
        let document = archMarkdown as NSString
        let caretPlaces: [(selection: NSRange, allows: Set<CommandId>)] = [
            (document.range(of: "Preamble"), [.copyMarkdown, .copyRenderedRichText]),
            (NSRange(location: document.range(of: "Galley](").location, length: 0), [.followLink])
        ]
        let caretDependentCommands = caretPlaces.reduce(into: Set<CommandId>()) { $0.formUnion($1.allows) }

        var parityMatches = 0
        var parityTotal = 0

        if let worktreeSession = controller.workspaces.first(where: { $0.workspaceRootURL != nil }) {
            _ = try? controller.selectWorkspace(id: worktreeSession.id)
        }
        controller.setChromeMode(.technicalIDE)
        controller.setOutlineVisible(true)
        let editorTextView = controller.editorController.textView
        window.layoutIfNeeded()

        func checkContextParity(expectedContext: FocusContext, caretAllows: Set<CommandId> = []) {
            parityTotal += CommandId.allCases.count
            guard coordinator.currentFocusContext() == expectedContext else {
                return
            }
            let state = coordinator.currentRuntimeState()
            // The palette fills its rows before it takes focus, so it has none to check in its own context.
            let paletteRows = expectedContext == .palette
                ? nil
                : controller.panelCoordinator.evaluateCurrentCommandPaletteSnapshot()
            for commandId in CommandId.allCases {
                let inMenu = coordinator.validateCommandViaResponderChain(commandId)
                let inPalette = paletteRows?.isEnabled(commandId)
                var expected = coordinator.registry.isEnabled(commandId, in: state)
                if caretDependentCommands.contains(commandId) {
                    expected = expected && caretAllows.contains(commandId)
                }
                if editingCommands.contains(commandId) {
                    expected = expectedContext == .editor
                }
                if findCommands.contains(commandId) {
                    expected = expectedContext == .editor || expectedContext == .outline
                }
                if inMenu == expected, inPalette == nil || inPalette == expected {
                    parityMatches += 1
                } else {
                    print(
                        "focus_parity_mismatch context=\(expectedContext) command=\(commandId.rawValue)",
                        "expected=\(expected) menu=\(inMenu) palette=\(inPalette.map(String.init) ?? "none")"
                    )
                }
            }
        }

        let palettePanel = NSPanel(
            contentRect: NSRect(x: 200, y: 200, width: 420, height: 240),
            styleMask: [.titled, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        palettePanel.isReleasedWhenClosed = false
        let paletteGate = GalleyPaletteCommandGate(registry: coordinator.registry)
        palettePanel.delegate = paletteGate
        let paletteSource = LiveProbePaletteFocusSource(isPaletteActive: true, paletteWindow: palettePanel)

        for place in caretPlaces {
            controller.editorController.setSelection(place.selection)

            window.makeFirstResponder(editorTextView)
            checkContextParity(expectedContext: .editor, caretAllows: place.allows)

            window.makeFirstResponder(controller.documentSymbolsView.tableView)
            checkContextParity(expectedContext: .outline, caretAllows: place.allows)

            coordinator.paletteFocusSource = paletteSource
            window.makeFirstResponder(editorTextView)
            checkContextParity(expectedContext: .palette, caretAllows: place.allows)
            coordinator.paletteFocusSource = nil
        }
        palettePanel.delegate = nil
        palettePanel.orderOut(nil)
        palettePanel.close()

        while let activeId = controller.activeWorkspaceId {
            _ = try? controller.closeWorkspace(id: activeId)
        }
        checkContextParity(expectedContext: .emptyWorkspace)

        let totalTK1 = imeTK1 + controller.editorController.textView.willSwitchToNSLayoutManagerCount
        let totalUnsupported = imeUnsupported + controller.editorController.textView.unsupportedAttributeAddedCount

        let allOK = keymapOK
            && imePassed == 15
            && stolenKeys == 0
            && markedCmdGuardsOK
            && unmarkCleanOK
            && clipboardMarkdownOK
            && clipboardRichOK
            && clipboardRefOK
            && parityMatches == parityTotal
            && totalTK1 == 0
            && totalUnsupported == 0

        print(
            String(
                format: "input_live_probe_summary keymap_ok=%@ ime_cases=%d/15 stolen_keys=%d marked_guards_ok=%@ unmark_clean_ok=%@ clipboard_md_ok=%@ clipboard_rich_ok=%@ clipboard_ref_ok=%@ focus_parity=%d/%d tk1=%d unsupported=%d ok=%@",
                keymapOK ? "true" : "false",
                imePassed,
                stolenKeys,
                markedCmdGuardsOK ? "true" : "false",
                unmarkCleanOK ? "true" : "false",
                clipboardMarkdownOK ? "true" : "false",
                clipboardRichOK ? "true" : "false",
                clipboardRefOK ? "true" : "false",
                parityMatches,
                parityTotal,
                totalTK1,
                totalUnsupported,
                allOK ? "true" : "false"
            )
        )
        fflush(stdout)
        return allOK
    }

    private static func verifyRichAttributedString(_ attributed: NSAttributedString) -> Bool {
        let fullText = attributed.string as NSString
        let boldRange = fullText.range(of: "bold text")
        let italicRange = fullText.range(of: "italic text")
        let linkRange = fullText.range(of: "Galley")
        guard boldRange.location != NSNotFound,
              italicRange.location != NSNotFound,
              linkRange.location != NSNotFound
        else {
            return false
        }

        let boldFont = attributed.attribute(.font, at: boldRange.location, effectiveRange: nil) as? NSFont
        let italicFont = attributed.attribute(.font, at: italicRange.location, effectiveRange: nil) as? NSFont
        let hasBold = boldFont.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } ?? false
        let hasItalic = italicFont.map { NSFontManager.shared.traits(of: $0).contains(.italicFontMask) } ?? false

        let rawLink = attributed.attribute(.link, at: linkRange.location, effectiveRange: nil)
        let linkString: String?
        if let url = rawLink as? URL {
            linkString = url.absoluteString
        } else if let str = rawLink as? String {
            linkString = str
        } else {
            linkString = nil
        }

        return hasBold && hasItalic && linkString == "https://example.com/galley"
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
        var expectedPositions: [WorkspaceID: GalleyEditorController.ReadingPosition] = [:]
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

                let selection = editor.textView.selectedRange()
                workspaceIDs.append(session.id)
                expectedPositions[session.id] = editor.readingPosition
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
                let delta = editor.drift(from: expectedPositions[expectedId])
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
                let expectedPosition = expectedPositions[targetId]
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
                    let delta = editor.drift(from: expectedPosition)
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

                        editor.setSelection(expectedSel)
                        editor.restore(expectedPosition)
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
                    guard let activeFile = persisted.activeFile, let place = activeFile.place,
                          let ws = controller.workspaceCoordinator.workspace(for: persisted.id)
                    else {
                        return nil
                    }
                    return WorkspaceRelaunchExpectation.Entry(
                        id: persisted.id.rawValue,
                        rootPath: persisted.rootPath,
                        activeFilePath: activeFile.path,
                        place: place,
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
                    return Set(afObj.keys) == Set(["path", "verticalScrollOffset", "place"])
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
                let text = editor.textView.galleyTextStorage.string as NSString
                let delta = editor.drift(
                    from: .init(character: entry.place.top(in: text), y: entry.place.distanceFromTop)
                )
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
            // The probe goes on at once and has no time for a jump in motion.
            controller.editorController.reducesMotion = { true }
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

        let scrollBefore = editor.verticalScrollOffset
        let positionBefore = editor.readingPosition
        let selectionBefore = textView.selectedRange()

        controller.toggleViewMode(nil)
        window.layoutIfNeeded()
        window.displayIfNeeded()
        let driftAfterFirst = editor.drift(from: positionBefore)
        let selectionAfterFirst = textView.selectedRange()
        let dirtyAfterFirst = controller.isDocumentDirty
            && controller.breadcrumbBar.isDirtyIndicatorVisible
            && window.isDocumentEdited

        controller.toggleViewMode(nil)
        window.layoutIfNeeded()
        window.displayIfNeeded()
        let driftAfterSecond = editor.drift(from: positionBefore)
        let selectionAfterSecond = textView.selectedRange()
        let dirtyAfterSecond = controller.isDocumentDirty
            && controller.breadcrumbBar.isDirtyIndicatorVisible
            && window.isDocumentEdited

        let scrollDelta = max(driftAfterFirst, driftAfterSecond)
        let scrollPreservedOK = scrollDelta <= 1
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
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: bounds, to: bitmapRep)
        }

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

    private func saveCompositeScreenshot(
        baseView: NSView,
        baseWindow: NSWindow,
        overlayView: NSView,
        overlayWindow: NSWindow,
        cornerRadius: CGFloat,
        to path: String
    ) -> Bool {
        let captureOverlayView = overlayView

        let baseBounds = baseView.bounds
        let overlayBounds = captureOverlayView.bounds
        guard baseBounds.width > 0, baseBounds.height > 0,
              overlayBounds.width > 0, overlayBounds.height > 0
        else {
            return false
        }

        let scale = max(baseWindow.backingScaleFactor, 2.0)
        let basePixelsWide = max(1, Int(ceil(baseBounds.width * scale)))
        let basePixelsHigh = max(1, Int(ceil(baseBounds.height * scale)))

        guard let baseRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: basePixelsWide,
            pixelsHigh: basePixelsHigh,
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
        baseRep.size = baseBounds.size
        baseView.effectiveAppearance.performAsCurrentDrawingAppearance {
            baseView.cacheDisplay(in: baseBounds, to: baseRep)
        }

        let overlayPixelsWide = max(1, Int(ceil(overlayBounds.width * scale)))
        let overlayPixelsHigh = max(1, Int(ceil(overlayBounds.height * scale)))
        guard let overlayRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: overlayPixelsWide,
            pixelsHigh: overlayPixelsHigh,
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
        overlayRep.size = overlayBounds.size
        captureOverlayView.effectiveAppearance.performAsCurrentDrawingAppearance {
            captureOverlayView.cacheDisplay(in: overlayBounds, to: overlayRep)
        }

        guard let composedRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: basePixelsWide,
            pixelsHigh: basePixelsHigh,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ),
              let graphicsContext = NSGraphicsContext(bitmapImageRep: composedRep)
        else {
            return false
        }
        composedRep.size = baseBounds.size

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphicsContext
        let cgContext = graphicsContext.cgContext
        cgContext.scaleBy(x: scale, y: scale)

        baseRep.draw(in: NSRect(origin: .zero, size: baseBounds.size))

        let relX = overlayWindow.frame.origin.x - baseWindow.frame.origin.x
        let relY = overlayWindow.frame.origin.y - baseWindow.frame.origin.y
        let overlayRect = NSRect(
            x: relX,
            y: relY,
            width: overlayBounds.width,
            height: overlayBounds.height
        )

        let clipPath = NSBezierPath(
            roundedRect: overlayRect,
            xRadius: cornerRadius,
            yRadius: cornerRadius
        )
        let shadowColor = ChromePalette.popoverShadow.resolvedCGColor(for: baseView.effectiveAppearance)
        cgContext.saveGState()
        cgContext.setShadow(
            offset: CGSize(width: 0, height: -8),
            blur: 24,
            color: shadowColor
        )
        let fillColor = PanelPalette.sheetTintOverlay.resolvedColor(for: baseView.effectiveAppearance)
        fillColor.setFill()
        clipPath.fill()
        cgContext.restoreGState()

        cgContext.saveGState()
        clipPath.addClip()
        overlayRep.draw(in: overlayRect)
        cgContext.restoreGState()

        NSGraphicsContext.restoreGraphicsState()

        guard let pngData = composedRep.representation(using: .png, properties: [:]) else {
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

    private func runAppearanceLiveProbe(
        on controller: MainWindowController,
        coordinator: GalleyInputCoordinator,
        screenshotsDir: String?
    ) -> Bool {
        guard let window = controller.window else {
            return false
        }

        let previousAppearance = NSApplication.shared.appearance
        defer {
            NSApplication.shared.appearance = previousAppearance
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-appearance-live-probe-\(UUID().uuidString)", isDirectory: true)
        let repoDir = tempDir.appendingPathComponent("galley-demo", isDirectory: true)
        let docsDir = repoDir.appendingPathComponent("docs", isDirectory: true)
        let srcDir = repoDir.appendingPathComponent("Sources", isDirectory: true)
        let readmeURL = repoDir.appendingPathComponent("README.md")
        let archURL = docsDir.appendingPathComponent("architecture.md")
        let tokensURL = docsDir.appendingPathComponent("design-tokens.md")
        let swiftURL = srcDir.appendingPathComponent("ThemeEngine.swift")

        let showcaseMarkdown = """
        # Galley Appearance Showcase

        Galley renders **plain-text Markdown** with *quiet, readable prose*, ~~deprecated markup~~, `NSTextLayoutManager` tokens, and [adaptive palettes](https://example.com/galley).

        ## Typography & Contrast

        > Native macOS System, Light, and Dark appearances update every window, floating panel, conflict banner, and TextKit 2 paragraph in place without populating `renderingAttributes`.

        Move the caret into **revealed bold delimiters** or inspect the crisp contrast on both Light and Dark canvases.

        ## Architecture

        ```swift
        @MainActor
        public func applyAppearance(_ preference: AppearancePreference) {
            NSApplication.shared.appearance = AppearanceController.nsAppearance(for: preference)
        }
        ```

        ### Verification Checklist

        Every `CALayer` border, surface tint, selection card, and diff hunk resolves against `effectiveAppearance` with `0` TextKit 1 fallbacks.
        """

        do {
            try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
            try Data(showcaseMarkdown.utf8).write(to: readmeURL)
            try Data("# Architecture\n\nTextKit 2 pipeline notes.\n".utf8).write(to: archURL)
            try Data("# Design Tokens\n\nLight and Dark palette pairs.\n".utf8).write(to: tokensURL)
            try Data("struct ThemeEngine {}\n".utf8).write(to: swiftURL)
        } catch {
            fputs("error: failed creating appearance probe fixture: \(error)\n", stderr)
            return false
        }
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        do {
            let session = try controller.openWorkspace(
                at: repoDir,
                initialFileURL: readmeURL,
                chromeMode: .technicalIDE
            )
            let now = Date().timeIntervalSinceReferenceDate
            controller.panelCoordinator.recordFileVisit(
                relativePath: "docs/architecture.md",
                workspaceId: session.id,
                at: now - 120
            )
            controller.panelCoordinator.recordFileVisit(
                relativePath: "docs/design-tokens.md",
                workspaceId: session.id,
                at: now - 600
            )
            controller.panelCoordinator.recordFileVisit(
                relativePath: "docs/design-tokens.md",
                workspaceId: session.id,
                at: now - 300
            )
        } catch {
            fputs("error: failed opening appearance probe workspace: \(error)\n", stderr)
            return false
        }

        func cgColorsMatch(_ lhs: CGColor?, _ rhs: CGColor?, tolerance: CGFloat = 0.015) -> Bool {
            guard let lhs, let rhs,
                  let leftNS = NSColor(cgColor: lhs)?.usingColorSpace(.sRGB),
                  let rightNS = NSColor(cgColor: rhs)?.usingColorSpace(.sRGB)
            else {
                return false
            }
            return abs(leftNS.redComponent - rightNS.redComponent) <= tolerance
                && abs(leftNS.greenComponent - rightNS.greenComponent) <= tolerance
                && abs(leftNS.blueComponent - rightNS.blueComponent) <= tolerance
                && abs(leftNS.alphaComponent - rightNS.alphaComponent) <= tolerance
        }

        let editor = controller.editorController
        let textView = editor.textView
        let panelCoordinator = controller.panelCoordinator
        let diskConflictText = showcaseMarkdown.replacingOccurrences(
            of: "Every `CALayer` border",
            with: "External disk edit: every `CALayer` border"
        )
        let conflictIdentity = FileIdentity(
            inode: 888_123,
            sha256: FileIdentity.sha256(of: Data(diskConflictText.utf8))
        )

        func applyAppearanceAndFlush(_ preference: AppearancePreference) {
            NSApplication.shared.appearance = AppearanceController.nsAppearance(for: preference)
            window.layoutIfNeeded()
            editor.layoutVisibleViewport()
            window.displayIfNeeded()
            panelCoordinator.quickSwitcherPanel.window.layoutIfNeeded()
            panelCoordinator.quickSwitcherPanel.window.displayIfNeeded()
            panelCoordinator.commandPalettePanel.window.layoutIfNeeded()
            panelCoordinator.commandPalettePanel.window.displayIfNeeded()
            editor.activeDiffSheet?.sheetWindow.layoutIfNeeded()
            editor.activeDiffSheet?.sheetWindow.displayIfNeeded()
            CATransaction.flush()
        }

        controller.setChromeMode(.technicalIDE)
        window.makeFirstResponder(textView)

        editor.handleWatcherEvent(
            .documentReloaded(
                url: readmeURL,
                outcome: .conflictDetected(
                    diskInode: conflictIdentity.inode,
                    diskSHA256: conflictIdentity.sha256,
                    diskText: diskConflictText
                ),
                state: .conflict(
                    baseInode: 1,
                    diskInode: conflictIdentity.inode,
                    diskSHA256: conflictIdentity.sha256
                )
            )
        )
        editor.presentConflictDiffSheet()

        let probeQuickSwitcher = panelCoordinator.quickSwitcherPanel
        probeQuickSwitcher.configureLayout(forParentFrame: window.frame)
        let probeCommandPalette = panelCoordinator.commandPalettePanel
        probeCommandPalette.configureLayout(forParentFrame: window.frame)
        let probeSwitcherBackdrop = probeQuickSwitcher.window.contentView as? PanelBackdropView
        let probePaletteBackdrop = probeCommandPalette.window.contentView as? PanelBackdropView

        let baselineScrollY = editor.scrollView.contentView.bounds.origin.y
        var layerChecksPassed = 0
        var layerChecksTotal = 0
        var maxScrollDelta: CGFloat = 0

        for step in 0..<10 {
            let preference: AppearancePreference = (step % 2 == 0) ? .light : .dark
            guard let expectedAppearance = AppearanceController.nsAppearance(for: preference) else {
                return false
            }

            applyAppearanceAndFlush(preference)
            let scrollDelta = abs(editor.scrollView.contentView.bounds.origin.y - baselineScrollY)
            maxScrollDelta = max(maxScrollDelta, scrollDelta)

            let checks: [(CGColor?, NSColor)] = [
                (controller.chromeRootView.layer?.backgroundColor, ChromePalette.canvasBackground),
                (controller.breadcrumbBar.layer?.backgroundColor, ChromePalette.chromeSurface),
                (controller.statusStripView.layer?.backgroundColor, ChromePalette.statusStripBackground),
                (controller.worktreeSidebarView.layer?.backgroundColor, ChromePalette.chromeSurface),
                (controller.documentSymbolsView.layer?.backgroundColor, ChromePalette.chromeSurface),
                (controller.floatingOutlinePopoverView.contentBackgroundLayerColor, ChromePalette.popoverTintOverlay),
                (editor.conflictBannerView.cardBackgroundLayerColor, BannerPalette.cardFill),
                (editor.conflictBannerView.cardBorderLayerColor, BannerPalette.cardBorder),
                (editor.activeDiffSheet?.rootBackgroundLayerColor, BannerPalette.canvasBackground),
                (editor.activeDiffSheet?.headerBackgroundLayerColor, BannerPalette.sheetHeaderBackground),
                (probeSwitcherBackdrop?.contentContainerView.layer?.backgroundColor, PanelPalette.sheetTintOverlay),
                (probePaletteBackdrop?.contentContainerView.layer?.backgroundColor, PanelPalette.sheetTintOverlay)
            ]

            for (actual, expectedToken) in checks {
                layerChecksTotal += 1
                if cgColorsMatch(actual, expectedToken.resolvedCGColor(for: expectedAppearance)) {
                    layerChecksPassed += 1
                }
            }
        }

        editor.dismissConflictDiffSheet()
        editor.keepMyEdits()

        var screenshotsSaved = 0
        var screenshotsExpected = 0
        if let rawDir = screenshotsDir, !rawDir.isEmpty {
            let expandedDir = (rawDir as NSString).expandingTildeInPath
            let baseDirURL = URL(fileURLWithPath: expandedDir, isDirectory: true)
            let captureRootView = window.contentView?.superview ?? window.contentView

            if let captureRootView {
                for preference in [AppearancePreference.light, AppearancePreference.dark] {
                    let suffix = preference.rawValue
                    applyAppearanceAndFlush(preference)

                    controller.setChromeMode(.technicalIDE)
                    controller.setOutlineVisible(true)
                    editor.setSelection(NSRange(location: 0, length: 0))
                    applyAppearanceAndFlush(preference)
                    screenshotsExpected += 1
                    if saveScreenshot(
                        of: captureRootView,
                        window: window,
                        to: baseDirURL.appendingPathComponent("technical-ide-\(suffix).png").path
                    ) {
                        screenshotsSaved += 1
                    }

                    controller.setChromeMode(.monospaceWriter)
                    controller.setOutlineVisible(false)
                    applyAppearanceAndFlush(preference)
                    screenshotsExpected += 1
                    if saveScreenshot(
                        of: captureRootView,
                        window: window,
                        to: baseDirURL.appendingPathComponent("monospace-writer-\(suffix).png").path
                    ) {
                        screenshotsSaved += 1
                    }

                    controller.setOutlineVisible(true)
                    applyAppearanceAndFlush(preference)
                    screenshotsExpected += 1
                    if saveScreenshot(
                        of: captureRootView,
                        window: window,
                        to: baseDirURL.appendingPathComponent("floating-outline-\(suffix).png").path
                    ) {
                        screenshotsSaved += 1
                    }
                    controller.setOutlineVisible(false)

                    controller.setChromeMode(.technicalIDE)
                    controller.setOutlineVisible(true)
                    applyAppearanceAndFlush(preference)

                    panelCoordinator.presentQuickSwitcher()
                    _ = panelCoordinator.quickSwitcherPanel.updateQuery("md")
                    applyAppearanceAndFlush(preference)
                    screenshotsExpected += 1
                    if let panelContent = panelCoordinator.quickSwitcherPanel.window.contentView,
                       saveCompositeScreenshot(
                           baseView: captureRootView,
                           baseWindow: window,
                           overlayView: panelContent,
                           overlayWindow: panelCoordinator.quickSwitcherPanel.window,
                           cornerRadius: PanelBackdropView.cornerRadius,
                           to: baseDirURL.appendingPathComponent("quick-switcher-\(suffix).png").path
                       )
                    {
                        screenshotsSaved += 1
                    }
                    panelCoordinator.dismissActivePanel(restoreFocus: true)

                    panelCoordinator.presentCommandPalette()
                    _ = panelCoordinator.commandPalettePanel.updateQuery("")
                    applyAppearanceAndFlush(preference)
                    screenshotsExpected += 1
                    if let panelContent = panelCoordinator.commandPalettePanel.window.contentView,
                       saveCompositeScreenshot(
                           baseView: captureRootView,
                           baseWindow: window,
                           overlayView: panelContent,
                           overlayWindow: panelCoordinator.commandPalettePanel.window,
                           cornerRadius: PanelBackdropView.cornerRadius,
                           to: baseDirURL.appendingPathComponent("command-palette-\(suffix).png").path
                       )
                    {
                        screenshotsSaved += 1
                    }
                    panelCoordinator.dismissActivePanel(restoreFocus: true)

                    editor.handleWatcherEvent(
                        .documentReloaded(
                            url: readmeURL,
                            outcome: .conflictDetected(
                                diskInode: conflictIdentity.inode,
                                diskSHA256: conflictIdentity.sha256,
                                diskText: diskConflictText
                            ),
                            state: .conflict(
                                baseInode: 1,
                                diskInode: conflictIdentity.inode,
                                diskSHA256: conflictIdentity.sha256
                            )
                        )
                    )
                    applyAppearanceAndFlush(preference)
                    screenshotsExpected += 1
                    if saveScreenshot(
                        of: captureRootView,
                        window: window,
                        to: baseDirURL.appendingPathComponent("conflict-banner-\(suffix).png").path
                    ) {
                        screenshotsSaved += 1
                    }

                    editor.presentConflictDiffSheet()
                    if let diffSheet = editor.activeDiffSheet,
                       let sheetView = diffSheet.sheetWindow.contentView
                    {
                        let sheetSize = diffSheet.sheetWindow.frame.size
                        let sheetOrigin = NSPoint(
                            x: floor(window.frame.midX - sheetSize.width * 0.5),
                            y: floor(window.frame.midY - sheetSize.height * 0.5)
                        )
                        diffSheet.sheetWindow.setFrameOrigin(sheetOrigin)
                        applyAppearanceAndFlush(preference)
                        screenshotsExpected += 1
                        if saveCompositeScreenshot(
                            baseView: captureRootView,
                            baseWindow: window,
                            overlayView: sheetView,
                            overlayWindow: diffSheet.sheetWindow,
                            cornerRadius: 10,
                            to: baseDirURL.appendingPathComponent("conflict-diff-sheet-\(suffix).png").path
                        ) {
                            screenshotsSaved += 1
                        }
                    }
                    editor.dismissConflictDiffSheet()
                    editor.keepMyEdits()
                }
            }
        }

        let diagnostics = editor.diagnosticsSnapshot()
        let emptyRendering = textView.hasEmptyRenderingAttributes()
        let allOK = layerChecksPassed == layerChecksTotal
            && maxScrollDelta <= 0.001
            && diagnostics.willSwitchToNSLayoutManagerCount == 0
            && diagnostics.unsupportedAttributeAddedCount == 0
            && emptyRendering
            && screenshotsSaved == screenshotsExpected

        print(
            String(
                format: "appearance_live_probe_summary switches=10 layer_checks=%d/%d scroll_delta=%.4f tk1=%d unsupported=%d empty_rendering=%@ screenshots=%d/%d ok=%@",
                layerChecksPassed,
                layerChecksTotal,
                maxScrollDelta,
                diagnostics.willSwitchToNSLayoutManagerCount,
                diagnostics.unsupportedAttributeAddedCount,
                emptyRendering ? "true" : "false",
                screenshotsSaved,
                screenshotsExpected,
                allOK ? "true" : "false"
            )
        )
        fflush(stdout)
        return allOK
    }
}

@main
@MainActor
enum GalleyApplication {
    static func main() {
        let launchStart = ContinuousClock.now
        let configuration = LaunchConfiguration.parse(arguments: CommandLine.arguments)
        if let mistake = configuration.mistake {
            fputs("error: \(mistake)\n", stderr)
            exit(64)
        }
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
