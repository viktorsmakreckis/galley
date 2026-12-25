import AppKit
import os
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// A folder is read in the background, and shows links to folders as closed entries.
///
/// The tree arrives on the main queue. So it isn't there yet as long as a test doesn't wait.
@MainActor
final class BackgroundWalkAndSymlinkTreeTests: FileLifecycleTestCase {
    private func link(_ path: String, to target: String, on desk: Desk) throws {
        try FileManager.default.createSymbolicLink(atPath: desk.url(path).path, withDestinationPath: target)
    }

    private func lock(_ path: String, _ mode: mode_t = 0, on desk: Desk) {
        let path = desk.url(path).path
        XCTAssertEqual(chmod(path, mode), 0)
        addTeardownBlock { chmod(path, 0o755) }
    }

    private func waitForTree(_ desk: Desk) {
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
    }

    private func sidebar(_ desk: Desk) -> WorktreeSidebarView {
        desk.controller.worktreeSidebarView
    }

    private func sidebarText(_ desk: Desk) -> [String] {
        sidebar(desk).subviews.compactMap { ($0 as? NSTextField)?.isHidden == false ? ($0 as? NSTextField)?.stringValue : nil }
    }

    private func title(ofRow row: Int, _ desk: Desk) -> String? {
        let cell = row < 0 ? nil : sidebar(desk).outlineView.view(atColumn: 0, row: row, makeIfNecessary: true)
        return cell?.subviews.lazy.compactMap { ($0 as? NSTextField)?.stringValue }.first
    }

    private func selectedPath(_ desk: Desk) -> String? {
        title(ofRow: sidebar(desk).outlineView.selectedRow, desk)
    }

    /// `notes` takes many seconds to read.
    private func makeSlowDesk(_ files: [String: String] = [:]) throws -> Desk {
        let desk = try makeDesk(files, watches: true)
        let rules = (0..<20_000).map { "**/a\($0)/**/b/**/c*\n" }.joined()
        try Data(rules.utf8).write(to: desk.url("notes/.gitignore"))
        for index in 0..<2_000 {
            try Data().write(to: desk.url("notes/file\(index).md"))
        }
        return desk
    }

    private func watcher(of session: WorkspaceSession) async throws -> WorktreeFSEventsWatcher {
        let root = CanonicalFilePath(url: try XCTUnwrap(session.workspaceRootURL))
        try await waitUntil("no watcher") { session.watcherBox.watcher(of: root) != nil }
        return try XCTUnwrap(session.watcherBox.watcher(of: root))
    }

    private func assertStopsSoon(_ watcher: WorktreeFSEventsWatcher, line: UInt = #line) {
        let start = ContinuousClock.now
        XCTAssertNil(watcher.waitForTree(), line: line)
        XCTAssertLessThan(start.duration(to: .now), .seconds(3), line: line)
    }

    // MARK: - The first file

    func testTheReadmeIsThereBeforeTheTree() throws {
        for name in ["README.md", "readme.md", "Readme.md"] {
            let desk = try makeDesk(["notes/\(name)": "# Hello\n", "notes/a.md": "# A\n"])
            try desk.controller.openWorkspace(at: desk.root)
            XCTAssertNil(desk.controller.worktreeSnapshot)
            XCTAssertEqual(desk.text, "# Hello\n")
            XCTAssertEqual(desk.controller.activeFileURL?.lastPathComponent, name)
            XCTAssertEqual(sidebarText(desk).filter { $0 != "WORKSPACE" }, [""], "says something about files it doesn't know")

            waitForTree(desk)
            XCTAssertEqual(sidebar(desk).snapshot?.relativePaths.count, 2)
            XCTAssertEqual(selectedPath(desk), name)
            XCTAssertEqual(sidebarText(desk), ["WORKSPACE"])
        }
    }

    func testWithoutAReadmeTheFirstFileOpensWithTheTree() throws {
        let desk = try makeDesk(notes)
        try FileManager.default.createDirectory(at: desk.url("notes/README.md"), withIntermediateDirectories: true)
        try desk.controller.openWorkspace(at: desk.root)
        XCTAssertNil(desk.controller.activeFileURL)
        waitForTree(desk)
        XCTAssertEqual(desk.text, "# A\n")
        XCTAssertEqual(desk.controller.activeFileURL, desk.url("notes/a.md"))
        XCTAssertEqual(selectedPath(desk), "a.md")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertEqual(desk.errors.count, 0)
    }

    func testWhatTheUserDidInTheMeantimeStays() throws {
        let typed = try makeDesk(notes)
        try typed.controller.openWorkspace(at: typed.root)
        typed.typeKeys("mine")
        waitForTree(typed)
        XCTAssertEqual(typed.text, "mine")
        XCTAssertNil(typed.controller.activeFileURL)
        XCTAssertTrue(typed.controller.isDocumentDirty)
        XCTAssertEqual(sidebar(typed).snapshot?.relativePaths, ["a.md", "b.md"])

        let opened = try makeDesk(notes)
        try opened.controller.openWorkspace(at: opened.root)
        try opened.controller.openFile(at: opened.url("notes/b.md"))
        waitForTree(opened)
        XCTAssertEqual(opened.text, "# B\n")
        XCTAssertEqual(selectedPath(opened), "b.md")
    }

    func testARelaunchOpensTheFileThatWasOpenAndNotTheReadme() throws {
        let desk = try makeDesk(["notes/README.md": "# Hello\n", "notes/b.md": "# B\n"])
        try desk.controller.openWorkspace(at: desk.root)
        try desk.controller.openFile(at: desk.url("notes/b.md"))
        try desk.controller.saveSession()
        try desk.controller.restoreSession()
        XCTAssertEqual(desk.text, "# B\n", "before the tree")
        waitForTree(desk)
        XCTAssertEqual(desk.text, "# B\n")
        XCTAssertEqual(selectedPath(desk), "b.md")
    }

    func testTheFirstFileLeavesTheFocusWhereItIs() throws {
        let desk = try makeDesk(notes)
        try desk.controller.openWorkspace(at: desk.root)
        desk.press("f")
        let field = try XCTUnwrap(desk.controller.window?.firstResponder as? NSTextView)
        XCTAssertFalse(field === desk.editor.textView, "the Find field has no focus")
        waitForTree(desk)
        XCTAssertEqual(desk.text, "# A\n")
        XCTAssertTrue(desk.controller.window?.firstResponder === field, "the next keys go into the file")

        let other = try makeDesk(notes)
        try other.controller.openWorkspace(at: other.root)
        waitForTree(other)
        XCTAssertTrue(other.controller.window?.firstResponder === other.editor.textView)
    }

    func testAWorkspaceThatIsNotOnScreenGetsItsTreeAndFile() async throws {
        let desk = try makeDesk(["notes/a.md": "# A\n", "c.md": "# C\n"])
        let folder = try desk.controller.openWorkspace(at: desk.root)
        try desk.controller.openStandaloneFile(at: desk.url("c.md"))
        try await waitUntil { folder.activeFileURL != nil }
        XCTAssertEqual(desk.text, "# C\n")
        XCTAssertEqual(desk.controller.activeFileURL, desk.url("c.md"))

        try desk.controller.selectWorkspace(id: folder.id)
        XCTAssertEqual(desk.text, "# A\n")
        XCTAssertEqual(selectedPath(desk), "a.md")
    }

    // MARK: - The walk

    func testClosingAndQuittingStopTheWalk() async throws {
        let desk = try makeSlowDesk()
        let closed = try await watcher(of: desk.controller.openWorkspace(at: desk.root))
        try desk.controller.closeActiveWorkspace()
        assertStopsSoon(closed)

        let quit = try await watcher(of: desk.controller.openWorkspace(at: desk.root))
        desk.controller.shutdownWorkspaces()
        assertStopsSoon(quit)
    }

    func testTheWindowWorksWhileAFolderIsRead() async throws {
        let desk = try makeSlowDesk(["notes/README.md": "# Hello\n", "c.md": "# C\n"])
        let session = try desk.controller.openWorkspace(at: desk.root)
        let first = try await watcher(of: session)
        desk.type("Typed. ")
        XCTAssertEqual(desk.text, "Typed. # Hello\n")

        try desk.controller.openStandaloneFile(at: desk.url("c.md"))
        try desk.controller.openWorkspace(at: desk.root)
        let second = try await watcher(of: session)
        XCTAssertTrue(first === second, "the walk goes on")
        XCTAssertNil(first.currentSnapshot)
        XCTAssertEqual(desk.text, "Typed. # Hello\n")

        try await waitUntil { self.sidebarText(desk).contains("Reading the folder…") }
        desk.controller.openQuickSwitcher(nil)
        let panel = desk.controller.panelCoordinator.quickSwitcherPanel
        guard case .unreadFolder = panel.searchSource else {
            return XCTFail("the switcher knows no files yet")
        }
        desk.controller.workspaceCoordinator.stopAllWatchers()
        assertStopsSoon(first)

        try FileManager.default.removeItem(at: desk.url("notes/.gitignore"))
        desk.controller.workspaceCoordinator.startWatching(session)
        try await waitUntil { !panel.currentSnapshot.rows.isEmpty }
        XCTAssertEqual(panel.currentSnapshot.totalIndexedPaths, 2_001)
    }

    func testAChangeDuringTheFirstWalkIsNotLost() async throws {
        for _ in 0..<5 {
            let desk = try makeDesk(notes, watches: true)
            try desk.controller.openWorkspace(at: desk.root)
            try Data("# New\n".utf8).write(to: desk.url("notes/new.md"))
            try FileManager.default.removeItem(at: desk.url("notes/b.md"))
            try await waitUntil { desk.controller.worktreeSnapshot?.relativePaths == ["a.md", "new.md"] }
        }
    }

    // MARK: - Folders that can't be read

    func testAnUnreadableSubfolderDoesNotBlockTheFolder() throws {
        let desk = try makeDesk(["notes/a.md": "# A\n", "notes/locked/in.md": "x", "notes/docs/b.md": "# B\n"])
        lock("notes/locked", on: desk)
        try desk.controller.openWorkspace(at: desk.root)
        waitForTree(desk)
        XCTAssertEqual(desk.controller.worktreeSnapshot?.relativePaths, ["a.md", "docs/b.md"])
        XCTAssertEqual(desk.errors.count, 0)
    }

    func testAnUnreadableFolderIsNamed() async throws {
        let desk = try makeDesk(notes)
        try desk.controller.openWorkspace(at: desk.root)
        waitForTree(desk)
        try desk.controller.saveSession()
        lock("notes", on: desk)
        try desk.controller.restoreSession()
        XCTAssertEqual(desk.controller.missingView.titleLabel.stringValue, "“notes” can’t be opened")
        XCTAssertThrowsError(try WorktreeWalker.readableRoot(desk.root)) {
            XCTAssertEqual(UnavailableItem($0)?.title, "“notes” can’t be opened")
        }

        chmod(desk.root.path, 0o755)
        desk.controller.missingView.tryAgainButton.performClick(nil)
        try await waitUntil { desk.controller.worktreeSnapshot?.relativePaths == ["a.md", "b.md"] }
        XCTAssertEqual(desk.text, "# A\n")
    }

    func testAFolderThatIsLockedBeforeItWasReadGetsItsPage() async throws {
        let desk = try makeDesk(notes)
        let session = try desk.controller.openWorkspace(at: desk.root)
        let coordinator = desk.controller.workspaceCoordinator
        coordinator.stopAllWatchers()
        let failure = WorktreeWatcherEvent.treeUnreadable(.unreadableDirectory(path: desk.root.path, errno: EACCES))
        coordinator.handleWatcherEvent(failure, forWorkspaceId: session.id)
        XCTAssertEqual(desk.controller.missingView.titleLabel.stringValue, "“notes” can’t be opened")
        XCTAssertEqual(desk.errors.count, 0)

        desk.controller.missingView.tryAgainButton.performClick(nil)
        try await waitUntil("it never came back") { desk.text == "# A\n" }
        XCTAssertTrue(desk.controller.missingView.isHidden)

        // An open text is never hidden behind the page.
        let other = try makeDesk(["notes/README.md": "# Hello\n"])
        let open = try other.controller.openWorkspace(at: other.root)
        other.controller.workspaceCoordinator.stopAllWatchers()
        other.controller.workspaceCoordinator.handleWatcherEvent(failure, forWorkspaceId: open.id)
        XCTAssertEqual(other.text, "# Hello\n")
        XCTAssertEqual((other.errors.first as? UnavailableItem)?.name, "notes")
        XCTAssertTrue(sidebarText(other).contains("“notes” can’t be opened"))
    }

    func testAReadThatFailsEndsTheWait() throws {
        let desk = try makeDesk(["notes/README.md": "# Hello\n"])
        let session = try desk.controller.openWorkspace(at: desk.root)
        let coordinator = desk.controller.workspaceCoordinator
        XCTAssertEqual(emptyQuickSwitcher(desk), "Reading the folder…")
        let failure = WorktreeWatcherEvent.treeUnreadable(.unreadableDirectory(path: desk.root.path, errno: EACCES))
        coordinator.handleWatcherEvent(failure, forWorkspaceId: session.id)
        let panel = desk.controller.panelCoordinator.quickSwitcherPanel
        XCTAssertEqual(panel.currentSnapshot.rows.map(\.relativePath), ["README.md"], "it still waits")
    }

    func testAFolderCanBeReadAgainAfterTheFirstReadFailed() async throws {
        let desk = try makeDesk(notes)
        lock("notes", on: desk)
        let failures = OSAllocatedUnfairLock(initialState: 0)
        let watcher = try WorktreeFSEventsWatcher(rootURL: desk.root, documentIO: CoordinatedDocumentIO()) { event in
            if case .treeUnreadable = event {
                failures.withLock { $0 += 1 }
            }
        }
        defer { watcher.stop() }
        try watcher.start(watchesChanges: false)
        XCTAssertNil(watcher.waitForTree())
        try await waitUntil { failures.withLock { $0 } == 1 }

        chmod(desk.root.path, 0o755)
        watcher.readTreeAgain()
        XCTAssertEqual(watcher.waitForTree()?.relativePaths, ["a.md", "b.md"])
    }

    /// A link that led nowhere leads to a folder now, so the whole folder has to be read again.
    func testASaveDoesNotReadTheFolderOnTheMainThread() async throws {
        let desk = try makeDesk(notes)
        try link("notes/later", to: "../far", on: desk)
        let session = try desk.controller.openWorkspace(at: desk.root)
        waitForTree(desk)
        try FileManager.default.createDirectory(at: desk.url("far"), withIntermediateDirectories: true)
        try Data().write(to: desk.url("far/x.md"))
        try Data().write(to: desk.url("notes/new.md"))

        _ = desk.controller.workspaceCoordinator.rebind(session, to: desk.url("notes/new.md"), mayChangeWorkspace: false)
        XCTAssertEqual(session.worktreeSnapshot?.relativePaths, ["a.md", "b.md"], "read at once")
        try await waitUntil { session.worktreeSnapshot?.relativePaths == ["a.md", "b.md", "later/x.md", "new.md"] }
    }

    // MARK: - A file that is opened alone

    func testAFileAloneIsWatchedWithoutReadingItsFolder() async throws {
        let desk = try makeSlowDesk(["notes/README.md": "# Hello\n"])
        lock("notes", 0o311, on: desk)
        let session = try desk.controller.openStandaloneFile(at: desk.url("notes/README.md"))
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        let file = CanonicalFilePath(url: desk.url("notes/README.md"))
        let watcher = try XCTUnwrap(session.watcherBox.watcher(of: file), "it watches something else")
        XCTAssertNil(watcher.waitForTree())

        try Data("# Changed\n".utf8).write(to: file.url)
        try await waitUntil("the change never came") { desk.text == "# Changed\n" }
        XCTAssertNil(watcher.currentSnapshot)
        XCTAssertEqual(desk.errors.count, 0)
    }

    func testAFileAloneIsStillWatchedWhenOnlyItsCaseChanged() async throws {
        let desk = try makeDesk(["notes/a.md": "# A\n"], watches: true)
        try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        try await letTheWatchersStart(desk)
        XCTAssertEqual(rename(desk.url("notes/a.md").path, desk.url("notes/A.md").path), 0)
        try await waitUntil("not followed") { desk.controller.activeFileURL?.lastPathComponent == "A.md" }
        try await letTheWatchersStart(desk)

        try Data("# Later\n".utf8).write(to: desk.url("notes/A.md"))
        try await waitUntil("the change never came") { desk.text == "# Later\n" }
    }

    func testAFileAloneThatIsALinkIsWatchedAtBothEnds() async throws {
        let desk = try makeDesk(["far/real.md": "# Real\n"], watches: true)
        try link("notes/link.md", to: "../far/real.md", on: desk)
        try desk.controller.openStandaloneFile(at: desk.url("notes/link.md"))
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        try await giveWrongFollowUpsTime()
        try Data("# Changed\n".utf8).write(to: desk.url("far/real.md"))
        try await waitUntil("the change never came") { desk.text == "# Changed\n" }

        try FileManager.default.removeItem(at: desk.url("notes/link.md"))
        try await waitUntil("nobody saw that the link is gone") { desk.editor.isFileMissing }
    }

    // MARK: - Links to folders

    func testAClickOnALinkSelectsTheRealFolder() throws {
        let desk = try makeDesk([
            "notes/README.md": "# Hello\n", "notes/docs/guide/deep/g.md": "g", "notes/pictures/p.png": "p",
            "notes/z1.md": "z", "notes/z2.md": "z", "notes/z3.md": "z", "notes/z4.md": "z", "notes/z5.md": "z", "notes/z6.md": "z"
        ])
        try link("notes/latest", to: "docs/guide", on: desk)
        try link("notes/shots", to: "pictures", on: desk)
        try desk.controller.openWorkspace(at: desk.root)
        waitForTree(desk)
        let sidebar = sidebar(desk)
        XCTAssertFalse(sidebar.containsDisplayedRelativePath("shots"), "its folder has no row")
        XCTAssertEqual(sidebar.outlineView.numberOfRows, 9, "nothing is open")

        XCTAssertTrue(sidebar.activateItem(atRelativePath: "latest"))
        XCTAssertEqual(selectedPath(desk), "guide")
        XCTAssertEqual(sidebar.outlineView.numberOfRows, 11, "docs and docs/guide are open")
        XCTAssertEqual(desk.text, "# Hello\n")
        XCTAssertTrue(sidebar.activateItem(atRelativePath: "latest"))
        XCTAssertEqual(selectedPath(desk), "guide", "a second click doesn't close it")

        // What a click does: it selects the row and sends the action.
        let outline = sidebar.outlineView
        let titles = (0..<outline.numberOfRows).map { title(ofRow: $0, desk) }
        let linkRow = try XCTUnwrap(titles.firstIndex(of: "latest  → docs/guide"), "\(titles)")
        outline.selectRowIndexes(IndexSet(integer: linkRow), byExtendingSelection: false)
        XCTAssertTrue(outline.sendAction(outline.action, to: outline.target))
        XCTAssertEqual(selectedPath(desk), "guide")

        desk.controller.window?.layoutIfNeeded()
        XCTAssertEqual(outline.frame.width, sidebar.bounds.width, "open folders don't push the end of a title out of sight")
    }

    func testAFileBehindALinkOutOfTheFolderStillAsksBeforeASave() async throws {
        let desk = try makeDesk(["notes/README.md": "# Hello\n", "far/f.md": "# Far\n"])
        try link("notes/out", to: "../far", on: desk)
        try desk.controller.openWorkspace(at: desk.root)
        waitForTree(desk)
        XCTAssertTrue(sidebar(desk).activateItem(atRelativePath: "out/f.md"))
        XCTAssertEqual(desk.text, "# Far\n")
        desk.type("New. ")
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(desk.linkQuestions.count, 1)
        XCTAssertEqual(try desk.contents("far/f.md"), "New. # Far\n")
    }
}
