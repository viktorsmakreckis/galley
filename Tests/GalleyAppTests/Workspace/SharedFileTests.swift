import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// All workspaces share what is known about a file on disk, and only the first watcher to look at a
/// changed file is told what is new. It can belong to a workspace that shows another file.
@MainActor
final class SharedFileTests: FileLifecycleTestCase {
    private func write(_ text: String, to path: String, on desk: Desk) throws {
        try Data(text.utf8).write(to: desk.url(path))
    }

    /// What the watcher of another workspace does, before anybody is told.
    private func letAnotherWatcherLook(at path: String, on desk: Desk) throws {
        let documentIO = desk.controller.workspaceCoordinator.documentIO
        let file = CanonicalFilePath(url: desk.url(path))
        let hasLooked = expectation(description: "looked")
        Thread.detachNewThread {
            _ = try? documentIO.evaluateExternalChangeSync(for: file)
            hasLooked.fulfill()
        }
        XCTAssertEqual(XCTWaiter().wait(for: [hasLooked], timeout: 10), .completed)
    }

    /// Opens `notes/a.md` in the folder's workspace and on its own. The second one is on screen.
    private func openTwice(on desk: Desk) throws {
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        XCTAssertEqual(desk.openFiles, ["a.md", "a.md"])
    }

    private func show(_ index: Int, on desk: Desk) throws {
        _ = try desk.controller.selectWorkspace(atZeroBasedIndex: index)
    }

    func testEveryWorkspaceShowsWhatAnotherAppWrote() async throws {
        let paths = ["notes/a.md", "notes/b.md", "notes/c.md", "notes/d.md"]
        for warmCapacity in [6, 1] {
            let desk = try makeDesk(
                Dictionary(uniqueKeysWithValues: paths.map { ($0, "old\n") }),
                warmCapacity: warmCapacity,
                watches: true
            )
            _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url(paths[0]))
            for path in paths.dropFirst() {
                _ = try desk.controller.openStandaloneFile(at: desk.url(path))
            }
            desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()

            for round in 1...4 {
                for path in paths {
                    try write("\(path) \(round)\n", to: path, on: desk)
                }
                for (index, path) in paths.enumerated() {
                    try show(index, on: desk)
                    try await waitUntil("\(path), round \(round), \(warmCapacity) warm") {
                        desk.text == "\(path) \(round)\n"
                    }
                    XCTAssertFalse(desk.editor.conflictBannerState.isVisible)
                }
            }

            for (index, path) in paths.enumerated() {
                try show(index, on: desk)
                desk.type("mine ")
                try write("theirs\n", to: path, on: desk)
                try await waitUntil("\(path), \(warmCapacity) warm") { desk.editor.conflictBannerState.isVisible }
                XCTAssertEqual(desk.text, "mine \(path) 4\n")
                XCTAssertEqual(try desk.contents(path), "theirs\n")
            }
            XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        }
    }

    func testASaveKeepsAVersionThatOnlyAnotherWorkspaceKnows() async throws {
        typealias Step = (Desk) async throws -> Void
        let theyWrite: Step = { desk in
            try self.write("theirs\n", to: "notes/a.md", on: desk)
            try self.letAnotherWatcherLook(at: "notes/a.md", on: desk)
        }
        let type: Step = { $0.type("mine ") }
        let undo: Step = { $0.editor.textView.undoManager?.undo() }
        let redo: Step = { $0.editor.textView.undoManager?.redo() }
        let seeAnotherVersionAndKeepMine: Step = { desk in
            try self.write("seen\n", to: "notes/a.md", on: desk)
            desk.press("s")
            try await self.waitForSaves(desk)
            XCTAssertTrue(desk.editor.conflictBannerState.isVisible)
            desk.errors = []
            try await theyWrite(desk)
            desk.editor.keepMyEdits()
        }
        let typeWhileASaveEnds: Step = { desk in
            desk.type("first ")
            let disk = try await self.startSlowSave(desk, of: "notes/a.md")
            desk.type("mine ")
            disk.letGo()
            try self.blockTheMainThread { try desk.contents("notes/a.md") != "# A\n" }
            try await theyWrite(desk)
            try await self.waitForSaves(desk)
        }
        let cases: [(name: String, steps: [Step], mine: String)] = [
            ("then typing", [theyWrite, type], "mine # A\n"),
            ("after typing", [type, theyWrite], "mine # A\n"),
            ("undone and typed again", [type, theyWrite, undo, type], "mine # A\n"),
            ("undone and redone", [type, undo, theyWrite, redo], "mine # A\n"),
            ("behind the banner", [type, seeAnotherVersionAndKeepMine], "mine # A\n"),
            ("right after a save", [typeWhileASaveEnds], "mine first # A\n")
        ]
        for (name, steps, mine) in cases {
            let desk = try makeDesk(notes)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            for step in steps {
                try await step(desk)
            }
            // Once the banner is up, Cmd+S means that the user wants their own version.
            if !desk.editor.conflictBannerState.isVisible {
                desk.press("s")
                try await waitForSaves(desk)
                XCTAssertEqual(
                    desk.errors as? [SaveFailure],
                    [SaveFailure(fileName: "a.md", reason: .changedOnDisk)],
                    name
                )
            }
            XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n", name)
            XCTAssertEqual(desk.text, mine, name)
            XCTAssertTrue(desk.editor.conflictBannerState.isVisible, name)
        }
    }

    func testASaveIsShownInTheOtherWorkspaceWithTheFile() async throws {
        for warmCapacity in [6, 1] {
            let desk = try makeDesk(notes, warmCapacity: warmCapacity)
            try openTwice(on: desk)
            desk.type("one ")
            desk.press("s")
            try await waitForSaves(desk)
            try show(0, on: desk)
            try await waitUntil("\(warmCapacity) warm") { desk.text == "one # A\n" }
            XCTAssertFalse(desk.controller.isDocumentDirty)
            XCTAssertFalse(desk.editor.conflictBannerState.isVisible)

            desk.type("unsaved ")
            try show(1, on: desk)
            XCTAssertEqual(desk.text, "one # A\n", "unsaved edits stay where they were typed")
            desk.type("two ")
            desk.press("s")
            try await waitForSaves(desk)
            XCTAssertFalse(desk.editor.conflictBannerState.isVisible)
            try show(0, on: desk)
            try await waitUntil("\(warmCapacity) warm") { desk.editor.conflictBannerState.isVisible }
            XCTAssertEqual(desk.text, "unsaved one # A\n")
            XCTAssertEqual(try desk.contents("notes/a.md"), "two one # A\n")
            XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        }
    }

    func testOnlyUnsavedEditsMakeAConflict() async throws {
        let desk = try makeDesk(notes, watches: true)
        try openTwice(on: desk)
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        desk.type("mine ")
        for theirs in ["theirs\n", "theirs again\n"] {
            try write(theirs, to: "notes/a.md", on: desk)
            try show(0, on: desk)
            try await waitUntil { desk.text == theirs }
            try await giveWrongFollowUpsTime()
            XCTAssertFalse(desk.editor.conflictBannerState.isVisible)
            XCTAssertFalse(desk.controller.isDocumentDirty)
            try show(1, on: desk)
            try await waitUntil { desk.editor.conflictBannerState.isVisible }
            XCTAssertEqual(desk.text, "mine # A\n")
        }
    }

    func testACopyHoldsTheTextThatWasOnScreen() async throws {
        for isRefused in [false, true] {
            let desk = try makeDesk(notes)
            try openTwice(on: desk)
            let disk = makeSlow(desk.url("copy.md"))
            saveCopy(desk, to: "copy.md")
            try await waitUntil { disk.isHoldingASave }
            try show(0, on: desk)
            desk.type("other ")
            desk.press("s")
            try await waitUntil { !desk.controller.isDocumentDirty }
            try await giveWrongFollowUpsTime()
            try show(1, on: desk)
            XCTAssertEqual(desk.text, "# A\n")
            if isRefused {
                try write("theirs\n", to: "copy.md", on: desk)
            }
            disk.letGo()
            try await waitForSaves(desk)

            XCTAssertEqual(try desk.contents("copy.md"), isRefused ? "theirs\n" : "# A\n")
            XCTAssertEqual(try desk.contents("notes/a.md"), "other # A\n")
            XCTAssertEqual(desk.openFiles, ["a.md", isRefused ? "a.md" : "copy.md"])
            try await waitUntil { desk.text == (isRefused ? "other # A\n" : "# A\n") }
            XCTAssertFalse(desk.controller.isDocumentDirty)
            XCTAssertEqual(desk.errors.count, isRefused ? 1 : 0)
        }
    }
}
