import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// Another app moves, renames or deletes the file of an open document.
@MainActor
final class MovedAndDeletedFileTests: FileLifecycleTestCase {
    private let files = FileManager.default

    /// A desk with `notes/a.md` open, in its folder or alone, and a watcher that runs.
    private func open(
        _ path: String = "notes/a.md",
        alone: Bool = false,
        with contents: [String: String]? = nil,
        warmCapacity: Int = 6
    ) async throws -> Desk {
        let desk = try makeDesk(contents ?? notes, warmCapacity: warmCapacity, watches: true)
        if alone {
            _ = try desk.controller.openStandaloneFile(at: desk.url(path))
        } else {
            _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url(path))
        }
        try await letTheWatchersStart(desk)
        return desk
    }

    private func move(_ from: String, to destination: String, on desk: Desk) {
        XCTAssertEqual(rename(desk.url(from).path, desk.url(destination).path), 0, String(cString: strerror(errno)))
    }

    private func write(_ text: String, to path: String, on desk: Desk) throws {
        try Data(text.utf8).write(to: desk.url(path))
    }

    private func names(_ path: String, on desk: Desk) throws -> [String] {
        try files.contentsOfDirectory(atPath: desk.url(path).path).sorted()
    }

    private func bar(_ desk: Desk) -> FileDeletedBannerView {
        (desk.editor.scrollView as! GalleyEditorScrollView).fileDeletedBannerView
    }

    private func waitForBar(_ desk: Desk, about name: String = "a.md", line: UInt = #line) async throws {
        try await waitUntil("no bar", line: line) { !self.bar(desk).isHidden }
        XCTAssertEqual(bar(desk).titleLabel.stringValue, "“\(name)” was moved or deleted", line: line)
        XCTAssertTrue(desk.controller.isDocumentDirty, line: line)
        XCTAssertEqual(desk.controller.window?.isDocumentEdited, true, line: line)
    }

    private func waitForFile(_ path: String, on desk: Desk, line: UInt = #line) async throws {
        try await waitUntil("not followed to \(path)", line: line) { desk.controller.activeFileURL == desk.url(path) }
        XCTAssertTrue(bar(desk).isHidden, line: line)
    }

    /// Longer than Galley waits before it decides.
    private func letItDecide() async throws {
        try await Task.sleep(for: .milliseconds(900))
    }

    /// Long enough for Galley to hear that the file is gone.
    private func beSlow() async throws {
        try await Task.sleep(for: .milliseconds(300))
    }

    // MARK: - Moved

    func testARenameKeepsEditsUndoAndCaret() async throws {
        for alone in [false, true] {
            let desk = try await open(alone: alone)
            desk.type("edit ")
            desk.editor.setSelection(NSRange(location: 3, length: 2))
            move("notes/a.md", to: "notes/c.md", on: desk)
            try await waitForFile("notes/c.md", on: desk)

            XCTAssertEqual(desk.text, "edit # A\n")
            XCTAssertEqual(desk.editor.textView.selectedRange(), NSRange(location: 3, length: 2))
            XCTAssertEqual(desk.controller.window?.title, "c.md — Edited")
            XCTAssertEqual(desk.openFiles, ["c.md"])
            if alone {
                XCTAssertEqual(desk.controller.activeWorkspace?.name, "c.md")
            } else {
                XCTAssertEqual(desk.controller.activeRelativePath, "c.md")
                XCTAssertEqual(desk.controller.worktreeSidebarView.activeRelativePath, "c.md")
                XCTAssertEqual(desk.controller.worktreeSnapshot?.relativePaths.sorted(), ["b.md", "c.md"])
            }
            let saved = try desk.controller.saveSession()
            XCTAssertEqual(saved.workspaces.first?.activeFile?.path, CanonicalFilePath(url: desk.url("notes/c.md")).path)

            desk.press("s")
            try await waitForSaves(desk)
            XCTAssertEqual(try names("notes", on: desk), ["b.md", "c.md"])
            XCTAssertEqual(try desk.contents("notes/c.md"), "edit # A\n")
            desk.editor.textView.undoManager?.undo()
            XCTAssertEqual(desk.text, "# A\n")
            XCTAssertTrue(desk.controller.isDocumentDirty)

            // The bookmark is a new one after the save.
            try await letTheWatchersStart(desk)
            move("notes/c.md", to: "notes/d.md", on: desk)
            try await waitForFile("notes/d.md", on: desk)
            try write("theirs\n", to: "notes/d.md", on: desk)
            try await waitUntil("the new file isn't watched") { desk.editor.conflictBannerState.isVisible }
            XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        }
    }

    func testAFileOpenedAloneIsFollowedAnywhereAndAnotherOneOnlyInItsFolder() async throws {
        let contents = ["notes/a.md": "# A\n", "notes/sub/x.md": "", "far/y.md": ""]
        let alone = try await open(alone: true, with: contents)
        move("notes/a.md", to: "far/a.md", on: alone)
        try await waitForFile("far/a.md", on: alone)
        XCTAssertFalse(alone.controller.isDocumentDirty)

        let inFolder = try await open(with: contents)
        move("notes/a.md", to: "notes/sub/a.md", on: inFolder)
        try await waitForFile("notes/sub/a.md", on: inFolder)
        XCTAssertEqual(inFolder.controller.worktreeSidebarView.activeRelativePath, "sub/a.md")
        try await letTheWatchersStart(inFolder)
        move("notes/sub/a.md", to: "far/a.md", on: inFolder)
        try await waitForBar(inFolder)
        XCTAssertEqual(inFolder.controller.activeFileURL, inFolder.url("notes/sub/a.md"))
    }

    func testAppsThatSaveThroughABackup() async throws {
        typealias Save = (Desk) async throws -> Void
        let ways: [(name: String, save: Save)] = [
            ("rename and copy back", { desk in
                self.move("notes/a.md", to: "notes/a.md~", on: desk)
                try self.files.copyItem(at: desk.url("notes/a.md~"), to: desk.url("notes/a.md"))
            }),
            ("rename, write a new one, delete the backup", { desk in
                self.move("notes/a.md", to: "notes/a.md~", on: desk)
                try await self.beSlow()
                try self.write("new\n", to: "notes/a.md", on: desk)
                try self.files.removeItem(at: desk.url("notes/a.md~"))
            }),
            ("delete and write", { desk in
                try self.files.removeItem(at: desk.url("notes/a.md"))
                try await self.beSlow()
                try self.write("new\n", to: "notes/a.md", on: desk)
            }),
            ("write next to it and rename", { desk in
                try self.write("new\n", to: "notes/a.tmp", on: desk)
                self.move("notes/a.tmp", to: "notes/a.md", on: desk)
            })
        ]
        var desks: [(name: String, desk: Desk)] = []
        for (name, save) in ways {
            for alone in [false, true] {
                let desk = try await open(alone: alone)
                try await save(desk)
                desks.append((name, desk))
            }
        }
        try await letItDecide()
        for (name, desk) in desks {
            XCTAssertEqual(desk.controller.activeFileURL, desk.url("notes/a.md"), name)
            XCTAssertEqual(desk.text, try desk.contents("notes/a.md"), name)
            XCTAssertTrue(bar(desk).isHidden, name)
            XCTAssertFalse(desk.controller.isDocumentDirty, name)
            // Now the backup is what the first bookmark leads to.
            move("notes/a.md", to: "notes/c.md", on: desk)
        }
        for (name, desk) in desks {
            try await waitForFile("notes/c.md", on: desk)
            XCTAssertTrue(desk.errors.isEmpty, "\(name) \(desk.errors)")
        }
    }

    func testTheOldVersionIsNotFollowedWhenTheNewOneIsRenamed() async throws {
        for (command, pause) in [("sed -i.bak s/A/Z/ a.md", 0), ("perl -i.bak -pe s/A/Z/ a.md", 0), ("sed -i.bak s/A/Z/ a.md", 2)] {
            let desk = try await open()
            let shell = Process()
            shell.executableURL = URL(fileURLWithPath: "/bin/sh")
            shell.arguments = ["-c", "\(command) && sleep \(pause) && mv a.md c.md"]
            shell.currentDirectoryURL = desk.root
            try shell.run()
            try await waitUntil(command) { !shell.isRunning }
            XCTAssertEqual(try names("notes", on: desk), ["a.md.bak", "b.md", "c.md"], command)
            let newVersion = desk.url("notes/c.md")
            try await waitUntil("\(command): no bar") { !self.bar(desk).isHidden || desk.controller.activeFileURL == newVersion }
            // On a slow machine too, Galley can have seen the new version in time. Then that is the file, and it is followed.
            if pause > 0 || desk.controller.activeFileURL == newVersion {
                XCTAssertEqual(desk.text, "# Z\n", command)
                try await waitForFile("notes/c.md", on: desk)
            } else {
                try await waitForBar(desk)
                XCTAssertEqual(desk.controller.activeFileURL, desk.url("notes/a.md"), command)
            }
        }
        // Without a new file next to it, a longer name is only a name.
        let desk = try await open()
        try await Task.sleep(for: .seconds(1.2))
        move("notes/a.md", to: "notes/a.md.txt", on: desk)
        try await waitForFile("notes/a.md.txt", on: desk)
    }

    func testARenameThatOnlyChangesUpperAndLowerCase() async throws {
        for alone in [false, true] {
            let desk = try await open(alone: alone)
            desk.type("edit ")
            move("notes/a.md", to: "notes/A.md", on: desk)
            try await waitUntil { desk.controller.activeFileURL?.lastPathComponent == "A.md" }
            XCTAssertEqual(desk.controller.window?.title, "A.md — Edited")
            if !alone {
                XCTAssertEqual(desk.controller.worktreeSidebarView.activeRelativePath, "A.md")
            }
            desk.press("s")
            try await waitForSaves(desk)
            XCTAssertEqual(try names("notes", on: desk), ["A.md", "b.md"])
            XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        }
    }

    func testARenameOntoAFileThatIsOpenInAnotherWorkspace() async throws {
        for alone in [false, true] {
            let desk = try await open("notes/b.md", alone: true)
            desk.type("mine ")
            if alone {
                _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            } else {
                _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
            }
            try await letTheWatchersStart(desk)
            move("notes/a.md", to: "notes/b.md", on: desk)
            if alone {
                // Two workspaces for one file would have the same name and place in the list.
                try await waitForBar(desk)
            } else {
                try await waitForFile("notes/b.md", on: desk)
                XCTAssertFalse(desk.controller.isDocumentDirty)
            }
            XCTAssertEqual(desk.text, "# A\n")
            _ = try desk.controller.selectWorkspace(atZeroBasedIndex: 0)
            try await waitUntil("the other text was overwritten in silence") { desk.editor.conflictBannerState.isVisible }
            XCTAssertEqual(desk.text, "mine # B\n")
            XCTAssertEqual(try desk.contents("notes/b.md"), "# A\n")
        }
    }

    func testAFolderWithTheOpenFileIsRenamed() async throws {
        let contents = ["notes/a.md": "# A\n", "notes/Sub/A.md": "# A\n"]
        let inside = try await open("notes/Sub/A.md", with: contents)
        move("notes/Sub", to: "notes/other", on: inside)
        try await waitForFile("notes/other/A.md", on: inside)
        XCTAssertEqual(inside.controller.worktreeSidebarView.activeRelativePath, "other/A.md")

        let alone = try await open("notes/Sub/A.md", alone: true, with: contents)
        alone.type("edit ")
        move("notes", to: "moved", on: alone)
        try await waitForFile("moved/Sub/A.md", on: alone)
        alone.press("s")
        try await waitForSaves(alone)
        XCTAssertEqual(try alone.contents("moved/Sub/A.md"), "edit # A\n")
        XCTAssertTrue(alone.errors.isEmpty, "\(alone.errors)")
    }

    func testTheWholeOpenFolderIsAwayForAWhile() async throws {
        let desk = try await open("notes/A.md", with: ["notes/A.md": "# A\n"])
        move("notes", to: "elsewhere", on: desk)
        try await waitForBar(desk, about: "A.md")
        bar(desk).saveAgainButton.performClick(nil)
        try await waitForSaves(desk)
        let failure = desk.errors.first as? SaveFailure
        XCTAssertTrue(failure?.recoverySuggestion?.contains("doesn’t exist") == true, "\(desk.errors)")
        XCTAssertEqual(desk.errors.count, 1)
        XCTAssertFalse(bar(desk).isHidden)

        move("elsewhere", to: "notes", on: desk)
        try await waitUntil("the bar stayed") { self.bar(desk).isHidden }
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertEqual(desk.errors.count, 1)
    }

    func testThePlaceComesAlong() async throws {
        let long = (1...300).map { "Line \($0)\n\n" }.joined()
        let desk = try await open(with: ["notes/a.md": long, "notes/b.md": "# B\n"])
        desk.controller.window?.layoutIfNeeded()
        let caret = NSRange(location: (long as NSString).range(of: "Line 200").location, length: 0)
        desk.editor.setSelection(caret)
        desk.editor.jump(to: caret, placing: .center)
        try await waitUntil { !desk.editor.isJumping }
        let position = desk.editor.readingPosition
        XCTAssertGreaterThan(try XCTUnwrap(position).character, 0)
        move("notes/a.md", to: "notes/c.md", on: desk)
        try await waitForFile("notes/c.md", on: desk)
        XCTAssertEqual(desk.editor.readingPosition, position)
        try desk.controller.openFile(atRelativePath: "b.md")
        try desk.controller.openFile(atRelativePath: "c.md")
        XCTAssertEqual(desk.editor.textView.selectedRange(), caret)
        XCTAssertEqual(desk.editor.readingPosition?.character, position?.character)
    }

    // MARK: - Links

    private func link(_ path: String, to target: String, on desk: Desk) throws {
        try files.createSymbolicLink(atPath: desk.url(path).path, withDestinationPath: target)
    }

    private func openLink(_ target: String, _ contents: [String: String]) async throws -> Desk {
        let desk = try makeDesk(contents, watches: true)
        try link("notes/link.md", to: target, on: desk)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/link.md"))
        try await letTheWatchersStart(desk)
        return desk
    }

    func testALinkIsFollowedOnlyWhileItLeadsToTheSameFile() async throws {
        let contents = ["notes/sub/x.md": "", "far/real.md": "real\n", "notes/far/real.md": "another\n"]
        let desk = try await openLink("../far/real.md", contents)
        desk.type("edit ")
        move("notes/link.md", to: "notes/renamed.md", on: desk)
        try await waitForFile("notes/renamed.md", on: desk)
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(desk.linkQuestions.count, 1)
        XCTAssertEqual(try desk.contents("far/real.md"), "edit real\n")
        XCTAssertNoThrow(try files.destinationOfSymbolicLink(atPath: desk.url("notes/renamed.md").path))

        // From there, “../far/real.md” is another file.
        try await letTheWatchersStart(desk)
        move("notes/renamed.md", to: "notes/sub/renamed.md", on: desk)
        try await waitForBar(desk, about: "renamed.md")
        XCTAssertEqual(desk.text, "edit real\n")
        XCTAssertEqual(try desk.contents("notes/far/real.md"), "another\n")
    }

    func testTheFileBehindALinkIsMoved() async throws {
        for (target, destination) in [("../far/real.md", "far/other.md"), ("sub/real.md", "notes/sub/other.md")] {
            let desk = try await openLink(target, ["notes/sub/real.md": "real\n", "far/real.md": "real\n"])
            let real = target == "sub/real.md" ? "notes/sub/real.md" : "far/real.md"
            move(real, to: destination, on: desk)
            try await waitForBar(desk, about: "link.md")
            desk.type("edit ")
            desk.press("s")
            try await waitForSaves(desk)
            // It goes where the link points, and asks when that is outside.
            XCTAssertEqual(desk.linkQuestions.count, real == "far/real.md" ? 1 : 0)
            XCTAssertEqual(try desk.contents(real), "edit real\n")
            XCTAssertEqual(try desk.contents(destination), "real\n")
            XCTAssertTrue(bar(desk).isHidden)
        }
    }

    /// What a branch switch does to a link, away and back.
    func testALinkComesBack() async throws {
        struct Case {
            let name: String
            var typed = ""
            var meanwhile: String?
            var target = "real.md"
            var isQuick = false
            let text: String
            var asks = false
        }
        let cases = [
            Case(name: "same", text: "real\n"),
            Case(name: "same, edited here", typed: "edit ", text: "edit real\n"),
            Case(name: "other text", meanwhile: "theirs\n", text: "theirs\n"),
            Case(name: "other file", target: "other.md", text: "other\n"),
            Case(name: "other file, edited here", typed: "edit ", target: "other.md", text: "edit real\n", asks: true),
            Case(name: "other file, same text", target: "twin.md", text: "real\n"),
            Case(name: "other file at once", target: "other.md", isQuick: true, text: "other\n")
        ]
        for folder in ["sub", "../far"] {
            var desks: [Desk] = []
            for test in cases {
                var contents = ["notes/b.md": ""]
                for place in ["notes/sub/", "far/"] {
                    contents[place + "real.md"] = "real\n"
                    contents[place + "twin.md"] = "real\n"
                    contents[place + "other.md"] = "other\n"
                }
                let desk = try await openLink(folder + "/real.md", contents)
                try files.removeItem(at: desk.url("notes/link.md"))
                desks.append(desk)
                if test.isQuick {
                    try link("notes/link.md", to: "\(folder)/\(test.target)", on: desk)
                }
            }
            for (test, desk) in zip(cases, desks) where !test.isQuick {
                try await waitForBar(desk, about: "link.md")
                if !test.typed.isEmpty {
                    desk.type(test.typed)
                }
                if let meanwhile = test.meanwhile {
                    try write(meanwhile, to: "notes/\(folder)/real.md", on: desk)
                }
                try link("notes/link.md", to: "\(folder)/\(test.target)", on: desk)
            }
            for (test, desk) in zip(cases, desks) {
                let name = "\(folder): \(test.name)"
                try await waitUntil("\(name): the bar stayed") { self.bar(desk).isHidden }
                try await waitUntil(name) {
                    desk.text == test.text && desk.editor.conflictBannerState.isVisible == test.asks
                }
                XCTAssertEqual(desk.controller.isDocumentDirty, !test.typed.isEmpty, name)
                XCTAssertEqual(desk.controller.activeFileURL, desk.url("notes/link.md"), name)
            }
            try await letItDecide()
            for (test, desk) in zip(cases, desks) where test.typed.isEmpty {
                let name = "\(folder): \(test.name)"
                XCTAssertTrue(bar(desk).isHidden, name)
                try write("later\n", to: "notes/\(folder)/\(test.target)", on: desk)
                try await waitUntil("\(name): the file isn't watched") { desk.text == "later\n" }
                desk.type("edit ")
                desk.press("s")
                try await waitForSaves(desk)
                XCTAssertEqual(try desk.contents("notes/\(folder)/\(test.target)"), "edit later\n", name)
                XCTAssertEqual(desk.linkQuestions.count, folder == "sub" ? 0 : 1, name)
                XCTAssertTrue(desk.errors.isEmpty, "\(name) \(desk.errors)")
            }
        }
    }

    func testALinkToAFolderComesBack() async throws {
        let desk = try makeDesk(["notes/b.md": "", "far/x.md": "far\n"], watches: true)
        try link("notes/folder", to: "../far", on: desk)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/folder/x.md"))
        try await letTheWatchersStart(desk)
        try files.removeItem(at: desk.url("notes/folder"))
        try await waitForBar(desk, about: "x.md")
        try link("notes/folder", to: "../far", on: desk)
        try await waitUntil("the bar stayed") { self.bar(desk).isHidden }
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    // MARK: - Deleted

    func testADeletedFileCountsAsUnsaved() async throws {
        typealias Removal = (Desk) throws -> Void
        let ways: [(name: String, remove: Removal)] = [
            ("deleted", { try self.files.removeItem(at: $0.url("notes/a.md")) }),
            // What a move to another disk does.
            ("copied and deleted", { desk in
                try self.files.copyItem(at: desk.url("notes/a.md"), to: desk.url("copy.md"))
                try self.files.removeItem(at: desk.url("notes/a.md"))
            })
        ]
        for (name, remove) in ways {
            for alone in [false, true] {
                let desk = try await open(alone: alone)
                try remove(desk)
                try await waitForBar(desk)
                XCTAssertEqual(desk.controller.workspaceCoordinator.titles[0].hasSuffix(" — Edited"), true, name)

                let question = UnsavedChangesQuestion(fileName: "a.md", isFileMissing: true)
                desk.press("w")
                XCTAssertEqual(desk.questions, [question], name)
                XCTAssertEqual(desk.quit(), .terminateCancel, name)
                XCTAssertEqual(desk.questions, [question, question], name)
                XCTAssertEqual(desk.text, "# A\n", name)

                bar(desk).saveAgainButton.performClick(nil)
                try await waitForSaves(desk)
                XCTAssertEqual(try desk.contents("notes/a.md"), "# A\n", name)
                XCTAssertTrue(bar(desk).isHidden, name)
                XCTAssertFalse(desk.controller.isDocumentDirty, name)
                XCTAssertTrue(desk.errors.isEmpty, "\(name) \(desk.errors)")
            }
        }
    }

    func testTheTrashCountsAsDeletedUntilTheFileIsPutBack() async throws {
        let desk = try await open(alone: true)
        var inTrash: NSURL?
        try files.trashItem(at: desk.url("notes/a.md"), resultingItemURL: &inTrash)
        let trashed = try XCTUnwrap(inTrash as URL?)
        addTeardownBlock { try? FileManager.default.removeItem(at: trashed) }
        try await waitForBar(desk)
        XCTAssertEqual(desk.controller.activeFileURL, desk.url("notes/a.md"))
        XCTAssertEqual(rename(trashed.path, desk.url("notes/a.md").path), 0)
        try await waitUntil("the bar stayed") { self.bar(desk).isHidden }
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    func testAFolderNamedTrashCountsAsTheTrash() async throws {
        let desk = try await open(with: ["notes/a.md": "# A\n", "notes/.trash/x.md": ""])
        move("notes/a.md", to: "notes/.trash/a.md", on: desk)
        try await waitForBar(desk)
        XCTAssertEqual(desk.controller.activeFileURL, desk.url("notes/a.md"))
    }

    func testSaveAgainBringsTheFolderBack() async throws {
        let desk = try await open("notes/sub/deep/a.md", with: ["notes/sub/deep/a.md": "# A\n", "notes/b.md": ""])
        try files.removeItem(at: desk.url("notes/sub"))
        try await waitForBar(desk)
        bar(desk).saveAgainButton.performClick(nil)
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/sub/deep/a.md"), "# A\n")
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        XCTAssertTrue(bar(desk).isHidden)
        XCTAssertFalse(desk.controller.isDocumentDirty)

        // Galley makes no folders outside the open one.
        let linked = try makeDesk(["notes/b.md": "", "far/sub/x.md": "far\n"], watches: true)
        try link("notes/folder", to: "../far", on: linked)
        _ = try linked.controller.openWorkspace(at: linked.root, initialFileURL: linked.url("notes/folder/sub/x.md"))
        try await letTheWatchersStart(linked)
        try files.removeItem(at: linked.url("far/sub"))
        try await waitForBar(linked, about: "x.md")
        bar(linked).saveAgainButton.performClick(nil)
        try await waitForSaves(linked)
        XCTAssertEqual(linked.errors.count, 1)
        XCTAssertEqual(try names("far", on: linked), [])
        XCTAssertFalse(bar(linked).isHidden)
    }

    func testCloseInTheBar() async throws {
        let desk = try await open()
        try files.removeItem(at: desk.url("notes/a.md"))
        try await waitForBar(desk)
        bar(desk).closeButton.performClick(nil)
        XCTAssertEqual(desk.questions.count, 1)
        XCTAssertEqual(desk.text, "# A\n")
        desk.answers = [.discard]
        bar(desk).closeButton.performClick(nil)
        XCTAssertEqual(desk.openFiles, ["untitled"], "the folder stays")
        XCTAssertEqual(desk.text, "")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertTrue(bar(desk).isHidden)
        try desk.controller.openFile(atRelativePath: "b.md")
        XCTAssertEqual(desk.text, "# B\n")

        let alone = try await open(alone: true)
        try files.removeItem(at: alone.url("notes/a.md"))
        try await waitForBar(alone)
        alone.answers = [.discard]
        bar(alone).closeButton.performClick(nil)
        XCTAssertEqual(alone.openFiles, [])
    }

    func testADeleteWhileASaveIsRunning() async throws {
        let desk = try await open()
        desk.type("edit ")
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        try files.removeItem(at: desk.url("notes/a.md"))
        try await letItDecide()
        XCTAssertTrue(bar(desk).isHidden, "nobody knows yet what the save leaves behind")
        disk.letGo()
        try await waitForSaves(desk)
        XCTAssertEqual(desk.errors as? [SaveFailure], [SaveFailure(fileName: "a.md", reason: .goneMeanwhile)])
        try await waitForBar(desk)
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
        try await letItDecide()
        XCTAssertTrue(bar(desk).isHidden)
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    func testARenameWhileASaveIsRunning() async throws {
        let desk = try await open()
        desk.type("edit ")
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        move("notes/a.md", to: "notes/c.md", on: desk)
        try await letItDecide()
        disk.letGo()
        try await waitForFile("notes/c.md", on: desk)
        XCTAssertEqual(try names("notes", on: desk), ["b.md", "c.md"], "a save must not bring the old name back")
        XCTAssertTrue(desk.controller.isDocumentDirty)
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/c.md"), "edit # A\n")
    }

    func testARenameWhileSaveAsIsRunning() async throws {
        let desk = try await open(alone: true)
        desk.type("edit ")
        let disk = makeSlow(desk.url("copy.md"))
        saveCopy(desk, to: "copy.md")
        try await waitUntil("the save never reached the disk") { disk.isHoldingASave }
        move("notes/a.md", to: "notes/c.md", on: desk)
        try await letItDecide()
        disk.letGo()
        try await waitForSaves(desk)
        try await letItDecide()
        XCTAssertEqual(desk.controller.activeFileURL, desk.url("copy.md"), "Save As counts, not the rename")
        XCTAssertEqual(try desk.contents("copy.md"), "edit # A\n")
        XCTAssertEqual(try desk.contents("notes/c.md"), "# A\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertTrue(bar(desk).isHidden)
    }

    // MARK: - Back again

    func testTheFileComesBack() async throws {
        let cases: [(name: String, typed: String, back: String, text: String, isDirty: Bool, asks: Bool)] = [
            ("same", "", "# A\n", "# A\n", false, false),
            ("same, edited here", "edit ", "# A\n", "edit # A\n", true, false),
            ("other text", "", "theirs\n", "theirs\n", false, false),
            ("other text, edited here", "edit ", "theirs\n", "edit # A\n", true, true),
            ("with the edits", "edit ", "edit # A\n", "edit # A\n", false, false)
        ]
        for (name, typed, back, text, isDirty, asks) in cases {
            let desk = try await open()
            try files.removeItem(at: desk.url("notes/a.md"))
            try await waitForBar(desk)
            if !typed.isEmpty {
                desk.type(typed)
            }
            try write(back, to: "notes/a.md", on: desk)
            try await waitUntil("\(name): the bar stayed") { self.bar(desk).isHidden }
            try await waitUntil(name) { desk.text == text && desk.editor.conflictBannerState.isVisible == asks }
            XCTAssertEqual(desk.controller.isDocumentDirty, isDirty, name)
            XCTAssertEqual(try desk.contents("notes/a.md"), back, name)
            if back == "theirs\n", !asks {
                desk.editor.textView.undoManager?.undo()
                XCTAssertEqual(desk.text, "# A\n", "\(name): Undo brings the last copy back")
            }
        }
    }

    func testAVersionNobodyChoseIsAskedAboutAgain() async throws {
        for warmCapacity in [6, 1] {
            let desk = try await open(warmCapacity: warmCapacity)
            desk.type("mine ")
            try write("theirs\n", to: "notes/a.md", on: desk)
            try await waitUntil { desk.editor.conflictBannerState.isVisible }
            try files.removeItem(at: desk.url("notes/a.md"))
            try await waitForBar(desk)
            XCTAssertFalse(desk.editor.conflictBannerState.isVisible)
            if warmCapacity == 1 {
                _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
                XCTAssertTrue(desk.controller.workspaces[0].isDehydrated)
            }
            try write("theirs\n", to: "notes/a.md", on: desk)
            if warmCapacity == 1 {
                try await waitUntil { desk.controller.workspaces[0].editorInMemory?.isFileMissing == false }
                _ = try desk.controller.selectWorkspace(atZeroBasedIndex: 0)
            }
            try await waitUntil("\(warmCapacity)") { desk.editor.conflictBannerState.isVisible && self.bar(desk).isHidden }
            desk.press("s")
            try await waitForSaves(desk)
            XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n")
            XCTAssertEqual(desk.text, "mine # A\n")
        }
    }

    // MARK: - A Workspace that isn't in memory

    func testAWorkspaceWhoseEditorWasPutAway() async throws {
        let desk = try await open(with: ["notes/a.md": "# A\n", "notes/b.md": "# B\n"], warmCapacity: 1)
        desk.type("edit ")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        try await letTheWatchersStart(desk)
        XCTAssertTrue(desk.controller.workspaces[0].isDehydrated)

        move("notes/a.md", to: "notes/c.md", on: desk)
        try await waitUntil("not followed") { desk.openFiles == ["c.md", "b.md"] }
        try await letTheWatchersStart(desk)
        try files.removeItem(at: desk.url("notes/c.md"))
        try await waitUntil { desk.controller.workspaces[0].editorInMemory?.isFileMissing == true }

        _ = try desk.controller.selectWorkspace(atZeroBasedIndex: 0)
        try await waitForBar(desk, about: "c.md")
        XCTAssertEqual(desk.text, "edit # A\n")
        XCTAssertGreaterThan(bar(desk).frame.height, 0)
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/c.md"), "edit # A\n")
    }

    // MARK: - Bookmarks

    func testABookmarkNeverLeadsToAnotherFile() async throws {
        let desk = try makeDesk(notes)
        let trace = try XCTUnwrap(FileTrace(of: desk.url("notes/a.md")))
        move("notes/a.md", to: "far.md", on: desk)
        XCTAssertEqual(trace.find(from: desk.url("notes/a.md"), knownAs: Data()), desk.url("far.md"))
        // The bookmark goes by the path first.
        try write("another\n", to: "notes/a.md", on: desk)
        XCTAssertNil(trace.find(from: desk.url("notes/a.md"), knownAs: Data()))
    }
}
