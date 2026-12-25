import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
final class MissingWorkspaceTests: FileLifecycleTestCase {
    private let files = [
        "notes/a.md": "# A\n\nFirst line.\n\nSecond line.\n", "notes/b.md": "# B\n", "c.md": "# C\n", "d.md": "# D\n"
    ]

    /// Three Workspaces in the list, the folder on screen, and no text of the other two in memory, as after a relaunch.
    private func makeRestoredDesk(meanwhile: (Desk) throws -> Void = { _ in }) throws -> Desk {
        let desk = try makeDesk(files)
        try desk.controller.openStandaloneFile(at: desk.url("c.md"))
        try desk.controller.openStandaloneFile(at: desk.url("d.md"))
        try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.editor.setSelection(NSRange(location: 10, length: 0))
        try desk.controller.saveSession()
        try meanwhile(desk)
        try desk.controller.restoreSession()
        return desk
    }

    private func hide(_ path: String, on desk: Desk) throws {
        try FileManager.default.moveItem(at: desk.url(path), to: desk.url("away"))
    }

    private func putBack(_ path: String, on desk: Desk) throws {
        try FileManager.default.moveItem(at: desk.url("away"), to: desk.url(path))
    }

    private func page(_ desk: Desk) -> MissingWorkspaceView {
        desk.controller.missingView
    }

    private func activeName(_ desk: Desk) -> String? {
        desk.controller.activeWorkspace?.name
    }

    private func assertPage(_ desk: Desk, about name: String, line: UInt = #line) {
        let page = page(desk)
        XCTAssertFalse(page.isHiddenOrHasHiddenAncestor, "no page", line: line)
        XCTAssertEqual(page.titleLabel.stringValue, "“\(name)” can’t be found", line: line)
        XCTAssertTrue(page.window === desk.controller.window, line: line)
        XCTAssertGreaterThan(page.frame.height, 100, line: line)
        XCTAssertTrue(desk.editor.scrollView.isHidden, "the empty editor shows through", line: line)
        XCTAssertTrue(desk.controller.window?.firstResponder === page, line: line)
    }

    private func assertText(_ desk: Desk, _ text: String, line: UInt = #line) {
        XCTAssertTrue(page(desk).isHidden, "the page is still there", line: line)
        XCTAssertFalse(desk.editor.scrollView.isHiddenOrHasHiddenAncestor, line: line)
        XCTAssertTrue(desk.editor.scrollView.window === desk.controller.window, "a blank window", line: line)
        XCTAssertTrue(desk.editor.textView.isEditable, line: line)
        XCTAssertEqual(desk.text, text, line: line)
    }

    // MARK: - Missing

    func testAMissingFolderStaysAndComesBackAtItsPlace() async throws {
        let desk = try makeRestoredDesk { try self.hide("notes", on: $0) }
        XCTAssertEqual(desk.controller.workspaces.map(\.name), ["c.md", "d.md", "notes"])
        assertPage(desk, about: "notes")
        XCTAssertEqual(page(desk).pathLabel.stringValue, CanonicalFilePath(url: desk.root).path)
        XCTAssertEqual(page(desk).reasonLabel.stringValue, "It was moved, renamed or deleted.")
        XCTAssertFalse(page(desk).tryAgainButton.isHidden)
        XCTAssertFalse(page(desk).closeButton.isHidden)

        let saved = try desk.controller.saveSession().workspaces[2]
        XCTAssertEqual(saved.rootPath, CanonicalFilePath(url: desk.root).path)
        XCTAssertEqual(saved.activeFile?.place?.selection(in: files["notes/a.md"]! as NSString).location, 10)

        page(desk).tryAgainButton.performClick(nil)
        try await waitUntil { !desk.controller.activeWorkspace!.isBeingRead }
        assertPage(desk, about: "notes")

        try putBack("notes", on: desk)
        page(desk).tryAgainButton.performClick(nil)
        try await waitUntil("it never came back") { self.page(desk).isHidden }
        assertText(desk, files["notes/a.md"]!)
        XCTAssertEqual(desk.editor.textView.selectedRange().location, 10)
        XCTAssertEqual(desk.controller.layoutState.mode, .technicalIDE)
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        XCTAssertEqual(desk.controller.worktreeSidebarView.snapshot?.relativePaths, ["a.md", "b.md"])
    }

    /// Issue #45.
    func testClosingGoesToTheOneUsedLastThatCanBeRead() throws {
        let desk = try makeRestoredDesk()
        desk.press("1")
        desk.press("3")
        try FileManager.default.removeItem(at: desk.url("d.md"))
        desk.press("w")
        XCTAssertEqual(activeName(desk), "c.md", "the one used last, not the neighbor")
        assertText(desk, "# C\n")
        desk.press("w")
        XCTAssertEqual(activeName(desk), "d.md")
        assertPage(desk, about: "d.md")
        desk.press("w")
        XCTAssertTrue(desk.controller.workspaces.isEmpty)
        assertText(desk, "")
        desk.typeKeys("new")
        XCTAssertEqual(desk.text, "new", "the empty editor takes a new note")
    }

    func testClosingPassesOverAMissingOneThatWasNeverShown() throws {
        let desk = try makeRestoredDesk()
        try FileManager.default.removeItem(at: desk.url("d.md"))
        desk.press("w")
        XCTAssertEqual(activeName(desk), "c.md")
        assertText(desk, "# C\n")
    }

    /// The page of a folder that only misses its open file comes before the one of a missing Workspace.
    func testClosingPrefersATextToThePageOfAFolder() throws {
        let desk = try makeDesk(files.merging(["other/x.md": "# X\n"]) { $1 })
        try desk.controller.openStandaloneFile(at: desk.url("c.md"))
        try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        try desk.controller.openStandaloneFile(at: desk.url("d.md"))
        try desk.controller.openWorkspace(at: desk.url("other"), initialFileURL: desk.url("other/x.md"))
        try desk.controller.saveSession()
        try hide("notes/a.md", on: desk)
        try FileManager.default.removeItem(at: desk.url("d.md"))
        try desk.controller.restoreSession()

        desk.press("w")
        XCTAssertEqual(activeName(desk), "c.md")
        assertText(desk, "# C\n")
        desk.press("w")
        XCTAssertEqual(activeName(desk), "notes")
        assertPage(desk, about: "a.md")
    }

    func testEveryWorkspaceCanBeReachedAndClosed() throws {
        let desk = try makeRestoredDesk { try FileManager.default.removeItem(at: $0.url("d.md")) }
        for (key, names) in [("}", ["c.md", "d.md", "notes"]), ("{", ["d.md", "c.md", "notes"])] {
            for name in names {
                desk.press(key, [.command, .shift])
                XCTAssertEqual(activeName(desk), name)
                name == "d.md" ? assertPage(desk, about: name) : XCTAssertTrue(page(desk).isHidden)
            }
        }
        for (key, name) in [("1", "c.md"), ("2", "d.md"), ("3", "notes"), ("2", "d.md")] {
            desk.press(key)
            XCTAssertEqual(activeName(desk), name)
        }
        page(desk).closeButton.performClick(nil)
        XCTAssertEqual(desk.controller.workspaces.map(\.name), ["c.md", "notes"])
        XCTAssertEqual(activeName(desk), "notes")
        assertText(desk, files["notes/a.md"]!)
        XCTAssertTrue(desk.errors.isEmpty)
    }

    func testSelectingItAgainLooksForItAgain() async throws {
        let desk = try makeRestoredDesk()
        try hide("c.md", on: desk)
        desk.press("1")
        assertPage(desk, about: "c.md")
        try putBack("c.md", on: desk)
        desk.press("3")
        desk.press("1")
        try await waitUntil { self.page(desk).isHidden }
        assertText(desk, "# C\n")
    }

    func testAMissingOpenFileKeepsTheTree() async throws {
        let desk = try makeRestoredDesk { try self.hide("notes/a.md", on: $0) }
        assertPage(desk, about: "a.md")
        XCTAssertTrue(page(desk).closeButton.isHidden)
        XCTAssertFalse(desk.controller.chromeRootView.sidebarContainerView.isHidden)
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        assertPage(desk, about: "a.md")
        XCTAssertEqual(desk.controller.worktreeSidebarView.snapshot?.relativePaths, ["b.md"])
        XCTAssertNil(desk.controller.worktreeSidebarView.activeRelativePath)
        XCTAssertFalse(desk.controller.statusStripView.showsFileDetails)

        try desk.controller.openFile(atRelativePath: "b.md")
        assertText(desk, "# B\n")
        XCTAssertTrue(desk.controller.statusStripView.showsFileDetails)
        XCTAssertEqual(desk.controller.worktreeSidebarView.activeRelativePath, "b.md")

        try putBack("notes/a.md", on: desk)
        try desk.controller.openFile(atRelativePath: "a.md")
        assertText(desk, files["notes/a.md"]!)
        XCTAssertEqual(desk.editor.textView.selectedRange().location, 10)
        XCTAssertTrue(desk.errors.isEmpty)
    }

    func testAMissingOpenFileComesBackWithTryAgain() async throws {
        let desk = try makeRestoredDesk { try self.hide("notes/a.md", on: $0) }
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        try putBack("notes/a.md", on: desk)
        page(desk).tryAgainButton.performClick(nil)
        try await waitUntil { self.page(desk).isHidden }
        assertText(desk, files["notes/a.md"]!)
        XCTAssertEqual(desk.editor.textView.selectedRange().location, 10)
        try await waitUntil { desk.controller.worktreeSidebarView.snapshot?.relativePaths == ["a.md", "b.md"] }
    }

    /// Its file is gone, but the text isn't.
    func testATextInMemoryNeverGivesWayToThePage() throws {
        let desk = try makeDesk(files, warmCapacity: 1)
        try desk.controller.openStandaloneFile(at: desk.url("c.md"))
        desk.type("typed ")
        try desk.controller.openStandaloneFile(at: desk.url("d.md"))
        XCTAssertTrue(desk.controller.workspaces[0].isDehydrated)
        try FileManager.default.removeItem(at: desk.url("c.md"))
        try FileManager.default.removeItem(at: desk.url("d.md"))
        desk.press("1")
        assertText(desk, "typed # C\n")
        XCTAssertTrue(desk.controller.isDocumentDirty)
        desk.press("2")
        assertText(desk, "# D\n")
        desk.press("w")
        assertText(desk, "typed # C\n")
        desk.press("w")
        XCTAssertEqual(desk.questions.count, 1)
        assertText(desk, "typed # C\n")
    }

    func testThePageTakesNoTextAndNoSave() throws {
        let desk = try makeRestoredDesk { try self.hide("notes", on: $0) }
        desk.controller.window?.makeFirstResponder(desk.editor.textView)
        desk.editor.textView.insertText("lost", replacementRange: NSRange(location: NSNotFound, length: 0))
        desk.typeKeys("lost")
        XCTAssertEqual(desk.text, "")
        XCTAssertEqual(desk.controller.workspaces.count, 3)
        for command in [CommandId.saveDocument, .saveDocumentAs, .findInDocument, .toggleBold, .copyMarkdown] {
            XCTAssertFalse(desk.coordinator.validateCommand(command), command.rawValue)
        }
        for command in [CommandId.closeWorkspace, .nextWorkspace, .selectWorkspace1, .newFile, .openFile] {
            XCTAssertTrue(desk.coordinator.validateCommand(command), command.rawValue)
        }
    }

    // MARK: - Its files

    func testAMissingFolderIsNotBeingRead() throws {
        let desk = try makeRestoredDesk { try self.hide("notes", on: $0) }
        assertPage(desk, about: "notes")
        XCTAssertEqual(emptyQuickSwitcher(desk), "No files in workspace")
    }

    func testTheFilesComeBackWithAFolderThatWentAwayAfterItsOpenFile() async throws {
        let desk = try makeDesk(files, watches: true)
        try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/b.md"))
        try await letTheWatchersStart(desk)
        try desk.controller.saveSession()
        try FileManager.default.removeItem(at: desk.url("notes/b.md"))
        try desk.controller.restoreSession()
        assertPage(desk, about: "b.md")
        try await waitUntil("no files") { desk.controller.worktreeSnapshot?.relativePaths == ["a.md"] }

        try hide("notes", on: desk)
        try await giveWrongFollowUpsTime()
        page(desk).tryAgainButton.performClick(nil)
        try await waitUntil("no page") { self.page(desk).titleLabel.stringValue == "“notes” can’t be found" }
        XCTAssertNil(desk.controller.worktreeSnapshot)
        XCTAssertEqual(emptyQuickSwitcher(desk), "No files in workspace")
        desk.controller.panelCoordinator.dismissActivePanel(restoreFocus: false)

        try putBack("notes", on: desk)
        try await giveWrongFollowUpsTime()
        page(desk).tryAgainButton.performClick(nil)
        try await waitUntil("the files never came back") { desk.controller.worktreeSnapshot?.relativePaths == ["a.md"] }
        assertPage(desk, about: "b.md")
    }

    // MARK: - Reasons

    func testTheReasonIsInPlainWords() throws {
        let desk = try makeDesk(files)
        func reason(_ path: String) -> UnavailableItem? {
            let workspace = PersistedWorkspace(
                id: WorkspaceID(), rootPath: path, activeFile: PersistedActiveFile(path: path, verticalScrollOffset: 0)
            )!
            return WorkspaceContents.read(workspace, as: workspace.kind).missing?.item
        }
        XCTAssertNil(reason(desk.url("c.md").path))
        XCTAssertEqual(reason(desk.url("x/y.md").path)?.reason, .gone)
        XCTAssertEqual(reason(desk.url("c.md/y.md").path)?.reason, .gone)
        XCTAssertEqual(reason("/Volumes/No Such Disk/notes/y.md")?.reason, .diskNotConnected(name: "No Such Disk"))
        XCTAssertEqual(mkfifo(desk.url("pipe").path, 0o600), 0)
        XCTAssertEqual(reason(desk.url("pipe").path)?.reason, .notAFile)

        for path in ["c.md", "notes"] {
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: desk.url(path).path)
            let item = try XCTUnwrap(reason(desk.url(path).path))
            XCTAssertEqual(item.reason, .noPermission)
            XCTAssertEqual(item.title, "“\(path)” can’t be opened")
        }
        XCTAssertEqual(
            UnavailableItem(CoordinatedDocumentIOError.posixError(operation: "open", code: ETIMEDOUT, path: "/x/y"))?.reason,
            .diskNotAnswering
        )
        XCTAssertNil(UnavailableItem(LinkFollowError.missingFile(path: "x")))
    }

    // MARK: - A slow disk

    func testASlowDiskHoldsUpNothing() async throws {
        let desk = try makeRestoredDesk { try self.hide("notes", on: $0) }
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        desk.controller.workspaceCoordinator.readContents = { workspace, kind in
            if workspace.rootPath.hasSuffix("notes") {
                gate.wait()
                gate.signal()
            }
            return WorkspaceContents.read(workspace, as: kind)
        }
        try putBack("notes", on: desk)
        page(desk).tryAgainButton.performClick(nil)
        page(desk).tryAgainButton.performClick(nil)
        try await waitUntil("no word about the wait") {
            self.page(desk).reasonLabel.stringValue == "Waiting for the disk to answer…"
        }
        desk.press("1")
        assertText(desk, "# C\n")
        desk.press("3")
        assertPage(desk, about: "notes")
        desk.press("1")

        gate.signal()
        try await waitUntil { !desk.controller.workspaces[2].isBeingRead }
        assertText(desk, "# C\n")
        desk.press("3")
        assertText(desk, files["notes/a.md"]!)
    }

    func testAMissingWorkspaceCanBeClosedWhileItsDiskIsSilent() async throws {
        let desk = try makeRestoredDesk { try self.hide("notes", on: $0) }
        let gate = DispatchSemaphore(value: 0)
        desk.controller.workspaceCoordinator.readContents = { workspace, kind in
            if workspace.rootPath.hasSuffix("notes") {
                gate.wait()
            }
            return WorkspaceContents.read(workspace, as: kind)
        }
        page(desk).tryAgainButton.performClick(nil)
        page(desk).closeButton.performClick(nil)
        XCTAssertEqual(desk.controller.workspaces.map(\.name), ["c.md", "d.md"])
        gate.signal()
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(desk.controller.workspaces.map(\.name), ["c.md", "d.md"])
        XCTAssertTrue(page(desk).isHidden)
    }

    // MARK: - Opening it by hand, and the start

    func testOpeningAFolderThatIsBackShowsItAtOnce() throws {
        let desk = try makeRestoredDesk { try self.hide("notes", on: $0) }
        try putBack("notes", on: desk)
        try desk.controller.openWorkspace(at: desk.root)
        XCTAssertEqual(desk.controller.workspaces.count, 3)
        assertText(desk, files["notes/a.md"]!)
    }

    func testANoteSavedIntoAFolderThatIsBackBringsItsTreeBack() async throws {
        let desk = try makeDesk(files, watches: true)
        try desk.controller.openStandaloneFile(at: desk.url("c.md"))
        try desk.controller.openWorkspace(at: desk.root)
        try desk.controller.saveSession()
        try hide("notes", on: desk)
        try desk.controller.restoreSession()
        assertPage(desk, about: "notes")

        desk.press("n")
        desk.typeKeys("my note")
        try putBack("notes", on: desk)
        desk.saveTo = desk.url("notes/new.md")
        desk.press("s")
        try await waitForSaves(desk)

        XCTAssertEqual(desk.controller.workspaces.map(\.name), ["c.md", "notes"])
        assertText(desk, "my note")
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        XCTAssertEqual(desk.controller.worktreeSidebarView.snapshot?.relativePaths, ["a.md", "b.md", "new.md"])
        XCTAssertEqual(desk.controller.worktreeSidebarView.activeRelativePath, "new.md")
        let folder = CanonicalFilePath(url: desk.root)
        try await waitUntil("not watched") {
            desk.controller.activeWorkspace?.watcherBox.isWatching(rootPath: folder) == true
        }
        try desk.controller.openFile(atRelativePath: "a.md")
        assertText(desk, files["notes/a.md"]!)
    }

    func testAPathThatCannotBeReadAtTheStartShowsAMessageOverTheWindow() throws {
        let desk = try makeDesk(files)
        let first = try launch(["--open", desk.url("c.md").path], on: desk)
        first.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))

        let second = try launch(["--open", desk.url("x.md").path], on: desk)
        let controller = try XCTUnwrap(second.windowController)
        XCTAssertEqual(controller.window?.isVisible, true)
        XCTAssertEqual(controller.workspaces.map(\.name), ["c.md"])
        let sheet = try XCTUnwrap(controller.window?.attachedSheet)
        let words = texts(in: sheet).joined(separator: "\n")
        XCTAssertTrue(words.contains("“x.md” can’t be found."), words)
        XCTAssertTrue(words.contains("It was moved, renamed or deleted."), words)
        XCTAssertFalse(words.contains("Error"), words)
        try click("OK", in: sheet)
        XCTAssertEqual(controller.editorController.textView.galleyTextStorage.string, "# C\n")
    }

    func testAPathThatCannotBeReadWithoutASessionOpensANewNote() throws {
        let desk = try makeDesk(files)
        let delegate = try launch(["--open", desk.url("x.md").path], on: desk)
        let controller = try XCTUnwrap(delegate.windowController)
        XCTAssertEqual(controller.workspaces.map(\.kind), [.scratch])
        XCTAssertNotNil(controller.window?.attachedSheet)
        try click("OK", in: controller.window?.attachedSheet)
    }

    func testAFileInTheTreeThatCannotBeReadSaysWhy() throws {
        let desk = try makeDesk(files)
        let delegate = try launch(["--open", desk.root.path], on: desk)
        let controller = try XCTUnwrap(delegate.windowController)
        controller.workspaceCoordinator.waitForPendingWatcherStartups()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: desk.url("notes/b.md").path)
        controller.worktreeSidebarView.onSelectFile?("b.md")
        let sheet = try XCTUnwrap(controller.window?.attachedSheet)
        let words = texts(in: sheet).joined(separator: "\n")
        XCTAssertTrue(words.contains("“b.md” can’t be opened."), words)
        XCTAssertTrue(words.contains("Galley isn’t allowed to read it."), words)
        XCTAssertFalse(words.contains("Error"), words)
        try click("OK", in: sheet)
        XCTAssertEqual(controller.editorController.textView.galleyTextStorage.string, files["notes/a.md"])
    }

    // MARK: - VoiceOver

    func testVoiceOverReadsThePageAndItsButtons() throws {
        let desk = try makeRestoredDesk { try self.hide("notes", on: $0) }
        let page = page(desk)
        XCTAssertTrue(page.isAccessibilityElement())
        XCTAssertEqual(page.accessibilityRole(), .group)
        XCTAssertEqual(page.accessibilityLabel(), "“notes” can’t be found. It was moved, renamed or deleted.")
        for (button, title) in [(page.tryAgainButton, "Try Again"), (page.closeButton, "Close Workspace")] {
            XCTAssertEqual(button.cell?.accessibilityRole(), .button)
            XCTAssertEqual(button.cell?.accessibilityTitle(), title)
        }
    }

    // MARK: - The Workspace menu

    private func menuLines(_ desk: Desk) throws -> [String] {
        let menu = try XCTUnwrap(desk.coordinator.builtMainMenu.workspaceMenu)
        menu.delegate?.menuNeedsUpdate?(menu)
        return menu.items.filter { !$0.isHidden && !$0.isSeparatorItem }.map { item in
            (item.state == .on ? "✓ " : "") + item.title + (item.keyEquivalent.isEmpty ? "" : " [\(item.keyEquivalent)]")
        }
    }

    func testTheMenuListsNamesAndMarks() throws {
        let desk = try makeRestoredDesk { try self.hide("d.md", on: $0) }
        desk.press("1")
        desk.type("x")
        desk.press("2")
        XCTAssertEqual(try menuLines(desk), [
            "Previous Workspace [{]", "Next Workspace [}]", "c.md — Edited [1]", "✓ d.md [2]", "notes [3]",
            "Close Workspace [w]"
        ].map { $0.replacingOccurrences(of: "{", with: menuKey(.previousWorkspace, desk)) }
            .map { $0.replacingOccurrences(of: "}", with: menuKey(.nextWorkspace, desk)) })

        let palette = desk.controller.panelCoordinator.evaluateCurrentCommandPaletteSnapshot()
        for id in CommandId.allCases {
            let item = try XCTUnwrap(desk.coordinator.builtMainMenu.menuItem(for: id))
            let row = try XCTUnwrap(palette.row(for: id))
            if AppearancePreference(commandId: id) == nil {
                XCTAssertEqual(row.title, item.title)
            }
            XCTAssertEqual(row.isEnabled, desk.coordinator.validateUserInterfaceItem(item), id.rawValue)
        }
        XCTAssertEqual(CommandPaletteValidationEngine.filter(snapshot: palette, query: "notes").first?.descriptor.id, .selectWorkspace3)
    }

    private func menuKey(_ id: CommandId, _ desk: Desk) -> String {
        desk.coordinator.builtMainMenu.menuItem(for: id)!.keyEquivalent
    }

    func testTheMenuListsMoreThanNineAndTellsTwinsApart() throws {
        let names = (1...11).map { "f\($0)/n.md" }
        let desk = try makeDesk(Dictionary(uniqueKeysWithValues: names.map { ($0, "# \($0)\n") }))
        XCTAssertEqual(try menuLines(desk).count, 3, "no empty slots")
        for name in names {
            try desk.controller.openStandaloneFile(at: desk.url(name))
        }
        let lines = try menuLines(desk)
        XCTAssertEqual(lines.count, 3 + 11)
        XCTAssertEqual(Set(lines).count, 3 + 11)
        XCTAssertTrue(lines[2].hasPrefix("n.md — ") && lines[2].hasSuffix("/f1 [1]"), lines[2])
        XCTAssertTrue(lines[12].hasPrefix("✓ n.md — ") && lines[12].hasSuffix("/f11"), lines[12])

        let menu = try XCTUnwrap(desk.coordinator.builtMainMenu.workspaceMenu)
        let tenth = try XCTUnwrap(menu.items.first { $0.title.hasSuffix("/f10") })
        XCTAssertTrue(desk.coordinator.validateUserInterfaceItem(tenth))
        menu.performActionForItem(at: menu.index(of: tenth))
        XCTAssertEqual(desk.text, "# f10/n.md\n")
        for _ in names {
            desk.press("w")
        }
        XCTAssertEqual(try menuLines(desk).count, 3)
    }
}
