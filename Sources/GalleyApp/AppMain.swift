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
        holdSeconds: Double? = nil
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
            holdSeconds: holdSeconds
        )
    }
}

@MainActor
final class GalleyAppDelegate: NSObject, NSApplicationDelegate {
    private let configuration: LaunchConfiguration
    private let launchStart: ContinuousClock.Instant
    private var windowController: MainWindowController?
    private var pendingOpenURL: URL?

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
            autoWatchFiles: !configuration.smokeExit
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

        if !configuration.smokeExit || startupPath != nil || configuration.initialFilePath != nil {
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
