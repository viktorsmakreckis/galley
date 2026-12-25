import AppKit
import os
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// Saves that go into the file itself, saves that are refused, and disks that take long to finish.
@MainActor
final class WriteInPlaceTests: FileLifecycleTestCase {
    /// No process has this number, so the next start finds that it has crashed.
    private let crashed = ProcessIdentity(pid: 999_999, startMicroseconds: 1)

    /// `calls` are those for the files of the user, and `callsForCopies` those for the Recovery folder.
    private func makeDesk(
        _ files: [String: String], disk: Disk, calls: DiskCalls = DiskCalls(), callsForCopies: DiskCalls = DiskCalls(),
        watches: Bool = false
    ) throws -> (desk: Desk, recovery: URL) {
        let recovery = FileManager.default.temporaryDirectory.appendingPathComponent("galley-in-place-\(UUID().uuidString)")
        addTeardownBlock {
            disk.isStuck = false
            chmod(recovery.path, 0o700)
            try? FileManager.default.removeItem(at: recovery)
        }
        let desk = try makeDesk(
            files,
            watches: watches,
            recovery: RecoveryStore(folderURL: recovery, process: crashed, disk: callsForCopies),
            documentIO: CoordinatedDocumentIO(disk: calls, flush: disk.flush)
        )
        // Only a write in place asks for a copy here.
        desk.controller.workspaceCoordinator.recovery?.delays = (.seconds(60), .seconds(60))
        return (desk, recovery)
    }

    /// A `.tmp` holds the whole text already, but the next start throws it away.
    private func copies(in folder: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.compactMap { name in
            FileManager.default.contents(atPath: folder.appendingPathComponent(name).path)
                .flatMap { try? JSONDecoder().decode(RecoveryCopy.self, from: $0).text }
        }
    }

    private func inode(_ desk: Desk, _ path: String) -> ino_t {
        var info = stat()
        XCTAssertEqual(stat(desk.url(path).path, &info), 0)
        return info.st_ino
    }

    private func reasons(_ desk: Desk) -> [SaveFailure.Reason]? {
        (desk.errors as? [SaveFailure])?.map(\.reason)
    }

    // MARK: - Writes in place

    /// The file is open in its folder through a link, and alone. It has a second name.
    func testBothNamesAndBothWorkspacesGetTheNewText() async throws {
        let disk = Disk()
        let (desk, recovery) = try makeDesk(["notes/a.md": "old\n"], disk: disk, watches: true)
        try FileManager.default.linkItem(at: desk.url("notes/a.md"), to: desk.url("other.md"))
        try FileManager.default.createSymbolicLink(atPath: desk.url("notes/link.md").path, withDestinationPath: "a.md")
        let before = inode(desk, "notes/a.md")
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/link.md"))
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        _ = try desk.controller.selectWorkspace(atZeroBasedIndex: 0)
        try await letTheWatchersStart(desk)

        for text in ["longer than ", "even longer than "] {
            desk.type(text)
            let new = desk.text
            disk.isStuck = true
            desk.press("s")
            try await waitUntil("never written") { disk.isAsked }
            XCTAssertEqual(try desk.contents("other.md"), new)
            XCTAssertEqual(copies(in: recovery), [new], "kept until the disk is done")
            XCTAssertTrue(desk.controller.isDocumentDirty)
            disk.isStuck = false
            try await waitForSaves(desk)
            XCTAssertFalse(desk.controller.isDocumentDirty)
            for index in [0, 1] {
                _ = try desk.controller.selectWorkspace(atZeroBasedIndex: index)
                try await waitUntil("Workspace \(index)") { desk.text == new }
            }
            _ = try desk.controller.selectWorkspace(atZeroBasedIndex: 0)
        }
        // Long enough for a file that looks unfinished, too.
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(inode(desk, "notes/a.md"), before)
        XCTAssertEqual(inode(desk, "other.md"), before)
        XCTAssertFalse(desk.controller.workspaces.contains { $0.editorInMemory?.conflictBannerState.isVisible == true })
        XCTAssertFalse(desk.controller.workspaces.contains(where: \.isDirty))
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        try await waitUntil("the copy goes away") { self.copies(in: recovery).isEmpty }
    }

    func testAFolderThatMayNotBeWritten() async throws {
        let (desk, recovery) = try makeDesk(notes, disk: Disk())
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("new ")
        XCTAssertEqual(chmod(desk.root.path, 0o555), 0)
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
        XCTAssertEqual(chmod(recovery.path, 0o500), 0)
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "# A\n", "without a copy, the file is not touched")
        guard case .textNotKept? = reasons(desk)?.first else {
            return XCTFail("\(desk.errors)")
        }
        XCTAssertTrue(desk.controller.isDocumentDirty)

        desk.errors = []
        XCTAssertEqual(chmod(recovery.path, 0o700), 0)
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "new # A\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
    }

    func testAWriteInPlaceThatFailsKeepsTheText() async throws {
        let disk = Disk()
        let (desk, recovery) = try makeDesk(notes, disk: disk, watches: true)
        try FileManager.default.linkItem(at: desk.url("notes/a.md"), to: desk.url("other.md"))
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        try await letTheWatchersStart(desk)
        desk.type("new ")
        disk.error = EIO
        desk.press("s")
        try await waitForSaves(desk)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(reasons(desk), [.leftDamaged(isDiskFull: false, isTextKept: true)])
        XCTAssertTrue(desk.controller.isDocumentDirty)
        XCTAssertFalse(desk.editor.conflictBannerState.isVisible, "nobody else changed the file")
        XCTAssertEqual(copies(in: recovery), ["new # A\n"])

        desk.errors = []
        // Knows nothing of a disk that can't flush, and that is no failure.
        disk.error = ENOTSUP
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertEqual(try desk.contents("other.md"), "new # A\n")
        try await waitUntil { self.copies(in: recovery).isEmpty }
    }

    /// It takes all of the text, keeps three bytes, and says so only when the file is closed.
    func testAShareThatIsFullOnlyInTheEnd() async throws {
        let isFull = OSAllocatedUnfairLock(initialState: true)
        var share = DiskCalls()
        share.close = { fd in
            let isFull = isFull.withLock { $0 } && Darwin.fcntl(fd, F_GETFL) & O_ACCMODE != O_RDONLY
            if isFull {
                Darwin.ftruncate(fd, 3)
            }
            Darwin.close(fd)
            return isFull ? ENOSPC : 0
        }
        let (desk, recovery) = try makeDesk(notes, disk: Disk(), calls: share, watches: true)
        try FileManager.default.linkItem(at: desk.url("notes/a.md"), to: desk.url("other.md"))
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        try await letTheWatchersStart(desk)
        desk.type("mine ")
        desk.press("s")
        try await waitForSaves(desk)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(reasons(desk), [.leftDamaged(isDiskFull: true, isTextKept: true)])
        XCTAssertEqual(try desk.contents("other.md"), "min")
        XCTAssertEqual(desk.text, "mine # A\n")
        XCTAssertTrue(desk.controller.isDocumentDirty)
        XCTAssertEqual(copies(in: recovery), ["mine # A\n"])
        XCTAssertFalse(desk.editor.conflictBannerState.isVisible)

        desk.errors = []
        isFull.withLock { $0 = false }
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        XCTAssertEqual(try desk.contents("other.md"), "mine # A\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        try await waitUntil { self.copies(in: recovery).isEmpty }
    }

    func testACopyThatTheDiskRefusesLateStopsTheWrite() async throws {
        let (desk, _) = try makeDesk(notes, disk: Disk(), callsForCopies: .refusingToClose)
        try FileManager.default.linkItem(at: desk.url("notes/a.md"), to: desk.url("other.md"))
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("new ")
        desk.press("s")
        try await waitForSaves(desk)
        guard case .textNotKept? = reasons(desk)?.first else {
            return XCTFail("\(desk.errors)")
        }
        XCTAssertEqual(try desk.contents("other.md"), "# A\n")
        XCTAssertTrue(desk.controller.isDocumentDirty)
    }

    /// Its text is in its own file, and no copy stays.
    func testNoCopyIsPromisedForADocumentWithoutUnsavedText() async throws {
        let (desk, recovery) = try makeDesk(notes, disk: Disk(), calls: .refusingToClose)
        try FileManager.default.linkItem(at: desk.url("notes/b.md"), to: desk.url("other.md"))
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        for text in ["", "typed "] {
            desk.errors = []
            if !text.isEmpty {
                desk.type(text)
            }
            saveCopy(desk, to: "notes/b.md")
            try await waitForSaves(desk)
            try await giveWrongFollowUpsTime()
            XCTAssertEqual(reasons(desk), [.leftDamaged(isDiskFull: true, isTextKept: !text.isEmpty)])
            let message = (desk.errors.first as? SaveFailure)?.recoverySuggestion ?? ""
            XCTAssertEqual(message.contains("a copy is kept"), !copies(in: recovery).isEmpty, message)
            XCTAssertEqual(copies(in: recovery), text.isEmpty ? [] : ["typed # A\n"])
        }
    }

    func testAfterACrashDuringAWriteInPlaceTheTextIsThere() async throws {
        let disk = Disk()
        let (desk, recovery) = try makeDesk(notes, disk: disk)
        let file = desk.url("notes/a.md")
        try FileManager.default.linkItem(at: file, to: desk.url("other.md"))
        _ = try desk.controller.openStandaloneFile(at: file)
        desk.type("all of the new text ")
        disk.isStuck = true
        desk.press("s")
        try await waitUntil { disk.isAsked }
        desk.editor.textView.undoManager?.undo()
        XCTAssertFalse(desk.controller.isDocumentDirty)
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(copies(in: recovery), ["all of the new text # A\n"], "Undo doesn’t end the write")

        let left = recovery.appendingPathExtension("left")
        addTeardownBlock { try? FileManager.default.removeItem(at: left) }
        try FileManager.default.copyItem(at: recovery, to: left)
        try Data("all of the n".utf8).write(to: file)
        let next = try makeDesk(recovery: RecoveryStore(folderURL: left))
        try next.controller.restoreSession()
        try await letTheWatchersStart(next)
        XCTAssertEqual(next.openFiles, ["a.md"])
        XCTAssertEqual(next.text, "all of the new text # A\n")
        XCTAssertTrue(next.controller.isDocumentDirty)
        XCTAssertEqual(try desk.contents("notes/a.md"), "all of the n", "the user decides")
        XCTAssertFalse(next.editor.conflictBannerView.isHidden)

        try desk.controller.workspaceCoordinator.recovery?.leaveForNextStart(without: [])
        XCTAssertEqual(copies(in: recovery), ["# A\n"], "Quit Anyway leaves what is on the page")
    }

    /// What a crash leaves now, opened by the next start. `path` is damaged by then.
    private func restart(_ desk: Desk, _ recovery: URL, damaging path: String? = nil) async throws -> Desk {
        let left = recovery.appendingPathExtension("left-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: left) }
        try FileManager.default.copyItem(at: recovery, to: left)
        if let path {
            try Data("dam".utf8).write(to: desk.url(path))
        }
        let next = try makeDesk(recovery: RecoveryStore(folderURL: left))
        try next.controller.restoreSession()
        try await letTheWatchersStart(next)
        return next
    }

    private func texts(_ desk: Desk) -> [String: String] {
        Dictionary(desk.controller.workspaces.map { ($0.activeFileURL?.lastPathComponent ?? "untitled", $0.text ?? "") }) { $1 }
    }

    /// The write to the former file hangs. The copy it needs is not the one of the text that is typed meanwhile.
    func testTheCopyOfAWriteStaysWhenTheDocumentGoesOnElsewhere() async throws {
        for isInFolder in [false, true] {
            let disk = Disk()
            let (desk, recovery) = try makeDesk(notes, disk: disk)
            let keeper = desk.controller.workspaceCoordinator.recovery!
            try FileManager.default.linkItem(at: desk.url("notes/a.md"), to: desk.url("other.md"))
            _ = isInFolder
                ? try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
                : try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.type("mine ")
            disk.stuckFile = "a.md"
            disk.isStuck = true
            desk.press("s")
            try await waitUntil { disk.isAsked }
            saveCopy(desk, to: "new.md")
            try await waitUntil { desk.controller.workspaces.contains { $0.activeFileURL == desk.url("new.md") && !$0.isDirty } }
            keeper.delays = (.milliseconds(20), .milliseconds(100))
            desk.type("later ")
            var expected = ["a.md": "mine # A\n", "new.md": "later mine # A\n"]
            if isInFolder {
                _ = try desk.controller.selectWorkspace(atZeroBasedIndex: 0)
                try desk.controller.openFile(atRelativePath: "b.md")
                desk.type("beside ")
                expected["b.md"] = "beside # B\n"
            }
            try await waitUntil("\(copies(in: recovery))") { self.copies(in: recovery).sorted() == expected.values.sorted() }

            let next = try await restart(desk, recovery, damaging: "notes/a.md")
            XCTAssertEqual(texts(next), expected, "in a folder: \(isInFolder)")
            XCTAssertTrue(next.controller.workspaces.allSatisfy(\.isDirty))
            let damaged = next.controller.workspaces.first { $0.activeFileURL?.lastPathComponent == "a.md" }
            XCTAssertEqual(damaged?.hasConflict, true, "the user decides about the damaged file")

            try Data("mine # A\n".utf8).write(to: desk.url("notes/a.md"))
            try keeper.leaveForNextStart(without: [])
            let names = try FileManager.default.contentsOfDirectory(atPath: recovery.path)
            XCTAssertTrue(names.allSatisfy { !$0.contains(crashed.text) }, "Quit Anyway leaves them all: \(names)")
            XCTAssertEqual(copies(in: recovery).sorted(), expected.values.sorted())
        }
    }

    func testTheCopyOfAWriteGoesAwayWhenTheWriteEnds() async throws {
        let disk = Disk()
        let (desk, recovery) = try makeDesk(notes, disk: disk)
        try FileManager.default.linkItem(at: desk.url("notes/a.md"), to: desk.url("other.md"))
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("mine ")
        // The disk answers for the first time when the document has another file and other text by now.
        let slow = try await startSlowSave(desk, of: "notes/a.md")
        saveCopy(desk, to: "new.md")
        try await waitUntil { desk.openFiles == ["new.md"] }
        desk.controller.workspaceCoordinator.recovery?.delays = (.milliseconds(20), .milliseconds(100))
        desk.type("later ")
        try await waitUntil { self.copies(in: recovery) == ["later mine # A\n"] }
        disk.stuckFile = "a.md"
        disk.isStuck = true
        slow.letGo()
        try await waitUntil { disk.isAsked }
        XCTAssertEqual(copies(in: recovery).sorted(), ["later mine # A\n", "mine # A\n"], "what is written, not what is typed")
        disk.isStuck = false
        try await waitForSaves(desk)
        try await waitUntil { self.copies(in: recovery) == ["later mine # A\n"] }
        XCTAssertEqual(try desk.contents("other.md"), "mine # A\n")
        desk.press("s")
        try await waitForSaves(desk)
        try await waitUntil { self.copies(in: recovery).isEmpty }
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
    }

    func testACopyForAnotherFileComesBackAsThatFile() async throws {
        let disk = Disk()
        let (desk, recovery) = try makeDesk(notes, disk: disk)
        try FileManager.default.linkItem(at: desk.url("notes/b.md"), to: desk.url("other.md"))
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        disk.isStuck = true
        saveCopy(desk, to: "notes/b.md")
        try await waitUntil { disk.isAsked }
        let next = try await restart(desk, recovery, damaging: "notes/b.md")
        XCTAssertEqual(texts(next), ["b.md": "# A\n"])
        XCTAssertTrue(next.controller.hasDocumentConflict)

        desk.controller.workspaceCoordinator.recovery?.end()
        XCTAssertEqual(copies(in: recovery), ["# A\n"], "the write goes on")
    }

    /// Galley ends when the file has the new text, and before anybody has removed or renewed the copy.
    func testACopyIsNeverOlderThanTheFile() async throws {
        let disk = Disk()
        let (desk, recovery) = try makeDesk(notes, disk: disk)
        let keeper = desk.controller.workspaceCoordinator.recovery!
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        keeper.delays = (.milliseconds(20), .milliseconds(100))
        desk.type("one ")
        try await waitUntil { self.copies(in: recovery) == ["one # A\n"] }
        keeper.delays = (.seconds(60), .seconds(60))
        desk.type("two ")
        disk.isStuck = true
        desk.press("s")
        try await waitUntil { disk.isAsked }
        XCTAssertEqual(try desk.contents("notes/a.md"), "two one # A\n")
        keeper.writer.waitUntilDone()
        XCTAssertEqual(copies(in: recovery), ["two one # A\n"])
        let next = try await restart(desk, recovery)
        XCTAssertEqual(next.text, "two one # A\n")
        XCTAssertFalse(next.controller.hasDocumentConflict)
        XCTAssertFalse(next.controller.isDocumentDirty)
    }

    /// While another file than the document's own is written in place, the document can look saved.
    func testTheCopyStaysUntilTheWriteThatNeedsItHasEnded() async throws {
        let disk = Disk()
        let (desk, recovery) = try makeDesk(notes, disk: disk)
        for name in ["a.md", "b.md"] {
            try FileManager.default.linkItem(at: desk.url("notes/\(name)"), to: desk.url("other \(name)"))
        }
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("typed ")
        disk.isStuck = true
        saveCopy(desk, to: "notes/b.md")
        try await waitUntil { disk.isAsked }
        desk.editor.textView.undoManager?.undo()
        XCTAssertFalse(desk.controller.isDocumentDirty, "its own file has this text")
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(copies(in: recovery), ["typed # A\n"], "Save As and Undo")
        disk.isStuck = false
        try await waitForSaves(desk)
        XCTAssertEqual(desk.openFiles, ["b.md"])
        try await waitUntil("what is unsaved now") { self.copies(in: recovery) == ["# A\n"] }

        disk.stuckFile = "b.md"
        disk.isStuck = true
        desk.press("s")
        try await waitUntil { disk.isAsked }
        saveCopy(desk, to: "new.md")
        try await waitUntil { desk.openFiles == ["new.md"] && !desk.controller.isDocumentDirty }
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(copies(in: recovery), ["# A\n"], "the document has another file by now")
        disk.isStuck = false
        try await waitForSaves(desk)
        try await waitUntil("nothing needs it any more") { self.copies(in: recovery).isEmpty }
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
    }

    func testAFileThatWasLeftDamagedCountsAsKnown() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("galley-damaged-\(UUID().uuidString).md")
        let otherName = file.appendingPathExtension("other")
        addTeardownBlock { [file, otherName].forEach { try? FileManager.default.removeItem(at: $0) } }
        let size = 1_500_000
        try Data(repeating: UInt8(ascii: "o"), count: size).write(to: file)
        try FileManager.default.linkItem(at: file, to: otherName)
        let documentIO = CoordinatedDocumentIO()
        let known = try await documentIO.load(url: file)

        // Every write past this size fails, the one that should bring the old text back too.
        var usual = rlimit()
        XCTAssertEqual(getrlimit(RLIMIT_FSIZE, &usual), 0)
        let handler = signal(SIGXFSZ, SIG_IGN)
        defer {
            setrlimit(RLIMIT_FSIZE, &usual)
            signal(SIGXFSZ, handler)
        }
        let maximum = usual.rlim_max
        do {
            _ = try await documentIO.saveDocument(
                text: String(repeating: "n", count: size),
                metadata: known.metadata,
                to: file,
                replacing: nil,
                keepingText: {
                    var small = rlimit(rlim_cur: 1_000_000, rlim_max: maximum)
                    XCTAssertEqual(setrlimit(RLIMIT_FSIZE, &small), 0)
                }
            )
            XCTFail("saved")
        } catch CoordinatedDocumentIOError.atomicWriteError(.leftDamaged) {}
        let left = FileIdentity.sha256(of: try Data(contentsOf: file))
        XCTAssertEqual(documentIO.syncState(for: file), .dirty(baseInode: known.identity.inode, baseSHA256: left))
        let news = try await documentIO.evaluateExternalChange(at: file)
        XCTAssertEqual(news?.outcome, .echoIgnored)
    }

    // MARK: - Slow disks

    func testASlowDiskHoldsUpNothingElse() async throws {
        let disk = Disk()
        let (desk, _) = try makeDesk(notes.merging(["c.md": "# C\n"]) { $1 }, disk: disk, watches: true)
        let folder = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        _ = try desk.controller.selectWorkspace(atZeroBasedIndex: 0)
        try await letTheWatchersStart(desk)
        desk.type("new ")
        disk.isStuck = true
        desk.press("s")
        try await waitUntil { disk.isAsked }
        XCTAssertEqual(try desk.contents("notes/a.md"), "new # A\n", "the new text has the name before the disk is asked")
        XCTAssertTrue(desk.controller.isDocumentDirty, "it is not saved before the disk is done")

        desk.type("more ")
        try Data("theirs\n".utf8).write(to: desk.url("notes/b.md"))
        try Data("# D\n".utf8).write(to: desk.url("notes/d.md"))
        _ = try desk.controller.selectWorkspace(atZeroBasedIndex: 1)
        try await waitUntil("news about another file") { desk.text == "theirs\n" }
        try await waitUntil("the list of files") { folder.worktreeSnapshot?.relativePaths.contains("d.md") == true }
        XCTAssertEqual(desk.quit(), .terminateLater)
        XCTAssertEqual(desk.replies, [])

        disk.isStuck = false
        try await waitUntil { desk.replies == [false] }
        XCTAssertEqual(desk.questions.map(\.fileName), ["a.md"], "what was typed meanwhile is not saved")
        XCTAssertEqual(folder.text, "more new # A\n")
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
    }

    // MARK: - Rights

    func testAReadOnlyFileIsRefusedAndACopyOfItIsNot() async throws {
        for (mode, flags, reason) in [(0o444, 0, .permissions), (0o644, UF_IMMUTABLE, .locked)]
            as [(mode_t, Int32, AtomicFileWriterError.ReadOnlyReason)]
        {
            let (desk, _) = try makeDesk(notes, disk: Disk())
            let path = desk.url("notes/a.md").path
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.type("new ")
            XCTAssertEqual(chmod(path, mode), 0)
            XCTAssertEqual(chflags(path, UInt32(flags)), 0)
            _ = try await desk.editor.documentIO.evaluateExternalChange(at: desk.url("notes/a.md"))
            desk.press("s")
            try await waitForSaves(desk)
            XCTAssertEqual(chflags(path, 0), 0)
            XCTAssertEqual(reasons(desk), [.readOnly(reason)])
            XCTAssertEqual(try desk.contents("notes/a.md"), "# A\n")
            XCTAssertTrue(desk.controller.isDocumentDirty)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: desk.root.path).sorted(), ["a.md", "b.md"])
        }

        let (desk, _) = try makeDesk(notes, disk: Disk())
        XCTAssertEqual(chmod(desk.url("notes/a.md").path, 0o444), 0)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        for text in ["new ", "again "] {
            desk.type(text)
            saveCopy(desk, to: "mine.md")
            try await waitForSaves(desk)
            desk.type("and ")
            desk.press("s")
            try await waitForSaves(desk)
        }
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        XCTAssertEqual(try desk.contents("mine.md"), "and again and new # A\n")
    }

    func testRightsAreThoseTheFileHasNow() async throws {
        let (desk, _) = try makeDesk(notes, disk: Disk())
        func mode(_ path: String) throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: desk.url(path).path)[.posixPermissions] as? Int
        }
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        XCTAssertEqual(chmod(desk.url("notes/a.md").path, 0o600), 0)
        desk.type("new ")
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try mode("notes/a.md"), 0o600)

        saveCopy(desk, to: "new.md")
        try await waitForSaves(desk)
        XCTAssertEqual(try mode("new.md"), 0o600, "a private text stays private under a new name")

        XCTAssertEqual(chmod(desk.url("notes/b.md").path, 0o640), 0)
        let date = Date(timeIntervalSince1970: 1_577_923_200)
        try FileManager.default.setAttributes([.creationDate: date], ofItemAtPath: desk.url("notes/b.md").path)
        saveCopy(desk, to: "notes/b.md")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/b.md"), "new # A\n")
        XCTAssertEqual(try mode("notes/b.md"), 0o640, "a file that is replaced keeps its own")
        let attributes = try FileManager.default.attributesOfItem(atPath: desk.url("notes/b.md").path)
        XCTAssertEqual(attributes[.creationDate] as? Date, date)
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
    }
}

private extension DiskCalls {
    static var refusingToClose: DiskCalls {
        var disk = DiskCalls()
        disk.close = { fd in
            let isWritten = Darwin.fcntl(fd, F_GETFL) & O_ACCMODE != O_RDONLY
            Darwin.close(fd)
            return isWritten ? ENOSPC : 0
        }
        return disk
    }
}

/// Answers when a save asks the disk to finish.
private final class Disk: @unchecked Sendable {
    private let state = NSCondition()
    private var stuck = false
    private var asked = false
    private var code: Int32 = 0
    private var file: String?

    /// `nil` for all files.
    var stuckFile: String? {
        get { state.withLock { file } }
        set { state.withLock { file = newValue } }
    }

    var isStuck: Bool {
        get { state.withLock { stuck } }
        set {
            state.withLock {
                stuck = newValue
                asked = false
                state.broadcast()
            }
        }
    }

    var isAsked: Bool {
        state.withLock { asked }
    }

    var error: Int32 {
        get { state.withLock { code } }
        set { state.withLock { code = newValue } }
    }

    @Sendable func flush(_ url: URL) throws {
        try state.withLock {
            if file == nil || file == url.lastPathComponent {
                asked = true
                while stuck {
                    state.wait()
                }
            }
            if code != 0 {
                throw AtomicFileWriterError.posixError(operation: "fsync", code: code, path: url.path)
            }
        }
    }
}
