import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
final class SlowSaveTests: FileLifecycleTestCase {
    private func makeSlow(_ fileURL: URL) -> SlowDisk {
        let disk = SlowDisk(fileURL)
        addTeardownBlock { disk.remove() }
        return disk
    }

    /// Presses Cmd+S on the document on screen, and returns when its save is stuck on the slow disk.
    private func startSlowSave(_ desk: Desk, of path: String) async throws -> SlowDisk {
        let disk = makeSlow(desk.url(path))
        desk.press("s")
        try await waitUntil("the save never reached the disk") { disk.isHoldingASave }
        return disk
    }

    private func saveCopy(_ desk: Desk, to path: String) {
        desk.saveTo = desk.url(path)
        desk.press("S", [.command, .shift])
    }

    private var manyFiles: [String: String] {
        notes.merging(["w1.md": "1\n", "w2.md": "2\n", "w3.md": "3\n"]) { $1 }
    }

    private func openMany(_ desk: Desk) throws {
        for name in ["w1.md", "w2.md", "w3.md"] {
            _ = try desk.controller.openStandaloneFile(at: desk.url(name))
        }
    }

    func testClosingWaitsForAQueuedCopy() async throws {
        let desk = try makeDesk(notes.merging(["target.md": "old target\n"]) { $1 })
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        saveCopy(desk, to: "target.md")
        desk.press("w")
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(desk.openFiles, ["a.md"])
        XCTAssertEqual(try desk.contents("target.md"), "old target\n")

        disk.letGo()
        try await waitUntil { desk.controller.workspaces.isEmpty }
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(try desk.contents("target.md"), "# A\n")
        XCTAssertTrue(desk.questions.isEmpty)
        XCTAssertTrue(desk.errors.isEmpty)
    }

    func testOpeningAnotherFileWaitsForAQueuedCopy() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        saveCopy(desk, to: "notes/copy-of-a.md")
        try desk.controller.openFile(atRelativePath: "b.md")
        disk.letGo()
        try await waitUntil { desk.openFiles == ["b.md"] }
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(try desk.contents("notes/copy-of-a.md"), "# A\n")
        XCTAssertEqual(desk.text, "# B\n")
        XCTAssertEqual(desk.editor.currentFileURL, desk.url("notes/b.md"))
    }

    func testAQueuedCopyNeverTakesOverTheNextDocument() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        saveCopy(desk, to: "copy-of-a.md")
        desk.press("w")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        disk.letGo()
        try await waitUntil { desk.openFiles == ["b.md"] }
        try await giveWrongFollowUpsTime()
        desk.type("my edit to b ")
        desk.press("s")
        try await waitUntil { !desk.controller.isDocumentDirty }
        XCTAssertEqual(try desk.contents("notes/b.md"), "my edit to b # B\n")
        XCTAssertEqual(try desk.contents("copy-of-a.md"), "# A\n")
    }

    func testADocumentKeepsItsEditorUntilItsSavesEnd() async throws {
        let desk = try makeDesk(manyFiles, warmCapacity: 2)
        try openMany(desk)
        let session = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("important ")
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        desk.press("s")
        for key in ["1", "2", "3"] {
            desk.press(key)
        }
        XCTAssertEqual(desk.controller.workspaces.map(\.isWarm), [false, false, true, true])
        disk.letGo()
        try await waitUntil { !session.hasUnfinishedWork }
        XCTAssertEqual(try desk.contents("notes/a.md"), "important # A\n")

        for key in ["1", "2"] {
            desk.press(key)
        }
        XCTAssertEqual(desk.controller.workspaces.map(\.isWarm), [true, true, false, false])
        XCTAssertEqual(desk.quit(), .terminateNow)
    }

    func testManySlowSavesOnlyStretchTheCacheForAWhile() async throws {
        let desk = try makeDesk(manyFiles, warmCapacity: 1)
        var disks: [SlowDisk] = []
        for name in ["w1.md", "w2.md", "w3.md"] {
            _ = try desk.controller.openStandaloneFile(at: desk.url(name))
            desk.type("edit ")
            disks.append(makeSlow(desk.url(name)))
            desk.press("s")
        }
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        XCTAssertEqual(desk.controller.workspaces.map(\.isWarm), [true, true, true, true])
        disks.forEach { $0.letGo() }
        try await waitUntil { !desk.controller.workspaces.contains(where: \.hasUnfinishedWork) }
        XCTAssertEqual(try ["w1.md", "w2.md", "w3.md"].map(desk.contents), ["edit 1\n", "edit 2\n", "edit 3\n"])
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        XCTAssertEqual(desk.controller.workspaces.map(\.isWarm), [false, false, false, false, true])
    }

    func testTextTypedDuringTheFirstSaveOfANoteStaysUnsaved() async throws {
        let desk = try makeDesk(manyFiles, warmCapacity: 2)
        try openMany(desk)
        desk.press("n")
        desk.type("first")
        desk.saveTo = desk.url("new.md")
        let disk = try await startSlowSave(desk, of: "new.md")
        desk.type("late ")
        for key in ["1", "2", "3"] {
            desk.press(key)
        }
        disk.letGo()
        try await waitUntil { desk.openFiles.last == "new.md" }
        for key in ["1", "2", "3"] {
            desk.press(key)
        }
        XCTAssertEqual(desk.controller.workspaces.map(\.isDirty), [false, false, false, true])
        XCTAssertEqual(desk.quit(), .terminateCancel)
        XCTAssertEqual(desk.questions, [UnsavedChangesQuestion(fileName: "new.md")])
        XCTAssertEqual(desk.text, "late first")
        XCTAssertEqual(try desk.contents("new.md"), "first")
    }

    func testTextWithAFileIsCleanOnlyWhenItIsKnownToMatch() throws {
        let desk = try makeDesk(notes, warmCapacity: 1)
        let session = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        XCTAssertFalse(session.isDirty)
        desk.editor.loadDocument(text: "from nowhere", stabilize: true)
        XCTAssertTrue(session.isDirty)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        XCTAssertFalse(session.isWarm)
        XCTAssertTrue(session.isDirty)
    }

    func testANoteStaysApartFromAFolderThatIsBeingSaved() async throws {
        let desk = try makeDesk(notes.merging(["other.md": "# Other\n"]) { $1 })
        _ = try desk.controller.openStandaloneFile(at: desk.url("other.md"))
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.press("n")
        desk.type("note")
        desk.saveTo = desk.url("notes/new.md")
        let disk = try await startSlowSave(desk, of: "notes/new.md")
        desk.press("2")
        saveCopy(desk, to: "notes/copy.md")
        desk.press("1")
        disk.letGo()
        try await waitUntil { desk.openFiles == ["other.md", "copy.md", "new.md"] }
        XCTAssertEqual(try desk.contents("notes/copy.md"), "# A\n")
        XCTAssertEqual(try desk.contents("notes/new.md"), "note")
    }

    func testSavingAgainDuringTheFirstSaveOfANoteDoesNotAskAgain() async throws {
        let desk = try makeDesk()
        desk.press("n")
        desk.type("first")
        desk.saveTo = desk.url("notes/new.md")
        let disk = try await startSlowSave(desk, of: "notes/new.md")
        desk.type("late ")
        desk.press("s")
        disk.letGo()
        try await waitUntil { desk.controller.activeFileURL != nil && !desk.controller.isDocumentDirty }
        XCTAssertEqual(desk.suggestions.count, 1)
        XCTAssertEqual(try desk.contents("notes/new.md"), "late first")
    }

    func testACopyFollowsANoteThatJoinsItsFolder() async throws {
        let desk = try makeDesk(notes)
        let folder = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.press("n")
        desk.type("note")
        desk.saveTo = desk.url("notes/first.md")
        let disk = try await startSlowSave(desk, of: "notes/first.md")
        saveCopy(desk, to: "notes/second.md")
        disk.letGo()
        try await waitUntil { desk.openFiles == ["second.md"] }
        XCTAssertTrue(desk.controller.activeWorkspace === folder)
        XCTAssertEqual(desk.editor.currentFileURL, folder.activeFileURL)
        XCTAssertEqual(try desk.contents("notes/first.md"), "note")
        XCTAssertEqual(try desk.contents("notes/second.md"), "note")
    }

    func testTheWindowNeverGoesBlankWhenANoteIsSavedIntoTheFolderOnScreen() async throws {
        for isChoosing in [false, true] {
            let desk = try makeDesk(notes)
            _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
            desk.press("n")
            desk.type("note")
            var choose: ((URL?) -> Void)?
            desk.controller.askWhereToSave = { _, _, completion in choose = completion }
            desk.press("s")
            if isChoosing {
                try desk.controller.openStartupTarget(.resolve(path: desk.root.path))
                choose?(desk.url("notes/new.md"))
            } else {
                let disk = makeSlow(desk.url("notes/new.md"))
                choose?(desk.url("notes/new.md"))
                try await waitUntil { disk.isHoldingASave }
                desk.press("1")
                disk.letGo()
            }
            try await waitUntil { desk.openFiles == ["a.md", "new.md"] }
            XCTAssertNotNil(desk.editor.scrollView.window)
            XCTAssertEqual(desk.text, "# A\n")
            XCTAssertEqual(desk.controller.window?.title, "a.md")
            desk.press("2")
            XCTAssertEqual(desk.text, "note")
            XCTAssertNotNil(desk.editor.scrollView.window)
        }
    }

    func testClosingDuringASaveAsksNothingWhenTheSaveIsEnough() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("edit ")
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        desk.press("w")
        XCTAssertTrue(desk.questions.isEmpty)
        desk.press("1")
        disk.letGo()
        try await waitUntil { desk.controller.workspaces.count == 1 }
        XCTAssertEqual(desk.openFiles, ["b.md"], "the document that was asked about closes, not the one on screen")
        XCTAssertTrue(desk.questions.isEmpty)
        XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
    }

    func testADocumentAboutToCloseIsNotMoved() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.press("n")
        desk.type("note")
        desk.saveTo = desk.url("notes/new.md")
        let noteDisk = try await startSlowSave(desk, of: "notes/new.md")
        desk.press("w")
        noteDisk.letGo()
        try await waitUntil { desk.openFiles == ["a.md"] }
        XCTAssertEqual(try desk.contents("notes/new.md"), "note")

        let copyDisk = makeSlow(desk.url("outside.md"))
        saveCopy(desk, to: "outside.md")
        try await waitUntil { copyDisk.isHoldingASave }
        try desk.controller.openFile(atRelativePath: "b.md")
        copyDisk.letGo()
        try await waitUntil { desk.openFiles == ["b.md"] }
        XCTAssertEqual(desk.text, "# B\n")
        XCTAssertEqual(try desk.contents("outside.md"), "# A\n")
    }

    func testAFailedCopyStopsWhatWaitedForIt() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        saveCopy(desk, to: "missing/copy.md")
        XCTAssertEqual(desk.quit(), .terminateLater)
        try await waitUntil { !desk.replies.isEmpty }
        XCTAssertEqual(desk.replies, [false])

        saveCopy(desk, to: "missing/copy.md")
        desk.press("w")
        try await waitUntil { desk.errors.count == 2 && !desk.controller.fileLifecycle.isAsking }
        XCTAssertEqual(desk.openFiles, ["a.md"])
        XCTAssertTrue(desk.questions.isEmpty)
        desk.press("w")
        XCTAssertTrue(desk.controller.workspaces.isEmpty)
    }

    func testADocumentKeepsItsEditorWhileItsSavePanelIsOpen() async throws {
        let desk = try makeDesk(manyFiles, warmCapacity: 2)
        desk.press("n")
        desk.type("note")
        var choose: ((URL?) -> Void)?
        desk.controller.askWhereToSave = { _, _, completion in choose = completion }
        desk.press("s")
        try openMany(desk)
        choose?(desk.url("new.md"))
        try await waitUntil { desk.openFiles.first == "new.md" }
        XCTAssertEqual(try desk.contents("new.md"), "note")
    }

    func testAnEmptyNoteStaysOpenWhileItIsBeingSaved() async throws {
        let desk = try makeDesk(notes)
        desk.press("n")
        desk.saveTo = desk.url("new.md")
        let disk = try await startSlowSave(desk, of: "new.md")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        disk.letGo()
        try await waitUntil { desk.openFiles == ["new.md", "a.md"] }
        XCTAssertEqual(try desk.contents("new.md"), "")
    }
}
