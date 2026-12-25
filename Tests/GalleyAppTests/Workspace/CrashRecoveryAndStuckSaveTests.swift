import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
final class CrashRecoveryAndStuckSaveTests: FileLifecycleTestCase {
    /// No process has this number, so the next start finds that it has crashed.
    private let crashed = ProcessIdentity(pid: 999_999, startMicroseconds: 1)

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("galley-crash-\(UUID().uuidString)")
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        return folder
    }

    private func makeDesk(_ files: [String: String], in folder: URL, warmCapacity: Int = 6) throws -> Desk {
        let desk = try makeDesk(files, warmCapacity: warmCapacity, recovery: RecoveryStore(folderURL: folder, process: crashed))
        keeper(of: desk).delays = (.milliseconds(60), .milliseconds(400))
        return desk
    }

    private func keeper(of desk: Desk) -> RecoveryKeeper {
        desk.controller.workspaceCoordinator.recovery!
    }

    private func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    /// What the copies in `folder` hold, without taking them over.
    private func copies(in folder: URL) -> [RecoveryCopy] {
        names(in: folder).filter { $0.hasSuffix(".json") }.compactMap { name in
            let data = FileManager.default.contents(atPath: folder.appendingPathComponent(name).path)
            return data.flatMap { try? JSONDecoder().decode(RecoveryCopy.self, from: $0) }
        }
    }

    private func texts(in folder: URL) -> [String] {
        copies(in: folder).map(\.text).sorted()
    }

    /// Waits until the copies hold what is unsaved now, and starts Galley on what a crash would leave.
    private func crashAndRestart(
        _ desk: Desk,
        _ folder: URL,
        expecting unsaved: [String],
        watches: Bool = false,
        line: UInt = #line,
        configure: (Desk) -> Void = { _ in }
    ) async throws -> (desk: Desk, folder: URL) {
        try await waitUntil("not written", line: line) { self.texts(in: folder) == unsaved.sorted() }
        let left = try makeFolder()
        try FileManager.default.copyItem(at: folder, to: left)
        // This process goes on in the test.
        for name in names(in: left) {
            let oldName = name.replacingOccurrences(of: ProcessIdentity.current.text, with: crashed.text)
            try FileManager.default.moveItem(at: left.appendingPathComponent(name), to: left.appendingPathComponent(oldName))
        }
        try desk.controller.saveSession()
        let next = try makeDesk(watches: watches, recovery: RecoveryStore(folderURL: left))
        try FileManager.default.copyItem(at: desk.url("session.json"), to: next.url("session.json"))
        configure(next)
        try next.controller.restoreSession()
        if watches {
            try await letTheWatchersStart(next)
        }
        return (next, left)
    }

    private func bar(_ desk: Desk) -> NoticeBannerView {
        (desk.editor.scrollView as! GalleyEditorScrollView).recoveryBannerView
    }

    private func clickBar(_ title: String, _ desk: Desk, line: UInt = #line) throws {
        try XCTUnwrap(bar(desk).buttons.first { $0.title == title }, line: line).performClick(nil)
    }

    private func undo(_ desk: Desk) {
        desk.editor.undoManager(for: desk.editor.textView)?.undo()
    }

    private let unsavedText = "Galley closed unexpectedly. This text was not saved."

    // MARK: - When a copy is written and removed

    func testTheTextIsWrittenAfterAPauseAndWhileTypingGoesOn() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("x")
        XCTAssertEqual(names(in: folder), [], "a key never waits for the disk")
        try await waitUntil { self.texts(in: folder) == ["x# A\n"] }

        keeper(of: desk).delays = (.milliseconds(300), .milliseconds(600))
        let start = ContinuousClock.now
        while texts(in: folder) == ["x# A\n"], ContinuousClock.now - start < .seconds(3) {
            desk.type("y")
            try await Task.sleep(for: .milliseconds(20))
        }
        let time = ContinuousClock.now - start
        XCTAssertGreaterThan(time, .milliseconds(500), "typing puts it off")
        XCTAssertLessThan(time, .seconds(2), "but not for ever")
        XCTAssertEqual(try desk.contents("notes/a.md"), "# A\n")
        let copy = try XCTUnwrap(copies(in: folder).first)
        XCTAssertEqual(copy.baseSHA256, FileIdentity.sha256(of: Data("# A\n".utf8)))
    }

    func testASuggestionIsNoTextToRecoverOrToAskAbout() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(["notes/a.md": "", "notes/b.md": "b\n"], in: folder, warmCapacity: 1)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.typeKeys("The we")
        desk.editor.textView.predict("ather")
        try await waitUntil("not written") { self.texts(in: folder) == ["The we"] }
        XCTAssertEqual(desk.text, "The weather", "a copy in the background leaves the suggestion alone")
        let session = try XCTUnwrap(desk.controller.workspaces.first { $0.activeFileURL == desk.url("notes/a.md") })
        XCTAssertEqual(session.text, "The we")

        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        XCTAssertNil(session.warmStack)
        XCTAssertEqual(session.text, "The we")
        _ = try desk.controller.selectWorkspace(id: session.id)
        XCTAssertEqual(desk.text, "The we")
        desk.typeKeys("ek")
        XCTAssertEqual(desk.text, "The week")
        try await waitUntil("not written") { self.texts(in: folder) == ["The week"] }
    }

    func testTheDelays() throws {
        let desk = try makeDesk(recovery: RecoveryStore(folderURL: makeFolder()))
        XCTAssertEqual(keeper(of: desk).delays.pause, .seconds(2))
        XCTAssertEqual(keeper(of: desk).delays.typing, .seconds(10))
        XCTAssertEqual(keeper(of: desk).timeToStart, .seconds(30))
    }

    func testACopyGoesAwayWithWhatIsUnsaved() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        let file = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        func edit(_ text: String) async throws {
            desk.type(text)
            try await waitUntil("written") { self.texts(in: folder) == [desk.text] }
        }

        try await edit("saved ")
        desk.press("s")
        try await waitUntil("save") { self.texts(in: folder) == [] }

        try await edit("undone ")
        undo(desk)
        try await waitUntil("Undo") { self.texts(in: folder) == [] }

        try await edit("reloaded ")
        _ = try await desk.editor.reloadFromDisk()
        try await waitUntil("Reload") { self.texts(in: folder) == [] }
        undo(desk)
        XCTAssertTrue(file.isDirty)
        try await waitUntil("Undo of a reload") { self.texts(in: folder) == ["reloaded saved # A\n"] }

        desk.answers = [.discard]
        desk.press("w")
        try await waitUntil("Don’t Save") { self.texts(in: folder) == [] }

        desk.press("n")
        try await edit("note")
        undo(desk)
        try await waitUntil("an empty note") { self.texts(in: folder) == [] }
        try await edit("note")
        desk.saveTo = desk.url("notes/new.md")
        desk.press("s")
        try await waitUntil("first save") { self.texts(in: folder) == [] }
        XCTAssertEqual(try desk.contents("notes/new.md"), "note")
    }

    func testTextThatLeavesTheScreenOrTheMemoryKeepsItsCopy() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder, warmCapacity: 1)
        let first = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("a ")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        XCTAssertTrue(first.isDehydrated)
        desk.type("b ")
        try await waitUntil { self.texts(in: folder) == ["a # A\n", "b # B\n"] }
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(texts(in: folder), ["a # A\n", "b # B\n"])
        let (next, _) = try await crashAndRestart(desk, folder, expecting: ["a # A\n", "b # B\n"])
        XCTAssertEqual(next.text, "b # B\n")
    }

    func testAFolderThatCannotBeWrittenIsNoReasonToStop() async throws {
        let folder = try makeFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        let desk = try makeDesk(notes, in: folder)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("x")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(desk.text, "x# A\n")
        XCTAssertTrue(desk.errors.isEmpty)
        XCTAssertNil(desk.controller.window?.attachedSheet)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        desk.controller.workspaceCoordinator.sessionDidChange()
        try await waitUntil("the same text is tried again") { self.texts(in: folder) == ["x# A\n"] }
    }

    func testGoingToTheBackgroundWritesAtOnceAndAQuitLeavesNothing() async throws {
        let desk = try makeDesk(notes)
        let folder = try makeFolder()
        let delegate = try launch(["--open", desk.url("notes/a.md").path, "--recovery-dir", folder.path], on: desk)
        let controller = try XCTUnwrap(delegate.windowController)
        XCTAssertEqual(names(in: folder).count, 1, "the note of the start")
        controller.editorController.textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        delegate.applicationDidResignActive(Notification(name: NSApplication.didResignActiveNotification))
        let start = ContinuousClock.now
        try await waitUntil { self.texts(in: folder) == ["x# A\n"] }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))

        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        XCTAssertEqual(names(in: folder), [])
        XCTAssertEqual(try desk.contents("notes/a.md"), "# A\n")
    }

    // MARK: - The next start

    func testAFileAndANoteComeBackAndTheFileKeepsItsBytes() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(["notes/a.md": "# A\n", "notes/b.md": "# B\n", "c.md": "# C\n"], in: folder)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/b.md"))
        desk.type("folder ")
        desk.press("n")
        desk.type("note 😀")
        _ = try desk.controller.openStandaloneFile(at: desk.url("c.md"))

        let unsaved = ["folder # B\n", "note 😀"]
        let (next, left) = try await crashAndRestart(desk, folder, expecting: unsaved)
        XCTAssertEqual(next.openFiles, ["b.md", "c.md", "untitled"])
        XCTAssertEqual(next.text, "note 😀", "the text that was typed last is on screen")
        XCTAssertEqual(next.editor.textView.selectedRange(), NSRange(location: 7, length: 0))
        XCTAssertEqual(bar(next).label.stringValue, unsavedText)
        XCTAssertFalse(bar(next).isHidden)
        let folderWorkspace = next.controller.workspaces[0]
        XCTAssertEqual(folderWorkspace.kind.canonicalRootPath, desk.controller.workspaces[0].kind.canonicalRootPath)
        XCTAssertEqual(folderWorkspace.id, desk.controller.workspaces[0].id)
        try await waitUntil { folderWorkspace.worktreeSnapshot?.relativePaths == ["a.md", "b.md"] }
        XCTAssertEqual(folderWorkspace.activeRelativePath, "b.md")
        XCTAssertEqual(try desk.contents("notes/b.md"), "# B\n")

        XCTAssertEqual(next.quit(), .terminateCancel)
        XCTAssertEqual(next.questions.map(\.fileName), [nil])
        next.questions = []
        next.answers = [.discard]
        XCTAssertEqual(next.quit(), .terminateNow)
        XCTAssertEqual(next.questions.map(\.fileName), [nil, "b.md"], "a Workspace nobody has looked at is asked about too")
        keeper(of: next).end()
        XCTAssertEqual(names(in: left), [])
        XCTAssertEqual(try desk.contents("notes/b.md"), "# B\n")
    }

    func testRecoveredTextOutlivesAnotherCrashAndCanBeSaved() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("once ")
        let (second, left) = try await crashAndRestart(desk, folder, expecting: ["once # A\n"])
        let (third, _) = try await crashAndRestart(second, left, expecting: ["once # A\n"])
        XCTAssertEqual(third.controller.workspaces.count, 1)
        second.press("s")
        try await waitForSaves(second)
        XCTAssertTrue(second.errors.isEmpty)
        XCTAssertEqual(try desk.contents("notes/a.md"), "once # A\n")
        XCTAssertTrue(bar(second).isHidden)
        try await waitUntil { self.names(in: left) == [] }
    }

    func testDamagedBytesComeBackAfterACrash() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk([:], in: folder)
        let everyBadByte = Data(UInt8(0x80)...0xFF)
        let file = Data(String(repeating: "ā", count: 200).utf8) + Data("\r\nold\n".utf8) + everyBadByte + Data("\n".utf8)
        try file.write(to: desk.url("notes/a.md"))
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.editor.setSelection((desk.text as NSString).range(of: "old"))
        desk.typeKeys("new")
        let (next, _) = try await crashAndRestart(desk, folder, expecting: [desk.text])
        XCTAssertEqual(next.text, desk.text)
        next.press("s")
        try await waitForSaves(next)
        let expected = Data(String(repeating: "ā", count: 200).utf8) + Data("\r\nnew\n".utf8) + everyBadByte + Data("\n".utf8)
        XCTAssertEqual(try Data(contentsOf: desk.url("notes/a.md")), expected)
        XCTAssertTrue(next.errors.isEmpty, "\(next.errors)")
    }

    func testKeepOnlyClosesTheBar() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("x")
        let (next, left) = try await crashAndRestart(desk, folder, expecting: ["x# A\n"])
        XCTAssertEqual(bar(next).buttons.map(\.title), ["Keep", "Discard"])
        try clickBar("Keep", next)
        XCTAssertTrue(bar(next).isHidden)
        XCTAssertTrue(next.controller.isDocumentDirty)
        XCTAssertEqual(next.text, "x# A\n")
        XCTAssertEqual(texts(in: left), ["x# A\n"])
    }

    func testDiscardIsOneUndoStep() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("x")
        desk.press("n")
        desk.type("note")
        let (next, left) = try await crashAndRestart(desk, folder, expecting: ["x# A\n", "note"])
        keeper(of: next).delays = (.milliseconds(60), .milliseconds(400))

        XCTAssertEqual(next.text, "note")
        next.editor.setSelection(NSRange(location: 4, length: 0))
        next.typeKeys("!")
        XCTAssertEqual(next.text, "note!")
        try clickBar("Discard", next)
        // The click ends its undo group.
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(next.text, "")
        XCTAssertTrue(bar(next).isHidden)
        XCTAssertFalse(next.controller.isDocumentDirty)
        try await waitUntil { self.texts(in: left) == ["x# A\n"] }
        undo(next)
        XCTAssertEqual(next.text, "note!", "one step")
        XCTAssertTrue(next.controller.isDocumentDirty)
        try await waitUntil { self.texts(in: left) == ["note!", "x# A\n"] }
        undo(next)
        XCTAssertEqual(next.text, "note")
        XCTAssertTrue(next.controller.isDocumentDirty, "without any edit left, this text is still saved nowhere")
        XCTAssertEqual(next.controller.workspaces.last?.isDirty, true)

        _ = try next.controller.selectWorkspace(atZeroBasedIndex: 0)
        XCTAssertEqual(next.text, "x# A\n")
        XCTAssertFalse(bar(next).isHidden)
        try clickBar("Discard", next)
        try await waitUntil { next.text == "# A\n" }
        XCTAssertFalse(next.controller.isDocumentDirty)
        XCTAssertTrue(bar(next).isHidden)
        undo(next)
        XCTAssertEqual(next.text, "x# A\n")
        XCTAssertTrue(next.controller.isDocumentDirty)
        XCTAssertTrue(next.errors.isEmpty)
    }

    func testAFileThatChangedSinceShowsTheUsualQuestion() async throws {
        for hadConflict in [false, true] {
            let folder = try makeFolder()
            let desk = try makeDesk(notes, in: folder)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.type("mine ")
            let theirs = Data("theirs\n".utf8)
            try theirs.write(to: desk.url("notes/a.md"))
            if hadConflict {
                desk.editor.showVersionOnDisk(try GalleyEditorController.read(desk.url("notes/a.md")))
                XCTAssertTrue(desk.controller.hasDocumentConflict)
            }
            let (next, _) = try await crashAndRestart(desk, folder, expecting: ["mine # A\n"])
            XCTAssertTrue(next.controller.hasDocumentConflict)
            XCTAssertFalse(next.editor.conflictBannerView.isHidden)
            XCTAssertTrue(bar(next).isHidden)
            XCTAssertEqual(next.text, "mine # A\n")
            next.press("s")
            try await waitUntil { !next.errors.isEmpty }
            XCTAssertEqual(try Data(contentsOf: desk.url("notes/a.md")), theirs)
        }
    }

    func testASaveThatGotThroughAfterAllIsNoUnsavedText() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("x")
        try await waitUntil { self.texts(in: folder) == ["x# A\n"] }
        try Data("x# A\n".utf8).write(to: desk.url("notes/a.md"))
        let (next, left) = try await crashAndRestart(desk, folder, expecting: ["x# A\n"])
        XCTAssertFalse(next.controller.isDocumentDirty)
        XCTAssertFalse(next.controller.hasDocumentConflict)
        XCTAssertTrue(bar(next).isHidden)
        try await waitUntil { self.names(in: left) == [] }
    }

    func testAWorkspaceThatIsNotInTheListIsAddedAgain() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        let session = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.type("x")
        try await waitUntil { self.texts(in: folder) == ["x# A\n"] }
        let next = try makeDesk(recovery: RecoveryStore(folderURL: folder))
        try next.controller.restoreSession()
        XCTAssertEqual(next.controller.workspaces.map(\.kind.canonicalRootPath), [session.kind.canonicalRootPath])
        XCTAssertEqual(next.controller.workspaces.map(\.id), [session.id])
        try await waitUntil { next.controller.worktreeSnapshot?.relativePaths == ["a.md", "b.md"] }
        XCTAssertEqual(next.text, "x# A\n")
    }

    func testTextsForOneFileNeverReplaceEachOther() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes)
        let path = desk.url("notes/a.md").path
        let store = RecoveryStore(folderURL: folder, process: crashed)
        let origin = RecoveryCopy.Workspace(id: WorkspaceID(), rootPath: desk.root.path)
        for (second, text) in ["third", "second", "second", "first"].enumerated() {
            let copy = RecoveryCopy(
                id: UUID(),
                text: text,
                filePath: path,
                baseSHA256: FileIdentity.sha256(of: Data("# A\n".utf8)),
                metadata: DocumentMetadata(),
                workspace: origin,
                date: Date(timeIntervalSince1970: Double(second))
            )
            try store.write(copy)
        }
        let next = try makeDesk(recovery: RecoveryStore(folderURL: folder))
        try next.controller.restoreSession()
        XCTAssertEqual(next.controller.workspaces.map(\.text), ["first", "second", "third"])
        XCTAssertEqual(next.openFiles, ["a.md", "a.md", "untitled"])
        XCTAssertEqual(next.controller.workspaces.map(\.isDirty), [true, true, true])
        XCTAssertEqual(next.controller.workspaces.last?.untitledOriginFolder?.lastPathComponent, "notes")
        try await waitUntil { self.names(in: folder).count == 3 }
    }

    /// A dead disk can be the reason why Galley was ended.
    func testTextIsThereBeforeItsDiskAnswers() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("mine ")
        try await waitUntil { self.texts(in: folder) == ["mine # A\n"] }
        try Data("theirs\n".utf8).write(to: desk.url("notes/a.md"))
        let disk = DispatchSemaphore(value: 0)
        let start = ContinuousClock.now
        let (next, _) = try await crashAndRestart(desk, folder, expecting: ["mine # A\n"]) { next in
            next.controller.workspaceCoordinator.readContents = {
                disk.wait()
                return WorkspaceContents.read($0, as: $1)
            }
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
        XCTAssertEqual(next.text, "mine # A\n")
        XCTAssertFalse(bar(next).isHidden)
        disk.signal()
        try await waitUntil { next.controller.hasDocumentConflict }
        XCTAssertTrue(bar(next).isHidden)
        XCTAssertEqual(next.text, "mine # A\n")
    }

    func testAnOldAnswerOfTheDiskDoesNotTakeBackASave() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("mine ")
        let disk = DispatchSemaphore(value: 0)
        let (next, _) = try await crashAndRestart(desk, folder, expecting: ["mine # A\n"]) { next in
            next.controller.workspaceCoordinator.readContents = {
                let old = WorkspaceContents.read($0, as: $1)
                disk.wait()
                return old
            }
        }
        next.press("s")
        try await waitForSaves(next)
        disk.signal()
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(next.text, "mine # A\n")
        XCTAssertFalse(next.controller.isDocumentDirty)
    }

    func testAnOldAnswerOfTheDiskDoesNotBringBackAFile() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("mine ")
        let disk = DispatchSemaphore(value: 0)
        let (next, _) = try await crashAndRestart(desk, folder, expecting: ["mine # A\n"]) { next in
            next.controller.workspaceCoordinator.readContents = {
                let old = WorkspaceContents.read($0, as: $1)
                disk.wait()
                return old
            }
        }
        // As when another Workspace with the same file hears of it first.
        next.editor.fileWentMissing()
        disk.signal()
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(bars(next), [.deleted])
    }

    // MARK: - Files that are moved or deleted

    private enum Bar {
        case recovered, deleted, conflict
    }

    private func bars(_ desk: Desk) -> [Bar] {
        let scrollView = desk.editor.scrollView as! GalleyEditorScrollView
        let all: [(bar: Bar, view: NSView)] = [
            (.recovered, scrollView.recoveryBannerView),
            (.deleted, scrollView.fileDeletedBannerView),
            (.conflict, scrollView.conflictBannerView)
        ]
        return all.filter { !$0.view.isHidden }.map(\.bar)
    }

    private func saveAgain(_ desk: Desk) {
        (desk.editor.scrollView as! GalleyEditorScrollView).fileDeletedBannerView.saveAgainButton.performClick(nil)
    }

    private func write(_ text: String, to path: String, on desk: Desk) throws {
        try Data(text.utf8).write(to: desk.url(path))
    }

    private func move(_ path: String, to newPath: String, on desk: Desk) throws {
        try FileManager.default.moveItem(at: desk.url(path), to: desk.url(newPath))
    }

    /// `notes/a.md` is open, and its folder is watched.
    private func openWatched(alone: Bool = false, in folder: URL, warmCapacity: Int = 6) async throws -> Desk {
        let store = RecoveryStore(folderURL: folder, process: crashed)
        let desk = try makeDesk(notes, warmCapacity: warmCapacity, watches: true, recovery: store)
        keeper(of: desk).delays = (.milliseconds(60), .milliseconds(400))
        if alone {
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        } else {
            _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        }
        try await letTheWatchersStart(desk)
        return desk
    }

    func testUnchangedTextWhoseFileIsGoneGetsACopy() async throws {
        for isPutAway in [false, true] {
            let folder = try makeFolder()
            let desk = try await openWatched(in: folder, warmCapacity: isPutAway ? 1 : 6)
            if isPutAway {
                _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
                XCTAssertTrue(desk.controller.workspaces[0].isDehydrated)
            }
            XCTAssertEqual(names(in: folder), [])
            try move("notes/a.md", to: "copy.md", on: desk)
            try await waitUntil("no copy") { self.texts(in: folder) == ["# A\n"] }
            XCTAssertEqual(copies(in: folder).first?.baseSHA256, FileIdentity.sha256(of: Data("# A\n".utf8)))

            let (next, _) = try await crashAndRestart(desk, folder, expecting: ["# A\n"])
            XCTAssertEqual(next.text, "# A\n")
            XCTAssertEqual(bars(next), [.deleted])
            XCTAssertTrue(next.controller.isDocumentDirty)

            try move("copy.md", to: "notes/a.md", on: desk)
            try await waitUntil("the copy stayed") { self.names(in: folder) == [] }
        }
    }

    func testTextComesBackUnderTheNewNameOfItsFile() async throws {
        for alone in [false, true] {
            let folder = try makeFolder()
            let desk = try await openWatched(alone: alone, in: folder)
            desk.type("x")
            try await waitUntil { self.texts(in: folder) == ["x# A\n"] }
            try move("notes/a.md", to: "notes/c.md", on: desk)
            let newPath = desk.url("notes/c.md").path
            try await waitUntil("still the old name") { self.copies(in: folder).map(\.filePath) == [newPath] }

            let (next, _) = try await crashAndRestart(desk, folder, expecting: ["x# A\n"])
            XCTAssertEqual(next.openFiles, ["c.md"])
            XCTAssertEqual(next.controller.workspaces.map(\.id), desk.controller.workspaces.map(\.id))
            XCTAssertEqual(next.text, "x# A\n")
            XCTAssertEqual(bars(next), [.recovered])
            next.press("s")
            try await waitForSaves(next)
            XCTAssertEqual(try desk.contents("notes/c.md"), "x# A\n")
            XCTAssertFalse(FileManager.default.fileExists(atPath: desk.url("notes/a.md").path))
            XCTAssertTrue(next.errors.isEmpty, "\(next.errors)")
        }
    }

    func testTheQuestionAboutRecoveredTextWaitsUntilTheFileIsBack() async throws {
        let cases: [(back: String, bars: [Bar])] = [
            ("# A\n", [.recovered]), ("theirs\n", [.conflict]), ("mine # A\n", [])
        ]
        for (back, barsInTheEnd) in cases {
            let folder = try makeFolder()
            let desk = try makeDesk(notes, in: folder)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.type("mine ")
            let (next, _) = try await crashAndRestart(desk, folder, expecting: ["mine # A\n"], watches: true)
            XCTAssertEqual(bars(next), [.recovered])
            try FileManager.default.removeItem(at: desk.url("notes/a.md"))
            try await waitUntil("not missed") { self.bars(next) == [.deleted] }

            try write(back, to: "notes/a.md", on: desk)
            try await waitUntil("\(back) \(bars(next))") { self.bars(next) == barsInTheEnd }
            XCTAssertEqual(next.text, "mine # A\n")
            XCTAssertEqual(next.controller.isDocumentDirty, !barsInTheEnd.isEmpty)
            if barsInTheEnd == [.recovered] {
                try clickBar("Discard", next)
                try await waitUntil { next.text == "# A\n" }
                XCTAssertEqual(bars(next), [])
            }
        }
    }

    func testTextWhoseFileIsGoneAtTheStart() async throws {
        for (opened, gone) in [("notes", "notes/a.md"), ("notes/a.md", "notes/a.md"), ("notes", "notes")] {
            let name = "\(opened) without \(gone)"
            let folder = try makeFolder()
            let desk = try makeDesk(notes, in: folder)
            if opened == "notes" {
                _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
            } else {
                _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            }
            desk.type("x")
            try await waitUntil { self.texts(in: folder) == ["x# A\n"] }
            try move(gone, to: "away", on: desk)
            let (next, left) = try await crashAndRestart(desk, folder, expecting: ["x# A\n"], watches: true)
            XCTAssertEqual(next.text, "x# A\n", name)
            XCTAssertEqual(bars(next), [.deleted], name)
            XCTAssertTrue(next.controller.missingView.isHidden, name)
            XCTAssertFalse(next.editor.scrollView.isHiddenOrHasHiddenAncestor, name)

            saveAgain(next)
            try await waitForSaves(next)
            XCTAssertEqual(next.text, "x# A\n", name)
            if gone == "notes" {
                XCTAssertEqual(next.errors.count, 1, name)
                XCTAssertFalse(FileManager.default.fileExists(atPath: desk.root.path), name)
                XCTAssertEqual(bars(next), [.deleted], name)
                XCTAssertEqual(texts(in: left), ["x# A\n"], name)

                try move("away", to: "notes", on: desk)
                try write("theirs\n", to: "notes/a.md", on: desk)
                saveAgain(next)
                try await waitUntil("\(name): \(bars(next))") { self.bars(next) == [.conflict] }
                try await waitForSaves(next)
                XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n", name)
                XCTAssertEqual(next.text, "x# A\n", name)
            } else {
                XCTAssertTrue(next.errors.isEmpty, "\(name) \(next.errors)")
                XCTAssertEqual(try desk.contents("notes/a.md"), "x# A\n", name)
                XCTAssertEqual(bars(next), [], name)
                try await waitUntil("\(name): the copy stayed") { self.names(in: left) == [] }
                try write("theirs\n", to: "notes/a.md", on: desk)
                try await waitUntil("\(name): not watched") { next.text == "theirs\n" }
            }
        }
    }

    func testTextWhoseFolderIsGoneWaitsForNoFiles() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/b.md"))
        desk.type("x")
        try await waitUntil("not written") { !self.texts(in: folder).isEmpty }
        // The first is as quick as usual. The other answers after the window is there.
        for delay in [0.0, 0.5] {
            let (next, _) = try await crashAndRestart(desk, folder, expecting: ["x# B\n"], watches: true) { next in
                try? FileManager.default.moveItem(at: desk.root, to: desk.url("away"))
                next.controller.workspaceCoordinator.readContents = { workspace, kind in
                    Thread.sleep(forTimeInterval: delay)
                    return WorkspaceContents.read(workspace, as: kind)
                }
            }
            XCTAssertEqual(next.text, "x# B\n")
            try await waitUntil("no bar") { next.editor.isFileMissing }
            let words = views(NSTextField.self, in: next.controller.window).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
            XCTAssertTrue(words.contains("“notes” can’t be found"), "\(words)")
            XCTAssertNil(emptyQuickSwitcher(next), "it waits for files")
            try FileManager.default.moveItem(at: desk.url("away"), to: desk.root)
        }
    }

    func testDiscardWhenTheFileIsGoneKeepsTheText() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("x")
        let (next, left) = try await crashAndRestart(desk, folder, expecting: ["x# A\n"])
        try FileManager.default.removeItem(at: desk.url("notes/a.md"))
        try clickBar("Discard", next)
        try await waitUntil { !next.errors.isEmpty }
        XCTAssertEqual(next.text, "x# A\n", "there is nothing to go back to")
        XCTAssertTrue(next.controller.isDocumentDirty)
        XCTAssertEqual(texts(in: left), ["x# A\n"])
        next.press("s")
        try await waitForSaves(next)
        XCTAssertEqual(next.errors.count, 1)
        XCTAssertEqual(try desk.contents("notes/a.md"), "x# A\n")
    }

    func testSaveAgainWhileItsSaveIsStuck() async throws {
        for goesElsewhere in [false, true] {
            let folder = try makeFolder()
            let desk = try await openWatched(alone: true, in: folder)
            try FileManager.default.removeItem(at: desk.url("notes/a.md"))
            try await waitUntil("not missed") { self.bars(desk) == [.deleted] }
            let disk = makeSlow(desk.url("notes/a.md"))
            saveAgain(desk)
            try await waitUntil { disk.isHoldingASave }
            XCTAssertEqual(bars(desk), [.deleted], "nothing is saved yet")
            desk.type("late ")
            try await waitUntil("no copy") { self.texts(in: folder) == ["late # A\n"] }

            if goesElsewhere {
                saveCopy(desk, to: "other.md")
                try await waitUntil("held up") { desk.openFiles == ["other.md"] && !desk.controller.isDocumentDirty }
                XCTAssertEqual(bars(desk), [])
            } else {
                saveAgain(desk)
            }
            disk.letGo()
            try await waitForSaves(desk)
            XCTAssertEqual(try desk.contents("notes/a.md"), goesElsewhere ? "# A\n" : "late # A\n")
            XCTAssertEqual(desk.openFiles, [goesElsewhere ? "other.md" : "a.md"])
            XCTAssertEqual(bars(desk), [])
            XCTAssertFalse(desk.controller.isDocumentDirty)
            XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
            try await waitUntil("the copy stayed") { self.names(in: folder) == [] }
        }
    }

    func testAStuckSaveDoesNotHideWhatHappensToTheNextFile() async throws {
        for isRenamed in [false, true] {
            let folder = try makeFolder()
            let desk = try await openWatched(alone: true, in: folder)
            desk.type("edit ")
            try await waitUntil("not written") { self.texts(in: folder) == ["edit # A\n"] }
            let disk = try await startSlowSave(desk, of: "notes/a.md")
            saveCopy(desk, to: "other.md")
            try await waitUntil { desk.openFiles == ["other.md"] && !desk.controller.isDocumentDirty }
            try await waitUntil("the copy names a file that has all of its text") { self.names(in: folder) == [] }
            try await letTheWatchersStart(desk)

            if isRenamed {
                try move("other.md", to: "renamed.md", on: desk)
                try await waitUntil("not followed") { desk.openFiles == ["renamed.md"] }
            } else {
                try FileManager.default.removeItem(at: desk.url("other.md"))
                try await waitUntil("not missed") { self.bars(desk) == [.deleted] }
                try await waitUntil("the only copy isn't kept") { self.texts(in: folder) == ["edit # A\n"] }
            }
            disk.letGo()
            try await waitForSaves(desk)
            XCTAssertEqual(bars(desk), isRenamed ? [] : [.deleted])
            XCTAssertEqual(desk.openFiles, [isRenamed ? "renamed.md" : "other.md"])
            XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
        }
    }

    func testALinkThatLeadsElsewhereByNowAsks() async throws {
        for isGalleyRunning in [false, true] {
            let folder = try makeFolder()
            let desk = try makeDesk(
                ["notes/real.md": "real\n", "notes/other.md": "other\n"],
                watches: isGalleyRunning,
                recovery: RecoveryStore(folderURL: folder, process: crashed)
            )
            keeper(of: desk).delays = (.milliseconds(60), .milliseconds(400))
            let link = desk.url("notes/link.md")
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "real.md")
            _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: link)
            try await letTheWatchersStart(desk)
            desk.type("mine ")
            try await waitUntil { self.texts(in: folder) == ["mine real\n"] }

            try FileManager.default.removeItem(at: link)
            if isGalleyRunning {
                try await waitUntil("not missed") { self.bars(desk) == [.deleted] }
            }
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "other.md")
            if isGalleyRunning {
                try await waitUntil("no question") { self.bars(desk) == [.conflict] }
                try await waitUntil("still the old base") { self.copies(in: folder).map(\.baseSHA256) == [nil] }
            }

            let (next, _) = try await crashAndRestart(desk, folder, expecting: ["mine real\n"])
            XCTAssertEqual(next.openFiles, ["link.md"])
            XCTAssertEqual(next.text, "mine real\n")
            XCTAssertEqual(bars(next), [.conflict], "running: \(isGalleyRunning)")
            next.press("s")
            try await waitUntil { !next.errors.isEmpty }
            XCTAssertEqual(try desk.contents("notes/real.md"), "real\n")
            XCTAssertEqual(try desk.contents("notes/other.md"), "other\n")
        }
    }

    // MARK: - Two crashes in a row

    private func crashTwice(_ folder: URL) {
        for start in 1...2 {
            let process = ProcessIdentity(pid: crashed.pid, startMicroseconds: Int64(start))
            _ = RecoveryStore(folderURL: folder, process: process).noteStart()
        }
    }

    func testTheThirdStartOpensNothingAndKeepsEverything() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.type("x")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        try await waitUntil { self.texts(in: folder) == ["x# A\n"] }
        try desk.controller.saveSession()
        let sessionURL = desk.url("app-session.json")
        try FileManager.default.copyItem(at: desk.url("session.json"), to: sessionURL)
        let workspaces = desk.controller.workspaces.map(\.id)
        crashTwice(folder)

        for opensAgain in [false, true] {
            if opensAgain {
                crashTwice(folder)
            }
            let delegate = try launch(["--recovery-dir", folder.path, "--open", desk.url("notes/b.md").path], on: desk)
            let controller = try XCTUnwrap(delegate.windowController)
            let scrollView = try XCTUnwrap(controller.editorController.scrollView as? GalleyEditorScrollView)
            XCTAssertEqual(controller.editorController.textView.galleyTextStorage.string, "")
            XCTAssertEqual(
                scrollView.recoveryBannerView.label.stringValue,
                "Galley did not start properly. Your documents and unsaved text are kept."
            )
            XCTAssertEqual(scrollView.recoveryBannerView.buttons.map(\.title), ["Open Them Again"])
            XCTAssertEqual(controller.workspaces.dropLast().map(\.id), workspaces)
            XCTAssertTrue(controller.workspaces.dropLast().allSatisfy(\.isPendingRestore))
            XCTAssertEqual(texts(in: folder), ["x# A\n"])

            if opensAgain {
                controller.newFile(nil)
                XCTAssertEqual(controller.workspaces.count, 4, "the note with the button stays")
                try controller.selectWorkspace(atZeroBasedIndex: 2)
                scrollView.recoveryBannerView.buttons.first?.performClick(nil)
                XCTAssertEqual(controller.workspaces.dropLast().map(\.id), workspaces)
                XCTAssertEqual(controller.workspaces.first?.text, "x# A\n")
                XCTAssertEqual(controller.activeFileURL?.lastPathComponent, "b.md", "the path of the start")
                XCTAssertTrue(names(in: folder).contains { $0.hasPrefix("start-2.") }, "a crash now is one more")
            }
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            XCTAssertEqual(texts(in: folder), opensAgain ? [] : ["x# A\n"])
            XCTAssertFalse(names(in: folder).contains { $0.hasPrefix("start") })
            XCTAssertEqual(SessionStore(fileURL: sessionURL).load().snapshot.workspaces.map(\.id), workspaces)
        }
    }

    func testSafeStartWithAFolderThatIsGone() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.type("x")
        try await waitUntil { self.texts(in: folder) == ["x# A\n"] }
        try desk.controller.saveSession()
        try FileManager.default.copyItem(at: desk.url("session.json"), to: desk.url("app-session.json"))
        try move("notes", to: "away", on: desk)
        crashTwice(folder)

        let delegate = try launch(["--recovery-dir", folder.path], on: desk)
        let controller = try XCTUnwrap(delegate.windowController)
        try controller.selectWorkspace(atZeroBasedIndex: 0)
        XCTAssertFalse(controller.missingView.isHidden)
        XCTAssertEqual(texts(in: folder), ["x# A\n"], "the page is no answer to what happens to the text")

        try controller.selectWorkspace(atZeroBasedIndex: 1)
        let note = try XCTUnwrap(controller.editorController.scrollView as? GalleyEditorScrollView)
        note.recoveryBannerView.buttons.first?.performClick(nil)
        XCTAssertTrue(controller.missingView.isHidden)
        XCTAssertEqual(controller.workspaces.map(\.name), ["notes"])
        XCTAssertEqual(controller.editorController.textView.galleyTextStorage.string, "x# A\n")
        let page = try XCTUnwrap(controller.editorController.scrollView as? GalleyEditorScrollView)
        XCTAssertFalse(page.fileDeletedBannerView.isHidden)
        XCTAssertTrue(page.recoveryBannerView.isHidden)
        XCTAssertTrue(controller.isDocumentDirty)
        XCTAssertEqual(texts(in: folder), ["x# A\n"])
    }

    func testAStartIsGoodAfterAWhile() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(recovery: RecoveryStore(folderURL: folder))
        keeper(of: desk).timeToStart = .milliseconds(150)
        XCTAssertFalse(keeper(of: desk).start())
        XCTAssertEqual(names(in: folder).count, 1)
        try await waitUntil { self.names(in: folder) == [] }

        crashTwice(folder)
        XCTAssertTrue(keeper(of: desk).start())
    }

    func testOnlyARunForAPersonUsesTheRealFolder() throws {
        func folder(_ arguments: String...) -> URL? {
            LaunchConfiguration.parse(arguments: arguments).recoveryFolderURL
        }
        XCTAssertEqual(folder("--open", "x"), RecoveryStore.defaultFolderURL)
        XCTAssertNil(folder("--open", "x", "--hold-seconds", "5"))
        XCTAssertNil(folder("--session-file", "x"))
        XCTAssertEqual(folder("--session-file", "x", "--recovery-dir", "/tmp/r")?.path, "/tmp/r")
        for probe in ["--smoke-exit", "--live-probe", "--chrome-live-probe", "--workspace-live-probe", "--input-live-probe",
                      "--appearance-live-probe"] {
            XCTAssertNil(folder(probe), probe)
            XCTAssertNil(folder(probe, "--recovery-dir", "/tmp/r"), probe)
        }
        XCTAssertNil(try makeDesk().controller.workspaceCoordinator.recovery)
    }
    // MARK: - A save that never ends

    /// Edits `path`, and returns when its save is stuck.
    private func makeStuck(_ desk: Desk, _ path: String = "notes/a.md") async throws -> SlowDisk {
        _ = try desk.controller.openStandaloneFile(at: desk.url(path))
        desk.type("edit ")
        return try await startSlowSave(desk, of: path)
    }

    private func waitForSheet(_ desk: Desk, line: UInt = #line) async throws -> NSWindow {
        let window = desk.controller.window!
        window.orderBack(nil)
        try await waitUntil("no sheet", line: line) {
            self.texts(in: window.attachedSheet).contains { $0.hasSuffix("is still being saved.") }
        }
        return try XCTUnwrap(window.attachedSheet)
    }

    private func answers(in sheet: NSWindow) -> Set<String> {
        Set(views(NSButton.self, in: sheet).map(\.title)).subtracting([""])
    }

    private func trackedFiles(_ desk: Desk) -> [String] {
        desk.controller.workspaceCoordinator.documentIO.trackedBuffers().map(\.url.lastPathComponent)
    }

    func testSaveAsGoesElsewhereWhileASaveIsStuck() async throws {
        let desk = try makeDesk(notes)
        let disk = try await makeStuck(desk)
        saveCopy(desk, to: "other.md")
        try await waitUntil { desk.openFiles == ["other.md"] && !desk.controller.isDocumentDirty }
        XCTAssertEqual(try desk.contents("other.md"), "edit # A\n")

        desk.type("more ")
        desk.press("s")
        try await waitUntil { !desk.controller.isDocumentDirty }
        XCTAssertEqual(try desk.contents("other.md"), "more edit # A\n")
        XCTAssertEqual(try desk.contents("notes/a.md"), "# A\n")

        disk.letGo()
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
        XCTAssertEqual(try desk.contents("other.md"), "more edit # A\n")
        XCTAssertEqual(desk.editor.currentFileURL, desk.url("other.md"))
        XCTAssertEqual(desk.text, "more edit # A\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertEqual(trackedFiles(desk), ["other.md"])
        XCTAssertTrue(desk.errors.isEmpty)
    }

    func testAStuckSaveThatFailsLeavesTheNextFileAlone() async throws {
        let desk = try makeDesk(notes)
        let disk = try await makeStuck(desk)
        saveCopy(desk, to: "other.md")
        try await waitUntil { desk.openFiles == ["other.md"] && !desk.controller.isDocumentDirty }
        try Data("theirs\n".utf8).write(to: desk.url("notes/a.md"))
        disk.letGo()
        try await waitForSaves(desk)
        XCTAssertEqual(desk.text, "edit # A\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n")
        XCTAssertEqual(try desk.contents("other.md"), "edit # A\n")
        XCTAssertEqual(desk.errors as? [SaveFailure], [SaveFailure(fileName: "a.md", reason: .nameTakenMeanwhile)])
    }

    func testTheSaveAsThatWasAskedForLastDecides() async throws {
        for endsFirst in ["one.md", "two.md"] {
            let desk = try makeDesk(notes)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.type("edit ")
            var disks: [String: SlowDisk] = [:]
            for name in ["one.md", "two.md"] {
                let disk = makeSlow(desk.url(name))
                disks[name] = disk
                saveCopy(desk, to: name)
                try await waitUntil { disk.isHoldingASave }
            }
            disks[endsFirst]?.letGo()
            try await waitUntil { desk.openFiles == [endsFirst] }
            disks.values.forEach { $0.letGo() }
            try await waitForSaves(desk)
            XCTAssertEqual(desk.openFiles, ["two.md"], "\(endsFirst) ended first")
            XCTAssertEqual(desk.editor.currentFileURL, desk.url("two.md"))
            XCTAssertEqual(trackedFiles(desk), ["two.md"])

            desk.type("more ")
            desk.press("s")
            try await waitUntil { !desk.controller.isDocumentDirty }
            XCTAssertEqual(try desk.contents("one.md"), "edit # A\n")
            XCTAssertEqual(try desk.contents("two.md"), "more edit # A\n")
        }
    }

    /// The second save to `one.md` starts when the document is there already, and `two.md` was asked for after it.
    func testTheLastSaveAsDecidesAlsoWhenAnEarlierOneStartsAfterIt() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("edit ")
        let first = makeSlow(desk.url("one.md"))
        let second = makeSlow(desk.url("two.md"))
        saveCopy(desk, to: "one.md")
        try await waitUntil { first.isHoldingASave }
        saveCopy(desk, to: "one.md")
        saveCopy(desk, to: "two.md")
        try await waitUntil { second.isHoldingASave }
        first.letGo()
        try await waitUntil { desk.openFiles == ["one.md"] }
        try await giveWrongFollowUpsTime()
        second.letGo()
        try await waitForSaves(desk)
        XCTAssertEqual(desk.openFiles, ["two.md"])
        XCTAssertEqual(desk.editor.currentFileURL, desk.url("two.md"))
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    /// Cmd+S twice on a disk that doesn't answer, then Save As to another one, and the user types on there.
    func testASaveThatWaitsStaysOutOfTheFileThatSaveAsLeft() async throws {
        for isEdited in [false, true] {
            let desk = try makeDesk(notes)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            if isEdited {
                desk.type("edit ")
            }
            let saved = desk.text
            let disk = try await startSlowSave(desk, of: "notes/a.md")
            desk.press("s")
            saveCopy(desk, to: "other.md")
            try await waitUntil { desk.openFiles == ["other.md"] }
            desk.type("later ")
            disk.letGo()
            try await waitForSaves(desk)
            try await giveWrongFollowUpsTime()

            XCTAssertEqual(desk.openFiles, ["other.md"])
            XCTAssertEqual(desk.text, "later " + saved, "edited: \(isEdited)")
            XCTAssertTrue(desk.controller.isDocumentDirty)
            XCTAssertEqual(try desk.contents("other.md"), saved)
            XCTAssertEqual(try desk.contents("notes/a.md"), saved)
            desk.press("s")
            try await waitForSaves(desk)
            XCTAssertEqual(try desk.contents("other.md"), "later " + saved)
            XCTAssertEqual(desk.errors.count, 0)
        }
    }

    /// The first disk answers before the second one, so the save that waits runs while the document is still `a.md`.
    func testASaveThatWaitsWritesTheTextOfItsMoment() async throws {
        for goesElsewhere in [false, true] {
            let desk = try makeDesk(notes)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.type("one ")
            let disk = try await startSlowSave(desk, of: "notes/a.md")
            desk.type("two ")
            desk.press("s")
            let otherDisk = makeSlow(desk.url("other.md"))
            if goesElsewhere {
                saveCopy(desk, to: "other.md")
                try await waitUntil { otherDisk.isHoldingASave }
            }
            desk.type("later ")
            disk.letGo()
            try await waitUntil { ["# A\n", "one # A\n"].contains(try? desk.contents("notes/a.md")) == false }
            try await giveWrongFollowUpsTime()
            XCTAssertEqual(try desk.contents("notes/a.md"), "two one # A\n", "elsewhere: \(goesElsewhere)")
            XCTAssertTrue(desk.controller.isDocumentDirty)

            otherDisk.letGo()
            try await waitForSaves(desk)
            XCTAssertEqual(desk.openFiles, [goesElsewhere ? "other.md" : "a.md"])
            XCTAssertEqual(desk.text, "later two one # A\n")
            XCTAssertTrue(desk.controller.isDocumentDirty)
            desk.press("s")
            try await waitForSaves(desk)
            XCTAssertEqual(try desk.contents(goesElsewhere ? "other.md" : "notes/a.md"), "later two one # A\n")
            XCTAssertEqual(try desk.contents("notes/a.md"), goesElsewhere ? "two one # A\n" : "later two one # A\n")
            XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        }
    }

    /// Cmd+S was meant for the new file. When that is refused, the old one is still busy.
    func testASaveBehindARefusedSaveAsWaitsForTheOldFile() async throws {
        for (isOldFileWaitedFor, savesAgain) in [(false, false), (true, false), (true, true)] {
            let desk = try makeDesk(notes)
            let disk = try await makeStuck(desk)
            var text = "edit # A\n"
            func save(_ word: String) {
                desk.type(word)
                desk.press("s")
                text = word + text
            }
            if isOldFileWaitedFor {
                save("second ")
            }
            let otherDisk = makeSlow(desk.url("other.md"))
            saveCopy(desk, to: "other.md")
            try await waitUntil { otherDisk.isHoldingASave }
            save("late ")
            try write("taken\n", to: "other.md", on: desk)
            otherDisk.letGo()
            try await waitUntil("refused") { desk.errors.count == 1 }
            if savesAgain {
                save("last ")
            }
            try await giveWrongFollowUpsTime()
            disk.letGo()
            try await waitForSaves(desk)
            XCTAssertEqual(desk.openFiles, ["a.md"])
            XCTAssertEqual(try desk.contents("notes/a.md"), text)
            XCTAssertEqual(desk.text, text)
            XCTAssertFalse(desk.controller.isDocumentDirty, text)
            XCTAssertFalse(desk.controller.hasDocumentConflict, text)
            XCTAssertEqual(desk.errors.count, 1, "\(desk.errors)")
            XCTAssertEqual(try desk.contents("other.md"), "taken\n")
        }
    }

    /// The same, but the document has a third file by the time the old one answers.
    func testASaveBehindARefusedSaveAsStaysOutOfAFormerFile() async throws {
        let desk = try makeDesk(notes)
        let disk = try await makeStuck(desk)
        let otherDisk = makeSlow(desk.url("other.md"))
        saveCopy(desk, to: "other.md")
        try await waitUntil { otherDisk.isHoldingASave }
        desk.type("late ")
        desk.press("s")
        try write("taken\n", to: "other.md", on: desk)
        otherDisk.letGo()
        try await waitUntil("refused") { desk.errors.count == 1 }
        try await giveWrongFollowUpsTime()
        saveCopy(desk, to: "third.md")
        try await waitUntil { desk.openFiles == ["third.md"] }
        disk.letGo()
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("third.md"), "late edit # A\n")
        XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertEqual(desk.errors.count, 1, "\(desk.errors)")
    }

    /// A newer save gets to the old file before the one that the refused Save As held up.
    func testAnOldSaveNeverReplacesNewerText() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("edit ")
        let otherDisk = makeSlow(desk.url("other.md"))
        saveCopy(desk, to: "other.md")
        try await waitUntil { otherDisk.isHoldingASave }
        let saveAs = try XCTUnwrap(desk.controller.activeWorkspace?.warmStack?.lastSaves.values.first)
        // Who waits first for a task isn't always the first to go on, so this waits on both sides of the save.
        func saveNewerTextAfterwards() -> Task<Void, Never> {
            Task { @MainActor in
                await saveAs.value
                if !desk.text.hasPrefix("newest ") {
                    desk.type("newest ")
                    desk.press("s")
                }
            }
        }
        let before = saveNewerTextAfterwards()
        try await giveWrongFollowUpsTime()
        desk.type("late ")
        desk.press("s")
        try await giveWrongFollowUpsTime()
        let after = saveNewerTextAfterwards()
        try await giveWrongFollowUpsTime()
        try write("taken\n", to: "other.md", on: desk)
        otherDisk.letGo()
        await before.value
        await after.value
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "newest late edit # A\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertEqual(desk.errors.count, 1, "\(desk.errors)")
    }

    func testASaveDuringSaveAsGoesToTheNewFile() async throws {
        for isOldFileStuck in [false, true] {
            let desk = try makeDesk(notes)
            if isOldFileStuck {
                _ = try await makeStuck(desk)
            } else {
                _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
                desk.type("edit ")
            }
            let otherDisk = makeSlow(desk.url("other.md"))
            saveCopy(desk, to: "other.md")
            try await waitUntil { otherDisk.isHoldingASave }
            desk.type("late ")
            desk.press("s")
            otherDisk.letGo()
            try await waitUntil { desk.openFiles == ["other.md"] && !desk.controller.isDocumentDirty }
            XCTAssertEqual(try desk.contents("other.md"), "late edit # A\n", "stuck: \(isOldFileStuck)")
            XCTAssertEqual(try desk.contents("notes/a.md"), "# A\n", "stuck: \(isOldFileStuck)")
        }
    }

    func testASaveDuringSaveAsGoesToTheOldFileWhenThatFails() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("edit ")
        saveCopy(desk, to: "missing/other.md")
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(desk.errors.count, 1)
        XCTAssertEqual(desk.openFiles, ["a.md"])
        XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    func testAnotherVersionOfTheOldFileNeverGetsIntoTheNewOne() async throws {
        let cases: [(name: String, isOldFileStuck: Bool, isRefused: Bool)] = [
            ("the watcher hears of it", false, false),
            ("the watcher hears of it, and Save As fails", false, true),
            ("a save to the old file finds it", true, false)
        ]
        for (name, isOldFileStuck, isRefused) in cases {
            let desk = try makeDesk(notes, watches: !isOldFileStuck)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            try await letTheWatchersStart(desk)
            let oldDisk = isOldFileStuck ? try await startSlowSave(desk, of: "notes/a.md") : nil
            let disk = makeSlow(desk.url("other.md"))
            saveCopy(desk, to: "other.md")
            try await waitUntil { disk.isHoldingASave }
            try write("theirs\n", to: "notes/a.md", on: desk)
            if let oldDisk {
                oldDisk.letGo()
                try await waitUntil(name) { !desk.errors.isEmpty }
            } else {
                try await Task.sleep(for: .milliseconds(800))
            }
            XCTAssertEqual(desk.text, "# A\n", name)
            if isRefused {
                try write("taken\n", to: "other.md", on: desk)
            }
            disk.letGo()
            try await waitForSaves(desk)

            XCTAssertEqual(desk.errors.count, isOldFileStuck || isRefused ? 1 : 0, "\(name) \(desk.errors)")
            XCTAssertEqual(desk.openFiles, [isRefused ? "a.md" : "other.md"], name)
            try await waitUntil(name) { desk.text == (isRefused ? "theirs\n" : "# A\n") }
            XCTAssertFalse(desk.controller.isDocumentDirty, name)
            XCTAssertEqual(try desk.contents("other.md"), isRefused ? "taken\n" : "# A\n", name)
            XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n", name)
        }
    }

    func testAnEarlierSaveAsStillKeepsTheOldFileOutWhenALaterOneFails() async throws {
        for isWrittenFirst in [false, true] {
            let name = isWrittenFirst ? "written before the later one fails" : "written after the later one failed"
            let desk = try makeDesk(notes, watches: true)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            try await letTheWatchersStart(desk)
            let disk = makeSlow(desk.url("other.md"))
            saveCopy(desk, to: "other.md")
            try await waitUntil { disk.isHoldingASave }
            if isWrittenFirst {
                try write("theirs\n", to: "notes/a.md", on: desk)
                try await Task.sleep(for: .milliseconds(800))
            }
            saveCopy(desk, to: "missing/later.md")
            try await waitUntil(name) { !desk.errors.isEmpty }
            if !isWrittenFirst {
                try write("theirs\n", to: "notes/a.md", on: desk)
            }
            try await Task.sleep(for: .milliseconds(800))
            XCTAssertEqual(desk.text, "# A\n", name)
            disk.letGo()
            try await waitForSaves(desk)
            try await Task.sleep(for: .milliseconds(300))

            XCTAssertEqual(desk.openFiles, ["other.md"], name)
            XCTAssertEqual(desk.text, "# A\n", name)
            XCTAssertFalse(desk.controller.isDocumentDirty, name)
            XCTAssertEqual(try desk.contents("other.md"), "# A\n", name)
            XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n", name)
        }
    }

    func testSaveAsOntoTheFileItselfKeepsTheDocumentThere() async throws {
        let desk = try makeDesk(notes, watches: true)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        try await letTheWatchersStart(desk)
        let disk = makeSlow(desk.url("other.md"))
        saveCopy(desk, to: "other.md")
        try await waitUntil { disk.isHoldingASave }
        try write("theirs\n", to: "notes/a.md", on: desk)
        try await Task.sleep(for: .milliseconds(800))
        saveCopy(desk, to: "notes/a.md")
        try await waitUntil { desk.text == "theirs\n" }
        disk.letGo()
        try await waitForSaves(desk)

        XCTAssertEqual(desk.openFiles, ["a.md"])
        XCTAssertEqual(desk.text, "theirs\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertEqual(try desk.contents("other.md"), "# A\n")
        XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n")
    }

    /// The user tries the slow place twice and then takes another one, or stays where they are.
    func testASaveAsThatWaitsIsForgottenWhenTheUserTakesAnotherPlace() async throws {
        for place in ["good.md", "notes/a.md"] {
            let desk = try makeDesk(notes, watches: true)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            try await letTheWatchersStart(desk)
            let disk = makeSlow(desk.url("other.md"))
            saveCopy(desk, to: "other.md")
            try await waitUntil { disk.isHoldingASave }
            saveCopy(desk, to: "other.md")
            if place == "good.md" {
                saveCopy(desk, to: place)
                try await waitUntil { desk.openFiles == ["good.md"] }
                desk.type("more ")
            } else {
                try write("theirs\n", to: place, on: desk)
                try await Task.sleep(for: .milliseconds(800))
                saveCopy(desk, to: place)
                try await waitUntil { desk.text == "theirs\n" }
            }
            let page = desk.text
            disk.letGo()
            try await waitForSaves(desk)

            XCTAssertEqual(desk.openFiles, [desk.url(place).lastPathComponent])
            XCTAssertEqual(desk.text, page)
            XCTAssertEqual(desk.controller.isDocumentDirty, place == "good.md")
            XCTAssertEqual(try desk.contents("other.md"), "# A\n", place)
            XCTAssertEqual(desk.errors.count, 0)
        }
    }

    /// The conflict bar refuses a Save As onto the file itself, and the user takes the other version.
    func testARefusedSaveAsOntoTheFileItselfKeepsTheDocumentThereToo() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("mine ")
        let ownDisk = try await startSlowSave(desk, of: "notes/a.md")
        let disk = makeSlow(desk.url("other.md"))
        saveCopy(desk, to: "other.md")
        try await waitUntil { disk.isHoldingASave }
        saveCopy(desk, to: "notes/a.md")
        try write("theirs\n", to: "notes/a.md", on: desk)
        ownDisk.letGo()
        try await waitUntil { desk.editor.conflictBannerState.isVisible }
        try await waitUntil { desk.editor.nextFile == nil }
        desk.editor.conflictBannerView.reloadButton.performClick(nil)
        try await waitUntil { desk.text == "theirs\n" }
        disk.letGo()
        try await waitForSaves(desk)

        XCTAssertEqual(desk.openFiles, ["a.md"])
        XCTAssertEqual(desk.text, "theirs\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertEqual(try desk.contents("other.md"), "mine # A\n")
    }

    func testReloadFromDiskWaitsForSaveAs() async throws {
        for isRefused in [false, true] {
            let desk = try makeDesk(notes, watches: true)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            try await letTheWatchersStart(desk)
            desk.type("mine ")
            try write("theirs\n", to: "notes/a.md", on: desk)
            try await waitUntil { desk.editor.conflictBannerState.isVisible }
            let disk = makeSlow(desk.url("other.md"))
            saveCopy(desk, to: "other.md")
            try await waitUntil { disk.isHoldingASave }
            desk.editor.conflictBannerView.reloadButton.performClick(nil)
            try await waitUntil { !desk.errors.isEmpty }
            let newFile = CanonicalFilePath(url: desk.url("other.md")).url
            XCTAssertEqual(desk.errors as? [ReloadDuringSaveAs], [ReloadDuringSaveAs(fileName: "a.md", newFile: newFile)])
            XCTAssertEqual(desk.text, "mine # A\n")
            if isRefused {
                try write("taken\n", to: "other.md", on: desk)
            }
            disk.letGo()
            try await waitForSaves(desk)

            XCTAssertEqual(desk.openFiles, [isRefused ? "a.md" : "other.md"])
            XCTAssertEqual(desk.text, "mine # A\n")
            XCTAssertEqual(desk.controller.isDocumentDirty, isRefused)
            XCTAssertEqual(desk.editor.conflictBannerState.isVisible, isRefused)
            XCTAssertEqual(try desk.contents("other.md"), isRefused ? "taken\n" : "mine # A\n")
            XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n")
            if isRefused {
                desk.editor.conflictBannerView.reloadButton.performClick(nil)
                try await waitUntil { desk.text == "theirs\n" }
            }
        }
    }

    func testACopyLeavesTheDocumentAsItIs() async throws {
        for isQuitting in [false, true] {
            let desk = try makeDesk(notes)
            let disk = try await makeStuck(desk)
            if isQuitting {
                XCTAssertEqual(desk.quit(), .terminateLater)
            } else {
                desk.press("w")
            }
            desk.saveTo = desk.url("copy.md")
            try await click("Save a Copy…", in: waitForSheet(desk))
            XCTAssertEqual(desk.suggestions.last?.fileName, "a.md")
            XCTAssertNotEqual(desk.suggestions.last?.folder, desk.root, "that disk may be the one that is stuck")
            try await waitUntil { (try? desk.contents("copy.md")) == "edit # A\n" }

            let sheet = try await waitForSheet(desk)
            XCTAssertEqual(desk.openFiles, ["a.md"])
            XCTAssertEqual(desk.editor.currentFileURL, desk.url("notes/a.md"))
            XCTAssertTrue(desk.controller.isDocumentDirty)
            XCTAssertEqual(trackedFiles(desk), ["a.md"])
            XCTAssertEqual(try desk.contents("notes/a.md"), "# A\n")
            try click("Stop Waiting", in: sheet)
            XCTAssertEqual(desk.replies, isQuitting ? [false] : [])

            desk.type("late ")
            disk.letGo()
            try await waitForSaves(desk)
            XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
            XCTAssertEqual(try desk.contents("copy.md"), "edit # A\n")
            XCTAssertTrue(desk.controller.isDocumentDirty)
            XCTAssertTrue(desk.errors.isEmpty)
        }
    }

    func testASaveThatEndsWhileTheUserPicksAPlaceEndsTheWait() async throws {
        for hasPicked in [false, true] {
            let desk = try makeDesk(notes)
            let disk = try await makeStuck(desk)
            var choose: ((URL?) -> Void)?
            desk.controller.askWhereToSave = { _, _, completion in choose = completion }
            XCTAssertEqual(desk.quit(), .terminateLater)
            try await click("Save a Copy…", in: waitForSheet(desk))
            disk.letGo()
            try await waitUntil { !desk.controller.isDocumentDirty }
            try await giveWrongFollowUpsTime()
            XCTAssertEqual(desk.replies, [], "the panel is still open")
            choose?(hasPicked ? desk.url("copy.md") : nil)
            try await waitUntil { desk.replies == [true] }
            XCTAssertEqual(try? desk.contents("copy.md"), hasPicked ? "edit # A\n" : nil)
            XCTAssertNil(desk.controller.window?.attachedSheet)
        }
    }

    func testACopyThatCannotBeWrittenIsReported() async throws {
        let desk = try makeDesk(notes)
        _ = try await makeStuck(desk)
        XCTAssertEqual(desk.quit(), .terminateLater)
        desk.saveTo = desk.url("notes/a.md")
        try await click("Save a Copy…", in: waitForSheet(desk))
        XCTAssertEqual(desk.errors.count, 1, "that would wait for the stuck save")

        desk.saveTo = desk.url("missing/copy.md")
        try await click("Save a Copy…", in: waitForSheet(desk))
        try await waitUntil { desk.replies == [false] }
        XCTAssertEqual(desk.errors.count, 2)
        XCTAssertEqual(desk.text, "edit # A\n")
        XCTAssertTrue(desk.controller.isDocumentDirty)
    }

    func testQuitAnywayBringsTheTextBack() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        // Only the quit itself writes what is typed last.
        keeper(of: desk).delays = (.seconds(60), .seconds(60))
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        desk.type("not wanted ")
        _ = try await makeStuck(desk)
        desk.answers = [.discard]
        XCTAssertEqual(desk.quit(), .terminateLater)
        XCTAssertEqual(desk.questions, [UnsavedChangesQuestion(fileName: "b.md")])
        let sheet = try await waitForSheet(desk)
        XCTAssertEqual(answers(in: sheet), ["Stop Waiting", "Save a Copy…", "Quit Anyway"])
        try desk.controller.selectWorkspace(atZeroBasedIndex: 1)
        desk.type("late ")
        try click("Quit Anyway", in: sheet)
        XCTAssertEqual(desk.replies, [true])
        XCTAssertEqual(texts(in: folder), ["late edit # A\n"], "written before Galley lets go")
        // What `applicationWillTerminate` does.
        keeper(of: desk).end()
        XCTAssertEqual(texts(in: folder), ["late edit # A\n"])
        XCTAssertFalse(names(in: folder).contains { $0.contains(crashed.text) }, "it belongs to the next start")

        let next = try makeDesk(recovery: RecoveryStore(folderURL: folder))
        try next.controller.restoreSession()
        XCTAssertEqual(next.openFiles, ["a.md"])
        XCTAssertEqual(next.text, "late edit # A\n")
        XCTAssertTrue(next.controller.isDocumentDirty)
        XCTAssertEqual(bar(next).label.stringValue, unsavedText)
        XCTAssertEqual(try desk.contents("notes/a.md"), "# A\n")
    }

    /// AppKit doesn't ask again when something calls `terminate` a second time.
    func testAnEndDuringTheQuestionKeepsTheText() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes)
        let delegate = try launch(["--recovery-dir", folder.path, "--open", desk.url("notes/a.md").path], on: desk)
        let editor = try XCTUnwrap(delegate.windowController?.editorController)
        editor.textView.insertText("late ", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateCancel, "the question is still open")
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        XCTAssertEqual(texts(in: folder), ["late # A\n"])
        XCTAssertFalse(names(in: folder).contains { $0.hasPrefix("start") }, "a quit is no crash")
    }

    func testANoteWhoseFirstSaveIsStuckComesBack() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        desk.press("n")
        desk.type("note")
        desk.saveTo = desk.url("new.md")
        desk.answers = [.save]
        let disk = makeSlow(desk.url("new.md"))
        XCTAssertEqual(desk.quit(), .terminateLater)
        try await waitUntil { disk.isHoldingASave }
        try await click("Quit Anyway", in: waitForSheet(desk))
        XCTAssertEqual(desk.replies, [true])

        let next = try makeDesk(recovery: RecoveryStore(folderURL: folder))
        try next.controller.restoreSession()
        XCTAssertEqual(next.openFiles, ["untitled"])
        XCTAssertEqual(next.text, "note")
        XCTAssertTrue(next.controller.isDocumentDirty)
    }

    func testGalleyStaysOpenWhenTheTextCannotBeKept() async throws {
        let folder = try makeFolder()
        let desk = try makeDesk(notes, in: folder)
        _ = try await makeStuck(desk)
        try await waitUntil { self.texts(in: folder) == ["edit # A\n"] }
        XCTAssertEqual(desk.quit(), .terminateLater)
        let sheet = try await waitForSheet(desk)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        desk.type("late ")
        try click("Quit Anyway", in: sheet)
        XCTAssertEqual(desk.replies, [false])
        XCTAssertEqual(desk.errors.map(\.localizedDescription), ["The unsaved text couldn’t be kept for the next start."])
        XCTAssertFalse(desk.controller.fileLifecycle.isQuittingAnyway)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        desk.type("more ")
        try await waitUntil("it goes on as before") { self.texts(in: folder) == ["more late edit # A\n"] }
    }

    func testQuitAnywayIsOnlyThereWhenTheTextComesBack() async throws {
        for isQuitting in [false, true] {
            let desk = isQuitting ? try makeDesk(notes) : try makeDesk(notes, in: makeFolder())
            _ = try await makeStuck(desk)
            if isQuitting {
                XCTAssertEqual(desk.quit(), .terminateLater)
            } else {
                desk.press("w")
            }
            let sheet = try await waitForSheet(desk)
            XCTAssertEqual(answers(in: sheet), ["Stop Waiting", "Save a Copy…"])
            try click("Stop Waiting", in: sheet)
        }
    }
}
