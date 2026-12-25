import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// A save through a link writes the real file, keeps the link, and never leaves the open folder by surprise.
@MainActor
final class SymlinkSaveTests: FileLifecycleTestCase {
    private let threeLines = "one\ntwo\nthree\n"

    private func link(_ desk: Desk, _ path: String, to target: String) throws {
        let folder = desk.url(path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: desk.url(path))
        try FileManager.default.createSymbolicLink(atPath: desk.url(path).path, withDestinationPath: target)
    }

    private func target(_ desk: Desk, _ path: String) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: desk.url(path).path)
    }

    private func names(in desk: Desk, _ path: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: desk.url(path).path).sorted()
    }

    private func realPath(_ desk: Desk, _ path: String) -> String {
        CanonicalFilePath(url: desk.url(path)).path
    }

    private func shownPath(_ desk: Desk, _ path: String) -> String {
        (realPath(desk, path) as NSString).abbreviatingWithTildeInPath
    }

    /// An open folder with `outside.md`, which leads to `far/real.md`.
    private func makeDeskWithLinkOut(watches: Bool = false) throws -> Desk {
        let desk = try makeDesk(["notes/a.md": "# A\n", "far/real.md": "real\n"], watches: watches)
        try link(desk, "notes/outside.md", to: "../far/real.md")
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        try desk.controller.openFile(atRelativePath: "outside.md")
        XCTAssertEqual(desk.text, "real\n")
        return desk
    }

    // MARK: - Which file is written

    func testASaveWritesTheFileAtTheEndOfTheLinks() async throws {
        let cases: [(name: String, links: [(path: String, target: String)])] = [
            ("one link", [("notes/link.md", "real.md")]),
            ("a link to a link", [("notes/link.md", "middle.md"), ("notes/middle.md", "real.md")]),
            ("an absolute link", [("notes/link.md", "ABSOLUTE")]),
            // Here “..” is the folder above notes/deep/er, and not the one above notes/short.
            ("“..” behind a linked folder", [("notes/short", "deep/er"), ("notes/deep/er/link.md", "../../real.md")])
        ]
        for (name, links) in cases {
            let desk = try makeDesk(["notes/real.md": threeLines, "notes/deep/er/x.md": ""])
            for (path, target) in links {
                try link(desk, path, to: target == "ABSOLUTE" ? realPath(desk, "notes/real.md") : target)
            }
            let opened = links[0].path == "notes/short" ? "notes/short/link.md" : "notes/link.md"
            _ = try desk.controller.openStandaloneFile(at: desk.url(opened))
            desk.editor.textView.insertText("2", replacementRange: NSRange(location: 4, length: 3))
            desk.press("s")
            try await waitForSaves(desk)

            XCTAssertEqual(try desk.contents("notes/real.md"), "one\n2\nthree\n", name)
            for (path, target) in links where target != "ABSOLUTE" {
                XCTAssertEqual(self.target(desk, path), target, name)
            }
            XCTAssertNotNil(target(desk, links[0].path), name)
            XCTAssertFalse(desk.controller.isDocumentDirty, name)
            XCTAssertTrue(desk.errors.isEmpty, "\(name) \(desk.errors)")
            XCTAssertTrue(desk.linkQuestions.isEmpty, name)
            XCTAssertFalse(try names(in: desk, "notes").contains { $0.contains("tmp") }, name)
        }
    }

    func testAMissingFileIsCreatedWhereTheLinkPoints() async throws {
        let desk = try makeDesk(["real/real.md": "old\n"], watches: true)
        try link(desk, "notes/link.md", to: "../real/real.md")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/link.md"))
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        desk.type("new ")
        try FileManager.default.removeItem(at: desk.url("real/real.md"))
        let disk = try await startSlowSave(desk, of: "real/real.md")
        desk.type("more ")
        desk.press("s")
        disk.letGo()
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("real/real.md"), "more new old\n")
        XCTAssertEqual(target(desk, "notes/link.md"), "../real/real.md")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")

        // Its own save must not come back as a change by someone else, because a reload clears undo.
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(desk.editor.textView.undoManager?.canUndo, true)
    }

    func testLinksThatLeadNowhereFailWithAReasonAndChangeNothing() async throws {
        for target in ["link.md", "../gone/real.md"] {
            let desk = try makeDesk(["real/real.md": "old\n"])
            let reason = target == "link.md"
                ? "It is a link that leads back to itself"
                : "The folder “\(shownPath(desk, "gone"))” doesn’t exist"
            try link(desk, "notes/link.md", to: "../real/real.md")
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/link.md"))
            desk.type("new ")
            try link(desk, "notes/link.md", to: target)
            desk.press("s")
            try await waitForSaves(desk)

            let failure = try XCTUnwrap(desk.errors.first as? SaveFailure, target)
            XCTAssertEqual(desk.errors.count, 1, target)
            XCTAssertTrue(failure.recoverySuggestion?.hasPrefix(reason) == true, "\(failure.recoverySuggestion ?? "")")
            XCTAssertEqual(self.target(desk, "notes/link.md"), target)
            XCTAssertEqual(try names(in: desk, "notes"), ["link.md"])
            XCTAssertEqual(try desk.contents("real/real.md"), "old\n")
            XCTAssertEqual(desk.text, "new old\n")
            XCTAssertTrue(desk.controller.isDocumentDirty, target)
        }
    }

    func testAFileWithoutWritePermissionKeepsLinkFileAndText() async throws {
        let desk = try makeDesk(["locked/real.md": "old\n"])
        try link(desk, "notes/link.md", to: "../locked/real.md")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/link.md"))
        desk.type("new ")
        XCTAssertEqual(chmod(desk.url("locked/real.md").path, 0o444), 0)
        desk.press("s")
        try await waitForSaves(desk)

        XCTAssertEqual((desk.errors as? [SaveFailure])?.map(\.reason), [.readOnly(.permissions)])
        XCTAssertEqual(target(desk, "notes/link.md"), "../locked/real.md")
        XCTAssertEqual(try names(in: desk, "locked"), ["real.md"])
        XCTAssertEqual(try desk.contents("locked/real.md"), "old\n")
        XCTAssertEqual(desk.text, "new old\n")
        XCTAssertTrue(desk.controller.isDocumentDirty)
    }

    // MARK: - Links that change

    func testALinkThatChangesDuringTheSaveIsNotFollowedToTheOtherFile() async throws {
        let desk = try makeDesk(["notes/one.md": "same\n", "notes/two.md": "same\n"])
        try link(desk, "notes/link.md", to: "one.md")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/link.md"))
        desk.type("new ")
        // Another app has the real file open, and the save waits for it.
        let disk = try await startSlowSave(desk, of: "notes/one.md")
        try link(desk, "notes/link.md", to: "two.md")
        disk.letGo()
        try await waitForSaves(desk)

        XCTAssertEqual(try desk.contents("notes/one.md"), "same\n")
        XCTAssertEqual(try desk.contents("notes/two.md"), "same\n")
        XCTAssertEqual(desk.errors as? [SaveFailure], [SaveFailure(fileName: "link.md", reason: .linkChangedMeanwhile)])
        XCTAssertEqual(desk.text, "new same\n")
        XCTAssertTrue(desk.controller.isDocumentDirty)

        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/one.md"), "same\n")
        XCTAssertEqual(try desk.contents("notes/two.md"), "new same\n")
        XCTAssertEqual(target(desk, "notes/link.md"), "two.md")
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    func testALinkThatChangesAndChangesBackDuringTheSaveIsNotFollowedEither() async throws {
        let desk = try makeDesk(["notes/one.md": "same\n", "notes/two.md": "same\n"])
        try link(desk, "notes/link.md", to: "one.md")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/link.md"))
        desk.type("new ")
        let disk = makeSlow(desk.url("notes/two.md"))
        desk.press("s")
        try link(desk, "notes/link.md", to: "two.md")
        try await waitUntil { disk.isHoldingASave || !desk.errors.isEmpty }
        try link(desk, "notes/link.md", to: "one.md")
        disk.letGo()
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/two.md"), "same\n")
        XCTAssertEqual((desk.errors as? [SaveFailure])?.map(\.reason), [.linkChangedMeanwhile])
        XCTAssertTrue(desk.controller.isDocumentDirty)
    }

    func testAFolderLinkThatChangesDuringTheSaveIsNotFollowedEither() async throws {
        let desk = try makeDesk(["notes/v1/x.md": "same\n", "notes/v2/x.md": "same\n"])
        try link(desk, "notes/now", to: "v1")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/now/x.md"))
        desk.type("new ")
        let disk = try await startSlowSave(desk, of: "notes/v1/x.md")
        try link(desk, "notes/now", to: "v2")
        disk.letGo()
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/v1/x.md"), "same\n")
        XCTAssertEqual(try desk.contents("notes/v2/x.md"), "same\n")
        XCTAssertEqual((desk.errors as? [SaveFailure])?.map(\.reason), [.linkChangedMeanwhile])
        XCTAssertTrue(desk.controller.isDocumentDirty)
    }

    func testALinkThatChangedSinceTheFileWasOpenedShowsTheOtherVersion() async throws {
        let desk = try makeDesk(["notes/one.md": "one\n", "notes/two.md": "two\n"])
        try link(desk, "notes/link.md", to: "one.md")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/link.md"))
        desk.type("new ")
        try link(desk, "notes/link.md", to: "two.md")
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/one.md"), "one\n")
        XCTAssertEqual(try desk.contents("notes/two.md"), "two\n")
        XCTAssertEqual(desk.editor.conflictBannerState.details?.diskText, "two\n")
        XCTAssertEqual(desk.text, "new one\n")
    }

    func testTwoLinksToOneFileInTwoWorkspacesNeverOverwriteEachOther() async throws {
        let desk = try makeDesk(["real/real.md": "old\n", "left/x.md": "", "right/x.md": ""])
        try link(desk, "left/l.md", to: "../real/real.md")
        try link(desk, "right/r.md", to: "../real/real.md")
        let left = try desk.controller.openWorkspace(at: desk.url("left"), initialFileURL: desk.url("left/l.md"))
        desk.type("left ")
        let right = try desk.controller.openWorkspace(at: desk.url("right"), initialFileURL: desk.url("right/r.md"))
        desk.type("right ")
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("real/real.md"), "right old\n")

        try desk.controller.selectWorkspace(id: left.id)
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("real/real.md"), "right old\n")
        XCTAssertEqual(desk.text, "left old\n")
        XCTAssertTrue(desk.editor.conflictBannerState.isVisible)

        desk.editor.keepMyEdits()
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("real/real.md"), "left old\n")
        XCTAssertFalse(right.isDirty)
        try await waitUntil("the other workspace shows it") { right.text == "left old\n" }
        XCTAssertEqual([target(desk, "left/l.md"), target(desk, "right/r.md")], ["../real/real.md", "../real/real.md"])
    }

    // MARK: - Out of the folder

    func testALinkOutOfTheFolderShowsItsRealPathAndAsksOnce() async throws {
        let desk = try makeDeskWithLinkOut()
        let shown = shownPath(desk, "far/real.md")
        XCTAssertEqual(desk.controller.window?.title, shown)
        XCTAssertEqual(desk.controller.breadcrumbBar.breadcrumbDisplayText, shown)

        desk.type("one ")
        desk.agreesToLinks = false
        desk.press("s")
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(desk.linkQuestions, [LinkQuestion(fileName: "outside.md", realPath: realPath(desk, "far/real.md"))])
        XCTAssertEqual(try desk.contents("far/real.md"), "real\n")
        XCTAssertTrue(desk.controller.isDocumentDirty)
        XCTAssertFalse(desk.controller.fileLifecycle.isAsking)

        desk.agreesToLinks = true
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(desk.linkQuestions.count, 2)
        XCTAssertEqual(try desk.contents("far/real.md"), "one real\n")
        XCTAssertEqual(target(desk, "notes/outside.md"), "../far/real.md")

        desk.type("two ")
        desk.press("s")
        try await waitForSaves(desk)
        try desk.controller.openFile(atRelativePath: "a.md")
        XCTAssertEqual(desk.controller.window?.title, "a.md")
        desk.type("inside ")
        desk.press("s")
        try await waitForSaves(desk)
        try desk.controller.openFile(atRelativePath: "outside.md")
        desk.type("three ")
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(desk.linkQuestions.count, 2, "once per document")
        XCTAssertEqual(try desk.contents("far/real.md"), "three two one real\n")
        XCTAssertEqual(try desk.contents("notes/a.md"), "inside # A\n")
    }

    func testTheAnswerCountsInEveryWorkspaceUntilGalleyEnds() async throws {
        let desk = try makeDeskWithLinkOut()
        func save(_ text: String) async throws {
            desk.type(text)
            desk.press("s")
            try await waitForSaves(desk)
        }
        try await save("one ")
        XCTAssertEqual(desk.linkQuestions.count, 1)
        desk.press("w")
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/outside.md"))
        try await save("two ")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/outside.md"))
        try await save("three ")
        XCTAssertEqual(desk.linkQuestions.count, 1)
        XCTAssertEqual(try desk.contents("far/real.md"), "three two one real\n")

        // The answer was not about this folder.
        try link(desk, "strange/README.md", to: "../far/real.md")
        _ = try desk.controller.openWorkspace(at: desk.url("strange"), initialFileURL: nil)
        try await save("four ")
        XCTAssertEqual(desk.linkQuestions.map(\.fileName), ["outside.md", "README.md"])
    }

    func testANewFileInALinkedFolderAsksOnce() async throws {
        let desk = try makeDesk(["notes/a.md": "# A\n", "far/real.md": "real\n"])
        try link(desk, "notes/linked", to: "../far")
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        saveCopy(desk, to: "notes/linked/new.md")
        try await waitForSaves(desk)
        XCTAssertEqual(desk.linkQuestions.map(\.realPath), [realPath(desk, "far/new.md")])
        desk.type("more ")
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(desk.linkQuestions.count, 1)
        XCTAssertEqual(try desk.contents("far/new.md"), "more # A\n")
    }

    func testTheAnswerIsOnlyAboutTheFileInTheQuestion() async throws {
        let desk = try makeDeskWithLinkOut()
        try Data("real\n".utf8).write(to: desk.url("far/other.md"))
        desk.controller.askAboutLink = { _, question, completion in
            desk.linkQuestions.append(question)
            if desk.linkQuestions.count == 1 {
                try? self.link(desk, "notes/outside.md", to: "../far/other.md")
                desk.press("s")
            }
            completion(true)
        }
        desk.type("new ")
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(desk.ignoredCommands, 1, "the question is still open")
        XCTAssertEqual(try desk.contents("far/real.md"), "real\n")
        XCTAssertEqual(try desk.contents("far/other.md"), "real\n")
        XCTAssertEqual((desk.errors as? [SaveFailure])?.map(\.reason), [.linkChangedMeanwhile])

        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(desk.linkQuestions.map(\.realPath), [realPath(desk, "far/real.md"), realPath(desk, "far/other.md")])
        XCTAssertEqual(try desk.contents("far/other.md"), "new real\n")
        XCTAssertEqual(try desk.contents("far/real.md"), "real\n")
    }

    func testEveryWayToSaveAsksFirst() async throws {
        let followsLink: (Desk) throws -> Void = { desk in
            try Data("[x](outside.md)\n".utf8).write(to: desk.url("notes/a.md"))
            try desk.controller.openFile(atRelativePath: "a.md")
            desk.editor.setSelection(NSRange(location: 1, length: 0))
            desk.press("\r")
            XCTAssertEqual(desk.text, "real\n")
        }
        let isRestored: (Desk) throws -> Void = { desk in
            _ = try desk.controller.saveSession()
            _ = try desk.controller.restoreSession()
        }
        let ways: [(name: String, before: (Desk) throws -> Void, save: (Desk) -> Void)] = [
            ("Cmd+W", { _ in }, { $0.press("w") }),
            ("Cmd+Q", { _ in }, { XCTAssertEqual($0.quit(), .terminateCancel) }),
            ("opened through a link in the text", followsLink, { $0.press("s") }),
            ("after the next launch", isRestored, { $0.press("s") }),
            ("a file that is gone", { try FileManager.default.removeItem(at: $0.url("far/real.md")) }, { $0.press("s") })
        ]
        for (name, before, save) in ways {
            let desk = try makeDeskWithLinkOut()
            try before(desk)
            desk.answers = [.save]
            desk.agreesToLinks = false
            desk.type("new ")
            XCTAssertEqual(desk.controller.window?.title, "\(shownPath(desk, "far/real.md")) — Edited", name)
            let onDisk = try? desk.contents("far/real.md")
            save(desk)
            try await giveWrongFollowUpsTime()
            XCTAssertEqual(desk.linkQuestions.map(\.realPath), [realPath(desk, "far/real.md")], name)
            XCTAssertEqual(try? desk.contents("far/real.md"), onDisk, name)
            XCTAssertEqual(desk.text, "new real\n", name)
            XCTAssertTrue(desk.controller.isDocumentDirty, name)
            XCTAssertFalse(desk.controller.fileLifecycle.isAsking, name)
        }
    }

    func testSaveAsOntoALinkOutOfTheFolderAsksToo() async throws {
        for targetExists in [true, false] {
            let desk = try makeDesk(["notes/a.md": "# A\n", "far/real.md": "real\n"])
            try link(desk, "notes/outside.md", to: "../far/real.md")
            if !targetExists {
                try FileManager.default.removeItem(at: desk.url("far/real.md"))
            }
            _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
            desk.agreesToLinks = false
            saveCopy(desk, to: "notes/outside.md")
            try await giveWrongFollowUpsTime()
            XCTAssertEqual(desk.linkQuestions.map(\.realPath), [realPath(desk, "far/real.md")])
            XCTAssertEqual(try? desk.contents("far/real.md"), targetExists ? "real\n" : nil)
            XCTAssertEqual(desk.openFiles, ["a.md"])

            desk.agreesToLinks = true
            saveCopy(desk, to: "notes/outside.md")
            try await waitForSaves(desk)
            XCTAssertEqual(try desk.contents("far/real.md"), "# A\n")
            XCTAssertEqual(target(desk, "notes/outside.md"), "../far/real.md")

            saveCopy(desk, to: "far/new.md")
            try await waitForSaves(desk)
            XCTAssertEqual(try desk.contents("far/new.md"), "# A\n")
            XCTAssertEqual(desk.linkQuestions.count, 2, "a place the user picked is no surprise")
        }
    }

    func testTheQuestionOnScreen() async throws {
        let desk = try makeDeskWithLinkOut()
        let window = desk.controller.window!
        window.orderBack(nil)
        desk.controller.askAboutLink = SavePrompts.showLinkSheet
        desk.type("new ")
        desk.press("s")
        let shown = shownPath(desk, "far/real.md")
        XCTAssertTrue(texts(in: window.attachedSheet).contains("This is a link to \(shown). Save there?"))
        try click("Cancel", in: window.attachedSheet)
        try await waitUntil { window.attachedSheet == nil && !desk.controller.fileLifecycle.isAsking }
        XCTAssertEqual(try desk.contents("far/real.md"), "real\n")

        desk.press("s")
        try click("Save", in: window.attachedSheet)
        try await waitUntil { !desk.controller.isDocumentDirty }
        XCTAssertEqual(try desk.contents("far/real.md"), "new real\n")
    }

    // MARK: - Changes by others

    func testAChangeToAFileOutsideTheFolderIsSeenWithoutReadingItsFolder() async throws {
        let desk = try makeDesk(["notes/a.md": "# A\n", "far/real.md": "real\n", "far/locked/x.md": ""], watches: true)
        // Walking `far` would fail here.
        let locked = desk.url("far/locked").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
        try link(desk, "notes/outside.md", to: "../far/real.md")
        let session = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/outside.md"))
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()

        for text in ["theirs\n", "theirs, replaced\n"] {
            try Data(text.utf8).write(to: desk.url("far/real.md"), options: text == "theirs\n" ? [] : .atomic)
            try await waitUntil(text) { desk.text == text }
        }
        desk.type("mine ")
        try Data("again\n".utf8).write(to: desk.url("far/real.md"))
        try await waitUntil("no banner") { desk.editor.conflictBannerState.details?.diskText == "again\n" }
        desk.editor.keepMyEdits()
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("far/real.md"), "mine theirs, replaced\n")
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")

        let file = CanonicalFilePath(url: desk.url("far/real.md"))
        XCTAssertTrue(session.linkedFileWatcherBox.isWatching(rootPath: file))
        try desk.controller.openFile(atRelativePath: "a.md")
        XCTAssertFalse(session.linkedFileWatcherBox.isWatching(rootPath: file), "another file is open now")
        try desk.controller.openFile(atRelativePath: "outside.md")
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        XCTAssertTrue(session.linkedFileWatcherBox.isWatching(rootPath: file))
        desk.press("w")
        XCTAssertFalse(session.linkedFileWatcherBox.isWatching(rootPath: file))
    }

    func testOpeningAndClosingFiftyLinkedFilesLeavesNoFileOpen() async throws {
        let desk = try makeDesk(["notes/a.md": "# A\n"], watches: true)
        for index in 0...50 {
            try FileManager.default.createDirectory(at: desk.url("far"), withIntermediateDirectories: true)
            try Data("real\n".utf8).write(to: desk.url("far/\(index).md"))
            try link(desk, "notes/l\(index).md", to: "../far/\(index).md")
        }
        let session = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        let openAndClose: (Int) throws -> Void = { index in
            try desk.controller.openFile(atRelativePath: "l\(index).md")
            desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
            let file = CanonicalFilePath(url: desk.url("far/\(index).md"))
            XCTAssertTrue(session.linkedFileWatcherBox.isWatching(rootPath: file))
            try desk.controller.openFile(atRelativePath: "a.md")
        }
        // The first one opens what the app keeps for good.
        try openAndClose(0)
        let before = try FileSystemTestSupport.countOpenFileDescriptorsInDevFD()
        for index in 1...50 {
            try openAndClose(index)
        }
        try await waitUntil("files stay open") {
            (try? FileSystemTestSupport.countOpenFileDescriptorsInDevFD()) ?? .max <= before
        }
    }
}
