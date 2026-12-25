import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
final class FileLifecycleTests: FileLifecycleTestCase {
    func testNewFileRemembersTheOpenFolder() throws {
        let desk = try makeDesk(notes)
        desk.press("n")
        XCTAssertEqual(desk.openFiles, ["untitled"])
        desk.press("s")
        XCTAssertEqual(desk.suggestions, [SaveLocationSuggestion(folder: nil, fileName: "Untitled.md")])

        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        XCTAssertEqual(desk.openFiles, ["a.md"], "the empty untitled document made way")
        desk.press("n")
        XCTAssertEqual(desk.openFiles, ["a.md", "untitled"])
        XCTAssertEqual(desk.controller.layoutState.mode, .monospaceWriter, "no sidebar that says “No folder open”")
        XCTAssertEqual(desk.text, "")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        desk.press("s")
        XCTAssertEqual(desk.suggestions.last?.folder?.lastPathComponent, "notes")
        XCTAssertEqual(desk.suggestions.last?.fileName, "Untitled.md")

        desk.type("x")
        desk.press("n")
        XCTAssertEqual(desk.openFiles, ["a.md", "untitled", "untitled"])
        desk.press("S", [.command, .shift])
        XCTAssertEqual(desk.suggestions.last?.folder?.lastPathComponent, "notes", "a note made from a note keeps the folder")
        XCTAssertTrue(desk.questions.isEmpty)
        XCTAssertTrue(desk.errors.isEmpty)
    }

    func testNewFileOnAnEmptyUntitledDocumentDoesNotPileThemUp() throws {
        let desk = try makeDesk()
        for _ in 0..<5 {
            desk.press("n")
        }
        XCTAssertEqual(desk.openFiles, ["untitled"])
    }

    func testANoteSavedIntoItsFolderJoinsThatWorkspace() async throws {
        let desk = try makeDesk(notes)
        let folder = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        desk.press("n")
        desk.type("note")
        let editor = desk.editor
        desk.saveTo = desk.url("notes/new.md")
        desk.press("s")
        try await waitUntil { desk.controller.activeFileURL != nil }

        XCTAssertEqual(desk.openFiles, ["new.md"])
        XCTAssertTrue(desk.controller.activeWorkspace === folder)
        XCTAssertTrue(desk.editor === editor)
        XCTAssertEqual(try desk.contents("notes/new.md"), "note")
        XCTAssertEqual(try desk.contents("notes/a.md"), "# A\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertEqual(desk.controller.window?.title, "new.md")
        XCTAssertEqual(desk.controller.layoutState.mode, .technicalIDE)
        XCTAssertEqual(desk.editor.documentState.chromeMode, .technicalIDE)
        XCTAssertEqual(desk.controller.activeRelativePath, "new.md")
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        XCTAssertEqual(desk.controller.worktreeSnapshot?.relativePaths, ["a.md", "b.md", "new.md"])
        XCTAssertEqual(desk.controller.worktreeSidebarView.snapshot?.relativePaths, ["a.md", "b.md", "new.md"])
        XCTAssertEqual(desk.controller.worktreeSidebarView.activeRelativePath, "new.md")
        let saved = try desk.controller.saveSession()
        XCTAssertEqual(saved.workspaces.map { $0.activeFile?.path }, [CanonicalFilePath(url: desk.url("notes/new.md")).path])

        editor.textView.undoManager?.undo()
        XCTAssertEqual(desk.text, "")
        XCTAssertTrue(desk.controller.isDocumentDirty)
        editor.textView.undoManager?.redo()
        XCTAssertEqual(desk.text, "note")

        let io = desk.controller.workspaceCoordinator.documentIO
        XCTAssertNotNil(io.syncState(for: desk.url("notes/new.md")))
        try desk.controller.openFile(atRelativePath: "a.md")
        XCTAssertEqual(desk.text, "# A\n")
        XCTAssertNil(io.syncState(for: desk.url("notes/new.md")))
        XCTAssertTrue(desk.errors.isEmpty)
    }

    func testANoteStaysApartFromAFolderWithUnsavedEdits() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.type("edit ")
        desk.press("n")
        desk.type("note")
        desk.saveTo = desk.url("notes/new.md")
        desk.press("s")
        try await waitUntil { desk.controller.activeFileURL != nil }
        XCTAssertEqual(desk.openFiles, ["a.md", "new.md"])
        XCTAssertEqual(desk.controller.workspaces.map(\.isDirty), [true, false])
        XCTAssertEqual(desk.controller.activeWorkspace?.kind, .standaloneFile(fileURL: desk.url("notes/new.md")))
        try desk.controller.selectWorkspace(atZeroBasedIndex: 0)
        XCTAssertEqual(desk.text, "edit # A\n")
    }

    func testANoteSavedOutsideItsFolderLeavesTheFolderAlone() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.press("n")
        desk.type("note")
        desk.saveTo = desk.url("elsewhere.md")
        desk.press("s")
        try await waitUntil { desk.controller.activeFileURL != nil }
        XCTAssertEqual(desk.openFiles, ["a.md", "elsewhere.md"])
        XCTAssertNil(desk.controller.workspaceRootURL)
        XCTAssertEqual(desk.controller.activeWorkspace?.scratchDirty, false)
    }

    func testSaveAsKeepsTrackingAFileAnotherWorkspaceShows() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.saveTo = desk.url("notes/c.md")
        desk.press("S", [.command, .shift])
        try await waitUntil { desk.openFiles == ["a.md", "c.md"] }
        XCTAssertNotNil(desk.controller.workspaceCoordinator.documentIO.syncState(for: desk.url("notes/a.md")))
        try desk.controller.selectWorkspace(atZeroBasedIndex: 0)
        desk.type("edit ")
        desk.press("s")
        try await waitUntil { !desk.controller.isDocumentDirty }
        XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
        XCTAssertEqual(try desk.contents("notes/c.md"), "# A\n")
    }

    func testSaveAsKeepsTheBytesAndLeavesTheOldFileAlone() async throws {
        let desk = try makeDesk()
        let old = desk.url("notes/old.md")
        let original = Data([0xEF, 0xBB, 0xBF]) + Data("# Tïtle 👩‍👩‍👧 e\u{301}\r\nmixed\nend".utf8)
        try original.write(to: old)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: old.path)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: old)
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        let textAtOpen = desk.text
        desk.type("x")
        desk.editor.setSelection(NSRange(location: 4, length: 0))

        desk.saveTo = desk.url("notes/deep/er/copy.md")
        try FileManager.default.createDirectory(at: desk.url("notes/deep/er"), withIntermediateDirectories: true)
        desk.press("S", [.command, .shift])
        XCTAssertEqual(desk.suggestions.first?.folder, desk.url("notes"))
        XCTAssertEqual(desk.suggestions.first?.fileName, "old.md")
        try await waitUntil { desk.controller.activeRelativePath == "deep/er/copy.md" }

        let copy = desk.url("notes/deep/er/copy.md")
        XCTAssertEqual(try Data(contentsOf: copy), original.prefix(3) + Data("x".utf8) + original.dropFirst(3))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int, 0o640)
        XCTAssertEqual(try Data(contentsOf: old), original)
        try await waitUntil("the new folder never showed up") {
            desk.controller.worktreeSidebarView.snapshot?.relativePaths == ["deep/er/copy.md", "old.md"]
        }
        XCTAssertEqual(desk.editor.textView.selectedRange().location, 4)
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertNil(desk.controller.workspaceCoordinator.documentIO.syncState(for: old))

        desk.type("y")
        desk.press("s")
        try await waitUntil { !desk.controller.isDocumentDirty }
        XCTAssertEqual(try Data(contentsOf: copy).count, original.count + 2)
        XCTAssertEqual(try Data(contentsOf: old), original)
        desk.editor.textView.undoManager?.undo()
        desk.editor.textView.undoManager?.undo()
        XCTAssertEqual(Array(desk.text.unicodeScalars), Array(textAtOpen.unicodeScalars))
    }

    func testSaveAsOutsideTheFolderGetsItsOwnWorkspace() async throws {
        let desk = try makeDesk(notes)
        let folder = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.type("edit ")
        desk.saveTo = desk.url("elsewhere.md")
        desk.press("S", [.command, .shift])
        try await waitUntil { desk.controller.activeFileURL == desk.url("elsewhere.md") }
        XCTAssertEqual(desk.openFiles, ["a.md", "elsewhere.md"])
        XCTAssertEqual(try desk.contents("elsewhere.md"), "edit # A\n")
        XCTAssertEqual(try desk.contents("notes/a.md"), "# A\n")
        XCTAssertNil(desk.controller.workspaceRootURL)
        XCTAssertEqual(desk.controller.layoutState.mode, .monospaceWriter)
        XCTAssertEqual(
            try desk.controller.saveSession().workspaces.map { $0.activeFile.map { ($0.path as NSString).lastPathComponent } },
            ["a.md", "elsewhere.md"]
        )
        desk.editor.textView.undoManager?.undo()
        XCTAssertEqual(desk.text, "# A\n")

        try desk.controller.selectWorkspace(id: folder.id)
        XCTAssertEqual(desk.text, "# A\n")
        XCTAssertEqual(desk.controller.activeRelativePath, "a.md")
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    func testSaveAsKeepsTheLineAtTheTopInBothWorkspaces() async throws {
        let paragraphs = (1...300).map { "Paragraph \($0) " + String(repeating: "is long enough to wrap. ", count: $0 % 9 + 1) }
        let desk = try makeDesk(["notes/a.md": paragraphs.joined(separator: "\n\n")])
        let folder = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        let page = desk.editor.scrollView.contentView
        page.scroll(to: NSPoint(x: 0, y: 5_000))
        desk.editor.scrollView.reflectScrolledClipView(page)
        let position = try XCTUnwrap(desk.editor.readingPosition)
        XCTAssertGreaterThan(position.character, 1_000)

        desk.saveTo = desk.url("elsewhere.md")
        desk.press("S", [.command, .shift])
        try await waitUntil { desk.controller.activeFileURL == desk.url("elsewhere.md") }
        XCTAssertLessThanOrEqual(desk.editor.drift(from: position), 1)

        desk.controller.window?.setContentSize(NSSize(width: 900, height: 760))
        try desk.controller.selectWorkspace(id: folder.id)
        XCTAssertLessThanOrEqual(desk.editor.drift(from: position), 1)
    }

    func testSaveAsOverOtherFiles() async throws {
        let desk = try makeDesk(notes.merging(["other.md": "# Other\n"]) { $1 })
        try FileManager.default.createSymbolicLink(at: desk.url("notes/link.md"), withDestinationURL: desk.url("notes/b.md"))
        _ = try desk.controller.openStandaloneFile(at: desk.url("other.md"))
        desk.type("unsaved ")
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.type("edit ")

        desk.saveTo = desk.url("other.md")
        desk.press("S", [.command, .shift])
        try await waitUntil { !desk.errors.isEmpty }
        XCTAssertEqual(desk.errors as? [SaveFailure], [SaveFailure(fileName: "other.md", reason: .openInAnotherWorkspace)])
        XCTAssertEqual(try desk.contents("other.md"), "# Other\n")
        XCTAssertEqual(desk.controller.workspaces.map(\.isDirty), [true, true])

        desk.saveTo = desk.url("notes/a.md")
        desk.press("S", [.command, .shift])
        try await waitUntil { !desk.controller.isDocumentDirty }
        XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
        XCTAssertEqual(desk.openFiles, ["other.md", "a.md"])

        desk.saveTo = desk.url("notes/link.md")
        desk.press("S", [.command, .shift])
        try await waitUntil { desk.controller.activeRelativePath == "b.md" }
        XCTAssertEqual(try desk.contents("notes/b.md"), "edit # A\n")
        XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: desk.url("notes/link.md").path))
        XCTAssertEqual(desk.errors.count, 1)
    }

    func testTheSavePanelAddsAnExtensionOnlyWhereTheFileHasOne() {
        XCTAssertEqual(SavePrompts.contentTypes(forSaving: "Untitled.md").first?.preferredFilenameExtension, "md")
        XCTAssertEqual(SavePrompts.contentTypes(forSaving: "notes.txt").first?.preferredFilenameExtension, "txt")
        XCTAssertTrue(SavePrompts.contentTypes(forSaving: "LICENSE").isEmpty)

        func name(_ typed: String, suggested: String) -> String? {
            let (panel, completion) = SavePrompts.makeSavePanel(
                SaveLocationSuggestion(folder: nil, fileName: suggested)
            )
            return withExtendedLifetime(completion) {
                panel.delegate?.panel?(panel, userEnteredFilename: typed, confirmed: true)
            }
        }
        XCTAssertEqual(name("my note", suggested: "Untitled.md"), "my note.md")
        XCTAssertEqual(name("my note", suggested: "notes.txt"), "my note.txt")
        XCTAssertEqual(name("Release 1.2", suggested: "Untitled.md"), "Release 1.2.md")
        XCTAssertEqual(name("Draft 1.2b", suggested: "Untitled.md"), "Draft 1.2b.md")
        XCTAssertEqual(name("Mr. Smith", suggested: "Untitled.md"), "Mr. Smith.md")
        XCTAssertEqual(name("x.7z", suggested: "Untitled.md"), "x.7z")
        XCTAssertEqual(name("my note.txt", suggested: "Untitled.md"), "my note.txt")
        XCTAssertEqual(name("COPYING", suggested: "LICENSE"), "COPYING")
    }

    func testTheWatcherFollowsTheNewFile() async throws {
        let desk = try makeDesk(notes, watches: true)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        try FileManager.default.createDirectory(at: desk.url("far"), withIntermediateDirectories: true)
        desk.saveTo = desk.url("far/c.md")
        desk.press("S", [.command, .shift])
        try await waitUntil { desk.controller.activeFileURL == desk.url("far/c.md") }
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        try await giveWrongFollowUpsTime()

        try Data("old file changed\n".utf8).write(to: desk.url("notes/a.md"))
        try Data("new file changed\n".utf8).write(to: desk.url("far/c.md"))
        try await waitUntil { desk.text == "new file changed\n" }
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(desk.text, "new file changed\n")
        XCTAssertFalse(desk.editor.conflictBannerState.isVisible)
    }

    func testTypingWhileSaveAsWritesStaysUnsaved() async throws {
        let desk = try makeDesk()
        desk.press("n")
        desk.type("first")
        desk.saveTo = desk.url("notes/new.md")
        desk.press("s")
        await letTheSaveStart()
        desk.type("late ")
        try await waitUntil { desk.controller.activeFileURL != nil }
        XCTAssertEqual(try desk.contents("notes/new.md"), "first")
        XCTAssertEqual(desk.text, "late first")
        XCTAssertTrue(desk.controller.isDocumentDirty)
        XCTAssertEqual(desk.controller.window?.title, "new.md — Edited")
    }

    func testClosingWithoutUnsavedEditsIsImmediate() throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openWorkspace(at: desk.root)
        desk.press("w")
        XCTAssertTrue(desk.controller.workspaces.isEmpty)
        XCTAssertTrue(desk.questions.isEmpty)
    }

    func testClosingAFileWithUnsavedEdits() async throws {
        for (answer, stays, saved) in [
            (UnsavedChangesChoice.cancel, true, "# A\n"),
            (.discard, false, "# A\n"),
            (.save, false, "edit # A\n")
        ] {
            let desk = try makeDesk(notes.merging(["other.md": "# Other\n"]) { $1 })
            _ = try desk.controller.openStandaloneFile(at: desk.url("other.md"))
            _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
            desk.type("edit ")
            desk.answers = [answer]
            desk.press("w")
            let openFiles = stays ? ["other.md", "a.md"] : ["other.md"]
            try await waitUntil("\(answer)") { desk.openFiles == openFiles }
            try await giveWrongFollowUpsTime()
            XCTAssertEqual(desk.questions, [UnsavedChangesQuestion(fileName: "a.md")], "\(answer)")
            XCTAssertEqual(desk.openFiles, openFiles, "\(answer)")
            XCTAssertEqual(desk.text, stays ? "edit # A\n" : "# Other\n", "\(answer)")
            XCTAssertEqual(try desk.contents("notes/a.md"), saved, "\(answer)")
            if stays {
                XCTAssertTrue(desk.controller.isDocumentDirty)
                XCTAssertFalse(desk.controller.workspaces.contains(where: \.isBeingSaved))
                desk.editor.textView.undoManager?.undo()
                XCTAssertEqual(desk.text, "# A\n")
                // It was open for work, not on its way out.
                desk.press("w")
                try await waitUntil("closing it again") { desk.openFiles == ["other.md"] }
                XCTAssertEqual(desk.questions.count, 1, "nothing is unsaved any more")
            }
        }
    }

    func testClosingAnUntitledDocumentAsksWhereToSave() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.press("n")
        desk.type("note")
        desk.answers = [.save]
        desk.press("w")
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(desk.questions, [UnsavedChangesQuestion(fileName: nil)])
        XCTAssertEqual(desk.suggestions.count, 1)
        XCTAssertEqual(desk.openFiles, ["a.md", "untitled"], "cancelling the panel cancels the close")
        XCTAssertEqual(desk.text, "note")
        XCTAssertTrue(desk.controller.isDocumentDirty)

        desk.saveTo = desk.url("notes/new.md")
        desk.press("w")
        try await waitUntil { desk.openFiles == ["a.md"] }
        XCTAssertEqual(try desk.contents("notes/new.md"), "note")
        XCTAssertEqual(desk.text, "# A\n")
    }

    func testClosingAFolderWhoseTextNeverHadAFile() async throws {
        let desk = try makeDesk()
        _ = try desk.controller.openWorkspace(at: desk.root)
        XCTAssertNil(desk.controller.activeFileURL)
        desk.type("note")
        desk.answers = [.save]
        desk.saveTo = desk.url("outside.md")
        desk.press("w")
        try await waitUntil { desk.controller.workspaces.isEmpty }
        XCTAssertEqual(desk.suggestions.first?.folder?.lastPathComponent, "notes")
        XCTAssertEqual(try desk.contents("outside.md"), "note")
        XCTAssertEqual(desk.text, "")
    }

    func testAFailedSaveKeepsTheDocumentOpen() async throws {
        let missing: (Desk) -> SaveFailure.Reason = { desk in
            let folder = CanonicalFilePath(url: desk.root).path as NSString
            return .other("The folder “\(folder.abbreviatingWithTildeInPath)” doesn’t exist")
        }
        let failures: [(String, (Desk) throws -> Void, (Desk) -> SaveFailure.Reason)] = [
            (
                "read-only file and folder",
                { desk in
                    XCTAssertEqual(chmod(desk.url("notes/a.md").path, 0o444), 0)
                    XCTAssertEqual(chmod(desk.root.path, 0o555), 0)
                },
                { $0.editor.currentFileURL == nil ? .folderNotWritable : .readOnly(.permissions) }
            ),
            ("vanished folder", { try FileManager.default.removeItem(at: $0.root) }, missing)
        ]
        for (name, breakIt, explain) in failures {
            for isUntitled in [false, true] {
                let desk = try makeDesk(notes)
                if isUntitled {
                    desk.press("n")
                    desk.saveTo = desk.url("notes/new.md")
                } else {
                    _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
                }
                desk.type("edit ")
                let text = desk.text
                try breakIt(desk)
                desk.answers = [.save]
                desk.press("w")
                try await waitUntil(name) { !desk.errors.isEmpty }
                try await giveWrongFollowUpsTime()
                XCTAssertEqual(desk.errors.count, 1, name)
                let failure = try XCTUnwrap(desk.errors.first as? SaveFailure)
                XCTAssertEqual(failure.reason, explain(desk), name)
                XCTAssertEqual(desk.controller.workspaces.count, 1, name)
                XCTAssertEqual(desk.text, text, name)
                XCTAssertTrue(desk.controller.isDocumentDirty, name)

                desk.answers = [.cancel]
                desk.press("w")
                XCTAssertEqual(desk.questions.count, 2, "\(name): the next close asks again")
            }
        }
    }

    func testSavingOntoAFolderSaysWhatIsInTheWay() async throws {
        let desk = try makeDesk()
        try FileManager.default.createDirectory(at: desk.url("notes/dir.md"), withIntermediateDirectories: true)
        desk.press("n")
        desk.type("note")
        desk.saveTo = desk.url("notes/dir.md")
        desk.press("s")
        try await waitUntil { !desk.errors.isEmpty }
        XCTAssertEqual(
            (desk.errors.first as? SaveFailure)?.recoverySuggestion,
            "There is already a folder with that name. Your text is still in Galley."
        )
        XCTAssertTrue(desk.controller.isDocumentDirty)

        desk.saveTo = desk.url("notes/new.md")
        desk.press("s")
        try await waitUntil { !desk.controller.isDocumentDirty }
        try FileManager.default.removeItem(at: desk.url("notes/new.md"))
        try FileManager.default.createDirectory(at: desk.url("notes/new.md"), withIntermediateDirectories: true)
        desk.type("late ")
        desk.press("s")
        try await waitUntil { desk.errors.count == 2 }
        XCTAssertEqual(
            (desk.errors.last as? SaveFailure)?.recoverySuggestion,
            "There is already a folder with that name. Your text is still in Galley."
        )
        XCTAssertTrue(desk.controller.isDocumentDirty)
    }

    func testTextTheEncodingCannotHoldIsNotLost() async throws {
        let desk = try makeDesk()
        try Data([0x63, 0x61, 0x66, 0xE9]).write(to: desk.url("notes/latin.md"))
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/latin.md"))
        desk.type("😀")
        desk.answers = [.save]
        desk.press("w")
        try await waitUntil { !desk.conversionQuestions.isEmpty }
        try await waitForSaves(desk)
        XCTAssertEqual(
            desk.conversionQuestions.map(\.recoverySuggestion),
            ["The file uses the Windows-1252 text encoding, which has no “😀”. "
                + "Convert to UTF-8 writes the whole file in UTF-8, which has every character."]
        )
        XCTAssertTrue(desk.errors.isEmpty, "one question is enough")
        XCTAssertEqual(desk.openFiles, ["latin.md"])
        XCTAssertEqual(desk.text, "😀café")
        XCTAssertEqual(try Data(contentsOf: desk.url("notes/latin.md")), Data([0x63, 0x61, 0x66, 0xE9]))
    }

    func testTypingWhileClosingSavesAsksAgain() async throws {
        for isUntitled in [false, true] {
            let desk = try makeDesk(notes)
            if isUntitled {
                desk.press("n")
                desk.saveTo = desk.url("notes/new.md")
            } else {
                _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            }
            desk.type("edit ")
            desk.answers = [.save, .cancel]
            desk.press("w")
            await letTheSaveStart()
            desk.type("late ")
            try await waitUntil { desk.questions.count == 2 }
            XCTAssertEqual(desk.questions.last?.fileName, isUntitled ? "new.md" : "a.md")
            XCTAssertEqual(desk.controller.workspaces.count, 1)
            XCTAssertEqual(desk.text, isUntitled ? "late edit " : "late edit # A\n")
        }
    }

    func testAQuestionIsNeverAskedOverAnotherDocument() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("edit ")
        desk.answers = [.save]
        desk.press("w")
        await letTheSaveStart()
        desk.type("late ")
        try desk.controller.selectWorkspace(atZeroBasedIndex: 0)
        try await waitUntil { try! desk.contents("notes/a.md") == "edit # A\n" }
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(desk.questions.count, 1)
        XCTAssertEqual(desk.openFiles, ["b.md", "a.md"])
        XCTAssertEqual(desk.controller.workspaces.map(\.isDirty), [false, true])
    }

    func testCompositionIsNeitherSavedNorLeftBehind() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("edit ")
        desk.compose("k")
        desk.answers = [.save]
        desk.press("w")
        XCTAssertEqual(desk.quit(), .terminateCancel)
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(try desk.contents("notes/a.md"), "# A\n")
        XCTAssertEqual(desk.openFiles, ["a.md"])
        XCTAssertTrue(desk.editor.textView.hasMarkedText())
        XCTAssertFalse(desk.coordinator.validateCommand(.saveDocument))
        XCTAssertFalse(desk.coordinator.validateCommand(.saveDocumentAs))

        desk.answers = [.discard]
        desk.press("w")
        XCTAssertTrue(desk.controller.workspaces.isEmpty)
        desk.press("n")
        desk.compose("k")
        desk.answers = [.save]
        desk.press("w")
        XCTAssertTrue(desk.suggestions.isEmpty, "a panel that can't save anything")
        XCTAssertEqual(desk.openFiles, ["untitled"])
        desk.answers = [.discard]
        desk.press("w")
        desk.press("n")
        XCTAssertFalse(desk.editor.textView.hasMarkedText())
        desk.editor.textView.insertText("か", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(desk.text, "か")
    }

    func testQuittingWithNothingUnsavedIsImmediateAndSilent() throws {
        let desk = try makeDesk(notes)
        XCTAssertEqual(desk.quit(), .terminateNow)
        _ = try desk.controller.openWorkspace(at: desk.root)
        desk.press("n")
        XCTAssertEqual(desk.quit(), .terminateNow)
        XCTAssertTrue(desk.questions.isEmpty)
        XCTAssertTrue(desk.replies.isEmpty)
    }

    private func makeDeskWithThreeUnsaved() throws -> Desk {
        let desk = try makeDesk(["a.md": "# A\n", "b.md": "# B\n", "c.md": "# C\n"], warmCapacity: 1)
        for name in ["a.md", "b.md", "c.md"] {
            _ = try desk.controller.openStandaloneFile(at: desk.url(name))
            if name != "b.md" {
                desk.type("edit ")
            }
        }
        desk.press("n")
        desk.type("note")
        try desk.controller.selectWorkspace(atZeroBasedIndex: 1)
        XCTAssertEqual(desk.controller.workspaces.map(\.isWarm), [false, true, false, false])
        XCTAssertEqual(desk.controller.workspaces.map(\.isDirty), [true, false, true, true])
        return desk
    }

    func testQuittingAsksAboutEveryUnsavedDocument() async throws {
        let desk = try makeDeskWithThreeUnsaved()
        var shown: [String] = []
        desk.whileAsking = { shown.append(desk.text) }
        desk.answers = [.save, .discard, .save]
        desk.saveTo = desk.url("note.md")
        XCTAssertEqual(desk.quit(), .terminateLater)
        XCTAssertEqual(desk.quit(), .terminateCancel, "a second quit doesn't start over")
        try await waitUntil { !desk.replies.isEmpty }
        try await giveWrongFollowUpsTime()

        XCTAssertEqual(desk.replies, [true])
        XCTAssertEqual(shown, ["edit # A\n", "edit # C\n", "note"], "the user sees what each question is about")
        XCTAssertEqual(desk.questions, [
            UnsavedChangesQuestion(fileName: "a.md", documentsAfterThis: 2),
            UnsavedChangesQuestion(fileName: "c.md", documentsAfterThis: 1),
            UnsavedChangesQuestion(fileName: nil, documentsAfterThis: 0)
        ])
        XCTAssertEqual(try desk.contents("a.md"), "edit # A\n")
        XCTAssertEqual(try desk.contents("c.md"), "# C\n")
        XCTAssertEqual(try desk.contents("note.md"), "note")
        let session = try desk.controller.saveSession()
        XCTAssertEqual(session.workspaces.map { ($0.rootPath as NSString).lastPathComponent }, ["a.md", "b.md", "c.md", "note.md"])
        XCTAssertEqual(session.activeWorkspaceId, desk.controller.workspaces[1].id, "the next launch opens where the user was")
    }

    func testOneSheetFollowsAnother() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("edit ")
        desk.press("n")
        desk.type("note")
        let window = desk.controller.window!
        window.orderBack(nil)
        desk.controller.askAboutUnsavedChanges = SavePrompts.showUnsavedChangesSheet
        var sheetUnderPanel: NSWindow?
        desk.controller.askWhereToSave = { _, _, completion in
            sheetUnderPanel = window.attachedSheet
            completion(desk.url("notes/new.md"))
        }

        XCTAssertEqual(desk.quit(), .terminateLater)
        XCTAssertTrue(texts(in: window.attachedSheet).contains { $0.contains("1 other document has unsaved changes") })
        try click("Save…", in: window.attachedSheet)
        try await waitUntil { self.texts(in: window.attachedSheet).contains { $0.contains("“a.md”") } }
        XCTAssertNil(sheetUnderPanel)
        XCTAssertEqual(try desk.contents("notes/new.md"), "note")
        try click("Don’t Save", in: window.attachedSheet)
        try await waitUntil { desk.replies == [true] }
        XCTAssertNil(window.attachedSheet)
    }

    func testOnlyDontSaveDiscards() throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("edit ")
        let window = desk.controller.window!
        window.orderBack(nil)
        desk.controller.askAboutUnsavedChanges = SavePrompts.showUnsavedChangesSheet

        for response in [NSApplication.ModalResponse.abort, .stop, .cancel, .OK, .init(rawValue: 1_003)] {
            desk.press("w")
            window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: response)
            XCTAssertEqual(desk.openFiles, ["a.md"], "\(response)")
        }
        desk.press("w")
        try click("Cancel", in: window.attachedSheet)
        XCTAssertEqual(desk.openFiles, ["a.md"])

        let otherSheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        otherSheet.isReleasedWhenClosed = false
        window.beginSheet(otherSheet)
        desk.press("w")
        XCTAssertEqual(desk.quit(), .terminateCancel, "there is no room for the question")
        XCTAssertEqual(desk.openFiles, ["a.md"])
        XCTAssertEqual(desk.text, "edit # A\n")
        window.endSheet(otherSheet)
        otherSheet.close()

        desk.press("w")
        try click("Don’t Save", in: window.attachedSheet)
        XCTAssertTrue(desk.controller.workspaces.isEmpty)
        XCTAssertEqual(try desk.contents("notes/a.md"), "# A\n")
    }

    func testCancellingTheRealSavePanelSavesNothing() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        let window = desk.controller.window!
        window.orderBack(nil)
        var answers: [URL?] = []
        SavePrompts.showSavePanel(
            in: desk.controller,
            suggestion: SaveLocationSuggestion(folder: desk.root, fileName: "copy.md")
        ) { answers.append($0) }
        let panel = try XCTUnwrap(window.attachedSheet as? NSSavePanel)
        XCTAssertEqual(panel.url?.lastPathComponent, "copy.md", "the panel has a location even when it is cancelled")
        window.endSheet(panel, returnCode: .cancel)
        try await waitUntil { !answers.isEmpty }
        XCTAssertEqual(answers, [nil])
        XCTAssertNil(window.attachedSheet)
    }

    func testAnAnswerOnlyConcernsTheDocumentItWasAskedAbout() throws {
        for isClosing in [false, true] {
            let desk = try makeDesk(notes.merging(["other.md": "# Other\n"]) { $1 })
            _ = try desk.controller.openStandaloneFile(at: desk.url("other.md"))
            _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
            desk.type("edit ")
            var answer: ((UnsavedChangesChoice) -> Void)?
            desk.controller.askAboutUnsavedChanges = { _, _, completion in answer = completion }
            if isClosing {
                desk.press("w")
            } else {
                try desk.controller.openFile(atRelativePath: "b.md")
            }
            try desk.controller.selectWorkspace(atZeroBasedIndex: 0)
            answer?(.discard)
            XCTAssertEqual(desk.openFiles, isClosing ? ["other.md"] : ["other.md", "a.md"])
            XCTAssertEqual(desk.text, "# Other\n")
            if !isClosing {
                try desk.controller.selectWorkspace(atZeroBasedIndex: 1)
                XCTAssertEqual(desk.text, "edit # A\n", "the file isn't replaced behind the user's back")
            }
        }
    }

    func testCancellingAQuitLeavesEveryDocument() async throws {
        let desk = try makeDeskWithThreeUnsaved()
        desk.answers = [.discard, .discard, .cancel]
        XCTAssertEqual(desk.quit(), .terminateCancel, "nothing had to be saved, so the answer is there at once")
        try await giveWrongFollowUpsTime()
        XCTAssertTrue(desk.replies.isEmpty)
        XCTAssertEqual(desk.controller.workspaces.map(\.isDirty), [true, false, true, true])
        var texts: [String] = []
        for index in 0..<4 {
            try desk.controller.selectWorkspace(atZeroBasedIndex: index)
            texts.append(desk.text)
        }
        XCTAssertEqual(texts, ["edit # A\n", "# B\n", "edit # C\n", "note"])
        XCTAssertEqual(try desk.contents("a.md"), "# A\n")

        desk.questions = []
        desk.answers = [.cancel]
        XCTAssertEqual(desk.quit(), .terminateCancel)
        XCTAssertEqual(
            desk.questions,
            [UnsavedChangesQuestion(fileName: nil, documentsAfterThis: 2)],
            "it starts with the document on screen, and an earlier Don’t Save doesn't count"
        )
    }

    func testAFailedSaveStopsTheQuit() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("edit ")
        XCTAssertEqual(chmod(desk.url("notes/a.md").path, 0o444), 0)
        desk.answers = [.save]
        XCTAssertEqual(desk.quit(), .terminateLater)
        try await waitUntil { !desk.replies.isEmpty }
        XCTAssertEqual(desk.replies, [false])
        XCTAssertEqual(desk.errors.count, 1)
        XCTAssertEqual(desk.text, "edit # A\n")
    }

    func testCancellingTheSavePanelStopsTheQuit() throws {
        let desk = try makeDesk()
        desk.press("n")
        desk.type("note")
        desk.answers = [.save]
        XCTAssertEqual(desk.quit(), .terminateCancel)
        XCTAssertEqual(desk.suggestions.count, 1)
        XCTAssertEqual(desk.text, "note")
    }

    func testQuittingRightAfterSaveWaitsForItInsteadOfAsking() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("edit ")
        desk.press("s")
        XCTAssertEqual(desk.quit(), .terminateLater)
        try await waitUntil { !desk.replies.isEmpty }
        XCTAssertEqual(desk.replies, [true])
        XCTAssertTrue(desk.questions.isEmpty)
        XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
    }

    func testQuittingWaitsForACopyThatIsBeingWritten() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.saveTo = desk.url("c.md")
        desk.press("S", [.command, .shift])
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertEqual(desk.quit(), .terminateLater)
        try await waitUntil { !desk.replies.isEmpty }
        XCTAssertEqual(try desk.contents("c.md"), "# A\n")
    }

    func testCommandsWaitWhileAQuestionIsOpen() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.type("edit ")
        var answer: ((UnsavedChangesChoice) -> Void)?
        desk.controller.askAboutUnsavedChanges = { _, question, completion in
            desk.questions.append(question)
            answer = completion
        }
        desk.press("w")
        for key in ["w", "n", "s"] {
            desk.press(key)
        }
        desk.press("S", [.command, .shift])
        try desk.controller.openFile(atRelativePath: "b.md")
        XCTAssertEqual(desk.quit(), .terminateCancel)
        XCTAssertEqual(desk.ignoredCommands, 6, "none of them does nothing without a sign")
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(desk.questions.count, 1)
        XCTAssertTrue(desk.suggestions.isEmpty)
        XCTAssertEqual(desk.openFiles, ["a.md"])
        XCTAssertEqual(try desk.contents("notes/a.md"), "# A\n")
        answer?(.discard)
        XCTAssertTrue(desk.controller.workspaces.isEmpty)
    }

    func testNothingClosesWhileAQuestionIsOpen() throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("edit ")
        var answer: ((UnsavedChangesChoice) -> Void)?
        desk.controller.askAboutUnsavedChanges = { _, _, completion in answer = completion }
        desk.press("w")
        desk.press("1")
        desk.press("w")
        XCTAssertEqual(desk.openFiles, ["b.md", "a.md"], "not even a document without unsaved edits")
        answer?(.cancel)
        desk.press("w")
        XCTAssertEqual(desk.openFiles, ["a.md"])
    }

    func testAnEditorThatLoadsOtherTextDuringASaveDoesNotTakeOverTheFile() async throws {
        let desk = try makeDesk()
        let file = desk.url("new.md")
        let disk = makeSlow(file)
        let editor = GalleyEditorController(autoWatchOpenedFiles: false)
        editor.loadDocument(text: "first")
        let save = Task { try await editor.saveDocument(as: file) }
        try await waitUntil { disk.isHoldingASave }
        editor.loadDocument(text: "second")
        disk.letGo()
        _ = try await save.value
        XCTAssertEqual(try desk.contents("new.md"), "first")
        XCTAssertNil(editor.currentFileURL)
    }

    func testWorkOnOneFileRunsInOrder() async throws {
        let desk = try makeDesk(notes)
        let file = desk.url("notes/a.md")
        let disk = makeSlow(file)
        let io = CoordinatedDocumentIO()
        let first = Task { try await io.save(text: "one", metadata: DocumentMetadata(), to: file) }
        try await waitUntil { disk.isHoldingASave }

        var hasSecondEnded = false
        let second = Task {
            defer { hasSecondEnded = true }
            // Fails before it needs the disk, so only the order can hold it back.
            return try await io.save(text: "→", metadata: DocumentMetadata(encoding: .windows1252), to: file)
        }
        try await giveWrongFollowUpsTime()
        XCTAssertFalse(hasSecondEnded)

        disk.letGo()
        _ = try await first.value
        let result = await second.result
        XCTAssertThrowsError(try result.get())
    }

    func testADocumentStaysWhileItsSavePanelIsOpen() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        var choose: ((URL?) -> Void)?
        desk.controller.askWhereToSave = { _, _, completion in choose = completion }
        desk.press("S", [.command, .shift])
        desk.press("w")
        try desk.controller.openFile(atRelativePath: "b.md")
        XCTAssertEqual(desk.openFiles, ["a.md"])
        choose?(desk.url("notes/c.md"))
        try await waitUntil { desk.openFiles == ["c.md"] }
        XCTAssertEqual(try desk.contents("notes/c.md"), "# A\n")
    }

    func testTheCloseButtonQuits() throws {
        let desk = try makeDesk()
        let window = desk.controller.window!
        XCTAssertTrue(desk.coordinator.windowShouldClose(window))
        var quits = 0
        desk.coordinator.onCloseWindow = { quits += 1 }
        XCTAssertFalse(desk.coordinator.windowShouldClose(window))
        XCTAssertEqual(quits, 1)
    }

    func testUnattendedRunsNeverAsk() throws {
        let unattended = [
            ["--smoke-exit"], ["--live-probe"], ["--chrome-live-probe"], ["--workspace-live-probe"],
            ["--input-live-probe"], ["--appearance-live-probe"], ["--workspace-relaunch-probe", "x.json"],
            ["--hold-seconds", "0"]
        ]
        for arguments in unattended {
            XCTAssertTrue(LaunchConfiguration.parse(arguments: arguments).isUnattended, "\(arguments)")
        }
        XCTAssertFalse(LaunchConfiguration.parse(arguments: ["--open", "x", "--restore-session"]).isUnattended)

        let desk = try makeDesk(notes)
        desk.controller.answerPromptsWithoutAsking()
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.type("edit ")
        XCTAssertEqual(desk.quit(), .terminateNow)
        try desk.controller.openFile(atRelativePath: "b.md")
        XCTAssertEqual(desk.openFiles, ["b.md"])
        desk.type("edit ")
        desk.press("w")
        XCTAssertTrue(desk.controller.workspaces.isEmpty)
        XCTAssertNil(desk.controller.window?.attachedSheet)
    }

    func testSaveNeverOverwritesAVersionTheUserHasNotSeen() async throws {
        let saves: [(String, (Desk) -> Void)] = [
            ("Cmd+S", { $0.press("s") }),
            ("Save As onto itself", { $0.press("S", [.command, .shift]) }),
            ("Cmd+W", { $0.press("w") }),
            ("Cmd+Q", { XCTAssertEqual($0.quit(), .terminateLater) })
        ]
        for (name, save) in saves {
            let desk = try makeDesk(notes)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.type("mine ")
            desk.answers = [.save]
            desk.saveTo = desk.url("notes/a.md")
            desk.whileAsking = { try! Data("theirs\n".utf8).write(to: desk.url("notes/a.md")) }
            if name.hasPrefix("Cmd+S") || name.hasPrefix("Save As") {
                desk.whileAsking?()
            }
            save(desk)
            try await waitUntil(name) { !desk.errors.isEmpty }
            XCTAssertEqual(desk.errors as? [SaveFailure], [SaveFailure(fileName: "a.md", reason: .changedOnDisk)], name)
            XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n", name)
            XCTAssertEqual(desk.text, "mine # A\n", name)
            XCTAssertTrue(desk.editor.conflictBannerState.isVisible, name)
            XCTAssertEqual(desk.openFiles, ["a.md"], name)
            XCTAssertEqual(desk.replies, name == "Cmd+Q" ? [false] : [], name)

            desk.whileAsking = nil
            desk.press("w")
            try await waitUntil(name) { desk.errors.count == 2 }
            XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n", "\(name): the banner is still open")

            desk.editor.keepMyEdits()
            desk.press("w")
            try await waitUntil(name) { desk.controller.workspaces.isEmpty }
            XCTAssertEqual(try desk.contents("notes/a.md"), "mine # A\n", name)
        }
    }

    func testSavingAnUneditedFileTakesTheNewerVersion() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        try Data("theirs\n".utf8).write(to: desk.url("notes/a.md"))
        desk.press("s")
        try await waitUntil { desk.text == "theirs\n" }
        XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n")
        XCTAssertTrue(desk.errors.isEmpty)
    }

    func testAnotherFileOpenedDuringSaveAsStaysOpen() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.saveTo = desk.url("notes/c.md")
        desk.press("S", [.command, .shift])
        await letTheSaveStart()
        try desk.controller.openFile(atRelativePath: "b.md")
        try await waitUntil { FileManager.default.fileExists(atPath: desk.url("notes/c.md").path) }
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(try desk.contents("notes/c.md"), "# A\n")
        XCTAssertEqual(desk.openFiles, ["b.md"])
        XCTAssertEqual(desk.editor.currentFileURL, desk.url("notes/b.md"))
        XCTAssertEqual(desk.text, "# B\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    func testAVersionReloadedDuringASaveIsNotOverwritten() async throws {
        let desk = try makeDesk(notes)
        let file = desk.url("notes/a.md")
        _ = try desk.controller.openStandaloneFile(at: file)
        try Data("theirs\n".utf8).write(to: file)
        let io = desk.controller.workspaceCoordinator.documentIO
        let evaluated = try await io.evaluateExternalChange(at: file)
        let theirs = try XCTUnwrap(evaluated)
        desk.press("s")
        await letTheSaveStart()
        desk.editor.handleWatcherEvent(.documentReloaded(url: file, outcome: theirs.outcome, state: theirs.state))
        desk.type("late ")
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(desk.text, "late theirs\n")
        XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n")
        XCTAssertTrue(desk.controller.isDocumentDirty)
        XCTAssertFalse(desk.editor.conflictBannerState.isVisible)
        XCTAssertTrue(desk.errors.isEmpty)
    }

    func testSavingRecreatesADeletedFile() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("edit ")
        try FileManager.default.removeItem(at: desk.url("notes/a.md"))
        desk.press("s")
        try await waitUntil { !desk.controller.isDocumentDirty }
        XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
    }

    func testReopeningAFolderAtAnotherFileAsksFirst() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.type("edit ")
        let reopen = { try desk.controller.openStartupTarget(.workspace(directoryURL: desk.root, initialFileURL: desk.url("notes/b.md"))) }
        try reopen()
        XCTAssertEqual(desk.questions, [UnsavedChangesQuestion(fileName: "a.md")])
        XCTAssertEqual(desk.text, "edit # A\n")
        desk.answers = [.save]
        try reopen()
        try await waitUntil { desk.text == "# B\n" }
        XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
        XCTAssertEqual(desk.openFiles, ["b.md"])
        try desk.controller.openStartupTarget(.workspace(directoryURL: desk.root, initialFileURL: desk.url("notes/a.md")))
        XCTAssertEqual(desk.text, "edit # A\n")
        XCTAssertEqual(desk.questions.count, 2)
    }

    func testTextTypedInTheEmptyEditorIsADocument() async throws {
        let desk = try makeDesk(notes)
        desk.controller.window?.makeFirstResponder(desk.editor.textView)
        XCTAssertFalse(desk.coordinator.validateCommandViaResponderChain(.saveDocument))
        desk.type("[b](<\(desk.url("notes/b.md").path)>)")
        XCTAssertEqual(desk.openFiles, ["untitled"])
        XCTAssertTrue(desk.controller.isDocumentDirty)
        for command in [CommandId.saveDocument, .saveDocumentAs, .closeWorkspace] {
            XCTAssertTrue(desk.coordinator.validateCommandViaResponderChain(command), "\(command)")
        }
        desk.editor.setSelection(NSRange(location: 1, length: 0))
        desk.press("\r")
        XCTAssertEqual(desk.openFiles, ["untitled", "b.md"], "Cmd+Return follows the link")

        try desk.controller.selectWorkspace(atZeroBasedIndex: 0)
        XCTAssertEqual(desk.quit(), .terminateCancel)
        XCTAssertEqual(desk.questions, [UnsavedChangesQuestion(fileName: nil)])
    }

    func testTextDeletedAgainLeavesNothing() throws {
        let desk = try makeDesk(notes)
        desk.type("x")
        desk.editor.setSelection(NSRange(location: 0, length: 1))
        desk.editor.textView.deleteBackward(nil)
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertEqual(desk.controller.window?.isDocumentEdited, false)
        XCTAssertEqual(desk.quit(), .terminateNow)
        try desk.controller.openFile(at: desk.url("notes/a.md"))
        XCTAssertEqual(desk.openFiles, ["a.md"])
        XCTAssertTrue(desk.questions.isEmpty)
    }
}
