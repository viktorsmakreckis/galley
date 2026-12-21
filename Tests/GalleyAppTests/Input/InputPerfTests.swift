import AppKit
import Foundation
import GalleyCore
import XCTest
@testable import GalleyApp

@MainActor
final class InputPerfTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeKeyEvent(
        characters: String,
        charactersIgnoringModifiers: String? = nil,
        modifiers: NSEvent.ModifierFlags,
        keyCode: UInt16 = 0,
        windowNumber: Int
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

    private static func fnv1a64(_ data: Data) -> UInt64 {
        var hash = EditorBenchRunner.fnvOffsetBasis
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* EditorBenchRunner.fnvPrime
        }
        return hash
    }

    func testKeyEventDispatchAndValidationPerformance() throws {
        try XCTSkipUnless(
            EditorBenchRunner.isBenchmarkModeEnabled,
            "Set GALLEY_BENCH=1 to run Release input dispatch and validation benchmarks"
        )

        _ = NSApplication.shared
        let tempDir = try makeTempDirectory(prefix: "galley-input-perf-dispatch")
        let repoDir = tempDir.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let docURL = repoDir.appendingPathComponent("bench.md")
        try Data("# Benchmark\n\nParagraph with **bold** text for validation.\n".utf8).write(to: docURL)

        let sessionStore = SessionStore(fileURL: tempDir.appendingPathComponent("session.json"))
        let controller = MainWindowController(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
            initialMode: .technicalIDE,
            autoWatchFiles: false,
            sessionStore: sessionStore
        )
        let builtMenu = MainMenuBuilder.build(registry: .default)
        let coordinator = GalleyInputCoordinator(builtMainMenu: builtMenu)
        coordinator.attach(to: controller, installEventMonitor: false)
        controller.window?.orderBack(nil)
        defer {
            coordinator.detach()
            controller.shutdownWorkspaces()
            controller.window?.orderOut(nil)
            controller.close()
        }

        _ = try controller.openWorkspace(at: repoDir, initialFileURL: docURL)
        let window = try XCTUnwrap(controller.window)
        let textView = controller.editorController.textView
        window.makeFirstResponder(textView)
        controller.editorController.setSelection(NSRange(location: 0, length: 10))
        window.layoutIfNeeded()

        let allCommands = CommandId.allCases
        let expectedEnabled: [CommandId: Bool] = Dictionary(
            uniqueKeysWithValues: allCommands.map { cmd in
                (cmd, coordinator.validateCommandViaResponderChain(cmd))
            }
        )

        var probeEvents: [(event: NSEvent, expectedCommand: CommandId?)] = []
        for descriptor in builtMenu.registry.allDescriptors {
            guard let chord = descriptor.effectiveChord else {
                continue
            }
            let rawChars: String
            let rawIgn: String
            if descriptor.id == .copyPathAndHeadingReference {
                rawChars = "Ç"
                rawIgn = "C"
            } else if descriptor.id == .previousWorkspace {
                rawChars = "{"
                rawIgn = "{"
            } else if descriptor.id == .nextWorkspace {
                rawChars = "}"
                rawIgn = "}"
            } else if descriptor.id == .toggleOutline {
                rawChars = "|"
                rawIgn = "|"
            } else {
                rawChars = chord.menuKeyEquivalent
                rawIgn = chord.menuKeyEquivalent
            }
            let event = try makeKeyEvent(
                characters: rawChars,
                charactersIgnoringModifiers: rawIgn,
                modifiers: chord.appKitModifierMask,
                windowNumber: window.windowNumber
            )
            probeEvents.append((event, descriptor.id))
        }
        probeEvents.append((try makeKeyEvent(characters: "#", charactersIgnoringModifiers: "3", modifiers: [.option], keyCode: 20, windowNumber: window.windowNumber), nil))
        probeEvents.append((try makeKeyEvent(characters: "\\", charactersIgnoringModifiers: "7", modifiers: [.option, .shift], keyCode: 26, windowNumber: window.windowNumber), nil))
        probeEvents.append((try makeKeyEvent(characters: "a", modifiers: [], keyCode: 0, windowNumber: window.windowNumber), nil))

        XCTAssertGreaterThanOrEqual(probeEvents.count, 25)

        let iterationsPerTrial = 40
        var perOpTotalMs: [Double] = []
        var perOpRouteMs: [Double] = []
        var perOpValidateMs: [Double] = []
        perOpTotalMs.reserveCapacity(5 * iterationsPerTrial * allCommands.count)
        perOpRouteMs.reserveCapacity(5 * iterationsPerTrial * allCommands.count)
        perOpValidateMs.reserveCapacity(5 * iterationsPerTrial * allCommands.count)

        var runNumber = 0

        let trialSummary = EditorBenchRunner.run(
            name: "GalleyInput.dispatch_and_validate.25_commands_x_40",
            warmup: 1,
            trials: 5
        ) {
            let isMeasured = runNumber >= 1
            runNumber += 1

            var checksum = EditorBenchRunner.fnvOffsetBasis
            var errors = 0
            var workItems = 0

            for _ in 0..<iterationsPerTrial {
                for index in 0..<allCommands.count {
                    let probe = probeEvents[index % probeEvents.count]
                    let commandId = allCommands[index]

                    let t0 = ContinuousClock.now
                    let decision = coordinator.router.route(event: probe.event)
                    let t1 = ContinuousClock.now
                    let enabled = coordinator.validateCommandViaResponderChain(commandId)
                    let t2 = ContinuousClock.now

                    switch (probe.expectedCommand, decision) {
                    case (.some(let expectedId), .dispatchMenuCommand(let descriptor, _)):
                        if descriptor.id != expectedId {
                            errors += 1
                        }
                    case (.none, .passThroughToTextInputContext):
                        break
                    default:
                        errors += 1
                    }

                    if enabled != expectedEnabled[commandId] {
                        errors += 1
                    }

                    if isMeasured {
                        let routeMs = EditorBenchRunner.milliseconds(from: t0.duration(to: t1))
                        let validateMs = EditorBenchRunner.milliseconds(from: t1.duration(to: t2))
                        perOpRouteMs.append(routeMs)
                        perOpValidateMs.append(validateMs)
                        perOpTotalMs.append(routeMs + validateMs)
                    }

                    workItems += 1
                    checksum = EditorBenchRunner.combineChecksum(
                        checksum,
                        with: UInt64(index) &+ (enabled ? 1 : 0)
                    )
                }
            }

            return EditorBenchTrialOutcome(workItems: workItems, checksum: checksum, errorCount: errors)
        }

        let perOpSummary = EditorBenchRunner.summarize(
            name: "GalleyInput.key_dispatch_plus_validate.per_event",
            warmupCount: iterationsPerTrial * allCommands.count,
            samplesMilliseconds: perOpTotalMs,
            errorCount: trialSummary.errorCount,
            workItemCount: perOpTotalMs.count,
            checksum: trialSummary.checksum
        )
        let routeSorted = perOpRouteMs.sorted()
        let validateSorted = perOpValidateMs.sorted()

        print(trialSummary.formattedSummary)
        print(perOpSummary.formattedSummary)
        print(
            String(
                format: "Key dispatch+validate phase breakdown (p50 / p99 ms) | route=%.4f/%.4f validate=%.4f/%.4f",
                EditorBenchRunner.percentile(routeSorted, 0.50),
                EditorBenchRunner.percentile(routeSorted, 0.99),
                EditorBenchRunner.percentile(validateSorted, 0.50),
                EditorBenchRunner.percentile(validateSorted, 0.99)
            )
        )

        XCTAssertEqual(trialSummary.errorCount, 0)
        XCTAssertEqual(perOpSummary.errorCount, 0)
        XCTAssertEqual(perOpSummary.workItemCount, 5 * iterationsPerTrial * allCommands.count)
        XCTAssertLessThanOrEqual(perOpSummary.p99Milliseconds, 0.25)
    }

    func testLiveCmdShiftCPasteboardWritePerformanceOnHostile50kSlice1000Lines() throws {
        try XCTSkipUnless(
            EditorBenchRunner.isBenchmarkModeEnabled,
            "Set GALLEY_BENCH=1 to run Release live Cmd+Shift+C pasteboard benchmarks"
        )

        let corpusURL = Self.repoRootURL
            .appendingPathComponent(".build")
            .appendingPathComponent("test-corpus")
            .appendingPathComponent("markdown")
            .appendingPathComponent("hostile_50k.md")
        guard FileManager.default.fileExists(atPath: corpusURL.path) else {
            XCTFail("Missing \(corpusURL.path); run python3 scripts/generate-corpus.py")
            return
        }

        _ = NSApplication.shared
        let savedPasteboard = GalleyPasteboardSnapshot.capture(from: .general)
        defer {
            savedPasteboard.restore(to: .general)
        }

        let tempDir = try makeTempDirectory(prefix: "galley-input-perf-pasteboard")
        let sessionStore = SessionStore(fileURL: tempDir.appendingPathComponent("session.json"))
        let controller = MainWindowController(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
            initialMode: .monospaceWriter,
            autoWatchFiles: false,
            sessionStore: sessionStore
        )
        let builtMenu = MainMenuBuilder.build(registry: .default)
        let coordinator = GalleyInputCoordinator(builtMainMenu: builtMenu)
        coordinator.attach(to: controller, installEventMonitor: false)
        controller.window?.orderBack(nil)
        defer {
            coordinator.detach()
            controller.shutdownWorkspaces()
            controller.window?.orderOut(nil)
            controller.close()
        }

        _ = try controller.openStandaloneFile(at: corpusURL, chromeMode: .monospaceWriter)
        let window = try XCTUnwrap(controller.window)
        let editor = controller.editorController
        let textView = editor.textView
        textView.pasteboard = .general
        window.makeFirstResponder(textView)

        let bridge = editor.documentState.engine.bridge
        XCTAssertGreaterThanOrEqual(bridge.lineCount, 50_000)
        let startLine = try XCTUnwrap(DocumentLineIndex(oneBased: 25_000))
        let endLine = try XCTUnwrap(DocumentLineIndex(oneBased: 25_999))
        let startUTF16 = try XCTUnwrap(bridge.lineUTF16Range(for: startLine))
        let endUTF16 = try XCTUnwrap(bridge.lineUTF16Range(for: endLine))
        let sliceNSRange = NSRange(
            location: startUTF16.lowerBound.rawValue,
            length: endUTF16.upperBound.rawValue - startUTF16.lowerBound.rawValue
        )
        let sliceUTF16Range = try XCTUnwrap(UTF16Range(nsRange: sliceNSRange))
        XCTAssertGreaterThan(sliceNSRange.length, 40_000)

        editor.setSelection(sliceNSRange)
        window.layoutIfNeeded()

        let cmdShiftCEvent = try makeKeyEvent(
            characters: "C",
            charactersIgnoringModifiers: "C",
            modifiers: [.command, .shift],
            keyCode: 8,
            windowNumber: window.windowNumber
        )

        var lastHTMLBytes = 0
        var lastRTFBytes = 0
        var lastPlainBytes = 0
        var referenceChecksum: UInt64?

        var measuredEndToEndMs: [Double] = []
        measuredEndToEndMs.reserveCapacity(5)
        var totalErrors = 0
        var combinedChecksum = EditorBenchRunner.fnvOffsetBasis

        for run in 0..<6 {
            let isMeasured = run >= 1
            NSPasteboard.general.clearContents()

            let t0 = ContinuousClock.now
            let dispatched = coordinator.dispatchKeyEvent(cmdShiftCEvent)
            let elapsedMs = EditorBenchRunner.milliseconds(from: t0.duration(to: ContinuousClock.now))

            let htmlData = NSPasteboard.general.data(forType: .html)
            let rtfData = NSPasteboard.general.data(forType: .rtf)
            let plainString = NSPasteboard.general.string(forType: .string)

            var trialError = 0
            if !dispatched {
                trialError += 1
            }
            if let htmlData, let rtfData, let plainString,
               !htmlData.isEmpty,
               !rtfData.isEmpty,
               !plainString.isEmpty,
               rtfData.starts(with: Data("{\\rtf1".utf8))
            {
                lastHTMLBytes = htmlData.count
                lastRTFBytes = rtfData.count
                lastPlainBytes = plainString.utf8.count
                var trialHash = Self.fnv1a64(htmlData)
                trialHash = EditorBenchRunner.combineChecksum(trialHash, with: Self.fnv1a64(rtfData))
                trialHash = EditorBenchRunner.combineChecksum(trialHash, with: Self.fnv1a64(Data(plainString.utf8)))

                if let expectedHash = referenceChecksum {
                    if trialHash != expectedHash {
                        trialError += 1
                    }
                } else {
                    referenceChecksum = trialHash
                }

                if isMeasured {
                    combinedChecksum = EditorBenchRunner.combineChecksum(combinedChecksum, with: trialHash)
                }
            } else {
                trialError += 1
            }

            if isMeasured {
                measuredEndToEndMs.append(elapsedMs)
                totalErrors += trialError
            }
        }

        let summary = EditorBenchRunner.summarize(
            name: "GalleyInput.live_CmdShiftC_pasteboard.hostile_50k_1000_lines",
            warmupCount: 1,
            samplesMilliseconds: measuredEndToEndMs,
            errorCount: totalErrors,
            workItemCount: 5 * 1_000,
            checksum: combinedChecksum
        )

        var formatSamplesMs: [Double] = []
        var pasteboardWriteSamplesMs: [Double] = []
        for run in 0..<6 {
            let t0 = ContinuousClock.now
            let payload = ClipboardFormatter.formatRenderedRichText(
                in: editor.documentState.engine,
                utf16Range: sliceUTF16Range
            )
            let t1 = ContinuousClock.now
            let wrote = payload.map { GalleyPasteboardWriter.writeRenderedRichText($0, to: .general) } ?? false
            let t2 = ContinuousClock.now

            XCTAssertTrue(wrote)
            if run >= 1 {
                formatSamplesMs.append(EditorBenchRunner.milliseconds(from: t0.duration(to: t1)))
                pasteboardWriteSamplesMs.append(EditorBenchRunner.milliseconds(from: t1.duration(to: t2)))
            }
        }
        let formatSorted = formatSamplesMs.sorted()
        let writeSorted = pasteboardWriteSamplesMs.sorted()

        print(summary.formattedSummary)
        print(
            String(
                format: "Cmd+Shift+C pasteboard payload | lines=1000 utf16=%d | html=%dB rtf=%dB plain=%dB",
                sliceNSRange.length,
                lastHTMLBytes,
                lastRTFBytes,
                lastPlainBytes
            )
        )
        print(
            String(
                format: "Cmd+Shift+C phase breakdown (p50 / p99 ms) | formatRenderedRichText=%.3f/%.3f NSPasteboardWrite=%.3f/%.3f",
                EditorBenchRunner.percentile(formatSorted, 0.50),
                EditorBenchRunner.percentile(formatSorted, 0.99),
                EditorBenchRunner.percentile(writeSorted, 0.50),
                EditorBenchRunner.percentile(writeSorted, 0.99)
            )
        )

        XCTAssertEqual(summary.errorCount, 0)
        XCTAssertGreaterThan(lastHTMLBytes, 40_000)
        XCTAssertGreaterThan(lastRTFBytes, 40_000)
        XCTAssertGreaterThan(lastPlainBytes, 30_000)
        XCTAssertLessThanOrEqual(summary.p99Milliseconds, 15.0)
    }
}
