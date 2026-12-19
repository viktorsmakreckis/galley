import AppKit
import Darwin
import Foundation
import GalleyCore

public struct LaunchConfiguration: Sendable, Equatable {
    public let smokeExit: Bool
    public let printLaunchMilliseconds: Bool
    public let openFilePath: String?
    public let chromeMode: EditorChromeMode?
    public let caretOffset: Int?
    public let selectText: String?
    public let screenshotPath: String?
    public let liveProbe: Bool
    public let holdSeconds: Double?

    public init(
        smokeExit: Bool = false,
        printLaunchMilliseconds: Bool = false,
        openFilePath: String? = nil,
        chromeMode: EditorChromeMode? = nil,
        caretOffset: Int? = nil,
        selectText: String? = nil,
        screenshotPath: String? = nil,
        liveProbe: Bool = false,
        holdSeconds: Double? = nil
    ) {
        self.smokeExit = smokeExit
        self.printLaunchMilliseconds = printLaunchMilliseconds
        self.openFilePath = openFilePath
        self.chromeMode = chromeMode
        self.caretOffset = caretOffset
        self.selectText = selectText
        self.screenshotPath = screenshotPath
        self.liveProbe = liveProbe
        self.holdSeconds = holdSeconds
    }

    public static func parse(arguments: [String]) -> LaunchConfiguration {
        var smokeExit = false
        var printLaunchMilliseconds = false
        var openFilePath: String?
        var chromeMode: EditorChromeMode?
        var caretOffset: Int?
        var selectText: String?
        var screenshotPath: String?
        var liveProbe = false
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
            case "--open":
                if index + 1 < arguments.count {
                    index += 1
                    openFilePath = arguments[index]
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
            chromeMode: chromeMode,
            caretOffset: caretOffset,
            selectText: selectText,
            screenshotPath: screenshotPath,
            liveProbe: liveProbe,
            holdSeconds: holdSeconds
        )
    }
}

@MainActor
final class GalleyAppDelegate: NSObject, NSApplicationDelegate {
    private let configuration: LaunchConfiguration
    private let launchStart: ContinuousClock.Instant
    private var mainWindow: NSWindow?
    private var editorController: GalleyEditorController?

    init(configuration: LaunchConfiguration, launchStart: ContinuousClock.Instant) {
        self.configuration = configuration
        self.launchStart = launchStart
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let resolvedMode = configuration.chromeMode ?? EditorChromeMode.defaultMode(isDirectory: false)
        let theme = GalleyEditorTheme.theme(for: resolvedMode)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = theme.canvasColor
        window.title = "Galley"
        window.center()

        if let filePath = configuration.openFilePath {
            let controller = GalleyEditorController(
                frame: window.contentLayoutRect,
                chromeMode: resolvedMode
            )
            window.contentView = controller.scrollView
            editorController = controller

            let fileURL = URL(fileURLWithPath: filePath)
            do {
                try controller.loadFile(at: fileURL)
                window.title = fileURL.lastPathComponent
            } catch {
                fputs("error: failed to load \(filePath): \(error)\n", stderr)
                fflush(stderr)
                exit(1)
            }
        } else {
            window.contentView = NSView(frame: window.contentLayoutRect)
        }

        window.makeKeyAndOrderFront(nil)
        if let controller = editorController {
            window.makeFirstResponder(controller.textView)
        }
        window.layoutIfNeeded()
        editorController?.layoutVisibleViewport()
        window.displayIfNeeded()
        mainWindow = window

        let elapsed = launchStart.duration(to: ContinuousClock.now)
        let launchMilliseconds =
            Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1e15

        if configuration.printLaunchMilliseconds {
            print(String(format: "launch_ms=%.3f", launchMilliseconds))
            fflush(stdout)
        }

        var probeFailed = false
        if let controller = editorController {
            if configuration.liveProbe {
                probeFailed = !runLiveProbe(on: controller, window: window)
            }

            applyRequestedSelection(on: controller)
            window.layoutIfNeeded()
            controller.layoutVisibleViewport()
            window.displayIfNeeded()

            if let screenshotPath = configuration.screenshotPath {
                if !saveScreenshot(of: controller.scrollView, window: window, to: screenshotPath) {
                    fputs("error: failed to save screenshot to \(screenshotPath)\n", stderr)
                    fflush(stderr)
                    exit(1)
                }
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
        } else if configuration.openFilePath != nil {
            print("ready pid=\(getpid())")
            fflush(stdout)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private func applyRequestedSelection(on controller: GalleyEditorController) {
        let backing = controller.textView.galleyTextStorage.string as NSString
        if let caretOffset = configuration.caretOffset {
            let clamped = min(max(0, caretOffset), backing.length)
            controller.setSelection(NSRange(location: clamped, length: 0))
            controller.textView.scrollRangeToVisible(NSRange(location: clamped, length: 0))
            return
        }

        if let query = configuration.selectText, !query.isEmpty {
            let match = backing.range(of: query)
            if match.location != NSNotFound {
                let midpoint = match.location + match.length / 2
                let caret = NSRange(location: midpoint, length: 0)
                controller.setSelection(caret)
                controller.textView.scrollRangeToVisible(match)
            }
        }
    }

    private func runLiveProbe(on controller: GalleyEditorController, window: NSWindow) -> Bool {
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
