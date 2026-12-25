import Foundation
import XCTest
@testable import GalleyCore

final class DomainModelsTests: XCTestCase {
    func testEditorChromeModeDefaultsAndToggle() throws {
        XCTAssertEqual(EditorChromeMode.defaultMode(isDirectory: true), .technicalIDE)
        XCTAssertEqual(EditorChromeMode.defaultMode(isDirectory: false), .monospaceWriter)
        XCTAssertEqual(EditorChromeMode.technicalIDE.toggled, .monospaceWriter)
        XCTAssertEqual(EditorChromeMode.monospaceWriter.toggled, .technicalIDE)
        XCTAssertEqual(EditorChromeMode.allCases, [.technicalIDE, .monospaceWriter])

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for mode in EditorChromeMode.allCases {
            let encoded = try encoder.encode(mode)
            let decoded = try decoder.decode(EditorChromeMode.self, from: encoded)
            XCTAssertEqual(decoded, mode)
        }
    }

    func testBufferSyncStateDerivedProperties() {
        let baseHash = Data([0xAA, 0xBB])
        let diskHash = Data([0xCC, 0xDD])

        let clean = BufferSyncState.clean(inode: 101, sha256: baseHash)
        XCTAssertFalse(clean.isDirty)
        XCTAssertFalse(clean.hasConflict)
        XCTAssertEqual(clean.baseInode, 101)

        let dirty = BufferSyncState.dirty(baseInode: 202, baseSHA256: baseHash)
        XCTAssertTrue(dirty.isDirty)
        XCTAssertFalse(dirty.hasConflict)
        XCTAssertEqual(dirty.baseInode, 202)

        let conflict = BufferSyncState.conflict(baseInode: 303, diskInode: 404, diskSHA256: diskHash)
        XCTAssertTrue(conflict.isDirty)
        XCTAssertTrue(conflict.hasConflict)
        XCTAssertEqual(conflict.baseInode, 303)

        XCTAssertEqual(clean, .clean(inode: 101, sha256: baseHash))
        XCTAssertNotEqual(clean, dirty)
    }

    func testTextEncodingDisplayNamesAndCodable() throws {
        XCTAssertEqual(TextEncoding.utf8.displayName, "UTF-8")
        XCTAssertEqual(TextEncoding.utf16LittleEndian.displayName, "UTF-16 LE")
        XCTAssertEqual(TextEncoding.utf16BigEndian.displayName, "UTF-16 BE")
        XCTAssertEqual(TextEncoding.windows1252.displayName, "Windows-1252")
        XCTAssertEqual(TextEncoding.isoLatin1.displayName, "ISO Latin 1")
        XCTAssertEqual(TextEncoding.allCases.count, 5)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for encoding in TextEncoding.allCases {
            let decoded = try decoder.decode(TextEncoding.self, from: encoder.encode(encoding))
            XCTAssertEqual(decoded, encoding)
        }
    }

    func testLineEndingAndProfileNormalization() throws {
        XCTAssertEqual(LineEnding.lf.bytes, [0x0A])
        XCTAssertEqual(LineEnding.lf.string, "\n")
        XCTAssertEqual(LineEnding.lf.displayName, "LF")

        XCTAssertEqual(LineEnding.crlf.bytes, [0x0D, 0x0A])
        XCTAssertEqual(LineEnding.crlf.string, "\r\n")
        XCTAssertEqual(LineEnding.crlf.displayName, "CRLF")

        XCTAssertEqual(LineEnding.cr.bytes, [0x0D])
        XCTAssertEqual(LineEnding.cr.string, "\r")
        XCTAssertEqual(LineEnding.cr.displayName, "CR")

        XCTAssertEqual(LineEndingProfile.from(lineEndings: []), .lf)
        XCTAssertEqual(LineEndingProfile.from(lineEndings: [.lf, .lf]), .lf)
        XCTAssertEqual(LineEndingProfile.from(lineEndings: [.crlf, .crlf, .crlf]), .crlf)
        XCTAssertEqual(LineEndingProfile.from(lineEndings: [.cr]), .cr)

        let mixed = LineEndingProfile.from(lineEndings: [.crlf, .lf, .cr])
        XCTAssertEqual(mixed, .mixed([.crlf, .lf, .cr]))
        XCTAssertEqual(mixed.displayName, "Mixed")
        XCTAssertEqual(mixed.ending(forLineAt: 0), .crlf)
        XCTAssertEqual(mixed.ending(forLineAt: 1), .lf)
        XCTAssertEqual(mixed.ending(forLineAt: 2), .cr)
        XCTAssertEqual(mixed.ending(forLineAt: 99), .cr)
        XCTAssertEqual(mixed.ending(forLineAt: -1), .crlf)

        XCTAssertEqual(LineEndingProfile.lf.ending(forLineAt: 5), .lf)
        XCTAssertEqual(LineEndingProfile.crlf.ending(forLineAt: 0), .crlf)
        XCTAssertEqual(LineEndingProfile.cr.ending(forLineAt: 3), .cr)
        XCTAssertEqual(LineEndingProfile.lf.displayName, "LF")
        XCTAssertEqual(LineEndingProfile.crlf.displayName, "CRLF")
        XCTAssertEqual(LineEndingProfile.cr.displayName, "CR")

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for profile in [LineEndingProfile.lf, .crlf, .cr, mixed] {
            let decoded = try decoder.decode(LineEndingProfile.self, from: encoder.encode(profile))
            XCTAssertEqual(decoded, profile)
        }

        let degenerateMixedJSON = Data(#"{"kind":"mixed","lineEndings":["crlf","crlf"]}"#.utf8)
        let normalized = try decoder.decode(LineEndingProfile.self, from: degenerateMixedJSON)
        XCTAssertEqual(normalized, .crlf)

        let invalidKindJSON = Data(#"{"kind":"unknown"}"#.utf8)
        XCTAssertThrowsError(try decoder.decode(LineEndingProfile.self, from: invalidKindJSON)) { error in
            guard case DecodingError.dataCorrupted = error else {
                XCTFail("Expected DecodingError.dataCorrupted, got \(error)")
                return
            }
        }
    }

    func testDocumentMetadataDefaultsAndCodable() throws {
        let defaults = DocumentMetadata()
        XCTAssertEqual(defaults.encoding, .utf8)
        XCTAssertFalse(defaults.hasUTF8BOM)
        XCTAssertEqual(defaults.lineEndingProfile, .lf)
        XCTAssertTrue(defaults.hasTrailingNewline)
        XCTAssertNil(defaults.posixPermissions)

        let custom = DocumentMetadata(
            encoding: .utf16LittleEndian,
            hasUTF8BOM: true,
            lineEndingProfile: .from(lineEndings: [.crlf, .lf]),
            hasTrailingNewline: false,
            posixPermissions: 0o640
        )
        let decoded = try JSONDecoder().decode(DocumentMetadata.self, from: JSONEncoder().encode(custom))
        XCTAssertEqual(decoded, custom)
    }

    func testFocusContextAndCommandId() throws {
        XCTAssertEqual(FocusContext.allCases, [.editor, .outline, .palette, .emptyWorkspace])

        XCTAssertEqual(CommandId.selectWorkspace(index: 1), .selectWorkspace1)
        XCTAssertEqual(CommandId.selectWorkspace(index: 5), .selectWorkspace5)
        XCTAssertEqual(CommandId.selectWorkspace(index: 9), .selectWorkspace9)
        XCTAssertNil(CommandId.selectWorkspace(index: 0))
        XCTAssertNil(CommandId.selectWorkspace(index: -1))
        XCTAssertNil(CommandId.selectWorkspace(index: 10))

        let expectedCommands: Set<CommandId> = [
            .openQuickSwitcher,
            .openCommandPalette,
            .followLink,
            .findInDocument,
            .findAndReplaceInDocument,
            .findNextMatch,
            .findPreviousMatch,
            .newFile,
            .saveDocument,
            .saveDocumentAs,
            .copyMarkdown,
            .copyRenderedRichText,
            .copyPathAndHeadingReference,
            .pasteAsIs,
            .toggleBold,
            .toggleItalic,
            .toggleStrikethrough,
            .toggleInlineCode,
            .insertLink,
            .toggleTaskCheckbox,
            .toggleOutline,
            .toggleViewMode,
            .setAppearanceSystem,
            .setAppearanceLight,
            .setAppearanceDark,
            .selectWorkspace1,
            .selectWorkspace2,
            .selectWorkspace3,
            .selectWorkspace4,
            .selectWorkspace5,
            .selectWorkspace6,
            .selectWorkspace7,
            .selectWorkspace8,
            .selectWorkspace9,
            .previousWorkspace,
            .nextWorkspace,
            .reloadFromDisk,
            .keepMyEdits,
            .viewConflictDiff,
            .openFolder,
            .openFile,
            .closeWorkspace
        ]
        XCTAssertEqual(Set(CommandId.allCases), expectedCommands)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for command in CommandId.allCases {
            let decoded = try decoder.decode(CommandId.self, from: encoder.encode(command))
            XCTAssertEqual(decoded, command)
        }
    }

    func testAppearancePreferenceMappingCodableAndSessionStoreSchemaUnchanged() throws {
        XCTAssertEqual(AppearancePreference.allCases, [.system, .light, .dark])
        XCTAssertEqual(AppearancePreference.defaultPreference, .system)

        let cases: [(preference: AppearancePreference, displayName: String, commandId: CommandId)] = [
            (.system, "System", .setAppearanceSystem),
            (.light, "Light", .setAppearanceLight),
            (.dark, "Dark", .setAppearanceDark)
        ]

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for entry in cases {
            XCTAssertEqual(entry.preference.displayName, entry.displayName)
            XCTAssertEqual(entry.preference.commandId, entry.commandId)
            XCTAssertEqual(AppearancePreference(commandId: entry.commandId), entry.preference)
            let decoded = try decoder.decode(
                AppearancePreference.self,
                from: encoder.encode(entry.preference)
            )
            XCTAssertEqual(decoded, entry.preference)
        }

        for command in CommandId.allCases where ![.setAppearanceSystem, .setAppearanceLight, .setAppearanceDark].contains(command) {
            XCTAssertNil(AppearancePreference(commandId: command))
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-domain-session-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sessionURL = tempDir.appendingPathComponent("session.json")
        let store = SessionStore(fileURL: sessionURL)
        let wsID = try XCTUnwrap(WorkspaceID(rawValue: "ws-schema-check"))
        let activeFile = try XCTUnwrap(PersistedActiveFile(path: "/tmp/repo/README.md", verticalScrollOffset: 42.5))
        let workspace = try XCTUnwrap(PersistedWorkspace(id: wsID, rootPath: "/tmp/repo", activeFile: activeFile))
        try store.save(SessionSnapshot(workspaces: [workspace], activeWorkspaceId: wsID))

        let rawData = try Data(contentsOf: sessionURL)
        let rawText = String(decoding: rawData, as: UTF8.self).lowercased()
        XCTAssertFalse(rawText.contains("appearance"))
        let rootObject = try XCTUnwrap(JSONSerialization.jsonObject(with: rawData) as? [String: Any])
        XCTAssertEqual(Set(rootObject.keys), Set(["workspaces", "activeWorkspaceId"]))
        let workspacesArray = try XCTUnwrap(rootObject["workspaces"] as? [[String: Any]])
        XCTAssertEqual(workspacesArray.count, 1)
        XCTAssertEqual(Set(workspacesArray[0].keys), Set(["id", "rootPath", "activeFile"]))
        let activeFileObj = try XCTUnwrap(workspacesArray[0]["activeFile"] as? [String: Any])
        XCTAssertEqual(Set(activeFileObj.keys), Set(["path", "verticalScrollOffset"]))
    }

    func testGalleySignpostsIntervalsAndExecution() {
        XCTAssertEqual(GalleySignposts.subsystem, "com.galley.app")
        XCTAssertEqual(GalleySignposts.category, "Performance")

        XCTAssertEqual(
            GalleySignposts.Interval.allCases.map(\.rawValue),
            [
                "edit -> parse -> layout -> frame",
                "FSEvents -> Worktree diff -> coordinated reload",
                "Cmd+T query -> filter -> rank",
                "Workspace switch -> first interactive frame"
            ]
        )

        let signposts = GalleySignposts.shared
        for interval in GalleySignposts.Interval.allCases {
            let state = signposts.beginInterval(interval)
            signposts.endInterval(interval, state)
        }

        let value = signposts.withInterval(.editToFrame) { 42 }
        XCTAssertEqual(value, 42)

        struct ProbeError: Error {}
        XCTAssertThrowsError(
            try signposts.withInterval(.quickSwitcherRank) { () -> Int in
                throw ProbeError()
            }
        ) { error in
            XCTAssertTrue(error is ProbeError)
        }
    }
}
