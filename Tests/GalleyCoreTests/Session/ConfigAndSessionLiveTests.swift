import Darwin
import Foundation
import GalleyCore
import XCTest

final class ConfigAndSessionLiveTests: XCTestCase {
    private struct Sandbox: Sendable {
        let rootURL: URL
        let configDirURL: URL
        let keymapURL: URL
        let supportDirURL: URL
        let sessionURL: URL
    }

    private func makeSandbox() throws -> Sandbox {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-live-config-session-\(UUID().uuidString)", isDirectory: true)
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

        return Sandbox(
            rootURL: rootURL,
            configDirURL: configDirURL,
            keymapURL: configDirURL.appendingPathComponent("keymap.json", isDirectory: false),
            supportDirURL: supportDirURL,
            sessionURL: supportDirURL.appendingPathComponent("session.json", isDirectory: false)
        )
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

    private func assertInjectiveRegistry(
        _ registry: CommandRegistry,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(registry.allDescriptors.map(\.id), CommandId.allCases, file: file, line: line)

        var seenSelectors: Set<String> = []
        var seenChords: [KeyChord: CommandId] = [:]

        for descriptor in registry.allDescriptors {
            XCTAssertTrue(
                seenSelectors.insert(descriptor.selectorName).inserted,
                "Duplicate selector \(descriptor.selectorName)",
                file: file,
                line: line
            )
            XCTAssertEqual(registry.descriptor(for: descriptor.id), descriptor, file: file, line: line)
            XCTAssertEqual(
                registry.descriptor(forSelector: descriptor.selectorName),
                descriptor,
                file: file,
                line: line
            )
            XCTAssertEqual(
                registry.effectiveChord(for: descriptor.id),
                descriptor.effectiveChord,
                file: file,
                line: line
            )

            if let effectiveChord = descriptor.effectiveChord {
                XCTAssertTrue(
                    effectiveChord.modifiers.contains(.command),
                    "Effective chord \(effectiveChord) must include Cmd",
                    file: file,
                    line: line
                )
                XCTAssertNil(
                    seenChords[effectiveChord],
                    "Duplicate chord \(effectiveChord) for \(descriptor.id)",
                    file: file,
                    line: line
                )
                seenChords[effectiveChord] = descriptor.id
                XCTAssertEqual(
                    registry.descriptor(forChord: effectiveChord),
                    descriptor,
                    file: file,
                    line: line
                )
            }
        }
    }

    private func directoryEntries(at directoryURL: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: directoryURL.path))
    }

    private func inodeNumber(at url: URL) throws -> UInt64 {
        var fileStat = stat()
        guard Darwin.lstat(url.path, &fileStat) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return fileStat.st_ino
    }

    private func collectJSONObjectKeys(_ object: Any) -> Set<String> {
        if let dictionary = object as? [String: Any] {
            var keys = Set(dictionary.keys)
            for value in dictionary.values {
                keys.formUnion(collectJSONObjectKeys(value))
            }
            return keys
        }
        if let array = object as? [Any] {
            var keys: Set<String> = []
            for element in array {
                keys.formUnion(collectJSONObjectKeys(element))
            }
            return keys
        }
        return []
    }

    func testValidKeymapOverridesOnRealDisk() throws {
        let sandbox = try makeSandbox()

        let keymapJSON = """
        {
          "openQuickSwitcher": "Cmd+Shift+P",
          "openCommandPalette": "Cmd+T",
          "saveDocument": "Cmd+Opt+S",
          "toggleOutline": "Cmd+U",
          "toggleViewMode": "Cmd+Opt+M",
          "copyMarkdown": "Cmd+Opt+C",
          "reloadFromDisk": "Cmd+R",
          "closeWorkspace": null
        }
        """
        try Data(keymapJSON.utf8).write(to: sandbox.keymapURL, options: .atomic)

        let loader = KeymapOverrideLoader(fileURL: sandbox.keymapURL)
        let result = loader.load()

        XCTAssertEqual(result.source, .loadedFile(processedEntries: 8, appliedOverrides: 8))
        XCTAssertTrue(result.diagnostics.isEmpty)

        let registry = result.registry
        assertInjectiveRegistry(registry)

        XCTAssertEqual(registry.effectiveChord(for: .openQuickSwitcher), chord("Cmd+Shift+P"))
        XCTAssertEqual(registry.descriptor(for: .openQuickSwitcher).defaultChord, chord("Cmd+T"))
        XCTAssertEqual(registry.effectiveChord(for: .openCommandPalette), chord("Cmd+T"))
        XCTAssertEqual(registry.descriptor(for: .openCommandPalette).defaultChord, chord("Cmd+Shift+P"))
        XCTAssertEqual(registry.effectiveChord(for: .saveDocument), chord("Cmd+Opt+S"))
        XCTAssertEqual(registry.effectiveChord(for: .toggleOutline), chord("Cmd+U"))
        XCTAssertEqual(registry.effectiveChord(for: .toggleViewMode), chord("Cmd+Opt+M"))
        XCTAssertEqual(registry.effectiveChord(for: .copyMarkdown), chord("Cmd+Opt+C"))
        XCTAssertEqual(registry.effectiveChord(for: .reloadFromDisk), chord("Cmd+R"))
        XCTAssertNil(registry.descriptor(for: .reloadFromDisk).defaultChord)
        XCTAssertNil(registry.effectiveChord(for: .closeWorkspace))
        XCTAssertEqual(registry.descriptor(for: .closeWorkspace).defaultChord, chord("Cmd+W"))

        XCTAssertEqual(registry.effectiveChord(for: .copyRenderedRichText), chord("Cmd+Shift+C"))
        XCTAssertEqual(registry.effectiveChord(for: .copyPathAndHeadingReference), chord("Cmd+Shift+Opt+C"))
        XCTAssertEqual(registry.effectiveChord(for: .openFolder), chord("Cmd+Shift+O"))
        XCTAssertEqual(registry.effectiveChord(for: .openFile), chord("Cmd+O"))
        XCTAssertEqual(registry.effectiveChord(for: .previousWorkspace), chord("Cmd+Shift+["))
        XCTAssertEqual(registry.effectiveChord(for: .nextWorkspace), chord("Cmd+Shift+]"))
        XCTAssertNil(registry.effectiveChord(for: .keepMyEdits))
        XCTAssertNil(registry.effectiveChord(for: .viewConflictDiff))

        XCTAssertEqual(registry.descriptor(forSelector: "openQuickSwitcher:")?.effectiveChord, chord("Cmd+Shift+P"))
        XCTAssertEqual(registry.descriptor(forSelector: "openCommandPalette:")?.effectiveChord, chord("Cmd+T"))
        XCTAssertEqual(registry.descriptor(forSelector: "reloadFromDisk:")?.effectiveChord, chord("Cmd+R"))
        XCTAssertNil(registry.descriptor(forSelector: "closeWorkspace:")?.effectiveChord)

        XCTAssertEqual(registry.descriptor(forChord: chord("Cmd+Shift+P"))?.id, .openQuickSwitcher)
        XCTAssertEqual(registry.descriptor(forChord: chord("Cmd+T"))?.id, .openCommandPalette)
        XCTAssertEqual(registry.descriptor(forChord: chord("Cmd+Opt+S"))?.id, .saveDocument)
        XCTAssertEqual(registry.descriptor(forChord: chord("Cmd+U"))?.id, .toggleOutline)
        XCTAssertEqual(registry.descriptor(forChord: chord("Cmd+Opt+M"))?.id, .toggleViewMode)
        XCTAssertEqual(registry.descriptor(forChord: chord("Cmd+Opt+C"))?.id, .copyMarkdown)
        XCTAssertEqual(registry.descriptor(forChord: chord("Cmd+R"))?.id, .reloadFromDisk)
        XCTAssertNil(registry.descriptor(forChord: chord("Cmd+S")))
        XCTAssertNil(registry.descriptor(forChord: chord("Cmd+W")))
        XCTAssertNil(registry.descriptor(forChord: chord("Cmd+C")))

        XCTAssertEqual(
            Set(registry.enabledCommands(in: .palette).map(\.id)),
            [.openFolder, .openFile]
        )
        XCTAssertEqual(
            Set(registry.enabledCommands(in: .emptyWorkspace).map(\.id)),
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
        XCTAssertEqual(
            Set(registry.enabledCommands(in: .outline).map(\.id)),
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
        XCTAssertEqual(
            Set(registry.enabledCommands(in: .editor).map(\.id)),
            Set(CommandId.allCases)
        )

        let editorNoConflict = CommandRuntimeState(
            focusContext: .editor,
            hasActiveDocument: true,
            hasConflict: false,
            hasMarkedText: false,
            openWorkspaceCount: 2
        )
        XCTAssertFalse(registry.isEnabled(.reloadFromDisk, in: editorNoConflict))
        XCTAssertTrue(registry.isEnabled(.copyMarkdown, in: editorNoConflict))
        XCTAssertTrue(registry.isEnabled(.openQuickSwitcher, in: editorNoConflict))

        let editorMarkedIMEWithConflict = CommandRuntimeState(
            focusContext: .editor,
            hasActiveDocument: true,
            hasConflict: true,
            hasMarkedText: true,
            openWorkspaceCount: 2
        )
        XCTAssertTrue(registry.isEnabled(.reloadFromDisk, in: editorMarkedIMEWithConflict))
        XCTAssertFalse(registry.isEnabled(.copyMarkdown, in: editorMarkedIMEWithConflict))
    }

    func testBrokenJSONAndNonCommandRejectionFallbackOnRealDisk() throws {
        let sandbox = try makeSandbox()
        let keymapLoader = KeymapOverrideLoader(fileURL: sandbox.keymapURL)

        let truncatedKeymap = #"{"openQuickSwitcher": "Cmd+K", "saveDocument":"#
        try Data(truncatedKeymap.utf8).write(to: sandbox.keymapURL, options: .atomic)

        let truncatedResult = keymapLoader.load()
        XCTAssertEqual(truncatedResult.source, .fallbackToDefaults)
        XCTAssertEqual(truncatedResult.registry, .default)
        assertInjectiveRegistry(truncatedResult.registry)
        XCTAssertEqual(truncatedResult.diagnostics.count, 1)
        XCTAssertEqual(truncatedResult.diagnostics.first?.severity, .error)
        if case .malformedJSON(let message) = truncatedResult.diagnostics.first?.reason {
            XCTAssertFalse(message.isEmpty)
        } else {
            XCTFail("Expected .malformedJSON diagnostic, got \(truncatedResult.diagnostics)")
        }

        let mixedKeymapJSON = """
        {
          "openQuickSwitcher": "Cmd+U",
          "reloadFromDisk": "Cmd+R",
          "closeWorkspace": null,
          "selectWorkspace1": "Opt+3",
          "selectWorkspace2": "Opt+5",
          "selectWorkspace3": "Opt+7",
          "selectWorkspace4": "Opt+Shift+7",
          "selectWorkspace5": "Opt+e",
          "selectWorkspace6": "Opt+u",
          "selectWorkspace7": "Opt+i",
          "selectWorkspace8": "Opt+n",
          "selectWorkspace9": "Opt+`",
          "unknownLegacyCommand": "Cmd+J",
          "unknownSplitCommand": "Cmd+Shift+D",
          "saveDocument": 123,
          "toggleOutline": true,
          "toggleViewMode": ["Cmd+M"],
          "openFile": {"chord": "Cmd+O"}
        }
        """
        try Data(mixedKeymapJSON.utf8).write(to: sandbox.keymapURL, options: .atomic)

        let mixedResult = keymapLoader.load()
        XCTAssertEqual(mixedResult.source, .loadedFile(processedEntries: 18, appliedOverrides: 3))
        assertInjectiveRegistry(mixedResult.registry)

        XCTAssertEqual(mixedResult.registry.effectiveChord(for: .openQuickSwitcher), chord("Cmd+U"))
        XCTAssertEqual(mixedResult.registry.effectiveChord(for: .reloadFromDisk), chord("Cmd+R"))
        XCTAssertNil(mixedResult.registry.effectiveChord(for: .closeWorkspace))

        for index in 1...9 {
            let command = try XCTUnwrap(CommandId.selectWorkspace(index: index))
            XCTAssertEqual(mixedResult.registry.effectiveChord(for: command), chord("Cmd+\(index)"))
        }
        XCTAssertEqual(mixedResult.registry.effectiveChord(for: .saveDocument), chord("Cmd+S"))
        XCTAssertEqual(mixedResult.registry.effectiveChord(for: .toggleOutline), chord("Cmd+Shift+\\"))
        XCTAssertEqual(mixedResult.registry.effectiveChord(for: .toggleViewMode), chord("Cmd+Shift+M"))
        XCTAssertEqual(mixedResult.registry.effectiveChord(for: .openFile), chord("Cmd+O"))

        XCTAssertEqual(mixedResult.diagnostics.count, 15)
        XCTAssertTrue(mixedResult.diagnostics.allSatisfy { $0.severity == .warning })

        let reasons = mixedResult.diagnostics.map(\.reason)
        let expectedRejectedChords: [(CommandId, String)] = [
            (.selectWorkspace1, "Opt+3"),
            (.selectWorkspace2, "Opt+5"),
            (.selectWorkspace3, "Opt+7"),
            (.selectWorkspace4, "Opt+Shift+7"),
            (.selectWorkspace5, "Opt+e"),
            (.selectWorkspace6, "Opt+u"),
            (.selectWorkspace7, "Opt+i"),
            (.selectWorkspace8, "Opt+n"),
            (.selectWorkspace9, "Opt+`")
        ]
        for (command, rawChord) in expectedRejectedChords {
            XCTAssertTrue(
                reasons.contains(.nonCommandChordRejected(command: command, rawChord: rawChord)),
                "Missing non-Cmd rejection diagnostic for \(command) '\(rawChord)'"
            )
        }
        XCTAssertTrue(reasons.contains(.unknownCommand(key: "unknownLegacyCommand")))
        XCTAssertTrue(reasons.contains(.unknownCommand(key: "unknownSplitCommand")))
        XCTAssertTrue(reasons.contains(.invalidBindingValue(command: .saveDocument)))
        XCTAssertTrue(reasons.contains(.invalidBindingValue(command: .toggleOutline)))
        XCTAssertTrue(reasons.contains(.invalidBindingValue(command: .toggleViewMode)))
        XCTAssertTrue(reasons.contains(.invalidBindingValue(command: .openFile)))

        let sessionStore = SessionStore(fileURL: sandbox.sessionURL)
        let corruptSession = #"{"workspaces":[{"id":"ws-1","rootPath":"/repo/broken","activeFile":{"path":"#
        try Data(corruptSession.utf8).write(to: sandbox.sessionURL, options: .atomic)

        let corruptSessionResult = sessionStore.load()
        XCTAssertEqual(corruptSessionResult.source, .fallbackToEmpty)
        XCTAssertEqual(corruptSessionResult.snapshot, .empty)
        XCTAssertEqual(corruptSessionResult.diagnostics.count, 1)
        if case .malformedJSON(let message) = corruptSessionResult.diagnostics.first?.reason {
            XCTAssertFalse(message.isEmpty)
        } else {
            XCTFail("Expected .malformedJSON session diagnostic, got \(corruptSessionResult.diagnostics)")
        }

        let repairedId = try XCTUnwrap(WorkspaceID(rawValue: "ws-repaired"))
        let repairedFile = try XCTUnwrap(
            PersistedActiveFile(path: "/Users/galley/repo/README.md", verticalScrollOffset: 642.375)
        )
        let repairedSnapshot = SessionSnapshot(
            workspaces: [
                try XCTUnwrap(
                    PersistedWorkspace(
                        id: repairedId,
                        rootPath: "/Users/galley/repo",
                        activeFile: repairedFile
                    )
                )
            ],
            activeWorkspaceId: repairedId
        )

        try sessionStore.save(repairedSnapshot)

        let reloaded = sessionStore.load()
        XCTAssertEqual(reloaded.source, .loadedFile)
        XCTAssertTrue(reloaded.diagnostics.isEmpty)
        XCTAssertEqual(reloaded.snapshot, repairedSnapshot)
        XCTAssertEqual(
            reloaded.snapshot.workspaces.first?.activeFile?.verticalScrollOffset.bitPattern,
            repairedFile.verticalScrollOffset.bitPattern
        )
        XCTAssertEqual(try directoryEntries(at: sandbox.supportDirURL), ["session.json", "session.json.damaged"])
    }

    func testStaleTempFileRecoveryOnRealDisk() throws {
        let sandbox = try makeSandbox()
        let store = SessionStore(fileURL: sandbox.sessionURL)

        let unrelatedHiddenA = sandbox.supportDirURL.appendingPathComponent(".DS_Store", isDirectory: false)
        let unrelatedHiddenB = sandbox.supportDirURL.appendingPathComponent(".other.json.tmp.keep", isDirectory: false)
        let unrelatedHiddenC = sandbox.supportDirURL.appendingPathComponent(".session.json.bak", isDirectory: false)
        let unrelatedRegular = sandbox.supportDirURL.appendingPathComponent("notes.txt", isDirectory: false)

        try Data("ds-store-bytes".utf8).write(to: unrelatedHiddenA)
        try Data("keep-temp-other".utf8).write(to: unrelatedHiddenB)
        try Data("backup-bytes".utf8).write(to: unrelatedHiddenC)
        try Data("user-notes".utf8).write(to: unrelatedRegular)

        let staleWithoutSession = [
            sandbox.supportDirURL.appendingPathComponent(".session.json.tmp.\(UUID().uuidString)", isDirectory: false),
            sandbox.supportDirURL.appendingPathComponent(".session.json.tmp.\(UUID().uuidString)", isDirectory: false),
            sandbox.supportDirURL.appendingPathComponent(".session.json.tmp.\(UUID().uuidString)", isDirectory: false)
        ]
        try Data(#"{"workspaces":[{"id":"ws-temp","rootPath":"/never/promote"}],"activeWorkspaceId":"ws-temp"}"#.utf8)
            .write(to: staleWithoutSession[0])
        try Data(#"{"workspaces":[{"id":"ws-partial""#.utf8).write(to: staleWithoutSession[1])
        try Data().write(to: staleWithoutSession[2])

        let noSessionResult = store.load()
        XCTAssertEqual(noSessionResult.source, .missingFile)
        XCTAssertEqual(noSessionResult.snapshot, .empty)
        XCTAssertEqual(
            noSessionResult.diagnostics,
            [SessionDiagnostic(reason: .cleanedStaleTempFiles(count: 3))]
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.sessionURL.path))
        for staleURL in staleWithoutSession {
            XCTAssertFalse(FileManager.default.fileExists(atPath: staleURL.path))
        }
        XCTAssertEqual(
            try directoryEntries(at: sandbox.supportDirURL),
            [".DS_Store", ".other.json.tmp.keep", ".session.json.bak", "notes.txt"]
        )
        XCTAssertEqual(try Data(contentsOf: unrelatedHiddenA), Data("ds-store-bytes".utf8))
        XCTAssertEqual(try Data(contentsOf: unrelatedHiddenB), Data("keep-temp-other".utf8))
        XCTAssertEqual(try Data(contentsOf: unrelatedHiddenC), Data("backup-bytes".utf8))
        XCTAssertEqual(try Data(contentsOf: unrelatedRegular), Data("user-notes".utf8))

        let cleanMissingReload = store.load()
        XCTAssertEqual(cleanMissingReload.source, .missingFile)
        XCTAssertEqual(cleanMissingReload.snapshot, .empty)
        XCTAssertTrue(cleanMissingReload.diagnostics.isEmpty)

        let validId = try XCTUnwrap(WorkspaceID(rawValue: "ws-committed"))
        let validFile = try XCTUnwrap(
            PersistedActiveFile(path: "/Users/galley/project/docs/SPEC.md", verticalScrollOffset: 2418.5)
        )
        let validSnapshot = SessionSnapshot(
            workspaces: [
                try XCTUnwrap(
                    PersistedWorkspace(
                        id: validId,
                        rootPath: "/Users/galley/project",
                        activeFile: validFile
                    )
                )
            ],
            activeWorkspaceId: validId
        )
        try store.save(validSnapshot)

        let staleWithSession = [
            sandbox.supportDirURL.appendingPathComponent(".session.json.tmp.\(UUID().uuidString)", isDirectory: false),
            sandbox.supportDirURL.appendingPathComponent(".session.json.tmp.\(UUID().uuidString)", isDirectory: false),
            sandbox.supportDirURL.appendingPathComponent(".session.json.tmp.\(UUID().uuidString)", isDirectory: false),
            sandbox.supportDirURL.appendingPathComponent(".session.json.tmp.\(UUID().uuidString)", isDirectory: false)
        ]
        for (offset, url) in staleWithSession.enumerated() {
            try Data("partial-crash-\(offset)".utf8).write(to: url)
        }

        let recoveredResult = store.load()
        XCTAssertEqual(recoveredResult.source, .loadedFile)
        XCTAssertEqual(recoveredResult.snapshot, validSnapshot)
        XCTAssertEqual(
            recoveredResult.diagnostics,
            [SessionDiagnostic(reason: .cleanedStaleTempFiles(count: 4))]
        )
        XCTAssertEqual(
            try directoryEntries(at: sandbox.supportDirURL),
            ["session.json", ".DS_Store", ".other.json.tmp.keep", ".session.json.bak", "notes.txt"]
        )

        let cleanSubsequentLoad = store.load()
        XCTAssertEqual(cleanSubsequentLoad.source, .loadedFile)
        XCTAssertEqual(cleanSubsequentLoad.snapshot, validSnapshot)
        XCTAssertTrue(cleanSubsequentLoad.diagnostics.isEmpty)
    }

    func testRepeatedSaveAndReloadCyclesOnRealDisk() throws {
        let sandbox = try makeSandbox()
        let store = SessionStore(fileURL: sandbox.sessionURL)
        let allowedAllKeys: Set<String> = [
            "workspaces",
            "activeWorkspaceId",
            "id",
            "rootPath",
            "activeFile",
            "path",
            "verticalScrollOffset"
        ]

        var previousInode: UInt64?

        for cycle in 0..<50 {
            let workspaceCount = (cycle % 12) + 1
            var workspaces: [PersistedWorkspace] = []
            workspaces.reserveCapacity(workspaceCount)

            for index in 0..<workspaceCount {
                let id = try XCTUnwrap(WorkspaceID(rawValue: "ws-c\(cycle)-i\(index)"))
                let variant = (cycle + index) % 5

                let workspace: PersistedWorkspace
                switch variant {
                case 0:
                    let standalonePath = "/Users/galley/standalone/cycle-\(cycle)/draft-\(index).md"
                    let scroll = Double(cycle) * 17.125 + Double(index) * 0.625
                    let activeFile = try XCTUnwrap(
                        PersistedActiveFile(path: standalonePath, verticalScrollOffset: scroll)
                    )
                    workspace = try XCTUnwrap(
                        PersistedWorkspace(id: id, rootPath: standalonePath, activeFile: activeFile)
                    )
                case 1:
                    let root = "/Users/galley/ワークスペース/café-\(cycle)-\(index)"
                    let filePath = "\(root)/設計書_🚀_\(index).md"
                    let scroll = 0.0
                    let activeFile = try XCTUnwrap(
                        PersistedActiveFile(path: filePath, verticalScrollOffset: scroll)
                    )
                    workspace = try XCTUnwrap(
                        PersistedWorkspace(id: id, rootPath: root, activeFile: activeFile)
                    )
                case 2:
                    let root = "/Users/galley/repos/empty-workspace-\(cycle)-\(index)"
                    workspace = try XCTUnwrap(
                        PersistedWorkspace(id: id, rootPath: root, activeFile: nil)
                    )
                case 3:
                    let root = "/Users/galley/repos/deep-doc-\(cycle)-\(index)"
                    let filePath = "\(root)/docs/hostile_50k.md"
                    let scroll = 482_910.0 + Double(cycle) * 13.375 + Double(index) * 0.0625
                    let activeFile = try XCTUnwrap(
                        PersistedActiveFile(path: filePath, verticalScrollOffset: scroll)
                    )
                    workspace = try XCTUnwrap(
                        PersistedWorkspace(id: id, rootPath: root, activeFile: activeFile)
                    )
                default:
                    let root = "/Users/galley/repos/fractional-\(cycle)-\(index)"
                    let filePath = "\(root)/notes/chapter-\(index).md"
                    let scroll = Double(cycle * 100 + index + 1) / 3.0
                    let activeFile = try XCTUnwrap(
                        PersistedActiveFile(path: filePath, verticalScrollOffset: scroll)
                    )
                    workspace = try XCTUnwrap(
                        PersistedWorkspace(id: id, rootPath: root, activeFile: activeFile)
                    )
                }

                workspaces.append(workspace)
            }

            let activeId = workspaces[cycle % workspaceCount].id
            let expected = SessionSnapshot(workspaces: workspaces, activeWorkspaceId: activeId)

            try store.save(expected)

            let currentInode = try inodeNumber(at: sandbox.sessionURL)
            if let priorInode = previousInode {
                XCTAssertNotEqual(
                    currentInode,
                    priorInode,
                    "Expected atomic inode replacement at cycle \(cycle)"
                )
            }
            previousInode = currentInode

            let entries = try directoryEntries(at: sandbox.supportDirURL)
            XCTAssertEqual(entries, ["session.json"], "Unexpected entries at cycle \(cycle): \(entries)")
            XCTAssertTrue(entries.filter { $0.contains(".tmp.") }.isEmpty)

            let loaded = store.load()
            XCTAssertEqual(loaded.source, .loadedFile, "cycle \(cycle)")
            XCTAssertTrue(loaded.diagnostics.isEmpty, "cycle \(cycle): \(loaded.diagnostics)")
            XCTAssertEqual(loaded.snapshot, expected, "cycle \(cycle)")
            XCTAssertEqual(loaded.snapshot.activeWorkspaceId, activeId, "cycle \(cycle)")

            for (actualWS, expectedWS) in zip(loaded.snapshot.workspaces, expected.workspaces) {
                XCTAssertEqual(actualWS.id, expectedWS.id, "cycle \(cycle)")
                XCTAssertEqual(actualWS.rootPath, expectedWS.rootPath, "cycle \(cycle)")
                XCTAssertEqual(actualWS.activeFile?.path, expectedWS.activeFile?.path, "cycle \(cycle)")
                XCTAssertEqual(
                    actualWS.activeFile?.verticalScrollOffset.bitPattern,
                    expectedWS.activeFile?.verticalScrollOffset.bitPattern,
                    "Bit-pattern scroll mismatch at cycle \(cycle) for \(expectedWS.id)"
                )
            }

            let rawDiskData = try Data(contentsOf: sandbox.sessionURL)
            let jsonObject = try JSONSerialization.jsonObject(with: rawDiskData)
            let topObject = try XCTUnwrap(jsonObject as? [String: Any], "cycle \(cycle)")
            XCTAssertEqual(Set(topObject.keys), ["workspaces", "activeWorkspaceId"], "cycle \(cycle)")

            let allKeys = collectJSONObjectKeys(jsonObject)
            XCTAssertTrue(
                allKeys.isSubset(of: allowedAllKeys),
                "Disallowed JSON keys at cycle \(cycle): \(allKeys.subtracting(allowedAllKeys))"
            )

            let rawWorkspaces = try XCTUnwrap(topObject["workspaces"] as? [[String: Any]], "cycle \(cycle)")
            XCTAssertEqual(rawWorkspaces.count, workspaceCount, "cycle \(cycle)")
            for (rawWS, expectedWS) in zip(rawWorkspaces, expected.workspaces) {
                if expectedWS.activeFile != nil {
                    XCTAssertEqual(Set(rawWS.keys), ["id", "rootPath", "activeFile"], "cycle \(cycle)")
                    let rawActive = try XCTUnwrap(rawWS["activeFile"] as? [String: Any], "cycle \(cycle)")
                    XCTAssertEqual(Set(rawActive.keys), ["path", "verticalScrollOffset"], "cycle \(cycle)")
                } else {
                    XCTAssertEqual(Set(rawWS.keys), ["id", "rootPath"], "cycle \(cycle)")
                }
            }
        }
    }
}
