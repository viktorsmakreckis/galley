import Foundation
import GalleyCore
import XCTest

final class ConfigSessionPerfTests: XCTestCase {
    private struct StartupFixture: Sendable {
        let rootURL: URL
        let keymapURL: URL
        let sessionURL: URL
        let expectedChords: [CommandId: KeyChord]
        let expectedUnknownKeys: Set<String>
        let expectedSession: SessionSnapshot
        let expectedActiveWorkspaceId: WorkspaceID

        var expectedAppliedOverrides: Int {
            expectedChords.count
        }

        var expectedProcessedEntries: Int {
            expectedChords.count + expectedUnknownKeys.count
        }

        var expectedWorkItemsPerTrial: Int {
            expectedProcessedEntries + expectedSession.workspaces.count
        }
    }

    private func makeStartupFixture() throws -> StartupFixture {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-perf-config-session-\(UUID().uuidString)", isDirectory: true)
        let configDirURL = rootURL
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("galley", isDirectory: true)
        let supportDirURL = rootURL
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Galley", isDirectory: true)

        try FileManager.default.createDirectory(at: configDirURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: supportDirURL, withIntermediateDirectories: true)

        addTeardownBlock {
            try? FileManager.default.removeItem(at: rootURL)
        }

        let keymapURL = configDirURL.appendingPathComponent("keymap.json", isDirectory: false)
        let sessionURL = supportDirURL.appendingPathComponent("session.json", isDirectory: false)

        let rawOverridePairs: [(CommandId, String)] = [
            (.openQuickSwitcher, "Cmd+Shift+T"),
            (.openCommandPalette, "Cmd+K"),
            (.followLink, "Cmd+Shift+Return"),
            (.findInDocument, "Cmd+Shift+F"),
            (.findAndReplaceInDocument, "Cmd+Ctrl+F"),
            (.findNextMatch, "Cmd+Opt+G"),
            (.findPreviousMatch, "Cmd+Ctrl+G"),
            (.newFile, "Cmd+Opt+N"),
            (.saveDocument, "Cmd+Shift+S"),
            (.saveDocumentAs, "Cmd+Opt+S"),
            (.copyMarkdown, "Cmd+Opt+C"),
            (.copyRenderedRichText, "Cmd+Ctrl+C"),
            (.copyPathAndHeadingReference, "Cmd+Shift+Ctrl+C"),
            (.pasteAsIs, "Cmd+Shift+Ctrl+V"),
            (.toggleBold, "Cmd+Opt+B"),
            (.toggleItalic, "Cmd+Opt+I"),
            (.toggleStrikethrough, "Cmd+Opt+X"),
            (.toggleInlineCode, "Cmd+Opt+E"),
            (.insertLink, "Cmd+Opt+K"),
            (.toggleTaskCheckbox, "Cmd+Opt+L"),
            (.toggleOutline, "Cmd+L"),
            (.toggleViewMode, "Cmd+Opt+M"),
            (.setAppearanceSystem, "Cmd+Ctrl+1"),
            (.setAppearanceLight, "Cmd+Ctrl+2"),
            (.setAppearanceDark, "Cmd+Ctrl+3"),
            (.selectWorkspace1, "Cmd+Opt+1"),
            (.selectWorkspace2, "Cmd+Opt+2"),
            (.selectWorkspace3, "Cmd+Opt+3"),
            (.selectWorkspace4, "Cmd+Opt+4"),
            (.selectWorkspace5, "Cmd+Opt+5"),
            (.selectWorkspace6, "Cmd+Opt+6"),
            (.selectWorkspace7, "Cmd+Opt+7"),
            (.selectWorkspace8, "Cmd+Opt+8"),
            (.selectWorkspace9, "Cmd+Opt+9"),
            (.previousWorkspace, "Cmd+Opt+["),
            (.nextWorkspace, "Cmd+Opt+]"),
            (.reloadFromDisk, "Cmd+R"),
            (.keepMyEdits, "Cmd+Shift+K"),
            (.viewConflictDiff, "Cmd+Shift+D"),
            (.openFolder, "Cmd+Opt+O"),
            (.openFile, "Cmd+Ctrl+O"),
            (.closeWorkspace, "Cmd+Shift+W")
        ]

        let unknownOverridePairs: [(String, String)] = [
            ("legacySplitEditor", "Cmd+Shift+\\"),
            ("togglePreviewPane", "Cmd+Shift+V"),
            ("exportMarkdownHTML", "Cmd+Shift+E"),
            ("openGitCommitDrawer", "Cmd+Shift+G"),
            ("focusTerminalPanel", "Cmd+Shift+J")
        ]

        var rawJSONMap: [String: String] = [:]
        var expectedChords: [CommandId: KeyChord] = [:]
        rawJSONMap.reserveCapacity(rawOverridePairs.count + unknownOverridePairs.count)
        expectedChords.reserveCapacity(rawOverridePairs.count)

        for (commandId, rawChord) in rawOverridePairs {
            let parsed = try KeyChord.parse(rawChord).get()
            rawJSONMap[commandId.rawValue] = rawChord
            expectedChords[commandId] = parsed
        }
        for (unknownKey, rawChord) in unknownOverridePairs {
            rawJSONMap[unknownKey] = rawChord
        }

        let keymapEncoder = JSONEncoder()
        keymapEncoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let keymapData = try keymapEncoder.encode(rawJSONMap)
        try keymapData.write(to: keymapURL, options: .atomic)

        var workspaces: [PersistedWorkspace] = []
        workspaces.reserveCapacity(20)
        for index in 1...20 {
            let formattedIndex = String(format: "%02d", index)
            let workspaceId = try XCTUnwrap(WorkspaceID(rawValue: "workspace-\(formattedIndex)"))
            let rootPath = "/Users/galley/Developer/org-alpha/repo-\(formattedIndex)"
            let activeFilePath = "\(rootPath)/docs/handbook/chapter-\(formattedIndex).md"
            let scrollOffset = Double(index) * 412.375 + 18.625
            let activeFile = try XCTUnwrap(
                PersistedActiveFile(path: activeFilePath, verticalScrollOffset: scrollOffset)
            )
            let workspace = try XCTUnwrap(
                PersistedWorkspace(id: workspaceId, rootPath: rootPath, activeFile: activeFile)
            )
            workspaces.append(workspace)
        }

        let activeWorkspaceId = workspaces[13].id
        let expectedSession = SessionSnapshot(
            workspaces: workspaces,
            activeWorkspaceId: activeWorkspaceId
        )

        let sessionStore = SessionStore(fileURL: sessionURL)
        try sessionStore.save(expectedSession)

        return StartupFixture(
            rootURL: rootURL,
            keymapURL: keymapURL,
            sessionURL: sessionURL,
            expectedChords: expectedChords,
            expectedUnknownKeys: Set(unknownOverridePairs.map(\.0)),
            expectedSession: expectedSession,
            expectedActiveWorkspaceId: activeWorkspaceId
        )
    }

    private func computeChecksumAndValidate(
        keymapResult: KeymapLoadResult,
        sessionResult: SessionLoadResult,
        fixture: StartupFixture
    ) -> BenchTrialOutcome {
        var errorCount = 0

        if keymapResult.source != .loadedFile(
            processedEntries: fixture.expectedProcessedEntries,
            appliedOverrides: fixture.expectedAppliedOverrides
        ) {
            errorCount += 1
        }
        if keymapResult.diagnostics.count != 5 {
            errorCount += 1
        }
        for diagnostic in keymapResult.diagnostics {
            if diagnostic.severity != .warning {
                errorCount += 1
            }
            if case .unknownCommand(let key) = diagnostic.reason {
                if !fixture.expectedUnknownKeys.contains(key) {
                    errorCount += 1
                }
            } else {
                errorCount += 1
            }
        }

        if sessionResult.source != .loadedFile {
            errorCount += 1
        }
        if !sessionResult.diagnostics.isEmpty {
            errorCount += 1
        }
        if sessionResult.snapshot.workspaces.count != 20 {
            errorCount += 1
        }
        if sessionResult.snapshot.activeWorkspaceId != fixture.expectedActiveWorkspaceId {
            errorCount += 1
        }

        var checksum = BenchRunner.fnvOffsetBasis
        for descriptor in keymapResult.registry.allDescriptors {
            guard let effectiveChord = descriptor.effectiveChord else {
                errorCount += 1
                continue
            }
            if fixture.expectedChords[descriptor.id] != effectiveChord {
                errorCount += 1
            }
            checksum = BenchRunner.combineChecksum(
                checksum,
                with: BenchRunner.fnv1a64(descriptor.id.rawValue.utf8)
            )
            checksum = BenchRunner.combineChecksum(
                checksum,
                with: BenchRunner.fnv1a64(effectiveChord.key.utf8)
            )
            checksum = BenchRunner.combineChecksum(
                checksum,
                with: UInt64(effectiveChord.modifiers.rawValue)
            )
        }

        for workspace in sessionResult.snapshot.workspaces {
            checksum = BenchRunner.combineChecksum(
                checksum,
                with: BenchRunner.fnv1a64(workspace.id.rawValue.utf8)
            )
            checksum = BenchRunner.combineChecksum(
                checksum,
                with: BenchRunner.fnv1a64(workspace.rootPath.utf8)
            )
            if let activeFile = workspace.activeFile {
                checksum = BenchRunner.combineChecksum(
                    checksum,
                    with: BenchRunner.fnv1a64(activeFile.path.utf8)
                )
                checksum = BenchRunner.combineChecksum(
                    checksum,
                    with: activeFile.verticalScrollOffset.bitPattern
                )
            } else {
                errorCount += 1
            }
        }

        return BenchTrialOutcome(
            workItems: fixture.expectedWorkItemsPerTrial,
            checksum: checksum,
            errorCount: errorCount > 0 ? 1 : 0
        )
    }

    private func runColdLoadTrial(fixture: StartupFixture) -> BenchTrialOutcome {
        let keymapResult = KeymapOverrideLoader(fileURL: fixture.keymapURL).load()
        let sessionResult = SessionStore(fileURL: fixture.sessionURL).load()
        return computeChecksumAndValidate(
            keymapResult: keymapResult,
            sessionResult: sessionResult,
            fixture: fixture
        )
    }

    private func printBreakdown(fixture: StartupFixture) throws {
        let keymapLoader = KeymapOverrideLoader(fileURL: fixture.keymapURL)
        let sessionStore = SessionStore(fileURL: fixture.sessionURL)
        let keymapData = try Data(contentsOf: fixture.keymapURL)
        let sessionData = try Data(contentsOf: fixture.sessionURL)

        let rawReadSummary = BenchRunner.run(
            name: "PR08.Breakdown.RawDiskReadBoth",
            warmup: 1,
            trials: 5
        ) {
            let kData = try Data(contentsOf: fixture.keymapURL)
            let sData = try Data(contentsOf: fixture.sessionURL)
            let ok = !kData.isEmpty && !sData.isEmpty
            let hash = BenchRunner.combineChecksum(
                BenchRunner.fnv1a64(kData),
                with: BenchRunner.fnv1a64(sData)
            )
            return BenchTrialOutcome(
                workItems: 2,
                checksum: hash,
                errorCount: ok ? 0 : 1
            )
        }

        let keymapParseSummary = BenchRunner.run(
            name: "PR08.Breakdown.KeymapDecodeAndMerge",
            warmup: 1,
            trials: 5
        ) {
            let result = keymapLoader.load(data: keymapData)
            var hash = BenchRunner.fnvOffsetBasis
            for descriptor in result.registry.allDescriptors {
                if let chord = descriptor.effectiveChord {
                    hash = BenchRunner.combineChecksum(hash, with: BenchRunner.fnv1a64(chord.key.utf8))
                    hash = BenchRunner.combineChecksum(hash, with: UInt64(chord.modifiers.rawValue))
                }
            }
            let ok = result.source == .loadedFile(
                processedEntries: fixture.expectedProcessedEntries,
                appliedOverrides: fixture.expectedAppliedOverrides
            ) && result.diagnostics.count == fixture.expectedUnknownKeys.count
            return BenchTrialOutcome(
                workItems: fixture.expectedProcessedEntries,
                checksum: hash,
                errorCount: ok ? 0 : 1
            )
        }

        let staleCleanSummary = BenchRunner.run(
            name: "PR08.Breakdown.SessionCleanStaleTemp",
            warmup: 1,
            trials: 5
        ) {
            let cleaned = sessionStore.cleanStaleTemporaryFiles()
            return BenchTrialOutcome(
                workItems: 1,
                checksum: BenchRunner.combineChecksum(BenchRunner.fnvOffsetBasis, with: UInt64(cleaned)),
                errorCount: cleaned == 0 ? 0 : 1
            )
        }

        let sessionParseSummary = BenchRunner.run(
            name: "PR08.Breakdown.SessionDecodeAndNormalize",
            warmup: 1,
            trials: 5
        ) {
            let result = sessionStore.load(data: sessionData)
            var hash = BenchRunner.fnvOffsetBasis
            for workspace in result.snapshot.workspaces {
                hash = BenchRunner.combineChecksum(hash, with: BenchRunner.fnv1a64(workspace.id.rawValue.utf8))
                if let activeFile = workspace.activeFile {
                    hash = BenchRunner.combineChecksum(hash, with: activeFile.verticalScrollOffset.bitPattern)
                }
            }
            let ok = result.source == .loadedFile
                && result.diagnostics.isEmpty
                && result.snapshot.workspaces.count == 20
                && result.snapshot.activeWorkspaceId == fixture.expectedActiveWorkspaceId
            return BenchTrialOutcome(workItems: 20, checksum: hash, errorCount: ok ? 0 : 1)
        }

        print(
            "PR08.FixtureSizes | keymapBytes=\(keymapData.count) sessionBytes=\(sessionData.count)"
        )
        print(rawReadSummary.formattedSummary)
        print(keymapParseSummary.formattedSummary)
        print(staleCleanSummary.formattedSummary)
        print(sessionParseSummary.formattedSummary)
    }

    func testStartupFixtureIntegrity() throws {
        let fixture = try makeStartupFixture()
        XCTAssertEqual(fixture.expectedChords.count, CommandId.allCases.count)
        XCTAssertEqual(Set(fixture.expectedChords.values).count, CommandId.allCases.count)
        XCTAssertEqual(fixture.expectedUnknownKeys.count, 5)
        XCTAssertEqual(fixture.expectedSession.workspaces.count, 20)
        XCTAssertEqual(fixture.expectedActiveWorkspaceId.rawValue, "workspace-14")

        let keymapResultA = KeymapOverrideLoader(fileURL: fixture.keymapURL).load()
        let keymapResultB = KeymapOverrideLoader(fileURL: fixture.keymapURL).load()
        XCTAssertEqual(keymapResultA, keymapResultB)
        XCTAssertEqual(
            keymapResultA.source,
            .loadedFile(
                processedEntries: fixture.expectedProcessedEntries,
                appliedOverrides: fixture.expectedAppliedOverrides
            )
        )
        XCTAssertEqual(keymapResultA.diagnostics.count, 5)
        XCTAssertTrue(keymapResultA.diagnostics.allSatisfy { $0.severity == .warning })

        let unknownDiagnosticKeys = Set(
            keymapResultA.diagnostics.compactMap { diagnostic -> String? in
                if case .unknownCommand(let key) = diagnostic.reason {
                    return key
                }
                return nil
            }
        )
        XCTAssertEqual(unknownDiagnosticKeys, fixture.expectedUnknownKeys)

        for commandId in CommandId.allCases {
            let expectedChord = try XCTUnwrap(fixture.expectedChords[commandId])
            let descriptor = keymapResultA.registry.descriptor(for: commandId)
            XCTAssertEqual(descriptor.effectiveChord, expectedChord)
            XCTAssertNotEqual(descriptor.defaultChord, expectedChord)
            XCTAssertEqual(keymapResultA.registry.descriptor(forChord: expectedChord)?.id, commandId)
            XCTAssertEqual(keymapResultA.registry.descriptor(forSelector: descriptor.selectorName)?.id, commandId)
        }

        let sessionResultA = SessionStore(fileURL: fixture.sessionURL).load()
        let sessionResultB = SessionStore(fileURL: fixture.sessionURL).load()
        XCTAssertEqual(sessionResultA, sessionResultB)
        XCTAssertEqual(sessionResultA.source, .loadedFile)
        XCTAssertTrue(sessionResultA.diagnostics.isEmpty)
        XCTAssertEqual(sessionResultA.snapshot, fixture.expectedSession)
        XCTAssertEqual(sessionResultA.snapshot.workspaces.count, 20)
        XCTAssertEqual(sessionResultA.snapshot.activeWorkspaceId, fixture.expectedActiveWorkspaceId)

        for (actual, expected) in zip(sessionResultA.snapshot.workspaces, fixture.expectedSession.workspaces) {
            XCTAssertEqual(
                actual.activeFile?.verticalScrollOffset.bitPattern,
                expected.activeFile?.verticalScrollOffset.bitPattern
            )
        }

        let outcomeA = computeChecksumAndValidate(
            keymapResult: keymapResultA,
            sessionResult: sessionResultA,
            fixture: fixture
        )
        let outcomeB = computeChecksumAndValidate(
            keymapResult: keymapResultB,
            sessionResult: sessionResultB,
            fixture: fixture
        )
        XCTAssertEqual(outcomeA.errorCount, 0)
        XCTAssertEqual(outcomeA.workItems, fixture.expectedWorkItemsPerTrial)
        XCTAssertNotEqual(outcomeA.checksum, BenchRunner.fnvOffsetBasis)
        XCTAssertEqual(outcomeA, outcomeB)
    }

    func testColdLoadAndParse30OverrideKeymapAnd20WorkspaceSessionPerf() throws {
        let fixture = try makeStartupFixture()

        guard BenchRunner.isBenchmarkModeEnabled else {
            let outcome = runColdLoadTrial(fixture: fixture)
            XCTAssertEqual(outcome.errorCount, 0)
            XCTAssertEqual(outcome.workItems, fixture.expectedWorkItemsPerTrial)
            XCTAssertNotEqual(outcome.checksum, BenchRunner.fnvOffsetBasis)
            return
        }

        let summary = BenchRunner.run(
            name: "PR08.ConfigAndSessionColdLoad",
            warmup: 1,
            trials: 5
        ) {
            runColdLoadTrial(fixture: fixture)
        }

        let formattedSamples = summary.samplesMilliseconds
            .map { String(format: "%.4f", $0) }
            .joined(separator: ", ")
        print(summary.formattedSummary)
        print("PR08.ConfigAndSessionColdLoad.samples_ms=[\(formattedSamples)]")

        try printBreakdown(fixture: fixture)

        XCTAssertEqual(summary.errorCount, 0)
        XCTAssertEqual(summary.workItemCount, fixture.expectedWorkItemsPerTrial * 5)
        XCTAssertLessThanOrEqual(summary.p99Milliseconds, 1.0)
        XCTAssertNotEqual(summary.checksum, BenchRunner.fnvOffsetBasis)
    }
}
