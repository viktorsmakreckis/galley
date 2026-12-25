import AppKit
import GalleyCore
import XCTest
@testable import GalleyApp

/// What belongs to a file besides its bytes. Oracle 5 of docs/v1.2/SPEC.md section 3, for section 1.8.
@MainActor
final class SaveDurabilityOraclesTests: FileLifecycleTestCase {
    /// With recovery, as in the app. Without a copy of the text there, no save writes into the file itself.
    private func makeDeskWithRecovery(_ files: [String: String]) throws -> Desk {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("galley-oracle-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return try makeDesk(files, recovery: RecoveryStore(folderURL: folder))
    }

    private func run(_ tool: String, _ arguments: String...) throws -> String {
        try OracleProcessRunner.run(executable: tool, arguments: arguments).stdout
    }

    /// As `ls` shows them, one rule in a line.
    private func rules(of file: URL) throws -> [String] {
        try run("/bin/ls", "-le", file.path).components(separatedBy: "\n").dropFirst().filter { !$0.isEmpty }
    }

    private func attribute<Value>(_ key: FileAttributeKey, of file: URL) throws -> Value? {
        try FileManager.default.attributesOfItem(atPath: file.path)[key] as? Value
    }

    private func change(_ old: String, to new: String, on desk: Desk) async throws {
        desk.editor.setSelection((desk.text as NSString).range(of: old))
        desk.typeKeys(new)
        desk.press("s")
        try await waitForSaves(desk)
    }

    func testOracle5DatesAndAccessRulesSurviveASave() async throws {
        let desk = try makeDeskWithRecovery(["notes/a.md": "one two\n"])
        let file = desk.url("notes/a.md")
        let created = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: file.path)
        _ = try desk.controller.openStandaloneFile(at: file)
        // Somebody changes both while the file is open, and the save has to keep what the file has now.
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        _ = try run("/bin/chmod", "+a", "everyone allow read,readattr", file.path)
        let before = try rules(of: file)
        XCTAssertEqual(before.count, 1)

        for (old, new) in [("one", "three"), ("two", "four")] {
            try await change(old, to: new, on: desk)
            XCTAssertEqual(try attribute(.creationDate, of: file), created, "the creation date after \(new)")
            XCTAssertEqual(try attribute(.posixPermissions, of: file), 0o640, "the permissions after \(new)")
            XCTAssertEqual(try rules(of: file), before, "the access rules after \(new)")
        }
        XCTAssertEqual(try desk.contents("notes/a.md"), "three four\n")
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
    }

    func testOracle5BothNamesOfAFileShowTheSavedText() async throws {
        let desk = try makeDeskWithRecovery(["notes/a.md": "one two\n"])
        let (file, second) = (desk.url("notes/a.md"), desk.url("second.md"))
        try FileManager.default.linkItem(at: file, to: second)
        let number: Int? = try attribute(.systemFileNumber, of: file)
        _ = try desk.controller.openStandaloneFile(at: file)
        for (old, new) in [("one", "a much longer word"), ("a much longer word", "x")] {
            try await change(old, to: new, on: desk)
            XCTAssertEqual(try desk.contents("notes/a.md"), "\(new) two\n")
            XCTAssertEqual(try desk.contents("second.md"), "\(new) two\n", "the second name still has the old text")
            XCTAssertEqual(try attribute(.systemFileNumber, of: file), number)
        }
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
    }

    func testOracle5AFileInAFolderWithoutWritePermissionCanBeSaved() async throws {
        let desk = try makeDeskWithRecovery(["notes/a.md": "one two\n"])
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        let folder = desk.root.path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        try await change("one", to: "three", on: desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "three two\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
    }

    func testOracle5AReadOnlyFileIsRefusedWithAReason() async throws {
        let desk = try makeDeskWithRecovery(["notes/a.md": "one two\n"])
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: desk.url("notes/a.md").path)
        try await change("one", to: "three", on: desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "one two\n", "a read-only file was overwritten")
        XCTAssertEqual(desk.text, "three two\n")
        XCTAssertTrue(desk.controller.isDocumentDirty)
        let reasons = desk.errors.map { ($0 as? LocalizedError)?.recoverySuggestion ?? "" }
        XCTAssertEqual(reasons.map { $0.hasPrefix("You can only read this file") }, [true], "\(reasons)")
    }
}
