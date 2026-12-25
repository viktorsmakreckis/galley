import Darwin
import Foundation
import XCTest
@testable import GalleyCore

final class SessionTests: XCTestCase {
    private func makeTemporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-session-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func directoryEntries(at directoryURL: URL) throws -> Set<String> {
        let entries = try FileManager.default.contentsOfDirectory(atPath: directoryURL.path)
        return Set(entries)
    }

    private func inodeNumber(at url: URL) throws -> UInt64 {
        var fileStat = stat()
        guard Darwin.lstat(url.path, &fileStat) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return fileStat.st_ino
    }

    private func posixMode(at url: URL) throws -> UInt16 {
        var fileStat = stat()
        guard Darwin.lstat(url.path, &fileStat) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return fileStat.st_mode & 0o777
    }

    func testWorkspaceIDInvariantsAndCodable() throws {
        XCTAssertNil(WorkspaceID(rawValue: ""))
        XCTAssertNil(WorkspaceID(rawValue: "   "))
        XCTAssertNil(WorkspaceID(rawValue: "\t\n"))
        XCTAssertNil(WorkspaceID(rawValue: " ws-1"))
        XCTAssertNil(WorkspaceID(rawValue: "ws-1 "))
        XCTAssertNil(WorkspaceID(rawValue: "\nws-1"))
        XCTAssertNil(WorkspaceID(rawValue: "ws-1\n"))

        let custom = try XCTUnwrap(WorkspaceID(rawValue: "workspace-alpha"))
        XCTAssertEqual(custom.rawValue, "workspace-alpha")
        XCTAssertEqual(custom.description, "workspace-alpha")

        let fixedUUID = try XCTUnwrap(UUID(uuidString: "12345678-1234-5678-9ABC-DEF012345678"))
        let fromUUID = WorkspaceID(uuid: fixedUUID)
        XCTAssertEqual(fromUUID.rawValue, fixedUUID.uuidString)
        XCTAssertEqual(fromUUID.description, fixedUUID.uuidString)

        let generatedA = WorkspaceID()
        let generatedB = WorkspaceID()
        XCTAssertNotEqual(generatedA, generatedB)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let encoded = try encoder.encode(custom)
        XCTAssertEqual(String(decoding: encoded, as: UTF8.self), #""workspace-alpha""#)
        XCTAssertEqual(try decoder.decode(WorkspaceID.self, from: encoded), custom)

        for invalidJSON in [#""""#, #""   ""#, #"" leading""#, #""trailing\n""#] {
            XCTAssertThrowsError(try decoder.decode(WorkspaceID.self, from: Data(invalidJSON.utf8))) { error in
                guard case DecodingError.dataCorrupted = error else {
                    XCTFail("Expected DecodingError.dataCorrupted for \(invalidJSON), got \(error)")
                    return
                }
            }
        }
    }

    func testPersistedActiveFileInvariantsAndCodable() throws {
        XCTAssertNil(PersistedActiveFile(path: "", verticalScrollOffset: 0.0))
        XCTAssertNil(PersistedActiveFile(path: "   \t\n ", verticalScrollOffset: 0.0))
        XCTAssertNil(PersistedActiveFile(path: "/tmp/bad\u{0000}file.md", verticalScrollOffset: 0.0))
        XCTAssertNil(PersistedActiveFile(path: "/tmp/doc.md", verticalScrollOffset: -0.0001))
        XCTAssertNil(PersistedActiveFile(path: "/tmp/doc.md", verticalScrollOffset: -42.0))
        XCTAssertNil(PersistedActiveFile(path: "/tmp/doc.md", verticalScrollOffset: .nan))
        XCTAssertNil(PersistedActiveFile(path: "/tmp/doc.md", verticalScrollOffset: .infinity))
        XCTAssertNil(PersistedActiveFile(path: "/tmp/doc.md", verticalScrollOffset: -.infinity))

        let negativeZero = try XCTUnwrap(PersistedActiveFile(path: "/tmp/doc.md", verticalScrollOffset: -0.0))
        XCTAssertEqual(negativeZero.verticalScrollOffset, 0.0)
        XCTAssertEqual(negativeZero.verticalScrollOffset.sign, .plus)
        XCTAssertEqual(negativeZero.verticalScrollOffset.bitPattern, 0.0.bitPattern)

        let fractional = try XCTUnwrap(
            PersistedActiveFile(path: "/Users/test/notes/日本語 file.md", verticalScrollOffset: 12345.625)
        )
        XCTAssertEqual(fractional.path, "/Users/test/notes/日本語 file.md")
        XCTAssertEqual(fractional.verticalScrollOffset, 12345.625)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(PersistedActiveFile.self, from: encoder.encode(fractional))
        XCTAssertEqual(decoded, fractional)
        XCTAssertEqual(decoded.verticalScrollOffset.bitPattern, fractional.verticalScrollOffset.bitPattern)

        let negativeZeroJSON = Data(#"{"path":"/tmp/doc.md","verticalScrollOffset":-0.0}"#.utf8)
        let decodedNegZero = try decoder.decode(PersistedActiveFile.self, from: negativeZeroJSON)
        XCTAssertEqual(decodedNegZero.verticalScrollOffset.sign, .plus)
        XCTAssertEqual(decodedNegZero.verticalScrollOffset.bitPattern, 0.0.bitPattern)

        let invalidPayloads = [
            #"{"path":"","verticalScrollOffset":0}"#,
            #"{"path":"   ","verticalScrollOffset":0}"#,
            #"{"path":"/tmp/a\u0000b.md","verticalScrollOffset":0}"#,
            #"{"path":"/tmp/doc.md","verticalScrollOffset":-1.25}"#
        ]
        for json in invalidPayloads {
            XCTAssertThrowsError(try decoder.decode(PersistedActiveFile.self, from: Data(json.utf8))) { error in
                guard case DecodingError.dataCorrupted = error else {
                    XCTFail("Expected DecodingError.dataCorrupted for \(json), got \(error)")
                    return
                }
            }
        }
    }

    func testPersistedWorkspaceInvariantsAndStandaloneSingleFile() throws {
        let id = try XCTUnwrap(WorkspaceID(rawValue: "ws-standalone"))
        XCTAssertNil(PersistedWorkspace(id: id, rootPath: ""))
        XCTAssertNil(PersistedWorkspace(id: id, rootPath: "  \n\t "))
        XCTAssertNil(PersistedWorkspace(id: id, rootPath: "/repo/a\u{0000}b"))

        let standaloneFile = try XCTUnwrap(
            PersistedActiveFile(path: "/Users/test/scratch/readme.md", verticalScrollOffset: 842.75)
        )
        let standaloneWorkspace = try XCTUnwrap(
            PersistedWorkspace(
                id: id,
                rootPath: "/Users/test/scratch/readme.md",
                activeFile: standaloneFile
            )
        )

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(PersistedWorkspace.self, from: encoder.encode(standaloneWorkspace))
        XCTAssertEqual(decoded, standaloneWorkspace)

        let noActiveFile = try XCTUnwrap(PersistedWorkspace(id: id, rootPath: "/Users/test/repo"))
        XCTAssertNil(noActiveFile.activeFile)
        XCTAssertEqual(try decoder.decode(PersistedWorkspace.self, from: encoder.encode(noActiveFile)), noActiveFile)

        let invalidPayloads = [
            #"{"id":"ws-1","rootPath":""}"#,
            #"{"id":"ws-1","rootPath":"   "}"#,
            #"{"id":"ws-1","rootPath":"/repo/\u0000bad"}"#
        ]
        for json in invalidPayloads {
            XCTAssertThrowsError(try decoder.decode(PersistedWorkspace.self, from: Data(json.utf8))) { error in
                guard case DecodingError.dataCorrupted = error else {
                    XCTFail("Expected DecodingError.dataCorrupted for \(json), got \(error)")
                    return
                }
            }
        }
    }

    func testSessionSnapshotDeduplicationActiveNormalizationAndEmpty() throws {
        XCTAssertTrue(SessionSnapshot.empty.workspaces.isEmpty)
        XCTAssertNil(SessionSnapshot.empty.activeWorkspaceId)
        XCTAssertNil(SessionSnapshot.empty.activeWorkspace)

        let idA = try XCTUnwrap(WorkspaceID(rawValue: "ws-a"))
        let idB = try XCTUnwrap(WorkspaceID(rawValue: "ws-b"))
        let idMissing = try XCTUnwrap(WorkspaceID(rawValue: "ws-missing"))

        let emptyWithDanglingActive = SessionSnapshot(workspaces: [], activeWorkspaceId: idMissing)
        XCTAssertEqual(emptyWithDanglingActive, .empty)
        XCTAssertNil(emptyWithDanglingActive.activeWorkspaceId)
        XCTAssertNil(emptyWithDanglingActive.activeWorkspace)

        let fileA1 = try XCTUnwrap(PersistedActiveFile(path: "/repo/a/first.md", verticalScrollOffset: 10.5))
        let fileA2 = try XCTUnwrap(PersistedActiveFile(path: "/repo/a/second.md", verticalScrollOffset: 99.0))
        let wsAFirst = try XCTUnwrap(PersistedWorkspace(id: idA, rootPath: "/repo/a-first", activeFile: fileA1))
        let wsADuplicate = try XCTUnwrap(PersistedWorkspace(id: idA, rootPath: "/repo/a-duplicate", activeFile: fileA2))
        let wsB = try XCTUnwrap(PersistedWorkspace(id: idB, rootPath: "/repo/b", activeFile: nil))

        let deduplicated = SessionSnapshot(
            workspaces: [wsAFirst, wsB, wsADuplicate],
            activeWorkspaceId: idB
        )
        XCTAssertEqual(deduplicated.workspaces, [wsAFirst, wsB])
        XCTAssertEqual(deduplicated.activeWorkspaceId, idB)
        XCTAssertEqual(deduplicated.activeWorkspace, wsB)

        let nilActive = SessionSnapshot(workspaces: [wsB, wsAFirst], activeWorkspaceId: nil)
        XCTAssertEqual(nilActive.activeWorkspaceId, idB)
        XCTAssertEqual(nilActive.activeWorkspace, wsB)

        let missingActive = SessionSnapshot(workspaces: [wsB, wsAFirst], activeWorkspaceId: idMissing)
        XCTAssertEqual(missingActive.activeWorkspaceId, idB)
        XCTAssertEqual(missingActive.activeWorkspace, wsB)

        let rawUnnormalizedJSON = Data(
            """
            {
              "workspaces": [
                {"id": "ws-a", "rootPath": "/repo/a-first", "activeFile": {"path": "/repo/a/first.md", "verticalScrollOffset": 10.5}},
                {"id": "ws-b", "rootPath": "/repo/b"},
                {"id": "ws-a", "rootPath": "/repo/a-duplicate", "activeFile": {"path": "/repo/a/second.md", "verticalScrollOffset": 99.0}}
              ],
              "activeWorkspaceId": "ws-missing"
            }
            """.utf8
        )
        let decodedDirectly = try JSONDecoder().decode(SessionSnapshot.self, from: rawUnnormalizedJSON)
        XCTAssertEqual(decodedDirectly.workspaces, [wsAFirst, wsB])
        XCTAssertEqual(decodedDirectly.activeWorkspaceId, idA)
        XCTAssertEqual(decodedDirectly.activeWorkspace, wsAFirst)
    }

    func testStrictSerializedSchemaAndStrippingExtraFields() throws {
        let tempDir = try makeTemporaryDirectory()
        let sessionURL = tempDir.appendingPathComponent("session.json", isDirectory: false)
        let store = SessionStore(fileURL: sessionURL)

        let id1 = try XCTUnwrap(WorkspaceID(rawValue: "ws-1"))
        let id2 = try XCTUnwrap(WorkspaceID(rawValue: "ws-2"))
        let activeFile = try XCTUnwrap(PersistedActiveFile(path: "/repo/one/docs/arch.md", verticalScrollOffset: 512.125))
        let ws1 = try XCTUnwrap(PersistedWorkspace(id: id1, rootPath: "/repo/one", activeFile: activeFile))
        let ws2 = try XCTUnwrap(PersistedWorkspace(id: id2, rootPath: "/repo/two", activeFile: nil))
        let snapshot = SessionSnapshot(workspaces: [ws1, ws2], activeWorkspaceId: id2)

        try store.save(snapshot)

        let rawData = try Data(contentsOf: sessionURL)
        let rawText = String(decoding: rawData, as: UTF8.self)
        XCTAssertFalse(rawText.contains(#"\/"#))

        let topObject = try XCTUnwrap(try JSONSerialization.jsonObject(with: rawData) as? [String: Any])
        XCTAssertEqual(Set(topObject.keys), ["workspaces", "activeWorkspaceId"])

        let workspaceObjects = try XCTUnwrap(topObject["workspaces"] as? [[String: Any]])
        XCTAssertEqual(workspaceObjects.count, 2)
        XCTAssertEqual(Set(workspaceObjects[0].keys), ["id", "rootPath", "activeFile"])
        XCTAssertEqual(Set(workspaceObjects[1].keys), ["id", "rootPath"])

        let activeFileObject = try XCTUnwrap(workspaceObjects[0]["activeFile"] as? [String: Any])
        XCTAssertEqual(Set(activeFileObject.keys), ["path", "verticalScrollOffset"])

        let pollutedJSON = Data(
            """
            {
              "activeWorkspaceId": "ws-1",
              "frecency": {"/repo/one/docs/arch.md": 98.4},
              "isPaletteOpen": true,
              "isQuickSwitcherOpen": true,
              "isOutlinePopoverOpen": true,
              "uiOverlays": {"bannerVisible": true},
              "workspaces": [
                {
                  "id": "ws-1",
                  "rootPath": "/repo/one",
                  "chromeMode": "technicalIDE",
                  "frecencyScores": {"a.md": 12.0},
                  "activeFile": {
                    "path": "/repo/one/docs/arch.md",
                    "verticalScrollOffset": 512.125,
                    "selection": {"location": 10, "length": 4},
                    "isDirty": true
                  }
                }
              ]
            }
            """.utf8
        )
        try pollutedJSON.write(to: sessionURL)

        let loaded = store.load()
        XCTAssertEqual(loaded.source, .loadedFile)
        XCTAssertTrue(loaded.diagnostics.isEmpty)
        XCTAssertEqual(loaded.snapshot, SessionSnapshot(workspaces: [ws1], activeWorkspaceId: id1))

        try store.save(loaded.snapshot)
        let rewrittenData = try Data(contentsOf: sessionURL)
        let rewrittenTop = try XCTUnwrap(try JSONSerialization.jsonObject(with: rewrittenData) as? [String: Any])
        XCTAssertEqual(Set(rewrittenTop.keys), ["workspaces", "activeWorkspaceId"])
        XCTAssertNil(rewrittenTop["frecency"])
        XCTAssertNil(rewrittenTop["isPaletteOpen"])
        XCTAssertNil(rewrittenTop["isQuickSwitcherOpen"])
        XCTAssertNil(rewrittenTop["isOutlinePopoverOpen"])
        XCTAssertNil(rewrittenTop["uiOverlays"])

        let rewrittenWorkspaces = try XCTUnwrap(rewrittenTop["workspaces"] as? [[String: Any]])
        XCTAssertEqual(rewrittenWorkspaces.count, 1)
        XCTAssertEqual(Set(rewrittenWorkspaces[0].keys), ["id", "rootPath", "activeFile"])

        let rewrittenActiveFile = try XCTUnwrap(rewrittenWorkspaces[0]["activeFile"] as? [String: Any])
        XCTAssertEqual(Set(rewrittenActiveFile.keys), ["path", "verticalScrollOffset"])

        try store.save(.empty)
        let emptyData = try Data(contentsOf: sessionURL)
        let emptyTop = try XCTUnwrap(try JSONSerialization.jsonObject(with: emptyData) as? [String: Any])
        XCTAssertEqual(Set(emptyTop.keys), ["workspaces"])
    }

    func testSessionStoreSaveAndLoadRoundTrip() throws {
        XCTAssertTrue(SessionStore.defaultFileURL.path.hasSuffix("/Library/Application Support/Galley/session.json"))

        let tempDir = try makeTemporaryDirectory()
        let nestedSessionURL = tempDir
            .appendingPathComponent("nested", isDirectory: true)
            .appendingPathComponent("support", isDirectory: true)
            .appendingPathComponent("session.json", isDirectory: false)
        let store = SessionStore(fileURL: nestedSessionURL)
        XCTAssertEqual(store.fileURL, nestedSessionURL)

        let id1 = try XCTUnwrap(WorkspaceID(rawValue: "ws-fractional"))
        let id2 = try XCTUnwrap(WorkspaceID(rawValue: "ws-zero"))
        let id3 = try XCTUnwrap(WorkspaceID(rawValue: "ws-empty-file"))
        let id4 = try XCTUnwrap(WorkspaceID(rawValue: "ws-standalone"))

        let file1 = try XCTUnwrap(PersistedActiveFile(path: "/Users/dev/repo/guide.md", verticalScrollOffset: 12345.625))
        let file2 = try XCTUnwrap(PersistedActiveFile(path: "/Users/dev/notes/top.md", verticalScrollOffset: 0.0))
        let file4 = try XCTUnwrap(
            PersistedActiveFile(path: "/Users/dev/単体/draft.md", verticalScrollOffset: 98765.33333333333)
        )

        let expected = SessionSnapshot(
            workspaces: [
                try XCTUnwrap(PersistedWorkspace(id: id1, rootPath: "/Users/dev/repo", activeFile: file1)),
                try XCTUnwrap(PersistedWorkspace(id: id2, rootPath: "/Users/dev/notes", activeFile: file2)),
                try XCTUnwrap(PersistedWorkspace(id: id3, rootPath: "/Users/dev/empty", activeFile: nil)),
                try XCTUnwrap(PersistedWorkspace(id: id4, rootPath: "/Users/dev/単体/draft.md", activeFile: file4))
            ],
            activeWorkspaceId: id3
        )

        try store.save(expected)
        let loaded = store.load()

        XCTAssertEqual(loaded.source, .loadedFile)
        XCTAssertTrue(loaded.diagnostics.isEmpty)
        XCTAssertEqual(loaded.snapshot, expected)
        XCTAssertEqual(loaded.snapshot.workspaces.map(\.id), [id1, id2, id3, id4])
        XCTAssertEqual(loaded.snapshot.activeWorkspaceId, id3)
        XCTAssertNil(loaded.snapshot.activeWorkspace?.activeFile)
        XCTAssertEqual(
            loaded.snapshot.workspaces[0].activeFile?.verticalScrollOffset.bitPattern,
            (12345.625 as Double).bitPattern
        )
        XCTAssertEqual(
            loaded.snapshot.workspaces[1].activeFile?.verticalScrollOffset.bitPattern,
            (0.0 as Double).bitPattern
        )
        XCTAssertEqual(
            loaded.snapshot.workspaces[3].activeFile?.verticalScrollOffset.bitPattern,
            (98765.33333333333 as Double).bitPattern
        )
    }

    func testSessionStoreMissingFileAndIOFailures() throws {
        let tempDir = try makeTemporaryDirectory()

        let missingParentStore = SessionStore(
            fileURL: tempDir
                .appendingPathComponent("does-not-exist", isDirectory: true)
                .appendingPathComponent("session.json", isDirectory: false)
        )
        let missingParentResult = missingParentStore.load()
        XCTAssertEqual(missingParentResult.source, .missingFile)
        XCTAssertEqual(missingParentResult.snapshot, .empty)
        XCTAssertTrue(missingParentResult.diagnostics.isEmpty)

        let missingFileStore = SessionStore(
            fileURL: tempDir.appendingPathComponent("session.json", isDirectory: false)
        )
        let missingFileResult = missingFileStore.load()
        XCTAssertEqual(missingFileResult.source, .missingFile)
        XCTAssertEqual(missingFileResult.snapshot, .empty)
        XCTAssertTrue(missingFileResult.diagnostics.isEmpty)

        let directoryAsFileURL = tempDir.appendingPathComponent("session-dir.json", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryAsFileURL, withIntermediateDirectories: true)
        let ioFailureStore = SessionStore(fileURL: directoryAsFileURL)
        let ioFailureResult = ioFailureStore.load()
        XCTAssertEqual(ioFailureResult.source, .fallbackToEmpty)
        XCTAssertEqual(ioFailureResult.snapshot, .empty)
        XCTAssertEqual(ioFailureResult.diagnostics.count, 1)
        if case .ioFailure(let message) = ioFailureResult.diagnostics.first?.reason {
            XCTAssertFalse(message.isEmpty)
        } else {
            XCTFail("Expected .ioFailure diagnostic, got \(ioFailureResult.diagnostics)")
        }

        let blockingFileURL = tempDir.appendingPathComponent("not-a-directory", isDirectory: false)
        try Data("blocker".utf8).write(to: blockingFileURL)
        let blockedStore = SessionStore(
            fileURL: blockingFileURL.appendingPathComponent("session.json", isDirectory: false)
        )
        XCTAssertThrowsError(try blockedStore.save(.empty)) { error in
            guard case SessionStoreError.parentDirectoryCreationFailed(let path, _) = error else {
                XCTFail("Expected parentDirectoryCreationFailed, got \(error)")
                return
            }
            XCTAssertEqual(path, blockingFileURL.path)
        }
    }

    func testADamagedSessionFileIsKeptNextToTheNewOne() throws {
        let store = SessionStore(fileURL: try makeTemporaryDirectory().appendingPathComponent("session.json"))
        let damaged = Data(#"{"workspaces":[{"id":"ws-1","rootPath":"/re"#.utf8)
        try damaged.write(to: store.fileURL)
        XCTAssertEqual(store.load().source, .fallbackToEmpty)
        try store.save(.empty)
        XCTAssertEqual(store.load().source, .loadedFile)
        XCTAssertEqual(try Data(contentsOf: store.damagedFileURL), damaged)

        // An empty file has nothing worth keeping, and must not take the place of the copy.
        try Data().write(to: store.fileURL)
        XCTAssertEqual(store.load().source, .fallbackToEmpty)
        XCTAssertEqual(try Data(contentsOf: store.damagedFileURL), damaged)
    }

    func testASessionFileThatCannotBeReadIsMovedAside() throws {
        let store = SessionStore(fileURL: try makeTemporaryDirectory().appendingPathComponent("session.json"))
        let list = Data(#"{"workspaces":[{"id":"ws-1","rootPath":"/repo"}]}"#.utf8)
        try list.write(to: store.fileURL)
        XCTAssertEqual(chmod(store.fileURL.path, 0), 0)
        XCTAssertEqual(store.load().source, .fallbackToEmpty)
        try store.save(.empty)
        XCTAssertEqual(store.load().source, .loadedFile)
        XCTAssertEqual(chmod(store.damagedFileURL.path, 0o600), 0)
        XCTAssertEqual(try Data(contentsOf: store.damagedFileURL), list)

        // Nothing replaces a folder, so it stays where it is.
        let folder = store.fileURL.deletingLastPathComponent().appendingPathComponent("folder.json", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        XCTAssertEqual(SessionStore(fileURL: folder).load().source, .fallbackToEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func testSessionStoreMalformedJSONAndNormalizationDiagnostics() throws {
        let tempDir = try makeTemporaryDirectory()
        let sessionURL = tempDir.appendingPathComponent("session.json", isDirectory: false)
        let store = SessionStore(fileURL: sessionURL)

        let malformedPayloads: [Data] = [
            Data(),
            Data("{not valid json".utf8),
            Data("[]".utf8),
            Data("{}".utf8),
            Data(#"{"workspaces":[{"id":"ws-1","rootPath":"/repo","activeFile":{"path":"/repo/a.md","verticalScrollOffset":-0.5}}]}"#.utf8),
            Data(#"{"workspaces":[{"id":"","rootPath":"/repo"}]}"#.utf8),
            Data(#"{"workspaces":[{"id":" ws-1 ","rootPath":"/repo"}]}"#.utf8),
            Data(#"{"workspaces":[{"id":"ws-1","rootPath":"/repo","activeFile":{"path":"   ","verticalScrollOffset":0}}]}"#.utf8),
            Data(#"{"workspaces":[{"id":"ws-1","rootPath":"/repo/\u0000x"}]}"#.utf8),
            Data(#"{"workspaces":[],"activeWorkspaceId":"   "}"#.utf8)
        ]

        for payload in malformedPayloads {
            let pureResult = store.load(data: payload)
            XCTAssertEqual(pureResult.source, .fallbackToEmpty)
            XCTAssertEqual(pureResult.snapshot, .empty)
            XCTAssertEqual(pureResult.diagnostics.count, 1)
            if case .malformedJSON(let message) = pureResult.diagnostics.first?.reason {
                XCTAssertFalse(message.isEmpty)
            } else {
                XCTFail("Expected .malformedJSON diagnostic, got \(pureResult.diagnostics)")
            }

            try payload.write(to: sessionURL)
            let diskResult = store.load()
            XCTAssertEqual(diskResult.source, .fallbackToEmpty)
            XCTAssertEqual(diskResult.snapshot, .empty)
            XCTAssertEqual(diskResult.diagnostics.count, 1)
            if case .malformedJSON = diskResult.diagnostics.first?.reason {
            } else {
                XCTFail("Expected .malformedJSON diagnostic from disk, got \(diskResult.diagnostics)")
            }
        }

        let ws1 = try XCTUnwrap(WorkspaceID(rawValue: "ws-1"))
        let ws2 = try XCTUnwrap(WorkspaceID(rawValue: "ws-2"))
        let wsGhost = try XCTUnwrap(WorkspaceID(rawValue: "ws-ghost"))

        let duplicateAndDangling = Data(
            """
            {
              "workspaces": [
                {"id": "ws-1", "rootPath": "/repo/one"},
                {"id": "ws-2", "rootPath": "/repo/two"},
                {"id": "ws-1", "rootPath": "/repo/one-dup"},
                {"id": "ws-2", "rootPath": "/repo/two-dup"}
              ],
              "activeWorkspaceId": "ws-ghost"
            }
            """.utf8
        )
        let normalizedResult = store.load(data: duplicateAndDangling)
        XCTAssertEqual(normalizedResult.source, .loadedFile)
        XCTAssertEqual(normalizedResult.snapshot.workspaces.map(\.rootPath), ["/repo/one", "/repo/two"])
        XCTAssertEqual(normalizedResult.snapshot.activeWorkspaceId, ws1)
        XCTAssertEqual(
            normalizedResult.diagnostics,
            [
                SessionDiagnostic(reason: .droppedDuplicateWorkspaces(count: 2)),
                SessionDiagnostic(reason: .normalizedActiveWorkspace(requested: wsGhost, resolved: ws1))
            ]
        )

        let missingActiveJSON = Data(#"{"workspaces":[{"id":"ws-2","rootPath":"/repo/two"}]}"#.utf8)
        let missingActiveResult = store.load(data: missingActiveJSON)
        XCTAssertEqual(missingActiveResult.source, .loadedFile)
        XCTAssertEqual(missingActiveResult.snapshot.activeWorkspaceId, ws2)
        XCTAssertEqual(
            missingActiveResult.diagnostics,
            [SessionDiagnostic(reason: .normalizedActiveWorkspace(requested: nil, resolved: ws2))]
        )

        let emptyWithActiveJSON = Data(#"{"workspaces":[],"activeWorkspaceId":"ws-ghost"}"#.utf8)
        let emptyWithActiveResult = store.load(data: emptyWithActiveJSON)
        XCTAssertEqual(emptyWithActiveResult.source, .loadedFile)
        XCTAssertEqual(emptyWithActiveResult.snapshot, .empty)
        XCTAssertEqual(
            emptyWithActiveResult.diagnostics,
            [SessionDiagnostic(reason: .normalizedActiveWorkspace(requested: wsGhost, resolved: nil))]
        )
    }

    /// Another Galley that starts looks for the leftovers of a crash.
    func testLoadingLeavesAWriteInProgressAlone() async throws {
        let store = SessionStore(fileURL: try makeTemporaryDirectory().appendingPathComponent("session.json"))
        let loads = (0..<8).map { _ in
            Task.detached {
                while !Task.isCancelled {
                    _ = store.load()
                }
            }
        }
        defer { loads.forEach { $0.cancel() } }
        for _ in 0..<1_000 {
            try store.save(.empty)
        }
    }

    func testStaleTempFileCleanupOnLoadAndSave() throws {
        let tempDir = try makeTemporaryDirectory()
        let sessionURL = tempDir.appendingPathComponent("session.json", isDirectory: false)
        let store = SessionStore(fileURL: sessionURL)

        let missingDirStore = SessionStore(
            fileURL: tempDir
                .appendingPathComponent("nonexistent", isDirectory: true)
                .appendingPathComponent("session.json", isDirectory: false)
        )
        XCTAssertEqual(missingDirStore.cleanStaleTemporaryFiles(), 0)

        let staleOnlyTemp = tempDir.appendingPathComponent(".session.json.tmp.crashed-write", isDirectory: false)
        let unrelatedHidden = tempDir.appendingPathComponent(".other.json.tmp.keep", isDirectory: false)
        try Data(#"{"workspaces":[{"id":"ws-temp","rootPath":"/should/never/promote"}]}"#.utf8).write(to: staleOnlyTemp)
        try Data("keep".utf8).write(to: unrelatedHidden)

        let noSessionResult = store.load()
        XCTAssertEqual(noSessionResult.source, .missingFile)
        XCTAssertEqual(noSessionResult.snapshot, .empty)
        XCTAssertEqual(
            noSessionResult.diagnostics,
            [SessionDiagnostic(reason: .cleanedStaleTempFiles(count: 1))]
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleOnlyTemp.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedHidden.path))

        let id = try XCTUnwrap(WorkspaceID(rawValue: "ws-valid"))
        let file = try XCTUnwrap(PersistedActiveFile(path: "/repo/a.md", verticalScrollOffset: 64.5))
        let snapshot = SessionSnapshot(
            workspaces: [try XCTUnwrap(PersistedWorkspace(id: id, rootPath: "/repo", activeFile: file))],
            activeWorkspaceId: id
        )
        try store.save(snapshot)

        let stale1 = tempDir.appendingPathComponent(".session.json.tmp.1111", isDirectory: false)
        let stale2 = tempDir.appendingPathComponent(".session.json.tmp.2222", isDirectory: false)
        try Data("partial".utf8).write(to: stale1)
        try Data("partial".utf8).write(to: stale2)

        let validWithStaleResult = store.load()
        XCTAssertEqual(validWithStaleResult.source, .loadedFile)
        XCTAssertEqual(validWithStaleResult.snapshot, snapshot)
        XCTAssertEqual(
            validWithStaleResult.diagnostics,
            [SessionDiagnostic(reason: .cleanedStaleTempFiles(count: 2))]
        )
        XCTAssertEqual(try directoryEntries(at: tempDir), ["session.json", ".other.json.tmp.keep"])

        let secondLoad = store.load()
        XCTAssertEqual(secondLoad.source, .loadedFile)
        XCTAssertEqual(secondLoad.snapshot, snapshot)
        XCTAssertTrue(secondLoad.diagnostics.isEmpty)

        let staleBeforeSave = tempDir.appendingPathComponent(".session.json.tmp.old-run", isDirectory: false)
        try Data("stale".utf8).write(to: staleBeforeSave)
        try store.save(snapshot)
        XCTAssertEqual(try directoryEntries(at: tempDir), ["session.json", ".other.json.tmp.keep"])

        try Data("{corrupt".utf8).write(to: sessionURL)
        let staleWithCorrupt = tempDir.appendingPathComponent(".session.json.tmp.corrupt-run", isDirectory: false)
        try Data("stale".utf8).write(to: staleWithCorrupt)
        let corruptWithStaleResult = store.load()
        XCTAssertEqual(corruptWithStaleResult.source, .fallbackToEmpty)
        XCTAssertEqual(corruptWithStaleResult.snapshot, .empty)
        XCTAssertEqual(corruptWithStaleResult.diagnostics.count, 2)
        XCTAssertEqual(
            corruptWithStaleResult.diagnostics.first,
            SessionDiagnostic(reason: .cleanedStaleTempFiles(count: 1))
        )
        if case .malformedJSON = corruptWithStaleResult.diagnostics.last?.reason {
        } else {
            XCTFail("Expected trailing .malformedJSON diagnostic, got \(corruptWithStaleResult.diagnostics)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleWithCorrupt.path))
    }

    func testAtomicSaveZeroLeftoverTempFilesAndInodeReplacement() throws {
        let tempDir = try makeTemporaryDirectory()
        let sessionURL = tempDir.appendingPathComponent("session.json", isDirectory: false)
        let store = SessionStore(fileURL: sessionURL)

        let id1 = try XCTUnwrap(WorkspaceID(rawValue: "ws-1"))
        let id2 = try XCTUnwrap(WorkspaceID(rawValue: "ws-2"))
        let snapshot1 = SessionSnapshot(
            workspaces: [try XCTUnwrap(PersistedWorkspace(id: id1, rootPath: "/repo/one"))],
            activeWorkspaceId: id1
        )
        let snapshot2 = SessionSnapshot(
            workspaces: [try XCTUnwrap(PersistedWorkspace(id: id2, rootPath: "/repo/two"))],
            activeWorkspaceId: id2
        )

        try store.save(snapshot1)
        XCTAssertEqual(try directoryEntries(at: tempDir), ["session.json"])
        XCTAssertEqual(try posixMode(at: sessionURL), 0o600)
        let firstInode = try inodeNumber(at: sessionURL)

        try store.save(snapshot2)
        XCTAssertEqual(try directoryEntries(at: tempDir), ["session.json"])
        XCTAssertEqual(try posixMode(at: sessionURL), 0o600)
        let secondInode = try inodeNumber(at: sessionURL)
        XCTAssertNotEqual(firstInode, secondInode)

        let reloaded = store.load()
        XCTAssertEqual(reloaded.source, .loadedFile)
        XCTAssertEqual(reloaded.snapshot, snapshot2)
        XCTAssertTrue(reloaded.diagnostics.isEmpty)

        let directoryTargetURL = tempDir.appendingPathComponent("occupied-target.json", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryTargetURL, withIntermediateDirectories: true)
        let failingStore = SessionStore(fileURL: directoryTargetURL)

        XCTAssertThrowsError(try failingStore.save(snapshot1)) { error in
            guard case SessionStoreError.renameFailed(_, let destination, let code) = error else {
                XCTFail("Expected SessionStoreError.renameFailed, got \(error)")
                return
            }
            XCTAssertEqual(destination, directoryTargetURL.path)
            XCTAssertEqual(code, EISDIR)
        }

        let remainingTempFiles = try directoryEntries(at: tempDir).filter { $0.contains(".tmp.") }
        XCTAssertTrue(remainingTempFiles.isEmpty)
    }

    // MARK: - Places

    /// What Galley 1.1 knows of the format.
    private enum Galley11 {
        struct File: Codable, Equatable {
            var path: String
            var verticalScrollOffset: Double
        }

        struct Workspace: Codable, Equatable {
            var id: String
            var rootPath: String
            var activeFile: File?
        }

        struct Session: Codable, Equatable {
            var workspaces: [Workspace]
            var activeWorkspaceId: String?
        }
    }

    private static let log = (1...200).map { "Line \($0) of the log.\n" }.joined(separator: "\n")

    private func offset(of line: String, in text: String) -> Int {
        (text as NSString).range(of: line).location
    }

    func testASessionFromGalley11OpensAndOneFromHereOpensInGalley11() throws {
        let store = SessionStore(fileURL: try makeTemporaryDirectory().appendingPathComponent("session.json"))
        let old = """
            {"activeWorkspaceId":"notes","workspaces":[\
            {"activeFile":{"path":"/repo/a.md","verticalScrollOffset":1200.5},"id":"repo","rootPath":"/repo"},\
            {"activeFile":{"path":"/notes.md","verticalScrollOffset":0},"id":"notes","rootPath":"/notes.md"}]}
            """
        try Data(old.utf8).write(to: store.fileURL)
        let loaded = store.load()
        XCTAssertEqual(loaded.source, .loadedFile)
        XCTAssertEqual(loaded.snapshot.workspaces.map(\.rootPath), ["/repo", "/notes.md"])
        XCTAssertEqual(loaded.snapshot.activeWorkspaceId?.rawValue, "notes")
        let oldFile = try XCTUnwrap(loaded.snapshot.workspaces[0].activeFile)
        XCTAssertEqual(oldFile.verticalScrollOffset, 1200.5)
        XCTAssertNil(oldFile.place)

        let selection = NSRange(location: offset(of: "Line 90 ", in: Self.log) + 3, length: 8)
        let place = DocumentPlace(
            top: offset(of: "Line 80 ", in: Self.log), distanceFromTop: -4.25, selection: selection, in: Self.log as NSString
        )
        let file = try XCTUnwrap(PersistedActiveFile(path: "/repo/a.md", verticalScrollOffset: 1300, place: place))
        let repo = loaded.snapshot.workspaces[0]
        let workspace = try XCTUnwrap(PersistedWorkspace(id: repo.id, rootPath: repo.rootPath, activeFile: file))
        let session = SessionSnapshot(workspaces: [workspace, loaded.snapshot.workspaces[1]], activeWorkspaceId: repo.id)
        try store.save(session)
        XCTAssertEqual(store.load().snapshot, session)
        XCTAssertFalse(try String(contentsOf: store.fileURL, encoding: .utf8).contains("Line"), "no text of the document")

        var inGalley11 = try JSONDecoder().decode(Galley11.Session.self, from: Data(contentsOf: store.fileURL))
        XCTAssertEqual(inGalley11.workspaces.map(\.rootPath), ["/repo", "/notes.md"])
        XCTAssertEqual(inGalley11.workspaces[0].activeFile, .init(path: "/repo/a.md", verticalScrollOffset: 1300))

        inGalley11.workspaces[0].activeFile?.verticalScrollOffset = 7
        try JSONEncoder().encode(inGalley11).write(to: store.fileURL)
        let back = try XCTUnwrap(store.load().snapshot.workspaces[0].activeFile)
        XCTAssertEqual(back.verticalScrollOffset, 7)
        XCTAssertNil(back.place, "the place from before must not win over where 1.1 left the page")
    }

    func testAPlaceThatMakesNoSenseDoesNotCostTheWorkspaces() throws {
        let anchor = #"{"paragraph":\#(Int.max),"column":\#(Int.max),"hash":1}"#
        let places = ["7", "{}", #"{"top":\#(anchor),"distanceFromTop":0,"caret":\#(anchor)}"#]
        for place in places {
            let json = """
                {"workspaces":[{"id":"a","rootPath":"/a",\
                "activeFile":{"path":"/a/b.md","verticalScrollOffset":3,"place":\(place)}}]}
                """
            let file = SessionStore().load(data: Data(json.utf8)).snapshot.workspaces.first?.activeFile
            XCTAssertEqual(file, PersistedActiveFile(path: "/a/b.md", verticalScrollOffset: 3), place)
        }
    }

    func testAPlaceIsFoundAgainInAChangedText() {
        let log = Self.log
        let line = offset(of: "Line 90 ", in: log)
        for (what, place) in [("a line", line + 5), ("the empty line above one", line - 1), ("the end", log.utf16.count)] {
            let anchor = TextAnchor(at: place, in: log as NSString)
            XCTAssertEqual(anchor.find(in: log as NSString), place, what)
            let new = String(repeating: "New.\n\n", count: 5)
            XCTAssertEqual(anchor.find(in: new + log as NSString), place + new.utf16.count, "\(what), with lines above")
            let cut = offset(of: "Line 20 ", in: log)
            XCTAssertEqual(anchor.find(in: (log as NSString).substring(from: cut) as NSString), place - cut, "\(what), with fewer")
        }

        let edited = log.replacingOccurrences(of: "Line 90 ", with: "Row 90 ") as NSString
        let anchor = TextAnchor(at: line, in: log as NSString)
        XCTAssertNil(anchor.find(in: edited))
        XCTAssertEqual(anchor.fallback(in: edited), line)
        XCTAssertEqual(anchor.fallback(in: "short"), 5)
        XCTAssertNil(anchor.find(in: ""))

        let twice = "same\n" + log + "same\n" + log + "same\n"
        let second = offset(of: "same\n", in: String(twice.dropFirst())) + 1
        XCTAssertEqual(TextAnchor(at: second, in: twice as NSString).find(in: "x\n" + twice as NSString), second + 2)
    }

    func testAChangedSelectionComesBackAsACaret() {
        let log = Self.log
        let start = offset(of: "Line 90 ", in: log)
        let selection = NSRange(location: start, length: offset(of: "Line 93 ", in: log) - start)
        let place = DocumentPlace(top: 0, distanceFromTop: 0, selection: selection, in: log as NSString)
        XCTAssertEqual(place.selection(in: "New.\n" + log as NSString), NSRange(location: start + 5, length: selection.length))
        let edited = log.replacingOccurrences(of: "Line 91 ", with: "Somebody else's line 91 ")
        XCTAssertEqual(place.selection(in: edited as NSString), NSRange(location: start, length: 0))
        // As long as before, and only the middle is different.
        let sameLength = log.replacingOccurrences(of: "Line 91 ", with: "Lime 91 ")
        XCTAssertEqual(place.selection(in: "New.\n" + sameLength as NSString), NSRange(location: start + 5, length: 0))
        XCTAssertEqual(place.selection(in: log.replacingOccurrences(of: "Line 93 ", with: "Row 93 ") as NSString), selection)
    }

    func testTheCaretStaysInItsRowAmongEqualRows() {
        let rows = "# Tasks\n" + String(repeating: "- [ ] call\n", count: 40)
        let caret = 8 + 20 * 11 + 6
        let place = DocumentPlace(top: 0, distanceFromTop: 0, selection: NSRange(location: caret, length: 0), in: rows as NSString)
        let new = String(repeating: "Note\n", count: 10)
        XCTAssertEqual(place.selection(in: new + rows as NSString), NSRange(location: caret + 50, length: 0))
    }

    // MARK: - Writer

    func testTheLastSessionIsTheOneThatStays() throws {
        let store = SessionStore(fileURL: try makeTemporaryDirectory().appendingPathComponent("session.json"))
        let writer = SessionWriter(store: store)
        func session(_ path: String) throws -> SessionSnapshot {
            let id = try XCTUnwrap(WorkspaceID(rawValue: path))
            return SessionSnapshot(workspaces: [try XCTUnwrap(PersistedWorkspace(id: id, rootPath: path))])
        }
        let old = try session("/old")
        let skipped = try session("/skipped")
        let new = try session("/new")
        let last = try session("/last")

        let diskIsFree = DispatchSemaphore(value: 0)
        writer.save {
            diskIsFree.wait()
            return old
        }
        Thread.sleep(forTimeInterval: 0.05)
        writer.save {
            XCTFail("a newer one was waiting")
            return skipped
        }
        writer.save { new }
        XCTAssertEqual(store.load().source, .missingFile, "nobody waited for the disk")

        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { diskIsFree.signal() }
        try writer.saveAndWait { last }
        XCTAssertEqual(store.load().snapshot, last)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(store.load().snapshot, last, "an older one came after it")

        writer.save { new }
        for _ in 0..<200 {
            if store.load().snapshot == new {
                break
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertEqual(store.load().snapshot, new)
    }
}
