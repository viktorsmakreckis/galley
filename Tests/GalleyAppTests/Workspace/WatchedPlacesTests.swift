import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// Where the open file is can change while it is open, and Galley watches the new place.
@MainActor
final class WatchedPlacesTests: FileLifecycleTestCase {
    private let files = FileManager.default

    private func link(_ path: String, to target: String, on desk: Desk) throws {
        try files.createDirectory(at: desk.url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try? files.removeItem(at: desk.url(path))
        try files.createSymbolicLink(atPath: desk.url(path).path, withDestinationPath: target)
    }

    private func write(_ text: String, to path: String, on desk: Desk) throws {
        try Data(text.utf8).write(to: desk.url(path))
    }

    private func waitForText(_ text: String, on desk: Desk, _ what: String, line: UInt = #line) async throws {
        try await waitUntil("\(what): \(desk.text)", line: line) { desk.text == text }
    }

    // MARK: - Links

    func testALinkOnTheWayToTheFileLeadsElsewhere() async throws {
        let contents = ["real/v1/x.md": "one\n", "real/v2/x.md": "two\n", "notes/a.md": ""]
        let ways: [(name: String, links: [(String, String)], change: (String, String), file: String, folder: String?)] = [
            ("a folder", [("far/now", "../real/v1")], ("far/now", "../real/v2"), "far/now/x.md", nil),
            ("a second link", [("notes/l.md", "../far/m.md"), ("far/m.md", "../real/v1/x.md")],
             ("far/m.md", "../real/v2/x.md"), "notes/l.md", nil),
            ("a second link, from an open folder", [("notes/l.md", "../far/m.md"), ("far/m.md", "../real/v1/x.md")],
             ("far/m.md", "../real/v2/x.md"), "notes/l.md", "notes"),
            ("a link in an open folder", [("notes/l.md", "../real/v1/x.md")],
             ("notes/l.md", "../real/v2/x.md"), "notes/l.md", "notes")
        ]
        for (name, links, change, file, folder) in ways {
            let desk = try makeDesk(contents, watches: true)
            for (path, target) in links {
                try link(path, to: target, on: desk)
            }
            if let folder {
                try desk.controller.openWorkspace(at: desk.url(folder), initialFileURL: desk.url(file))
            } else {
                try desk.controller.openStandaloneFile(at: desk.url(file))
            }
            try await letTheWatchersStart(desk)
            XCTAssertEqual(desk.text, "one\n", name)

            try link(change.0, to: change.1, on: desk)
            try await waitForText("two\n", on: desk, name)
            try await letTheWatchersStart(desk)
            try write("theirs\n", to: "real/v2/x.md", on: desk)
            try await waitForText("theirs\n", on: desk, "\(name), later change")
            try write("old place\n", to: "real/v1/x.md", on: desk)
            try await giveWrongFollowUpsTime()
            XCTAssertEqual(desk.text, "theirs\n", name)
            XCTAssertTrue(desk.errors.isEmpty, "\(name) \(desk.errors)")
        }
    }

    func testAFileAloneBecomesALinkIntoASubfolder() async throws {
        let desk = try makeDesk(["notes/a.md": "alone\n", "notes/sub/b.md": "real\n", "notes/sub/c.md": "other\n"], watches: true)
        try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        try await letTheWatchersStart(desk)

        try link("notes/a.md", to: "sub/b.md", on: desk)
        try await waitForText("real\n", on: desk, "the link")
        try await letTheWatchersStart(desk)
        try write("theirs\n", to: "notes/sub/b.md", on: desk)
        try await waitForText("theirs\n", on: desk, "the file behind it")
        try link("notes/a.md", to: "sub/c.md", on: desk)
        try await waitForText("other\n", on: desk, "the link again")
    }

    /// Both Workspaces share what is known about the file, whichever was opened first.
    func testALinkLeavesAFileThatAnotherWorkspaceShows() async throws {
        for linkComesFirst in [false, true] {
            let desk = try makeDesk(
                ["notes/in.md": "in\n", "links/x.md": "", "far/other.md": "other\n"], watches: true
            )
            try link("links/l.md", to: "../notes/in.md", on: desk)
            let openFile = { try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/in.md")) }
            let openLink = {
                try desk.controller.openWorkspace(at: desk.url("links"), initialFileURL: desk.url("links/l.md"))
            }
            let viaLink = linkComesFirst ? try openLink() : nil
            let plain = try openFile()
            let linked = try viaLink ?? openLink()
            try await letTheWatchersStart(desk)

            try link("links/l.md", to: "../far/other.md", on: desk)
            try await waitUntil("the link, first: \(linkComesFirst)") { linked.text == "other\n" }
            try await letTheWatchersStart(desk)
            try write("theirs\n", to: "notes/in.md", on: desk)
            try await waitUntil("the file, link first: \(linkComesFirst)") { plain.text == "theirs\n" }
            try write("more\n", to: "far/other.md", on: desk)
            try await waitUntil("the other file, link first: \(linkComesFirst)") { linked.text == "more\n" }
            XCTAssertEqual(plain.text, "theirs\n")
        }
    }

    func testTheTitleOfALinkOutOfAFolderThatIsOpenElsewhere() throws {
        let desk = try makeDesk(["notes/a.md": "# A\n", "far/real.md": "real\n"])
        try link("notes/out.md", to: "../far/real.md", on: desk)
        try link("notes/in.md", to: "a.md", on: desk)
        try desk.controller.openWorkspace(at: desk.root)
        let real = (CanonicalFilePath(url: desk.url("far/real.md")).path as NSString).abbreviatingWithTildeInPath

        try desk.controller.openStandaloneFile(at: desk.url("notes/out.md"))
        XCTAssertEqual(desk.controller.window?.title, real)
        desk.type("new ")
        XCTAssertEqual(desk.controller.window?.title, "\(real) — Edited")
        try desk.controller.openStandaloneFile(at: desk.url("notes/in.md"))
        XCTAssertEqual(desk.controller.window?.title, "in.md")
    }

    func testTheTitleSaysSoWhenALinkLeavesTheFolder() async throws {
        let desk = try makeDesk(["notes/a.md": "same\n", "far/real.md": "same\n"], watches: true)
        try link("notes/l.md", to: "a.md", on: desk)
        let real = (CanonicalFilePath(url: desk.url("far/real.md")).path as NSString).abbreviatingWithTildeInPath
        try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/l.md"))
        try desk.controller.openStandaloneFile(at: desk.url("notes/l.md"))
        try await letTheWatchersStart(desk)
        XCTAssertEqual(desk.controller.window?.title, "l.md")
        try link("notes/l.md", to: "../far/real.md", on: desk)
        try await waitUntil("alone") { desk.controller.window?.title == real }
        try desk.controller.openWorkspace(at: desk.root)
        try await waitUntil("in its folder") { desk.controller.window?.title == real }

        try desk.controller.openFile(atRelativePath: "a.md")
        try await letTheWatchersStart(desk)
        XCTAssertEqual(desk.controller.window?.title, "a.md")
        try link("notes/a.md", to: "../far/real.md", on: desk)
        try await waitUntil("a file that becomes a link") { desk.controller.window?.title == real }
    }

    func testAFileSavedThroughALinkedFolderIsInTheSidebar() async throws {
        let desk = try makeDesk(["notes/a.md": "# A\n", "far/old.md": "old\n"], watches: true)
        try link("notes/out", to: "../far", on: desk)
        let folder = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        try await letTheWatchersStart(desk)
        XCTAssertEqual(folder.worktreeSnapshot?.relativePaths, ["a.md", "out/old.md"])

        saveCopy(desk, to: "notes/out/new.md")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("far/new.md"), "# A\n")
        try await waitUntil("\(folder.worktreeSnapshot?.relativePaths ?? [])") {
            folder.worktreeSnapshot?.relativePaths == ["a.md", "out/new.md", "out/old.md"]
        }
    }

    // MARK: - When the watcher is late

    func testAChangeToTheOpenFileDoesNotWaitForTheFolder() async throws {
        let desk = try makeDesk(["notes/README.md": "# Hello\n"], watches: true)
        // `notes` takes many seconds to read.
        let rules = (0..<20_000).map { "**/a\($0)/**/b/**/c*\n" }.joined()
        try write(rules, to: "notes/.gitignore", on: desk)
        for index in 0..<2_000 {
            try write("", to: "notes/file\(index).md", on: desk)
        }
        let session = try desk.controller.openWorkspace(at: desk.root)
        let folder = CanonicalFilePath(url: desk.root)
        try await waitUntil("no watcher") { session.watcherBox.isWatching(rootPath: folder) }
        try await Task.sleep(for: .milliseconds(200))

        try write("# Changed\n", to: "notes/README.md", on: desk)
        try await waitForText("# Changed\n", on: desk, "the change")
        XCTAssertNil(session.worktreeSnapshot, "the folder was read too fast to tell")
    }

    func testAFileThatMovesOnBeforeItIsWatchedAgain() async throws {
        let desk = try makeDesk(["notes/a.md": "# A\n"], watches: true)
        try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        try await letTheWatchersStart(desk)
        let coordinator = desk.controller.workspaceCoordinator
        let onFileMoved = coordinator.onFileMoved
        coordinator.onFileMoved = { session in
            onFileMoved?(session)
            if session.activeFileURL?.lastPathComponent == "b.md" {
                // As if the one of the new place took its time.
                coordinator.stopAllWatchers()
                XCTAssertEqual(rename(desk.url("notes/b.md").path, desk.url("notes/c.md").path), 0)
            }
        }
        XCTAssertEqual(rename(desk.url("notes/a.md").path, desk.url("notes/b.md").path), 0)
        try await waitUntil("it stays on \(desk.openFiles)") { desk.openFiles == ["c.md"] }
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    func testAFolderThatCouldNotBeWatchedIsWatchedWhenItIsOpenedAgain() async throws {
        let desk = try makeDesk(["notes/a.md": "# A\n"], watches: true)
        let session = try desk.controller.openWorkspace(at: desk.root)
        try await letTheWatchersStart(desk)

        // What is left when macOS refuses to watch.
        let coordinator = desk.controller.workspaceCoordinator
        session.watcherBox.stop()
        let generation = try XCTUnwrap(session.watcherBox.beginGeneration(for: CanonicalFilePath(url: desk.root)))
        let id = session.id
        let reader = try WorktreeFSEventsWatcher(
            rootURL: desk.root, documentIO: coordinator.documentIO, deliveryQueue: .main
        ) { event in
            MainActor.assumeIsolated { coordinator.handleWatcherEvent(event, forWorkspaceId: id) }
        }
        try reader.start(watchesChanges: false)
        XCTAssertTrue(session.watcherBox.installIfCurrent(reader, generation: generation))

        try desk.controller.openWorkspace(at: desk.root)
        try await letTheWatchersStart(desk)
        try write("", to: "notes/b.md", on: desk)
        try await waitUntil("the new file never came") { session.worktreeSnapshot?.relativePaths == ["a.md", "b.md"] }
        try write("theirs\n", to: "notes/a.md", on: desk)
        try await waitForText("theirs\n", on: desk, "the open file")
        XCTAssertFalse(reader.isRunning)
    }

    // MARK: - Disks

    /// These have no way to look for a file by its number. FAT gives that number to the next new file.
    func testARenameOnExFATAndFATIsFollowedInItsFolder() async throws {
        for format in ["ExFAT", "MS-DOS"] {
            try await followARename(on: try makeVolume(format), format)
        }
    }

    private func followARename(on volume: URL, _ format: String) async throws {
        for alone in [false, true] {
            let desk = try makeDesk(notes, in: volume, watches: true)
            if alone {
                try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            } else {
                try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
            }
            try await letTheWatchersStart(desk)
            desk.type("edit ")
            XCTAssertEqual(rename(desk.url("notes/a.md").path, desk.url("notes/c.md").path), 0)
            try await waitUntil("\(format): not followed, alone: \(alone)") { desk.controller.activeFileURL == desk.url("notes/c.md") }
            XCTAssertFalse(desk.editor.isFileMissing)
            XCTAssertEqual(desk.text, "edit # A\n")
            desk.press("s")
            try await waitForSaves(desk)
            XCTAssertEqual(try desk.contents("notes/c.md"), "edit # A\n")

            try await letTheWatchersStart(desk)
            let created = try XCTUnwrap(files.attributesOfItem(atPath: desk.url("notes/c.md").path)[.creationDate])
            try files.removeItem(at: desk.url("notes/c.md"))
            try write("new\n", to: "notes/d.md", on: desk)
            try files.setAttributes([.creationDate: created], ofItemAtPath: desk.url("notes/d.md").path)
            try await waitUntil("\(format): no bar, alone: \(alone)") { desk.editor.isFileMissing }
            XCTAssertEqual(desk.controller.activeFileURL, desk.url("notes/c.md"))
            XCTAssertEqual(desk.text, "edit # A\n")
        }
    }

    func testADiskThatIsUnpluggedAndComesBack() async throws {
        let volume = try makeVolume("APFS")
        let image = volume.deletingLastPathComponent().appendingPathComponent("volume.dmg").path
        let desk = try makeDesk(notes, in: volume, watches: true)
        try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        try await letTheWatchersStart(desk)
        desk.type("mine ")
        XCTAssertTrue(hdiutil("detach", volume.path), "an open file keeps the disk busy")
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(desk.errors.count, 1)
        XCTAssertEqual(desk.text, "mine # A\n")
        XCTAssertTrue(desk.controller.isDocumentDirty)

        XCTAssertTrue(hdiutil("attach", "-nobrowse", "-mountpoint", volume.path, image))
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "mine # A\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertFalse(desk.editor.isFileMissing)
        try write("theirs\n", to: "notes/a.md", on: desk)
        try await waitForText("theirs\n", on: desk, "a later change")
    }
}
