import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
final class SlowSaveTests: FileLifecycleTestCase {
    private var manyFiles: [String: String] {
        notes.merging(["w1.md": "1\n", "w2.md": "2\n", "w3.md": "3\n"]) { $1 }
    }

    private func openMany(_ desk: Desk) throws {
        for name in ["w1.md", "w2.md", "w3.md"] {
            _ = try desk.controller.openStandaloneFile(at: desk.url(name))
        }
    }

    /// Only the optimizer of a release build broke this, so these tests also run with
    /// `swift test -c release`, in `scripts/verify-oracles.sh`.
    func testKeysTypedDuringASaveStayUnsaved() async throws {
        for original in ["# A\n", "x", String(repeating: "A line of text.\n", count: 50_000)] {
            let desk = try makeDesk(["a.md": original])
            _ = try desk.controller.openStandaloneFile(at: desk.url("a.md"))
            desk.typeKeys("AA ")
            let disk = try await startSlowSave(desk, of: "a.md")
            desk.typeKeys("BB ")
            XCTAssertTrue(desk.text == "AA BB " + original)
            disk.letGo()
            try await waitForSaves(desk)
            XCTAssertTrue(try desk.contents("a.md") == "AA " + original)
            XCTAssertEqual(desk.controller.window?.title, "a.md — Edited")
            XCTAssertEqual(desk.quit(), .terminateCancel)
            XCTAssertEqual(desk.questions, [UnsavedChangesQuestion(fileName: "a.md")])

            desk.press("s")
            try await waitForSaves(desk)
            XCTAssertTrue(try desk.contents("a.md") == "AA BB " + original)
            XCTAssertEqual(desk.controller.window?.title, "a.md")
            XCTAssertEqual(desk.quit(), .terminateNow)
        }
    }

    func testASaveWritesTheTextItBeganWith() async throws {
        let original = String(repeating: "A line of text with an \u{E9}.\n", count: 50_000)
        for encoding in [String.Encoding.utf8, .utf16] {
            let desk = try makeDesk(["a.md": ""])
            let file = desk.url("a.md")
            try XCTUnwrap(original.data(using: encoding)).write(to: file)
            _ = try desk.controller.openStandaloneFile(at: file)
            let editor = desk.editor
            desk.typeKeys("AA ")

            // Behind this read the save waits with its text, and turns it into bytes only after it.
            let disk = makeSlow(file)
            let documentIO = desk.controller.workspaceCoordinator.documentIO
            let read = Task { try await documentIO.load(url: file, track: false) }
            try await waitUntil { disk.isHoldingASave }
            let expected = try FileCodec.encode(desk.text, metadata: editor.documentState.metadata)
            let save = Task { try await editor.saveDocument() }
            await letTheSaveStart()
            desk.typeKeys("later ")
            disk.letGo()
            desk.typeKeys("and more ")
            _ = try await read.value
            _ = try await save.value

            XCTAssertTrue(try Data(contentsOf: file) == expected, "\(encoding)")
            XCTAssertTrue(desk.text == "AA later and more " + original, "\(encoding)")
            XCTAssertTrue(desk.controller.isDocumentDirty, "\(encoding)")
        }
    }

    func testKeysTypedBetweenSavesAreSavedOrUnsaved() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        var roundsWithUnsavedKeys = 0
        for round in 1...20 {
            desk.typeKeys("a")
            desk.press("s")
            await letTheSaveStart()
            desk.typeKeys("b")
            if round.isMultiple(of: 2) {
                desk.press("s")
                desk.typeKeys("c")
            }
            try await waitForSaves(desk)
            let isSaved = try desk.contents("notes/a.md") == desk.text
            XCTAssertEqual(desk.controller.isDocumentDirty, !isSaved, "round \(round)")
            roundsWithUnsavedKeys += isSaved ? 0 : 1
        }
        XCTAssertGreaterThan(roundsWithUnsavedKeys, 0, "no key was typed during a save")
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), String(repeating: "ababc", count: 10) + "# A\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    func testKeysTypedAndTakenBackDuringASaveAreSaved() async throws {
        for usesUndo in [false, true] {
            let desk = try makeDesk(notes)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.typeKeys("AA ")
            let disk = try await startSlowSave(desk, of: "notes/a.md")
            desk.typeKeys("B")
            XCTAssertEqual(desk.text, "AA B# A\n")
            if usesUndo {
                desk.editor.textView.undoManager?.undo()
            } else {
                desk.typeKeys("\u{7F}")
            }
            XCTAssertEqual(desk.text, "AA # A\n")
            disk.letGo()
            try await waitForSaves(desk)
            XCTAssertFalse(desk.controller.isDocumentDirty, "undo: \(usesUndo)")
            XCTAssertEqual(desk.quit(), .terminateNow)
        }
    }

    /// Cmd+S on a slow disk, then a saved word is converted again and kept as it was.
    func testKeysTypedAfterACompositionAcrossASaveAreUnsaved() async throws {
        let nowhere = NSRange(location: NSNotFound, length: 0)
        let desk = try makeDesk(["a.md": "公園 end\n"])
        _ = try desk.controller.openStandaloneFile(at: desk.url("a.md"))
        let textView = desk.editor.textView
        desk.editor.setSelection(NSRange(location: 6, length: 0))
        desk.typeKeys("x")
        desk.editor.setSelection(NSRange(location: 2, length: 0))
        let disk = try await startSlowSave(desk, of: "a.md")
        textView.setMarkedText("公園", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 2))
        desk.finishEvent()
        disk.letGo()
        try await waitForSaves(desk)
        textView.insertText("公園", replacementRange: nowhere)
        desk.finishEvent()

        desk.typeKeys("abc")
        XCTAssertTrue(desk.controller.isDocumentDirty)
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("a.md"), "公園abc endx\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        desk.typeKeys("LOST")
        XCTAssertEqual(desk.text, "公園abcLOST endx\n")
        XCTAssertTrue(desk.controller.isDocumentDirty)
        XCTAssertEqual(desk.quit(), .terminateCancel)
        XCTAssertEqual(desk.questions, [UnsavedChangesQuestion(fileName: "a.md")])
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("a.md"), "公園abcLOST endx\n")
    }

    func testASuggestionThatShowsDuringASaveIsNoText() async throws {
        let desk = try makeDesk(["a.md": "\n"])
        _ = try desk.controller.openStandaloneFile(at: desk.url("a.md"))
        desk.typeKeys("The we")
        let disk = try await startSlowSave(desk, of: "a.md")
        desk.editor.textView.predict("ather")
        disk.letGo()
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("a.md"), "The we\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        // A key of the test would take the suggestion, because AppKit doesn't know it for one of its own.
        desk.editor.textView.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
        desk.finishEvent()
        XCTAssertTrue(desk.controller.isDocumentDirty)
        desk.editor.textView.predict("ther")
        _ = try await desk.editor.saveDocument()
        XCTAssertEqual(try desk.contents("a.md"), "The wea\n")
        XCTAssertEqual(desk.text, "The wea\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    func testKeysTypedDuringSaveAsStayUnsaved() async throws {
        for isNote in [true, false] {
            let desk = try makeDesk(notes)
            if isNote {
                desk.press("n")
            } else {
                _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            }
            desk.typeKeys("AA ")
            let disk = makeSlow(desk.url("new.md"))
            saveCopy(desk, to: "new.md")
            try await waitUntil { disk.isHoldingASave }
            desk.typeKeys("BB ")
            disk.letGo()
            try await waitForSaves(desk)
            let original = isNote ? "" : "# A\n"
            XCTAssertEqual(try desk.contents("new.md"), "AA " + original)
            XCTAssertEqual(desk.text, "AA BB " + original)
            XCTAssertEqual(desk.controller.window?.title, "new.md — Edited")
        }
    }

    func testKeysTypedWhileClosingOrQuittingSavesAreAskedAbout() async throws {
        for isQuitting in [false, true] {
            let desk = try makeDesk(notes)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.typeKeys("AA ")
            let disk = makeSlow(desk.url("notes/a.md"))
            desk.answers = [.save, .cancel]
            if isQuitting {
                XCTAssertEqual(desk.quit(), .terminateLater)
            } else {
                desk.press("w")
            }
            try await waitUntil { disk.isHoldingASave }
            desk.typeKeys("BB ")
            disk.letGo()
            try await waitUntil { !desk.controller.fileLifecycle.isAsking }
            XCTAssertEqual(desk.questions.count, 2, "quitting: \(isQuitting)")
            XCTAssertEqual(desk.replies, isQuitting ? [false] : [])
            XCTAssertEqual(try desk.contents("notes/a.md"), "AA # A\n")
            XCTAssertEqual(desk.openFiles, ["a.md"])
            XCTAssertEqual(desk.controller.workspaces.map(\.text), ["AA BB # A\n"])
            XCTAssertEqual(desk.controller.workspaces.map(\.isDirty), [true])
        }
    }

    func testKeysTypedBeforeSwitchingAwayFromASaveStayUnsaved() async throws {
        for warmCapacity in [6, 1] {
            let desk = try makeDesk(manyFiles, warmCapacity: warmCapacity)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.typeKeys("AA ")
            let disk = try await startSlowSave(desk, of: "notes/a.md")
            desk.typeKeys("BB ")
            _ = try desk.controller.openStandaloneFile(at: desk.url("w1.md"))
            disk.letGo()
            try await waitForSaves(desk)
            _ = try desk.controller.openStandaloneFile(at: desk.url("w2.md"))
            XCTAssertEqual(desk.controller.workspaces.map(\.isDirty), [true, false, false])
            XCTAssertEqual(desk.quit(), .terminateCancel)
            XCTAssertEqual(desk.questions, [UnsavedChangesQuestion(fileName: "a.md")])
            XCTAssertEqual(desk.text, "AA BB # A\n")
            XCTAssertEqual(try desk.contents("notes/a.md"), "AA # A\n")
        }
    }

    func testClosingWaitsForTheSaveOfTheFormerFile() async throws {
        let desk = try makeDesk(notes.merging(["target.md": "old target\n"]) { $1 })
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("edit ")
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        saveCopy(desk, to: "target.md")
        desk.press("w")
        try await waitUntil { desk.openFiles == ["target.md"] }
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(desk.openFiles, ["target.md"])
        XCTAssertEqual(try desk.contents("target.md"), "edit # A\n", "a stuck save holds up no other file")
        XCTAssertEqual(try desk.contents("notes/a.md"), "# A\n")

        disk.letGo()
        try await waitUntil { desk.controller.workspaces.isEmpty }
        XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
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

    func testTypingAndUndoingDuringASaveLeavesNothingToAskAbout() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        try desk.controller.openFile(atRelativePath: "b.md")
        desk.type("TEMP ")
        desk.editor.textView.undoManager?.undo()
        XCTAssertEqual(desk.text, "# A\n")
        disk.letGo()
        try await waitUntil { !desk.controller.fileLifecycle.isAsking }
        XCTAssertTrue(desk.questions.isEmpty)
        XCTAssertEqual(desk.openFiles, ["b.md"])
    }

    func testOnlyTheSameCharactersCountAsSaved() async throws {
        for (typed, isUnsaved) in [("\u{E9}", false), ("e\u{301}", true)] {
            for isWritten in [false, true] {
                let desk = try makeDesk(["a.md": "\u{E9}"])
                _ = try desk.controller.openStandaloneFile(at: desk.url("a.md"))
                let oldFile = try fileNumber(desk.url("a.md"))
                let disk = try await startSlowSave(desk, of: "a.md")
                if isWritten {
                    disk.letGo()
                    try blockTheMainThread { try self.fileNumber(desk.url("a.md")) != oldFile }
                }
                desk.editor.textView.insertText(typed, replacementRange: NSRange(location: 0, length: 1))
                XCTAssertTrue(desk.controller.isDocumentDirty)
                disk.letGo()
                try await waitUntil { !desk.controller.activeWorkspace!.isBeingSaved }
                XCTAssertEqual(desk.controller.isDocumentDirty, isUnsaved)
                let state = desk.controller.workspaceCoordinator.documentIO.syncState(for: desk.url("a.md"))
                XCTAssertEqual(state, desk.editor.bufferSyncState)
            }
        }
    }

    func testUndoAfterSuchASaveKnowsWhatIsSaved() async throws {
        let desk = try makeDesk(["a.md": "saved text"])
        _ = try desk.controller.openStandaloneFile(at: desk.url("a.md"))
        let textView = desk.editor.textView
        let disk = try await startSlowSave(desk, of: "a.md")
        desk.editor.setSelection(NSRange(location: 10, length: 0))
        textView.insertText("s", replacementRange: NSRange(location: NSNotFound, length: 0))
        textView.deleteBackward(nil)
        disk.letGo()
        try await waitUntil { !desk.controller.activeWorkspace!.isBeingSaved }
        XCTAssertFalse(desk.controller.isDocumentDirty)
        textView.deleteBackward(nil)
        XCTAssertEqual(desk.text, "saved tex")

        let undoManager = try XCTUnwrap(textView.undoManager)
        while undoManager.canUndo {
            undoManager.undo()
            XCTAssertTrue(desk.controller.isDocumentDirty || desk.text == "saved text", desk.text)
        }
        while undoManager.canRedo {
            undoManager.redo()
            XCTAssertTrue(desk.controller.isDocumentDirty || desk.text == "saved text", desk.text)
        }
        XCTAssertEqual(desk.text, "saved tex")
    }

    func testSavingWhileAnotherFileWaitsToOpenSavesTheText() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        try desk.controller.openFile(atRelativePath: "b.md")
        desk.type("late ")
        desk.press("s")
        disk.letGo()
        try await waitUntil { !desk.controller.fileLifecycle.isAsking }
        XCTAssertTrue(desk.questions.isEmpty)
        XCTAssertEqual(desk.ignoredCommands, 0)
        XCTAssertEqual(desk.openFiles, ["b.md"])
        XCTAssertEqual(try desk.contents("notes/a.md"), "late # A\n")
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
        try await waitForSaves(desk)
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

    func testACancelledCloseDoesNotKeepANoteFromJoiningItsFolder() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.press("n")
        desk.type("note")
        desk.press("w")
        XCTAssertEqual(desk.questions.count, 1)
        desk.saveTo = desk.url("notes/new.md")
        desk.press("s")
        try await waitUntil { !desk.controller.isDocumentDirty }
        XCTAssertEqual(desk.openFiles, ["new.md"])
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

    func testASaveThatNeverEndsHoldsUpNoOtherDocument() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("edit ")
        _ = try await startSlowSave(desk, of: "notes/a.md")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        desk.type("edit ")
        desk.press("s")
        try await waitUntil { !desk.controller.isDocumentDirty }
        XCTAssertEqual(try desk.contents("notes/b.md"), "edit # B\n")
        saveCopy(desk, to: "copy.md")
        try await waitUntil { desk.openFiles == ["a.md", "copy.md"] }
        desk.press("w")
        XCTAssertEqual(desk.openFiles, ["a.md"])
        XCTAssertEqual(try desk.contents("notes/a.md"), "# A\n")
    }

    private func makeRealSheets(_ desk: Desk) -> NSWindow {
        let window = desk.controller.window!
        window.orderBack(nil)
        desk.controller.askAboutUnsavedChanges = SavePrompts.showUnsavedChangesSheet
        return window
    }

    private func isShowingSlowSave(_ window: NSWindow, of name: String) -> Bool {
        texts(in: window.attachedSheet).contains("“\(name)” is still being saved.")
    }

    func testStoppingTheWaitKeepsEverything() async throws {
        for isQuitting in [false, true] {
            let desk = try makeDesk(notes)
            let window = makeRealSheets(desk)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.type("edit ")
            let disk = try await startSlowSave(desk, of: "notes/a.md")
            if isQuitting {
                XCTAssertEqual(desk.quit(), .terminateLater)
            } else {
                desk.press("w")
            }
            XCTAssertNil(window.attachedSheet, "a short wait shows nothing")
            try await waitUntil { self.isShowingSlowSave(window, of: "a.md") }
            try click("Stop Waiting", in: window.attachedSheet)
            XCTAssertNil(window.attachedSheet)
            XCTAssertEqual(desk.replies, isQuitting ? [false] : [])
            XCTAssertEqual(desk.openFiles, ["b.md", "a.md"])
            XCTAssertEqual(desk.text, "edit # A\n")

            desk.press("1")
            desk.type("edit ")
            desk.press("s")
            try await waitUntil { !desk.controller.isDocumentDirty }
            XCTAssertEqual(try desk.contents("notes/b.md"), "edit # B\n")

            disk.letGo()
            try await waitUntil { !desk.controller.workspaces.contains(where: \.hasUnfinishedWork) }
            try await giveWrongFollowUpsTime()
            XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
            XCTAssertEqual(desk.openFiles, ["b.md", "a.md"], "the close that was stopped doesn't come back")
            XCTAssertEqual(desk.replies, isQuitting ? [false] : [])
            XCTAssertEqual(desk.quit(), .terminateNow)
        }
    }

    func testTheWaitEndsByItselfWhenTheSaveDoes() async throws {
        for isQuitting in [false, true] {
            let desk = try makeDesk(notes)
            let window = makeRealSheets(desk)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.type("edit ")
            let disk = try await startSlowSave(desk, of: "notes/a.md")
            if isQuitting {
                XCTAssertEqual(desk.quit(), .terminateLater)
            } else {
                desk.press("w")
            }
            try await waitUntil { self.isShowingSlowSave(window, of: "a.md") }
            disk.letGo()
            try await waitUntil { isQuitting ? desk.replies == [true] : desk.controller.workspaces.isEmpty }
            XCTAssertNil(window.attachedSheet)
            XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
        }
    }

    private func fileNumber(_ fileURL: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: fileURL.path)[.systemFileNumber] as? Int
    }

    func testStopAndTheEndOfTheSaveAtOnceGiveOneAnswer() async throws {
        for isStopFirst in [false, true] {
            let desk = try makeDesk(notes)
            let window = makeRealSheets(desk)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            let disk = makeSlow(desk.url("copy.md"))
            saveCopy(desk, to: "copy.md")
            XCTAssertEqual(desk.quit(), .terminateLater)
            try await waitUntil { self.isShowingSlowSave(window, of: "copy.md") }
            let stop = try XCTUnwrap(views(NSButton.self, in: window.attachedSheet).first { $0.title == "Stop Waiting" })
            disk.letGo()
            if isStopFirst {
                blockTheMainThread { FileManager.default.fileExists(atPath: desk.url("copy.md").path) }
                XCTAssertTrue(desk.replies.isEmpty)
            } else {
                try await waitUntil { !desk.replies.isEmpty }
            }
            stop.performClick(nil)
            try await waitUntil { !desk.controller.workspaces.contains(where: \.hasUnfinishedWork) }
            try await giveWrongFollowUpsTime()
            XCTAssertEqual(desk.replies, [!isStopFirst])
            XCTAssertEqual(try desk.contents("copy.md"), "# A\n")
            XCTAssertFalse(desk.controller.fileLifecycle.isAsking)
        }
    }

    func testTheWaitShowsUpOnceAnotherSheetIsGone() async throws {
        let desk = try makeDesk(notes)
        let window = makeRealSheets(desk)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        _ = try await startSlowSave(desk, of: "notes/a.md")
        let otherSheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        otherSheet.isReleasedWhenClosed = false
        window.beginSheet(otherSheet) { _ in }
        XCTAssertEqual(desk.quit(), .terminateLater)
        try await Task.sleep(for: .milliseconds(1_300))
        XCTAssertTrue(window.attachedSheet === otherSheet)
        XCTAssertTrue(desk.replies.isEmpty)
        window.endSheet(otherSheet)
        otherSheet.close()
        try await waitUntil { self.isShowingSlowSave(window, of: "a.md") }
        try click("Stop Waiting", in: window.attachedSheet)
        XCTAssertEqual(desk.replies, [false])
    }

    func testQuittingAsksAboutTheOthersBeforeItWaits() async throws {
        let desk = try makeDesk(notes)
        let window = makeRealSheets(desk)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        desk.type("edit ")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("edit ")
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        desk.type("late ")
        XCTAssertEqual(desk.quit(), .terminateLater)
        XCTAssertTrue(texts(in: window.attachedSheet).contains { $0.contains("“b.md”") })
        try click("Save", in: window.attachedSheet)
        try await waitUntil { self.isShowingSlowSave(window, of: "a.md") }
        XCTAssertEqual(try desk.contents("notes/b.md"), "edit # B\n")
        disk.letGo()
        try await waitUntil { self.texts(in: window.attachedSheet).contains { $0.contains("changes you made to “a.md”") } }
        try click("Don’t Save", in: window.attachedSheet)
        XCTAssertEqual(desk.replies, [true])
        XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
    }

    func testASaveThatFailsBehindAQuestionStopsThatQuitOnly() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        saveCopy(desk, to: "missing/copy.md")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        desk.type("edit ")
        var answer: ((UnsavedChangesChoice) -> Void)?
        desk.controller.askAboutUnsavedChanges = { _, _, completion in answer = completion }
        XCTAssertEqual(desk.quit(), .terminateLater)
        try await waitUntil { !desk.errors.isEmpty }
        answer?(.discard)
        XCTAssertEqual(desk.replies, [false], "the copy the user asked for doesn't exist")

        XCTAssertEqual(desk.quit(), .terminateLater)
        answer?(.discard)
        XCTAssertEqual(desk.replies, [false, true], "the user knows by now, so the next quit goes ahead")
    }

    func testTwoDocumentsHeadingForOneFileKeepBothTexts() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        let disk = makeSlow(desk.url("new.md"))
        saveCopy(desk, to: "new.md")
        try await waitUntil { disk.isHoldingASave }
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        saveCopy(desk, to: "new.md")
        try await waitUntil("it waits for the other document") { !desk.errors.isEmpty }
        disk.letGo()
        try await waitUntil { !desk.controller.workspaces.contains(where: \.isBeingSaved) }
        XCTAssertEqual(desk.errors as? [SaveFailure], [SaveFailure(fileName: "new.md", reason: .openInAnotherWorkspace)])
        XCTAssertEqual(desk.openFiles, ["new.md", "b.md"])
        XCTAssertEqual(try desk.contents("new.md"), "# A\n")
    }

    func testAFileThatIsOpenElsewhereIsRefusedWithoutWaiting() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("edit ")
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        saveCopy(desk, to: "notes/a.md")
        try await waitUntil { !desk.errors.isEmpty }
        disk.letGo()
        try await waitUntil { !desk.controller.workspaces.contains(where: \.hasUnfinishedWork) }
        XCTAssertEqual(desk.errors as? [SaveFailure], [SaveFailure(fileName: "a.md", reason: .openInAnotherWorkspace)])
        XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
    }

    func testOneFileEditedInTwoWorkspacesIsNotOverwritten() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.type("first ")
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("second ")
        desk.press("1")
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        desk.press("2")
        desk.press("s")
        disk.letGo()
        try await waitUntil { !desk.errors.isEmpty }
        XCTAssertEqual(desk.errors as? [SaveFailure], [SaveFailure(fileName: "a.md", reason: .changedOnDisk)])
        XCTAssertEqual(try desk.contents("notes/a.md"), "first # A\n")
        XCTAssertEqual(desk.text, "second # A\n")
    }
}
