import Darwin
import Foundation
import XCTest
@testable import GalleyCore

/// What belongs to a file besides its text, and what a save does when it can't put a new file in its place.
final class SaveDurabilityTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-durability-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        run("/usr/bin/chflags", "-R", "nouchg", folder.path)
        run("/bin/chmod", "-RN", folder.path)
        run("/bin/chmod", "-R", "u+rwX", folder.path)
        try FileManager.default.removeItem(at: folder)
    }

    // MARK: - What a new file takes over

    func testANewFileTakesOverWhatBelongsToTheOldOne() throws {
        let file = try makeFile("a.md", "old")
        let group = try XCTUnwrap(ownGroups().first { $0 != info(file).st_gid }, "the user is in one group only")
        XCTAssertEqual(chown(file.path, uid_t.max, group), 0)
        XCTAssertEqual(chmod(file.path, 0o640), 0)
        run("/usr/bin/xattr", "-w", "com.apple.metadata:_kMDItemUserTags", "Red", file.path)
        run("/bin/chmod", "+a", "group:everyone allow read,readattr", file.path)
        let rules = accessRules(file)
        XCTAssertFalse(rules.isEmpty)

        // In 2020, and in 2100, because a wrong clock or an archive can leave any date.
        for date in [timespec(tv_sec: 1_577_923_200, tv_nsec: 5), timespec(tv_sec: 4_102_444_800, tv_nsec: 0)] {
            setCreationDate(of: file, to: date)
            let before = info(file)
            let result = try AtomicFileWriter.write(Data("new".utf8), to: file)
            let after = info(file)
            XCTAssertEqual(try text(file), "new")
            XCTAssertNotEqual(after.st_ino, before.st_ino)
            XCTAssertEqual(after.st_birthtimespec.tv_sec, date.tv_sec)
            XCTAssertEqual(after.st_birthtimespec.tv_nsec, date.tv_nsec)
            XCTAssertLessThan(abs(after.st_mtimespec.tv_sec - time(nil)), 60)
            XCTAssertEqual(after.st_gid, group)
            XCTAssertEqual(after.st_mode & 0o7777, 0o640)
            XCTAssertEqual(result.posixPermissions, 0o640)
            XCTAssertEqual(accessRules(file), rules)
            XCTAssertEqual(getxattr(file.path, "com.apple.metadata:_kMDItemUserTags", nil, 0, 0, 0), 3)
        }
        XCTAssertEqual(try names(), ["a.md"])
    }

    func testTheRulesOfTheFolderAreForNewFilesOnly() throws {
        let old = try makeFile("old.md", "old")
        // Forbids to rename and to delete what is made in the folder from now on.
        run("/bin/chmod", "+a", "group:everyone deny delete,file_inherit", folder.path)
        _ = try AtomicFileWriter.write(Data("new".utf8), to: old)
        XCTAssertEqual(try text(old), "new")
        XCTAssertEqual(accessRules(old), "")

        let new = folder.appendingPathComponent("new.md")
        _ = try AtomicFileWriter.write(Data("first".utf8), to: new, replacing: ReplaceableFile(path: new.path))
        XCTAssertEqual(try text(new), "first")
        XCTAssertTrue(accessRules(new).contains("deny"), accessRules(new))
        XCTAssertEqual(try names(), ["new.md", "old.md"])
    }

    // MARK: - Files that stay as they are

    func testAFileThatMayNotBeWrittenStaysAsItIs() throws {
        let cases: [(name: String, forbid: [String], reason: AtomicFileWriterError.ReadOnlyReason)] = [
            ("mode", ["/bin/chmod", "444"], .permissions),
            ("rules", ["/bin/chmod", "+a", "group:everyone deny write"], .permissions),
            ("locked", ["/usr/bin/chflags", "uchg"], .locked)
        ]
        for (name, forbid, reason) in cases {
            let file = try makeFile("\(name).md", "old")
            run(forbid[0], Array(forbid.dropFirst()) + [file.path])
            let inode = info(file).st_ino
            let refused = AtomicFileWriterError.readOnly(path: file.path, reason: reason)
            XCTAssertThrowsError(try AtomicFileWriter.write(Data("new".utf8), to: file), name) {
                XCTAssertEqual($0 as? AtomicFileWriterError, refused, name)
            }
            XCTAssertThrowsError(try AtomicFileWriter.writeInPlace(Data("new".utf8), to: file), name) {
                XCTAssertEqual($0 as? AtomicFileWriterError, refused, name)
            }
            XCTAssertEqual(try text(file), "old", name)
            XCTAssertEqual(info(file).st_ino, inode, name)
        }

        let file = try makeFile("allowed.md", "old")
        XCTAssertEqual(chmod(file.path, 0o444), 0)
        run("/bin/chmod", "+a", "user:\(NSUserName()) allow write,append", file.path)
        _ = try AtomicFileWriter.write(Data("new".utf8), to: file)
        XCTAssertEqual(try text(file), "new", "the mode says no, and a rule says yes")
        XCTAssertEqual(info(file).st_mode & 0o7777, 0o444)
        XCTAssertEqual(try names(), ["allowed.md", "locked.md", "mode.md", "rules.md"])
    }

    // MARK: - Writes in place

    func testWhatWouldBeLostByANewFileIsWrittenInPlace() throws {
        let other = folder.appendingPathComponent("other name.md")
        let sub = folder.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let cases: [(name: String, prepare: (URL) throws -> Void)] = [
            ("hard link", { try FileManager.default.linkItem(at: $0, to: other) }),
            ("rule against deleting", { self.run("/bin/chmod", "+a", "group:everyone deny delete", $0.path) }),
            ("read-only folder", { _ in chmod(sub.path, 0o555) })
        ]
        for (name, prepare) in cases {
            let file = try makeFile("sub/\(name).md", "old text")
            setCreationDate(of: file, to: timespec(tv_sec: 1_577_923_200, tv_nsec: 0))
            try prepare(file)
            let before = info(file)
            let rules = accessRules(file)
            XCTAssertThrowsError(try AtomicFileWriter.write(Data("new".utf8), to: file), name) {
                XCTAssertEqual($0 as? AtomicFileWriterError, .needsWriteInPlace(path: file.path), name)
            }
            XCTAssertEqual(try text(file), "old text", "\(name): nothing happens before the text is safe")

            for new in ["short", "", "a much longer text than before\n"] {
                let result = try AtomicFileWriter.writeInPlace(Data(new.utf8), to: file)
                XCTAssertEqual(try text(file), new, name)
                XCTAssertEqual(result.identity, FileIdentity(inode: before.st_ino, sha256: FileIdentity.sha256(of: Data(new.utf8))))
            }
            XCTAssertEqual(info(file).st_ino, before.st_ino, name)
            XCTAssertEqual(info(file).st_birthtimespec.tv_sec, 1_577_923_200, name)
            XCTAssertEqual(accessRules(file), rules, name)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sub.path).filter { $0.hasPrefix(".") }, [], name)
        }
        XCTAssertEqual(try text(other), "a much longer text than before\n")
    }

    func testAWriteInPlaceSparesAFileThatChangedMeanwhile() throws {
        let file = try makeFile("a.md", "old")
        let known = ReplaceableFile(path: file.path)
        for theirs in ["old and more", "ol", "OLD"] {
            try Data(theirs.utf8).write(to: file)
            XCTAssertThrowsError(try AtomicFileWriter.writeInPlace(Data("mine".utf8), to: file, replacing: known)) {
                XCTAssertEqual($0 as? AtomicFileWriterError, .targetChanged(path: file.path))
            }
            XCTAssertEqual(try text(file), theirs)
        }

        // After the last look, another app puts a file of its own at the path.
        let replaceIt = { (_: FileIdentity) in try! Data("theirs".utf8).write(to: file, options: .atomic) }
        XCTAssertThrowsError(
            try AtomicFileWriter.writeInPlace(
                Data("mine".utf8), to: file, replacing: ReplaceableFile(path: file.path), beforeWriting: replaceIt
            )
        ) { XCTAssertEqual($0 as? AtomicFileWriterError, .targetChanged(path: file.path)) }
        XCTAssertEqual(try text(file), "theirs")

        let deleteIt = { (_: FileIdentity) in try! FileManager.default.removeItem(at: file) }
        XCTAssertThrowsError(
            try AtomicFileWriter.writeInPlace(Data("mine".utf8), to: file, beforeWriting: deleteIt)
        ) { XCTAssertEqual($0 as? AtomicFileWriterError, .targetMissing(path: file.path)) }
    }

    func testAFullDiskAndADiskThatGoesAwayDuringAWriteInPlace() throws {
        let volume = folder.appendingPathComponent("volume", isDirectory: true)
        let image = folder.appendingPathComponent("volume.dmg").path
        try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)
        let attach = ["attach", "-quiet", "-nobrowse", "-mountpoint", volume.path, image]
        try XCTSkipUnless(
            run("/usr/bin/hdiutil", "create", "-quiet", "-size", "8m", "-fs", "HFS+", "-volname", "Galley", image)
                && run("/usr/bin/hdiutil", attach),
            "no disk image here"
        )
        defer { run("/usr/bin/hdiutil", "detach", "-quiet", "-force", volume.path) }
        let file = volume.appendingPathComponent("a.md")
        let old = Data(repeating: UInt8(ascii: "o"), count: 100_000)
        try old.write(to: file)
        let filler = volume.appendingPathComponent("filler")
        FileManager.default.createFile(atPath: filler.path, contents: nil)
        let fd = open(filler.path, O_WRONLY)
        for size in [65_536, 512] {
            let bytes = [UInt8](repeating: 1, count: size)
            while Darwin.write(fd, bytes, size) == size {}
        }
        close(fd)

        XCTAssertThrowsError(
            try AtomicFileWriter.writeInPlace(Data(repeating: UInt8(ascii: "n"), count: 900_000), to: file)
        ) { XCTAssertEqual($0 as? AtomicFileWriterError, .posixError(operation: "write", code: ENOSPC, path: file.path)) }
        XCTAssertEqual(try Data(contentsOf: file), old, "a full disk doesn't cost the old text")
        let short = Data(repeating: UInt8(ascii: "s"), count: 90_000)
        _ = try AtomicFileWriter.writeInPlace(short, to: file)
        XCTAssertEqual(try Data(contentsOf: file), short, "what needs no room can be saved")

        var known = ReplaceableFile()
        known.addKnownVersion(sha256: FileIdentity.sha256(of: short))
        XCTAssertThrowsError(
            try AtomicFileWriter.writeInPlace(short + Data("more".utf8), to: file, replacing: known) { _ in
                XCTAssertTrue(self.run("/usr/bin/hdiutil", "detach", "-quiet", "-force", volume.path))
            }
        ) { XCTAssertEqual($0 as? AtomicFileWriterError, .posixError(operation: "write", code: EIO, path: file.path)) }
        XCTAssertThrowsError(try AtomicFileWriter.write(old, to: file, replacing: known)) {
            XCTAssertEqual($0 as? AtomicFileWriterError, .targetMissing(path: file.path))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: volume.path), [], "nothing is written where the disk was")

        XCTAssertTrue(run("/usr/bin/hdiutil", attach))
        XCTAssertEqual(try Data(contentsOf: file), short)
        XCTAssertThrowsError(
            try AtomicFileWriter.writeInPlace(Data(short.reversed().dropLast(9)), to: file, replacing: known) { _ in
                XCTAssertTrue(self.run("/usr/bin/hdiutil", "detach", "-quiet", "-force", volume.path))
            }
        ) { XCTAssertEqual($0 as? AtomicFileWriterError, .leftDamaged(path: file.path), "nobody knows what is there") }
    }

    // MARK: - Helpers

    private func makeFile(_ name: String, _ text: String) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: file)
        return URL(fileURLWithPath: file.path)
    }

    private func text(_ file: URL) throws -> String {
        try String(contentsOf: file, encoding: .utf8)
    }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    private func info(_ file: URL) -> stat {
        var info = stat()
        XCTAssertEqual(lstat(file.path, &info), 0)
        return info
    }

    private func ownGroups() -> [gid_t] {
        var groups = [gid_t](repeating: 0, count: Int(NGROUPS_MAX))
        let count = getgroups(Int32(groups.count), &groups)
        return Array(groups.prefix(Int(max(count, 0))))
    }

    private func setCreationDate(of file: URL, to date: timespec) {
        var date = date
        var attributes = attrlist()
        attributes.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        XCTAssertEqual(setattrlist(file.path, &attributes, &date, MemoryLayout<timespec>.size, 0), 0)
    }

    private func accessRules(_ file: URL) -> String {
        guard let list = acl_get_link_np(file.path, ACL_TYPE_EXTENDED) else {
            return ""
        }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        guard let text = acl_to_text(list, nil) else {
            return ""
        }
        defer { acl_free(text) }
        return String(cString: text)
    }

    @discardableResult
    private func run(_ tool: String, _ arguments: String...) -> Bool {
        run(tool, arguments)
    }

    @discardableResult
    private func run(_ tool: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
