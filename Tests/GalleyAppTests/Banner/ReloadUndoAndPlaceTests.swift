import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

private extension Reader {
    /// The first line that starts on the page.
    var topLine: Line? {
        lines.first { $0.top >= -0.5 }
    }

    func scroll(to share: CGFloat) {
        let page = editor.scrollView.contentView
        for _ in 0..<4 {
            page.scroll(to: NSPoint(x: 0, y: ((textView.frame.height - page.bounds.height) * share).rounded()))
            editor.scrollView.reflectScrolledClipView(page)
            finishEvent()
        }
        turnWheel(by: 7)
        turnWheel(by: 0)
    }

    /// What the watcher reports when another app has saved the file.
    func showOnDisk(_ text: String) {
        let file = editor.currentFileURL!
        let identity = FileIdentity(inode: 9, sha256: FileIdentity.sha256(of: Data(text.utf8)))
        editor.handleWatcherEvent(.documentReloaded(
            url: file,
            outcome: .autoReloaded(DocumentSnapshot(
                url: file,
                canonicalPath: CanonicalFilePath(url: file),
                text: text,
                metadata: editor.documentState.metadata,
                identity: identity
            )),
            state: .clean(inode: identity.inode, sha256: identity.sha256)
        ))
        finishEvent()
    }

    func redo() {
        textView.undoManager!.redo()
        finishEvent()
    }

    var text: String { textView.galleyTextStorage.string }
}

@MainActor
final class ReloadUndoAndPlaceTests: FileLifecycleTestCase {
    private static let spec = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/v1.1_SPEC.md")
    private static let twentyLines = "# Added by another app\n" + (1...19).map { "- [ ] New task \($0), long enough to be a real line.\n" }.joined()

    private func assertStays(
        _ before: Reader.Line?, movedDownBy added: Int = 0, in reader: Reader, _ what: String, line: UInt = #line
    ) throws {
        let before = try XCTUnwrap(before, what, line: line)
        let after = reader.lines.first { $0.number == before.number + added }
        XCTAssertEqual(try XCTUnwrap(after, "\(what): line \(before.number) left the page", line: line).top, before.top, accuracy: 1, what, line: line)
    }

    private func open(_ share: CGFloat, mode: EditorChromeMode = .technicalIDE) throws -> (Reader, String) {
        let reader = try Reader(Self.spec, mode: mode)
        addTeardownBlock { @MainActor in reader.close() }
        reader.scroll(to: share)
        return (reader, reader.text)
    }

    // MARK: - A suggestion on the page

    /// A suggestion is no unsaved text, so another version of the file comes on the page without a question.
    func testAReloadUnderASuggestionKeepsItOutOfTheText() throws {
        for newVersion in ["The we\n\nappended by a tool\n", "x\n", "# New title\n\nThe weather is fine today\n"] {
            let (reader, _) = try open(0)
            let old = reader.text
            reader.editor.setSelection(NSRange(location: 0, length: 0))
            reader.textView.predict("ather")
            reader.finishEvent()
            XCTAssertNotEqual(reader.text, old)
            reader.showOnDisk(newVersion)
            XCTAssertEqual(reader.text, newVersion)
            XCTAssertFalse(reader.textView.hasMarkedText())
            let caret = reader.textView.selectedRange().location
            reader.textView.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
            reader.finishEvent()
            let typed = (newVersion as NSString).replacingCharacters(in: NSRange(location: caret, length: 0), with: "a")
            XCTAssertEqual(reader.text, typed)
            var steps: [String] = []
            while reader.textView.undoManager!.canUndo {
                reader.undo()
                steps.append(reader.text)
            }
            XCTAssertEqual(steps, [newVersion, old])
            while reader.textView.undoManager!.canRedo {
                reader.redo()
            }
            XCTAssertEqual(reader.text, typed)
        }
    }

    // MARK: - The reader's place

    func testLinesAddedAboveLeaveTheTextAlone() throws {
        for spot in 0..<12 {
            let mode: EditorChromeMode = spot % 2 == 0 ? .technicalIDE : .monospaceWriter
            let (reader, text) = try open(0.04 + CGFloat(spot) * 0.08, mode: mode)
            let before = reader.topLine
            reader.showOnDisk(Self.twentyLines + text)
            try assertStays(before, movedDownBy: 20, in: reader, "spot \(spot)")
            reader.undo()
            XCTAssertEqual(reader.text, text)
            try assertStays(before, in: reader, "spot \(spot), undone")
            reader.redo()
            try assertStays(before, movedDownBy: 20, in: reader, "spot \(spot), redone")
            reader.close()
        }
    }

    func testAChangedOrDeletedTopLineLeavesTheRestOfThePageAlone() throws {
        for spot in 1...6 {
            for replacement in [nil, "Something else entirely stands here now."] {
                let (reader, text) = try open(CGFloat(spot) * 0.13)
                let place = try XCTUnwrap(reader.editor.readingPosition).character
                let top = (text as NSString).substring(to: place).components(separatedBy: "\n").count
                let next = reader.lines.first { $0.number > top }
                var lines = text.components(separatedBy: "\n")
                lines.replaceSubrange((top - 1)...(top - 1), with: replacement.map { [$0] } ?? [])
                reader.showOnDisk(lines.joined(separator: "\n"))
                try assertStays(next, movedDownBy: replacement == nil ? -1 : 0, in: reader, "spot \(spot)")
                reader.close()
            }
        }
    }

    /// The gap can be longer than Galley waits for the rest of a file.
    func testThePlaceComesBackWithTheTextAfterAnEmptyOrCutOffFile() throws {
        for kept in [CGFloat(0), 0.1, 0.4] {
            let (reader, text) = try open(0.6)
            let caret = (text as NSString).length * 6 / 10
            reader.editor.setSelection(NSRange(location: caret, length: 5))
            reader.finishEvent()
            let before = reader.topLine
            reader.showOnDisk(String(text.prefix(Int(CGFloat(text.count) * kept))))
            reader.showOnDisk(Self.twentyLines + text)
            try assertStays(before, movedDownBy: 20, in: reader, "\(kept) was left")
            XCTAssertEqual(reader.textView.selectedRange(), NSRange(location: caret + Self.twentyLines.utf16.count, length: 5))
            reader.undo()
            XCTAssertEqual(reader.text, text, "one step for both")
            try assertStays(before, in: reader, "undone")
            XCTAssertEqual(reader.textView.selectedRange(), NSRange(location: caret, length: 5))
            XCTAssertFalse(reader.textView.undoManager!.canUndo)
            reader.close()
        }
    }

    func testUndoKeepsTheLineTheReaderScrolledTo() throws {
        let (reader, text) = try open(0.3)
        reader.showOnDisk(Self.twentyLines + text)
        reader.scroll(to: 0.7)
        let before = reader.topLine
        reader.undo()
        try assertStays(before, movedDownBy: -20, in: reader, "undone")
        reader.redo()
        try assertStays(before, in: reader, "redone")
    }

    func testTheLastHeadingStaysAtTheTop() throws {
        let (reader, text) = try open(0.5)
        let heading = try XCTUnwrap(reader.controller.symbols.last)
        reader.editor.reducesMotion = { true }
        reader.editor.jump(to: heading.utf16Range.nsRange, placing: .top)
        reader.finishEvent()
        let before = reader.topLine
        reader.showOnDisk("One\n\n" + text)
        try assertStays(before, movedDownBy: 2, in: reader, "two lines above")
    }

    func testCaretAndSelectionStayOnTheirText() throws {
        let text = try String(contentsOf: Self.spec, encoding: .utf8)
        let word = (text as NSString).range(of: "checklist", options: [], range: NSRange(location: 6_000, length: text.utf16.count - 6_000))
        let ranges = word.location == NSNotFound ? NSRange(location: 6_000, length: 9) : word
        for selection in [ranges, NSRange(location: ranges.location, length: 0), NSRange(location: text.utf16.count, length: 0)] {
            let reader = try Reader(Self.spec, mode: .technicalIDE)
            defer { reader.close() }
            reader.editor.setSelection(selection)
            reader.showOnDisk(Self.twentyLines + text)
            XCTAssertEqual(reader.textView.selectedRange().location, selection.location + Self.twentyLines.utf16.count)
            XCTAssertEqual(reader.textView.selectedRange().length, selection.length)
            reader.undo()
            XCTAssertEqual(reader.textView.selectedRange(), selection)
        }
    }

    func testTheLineOfTheCaretKeepsShowingItsMarks() throws {
        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
            let (reader, text) = try open(0.55, mode: mode)
            let name = (text as NSString).range(of: "New File` (")
            func x(movedBy added: Int = 0) -> CGFloat {
                let range = NSRange(location: name.location + added, length: name.length)
                return reader.editor.selectionFrames(for: range).first?.minX ?? 0
            }
            let withoutMarks = x()
            reader.editor.setSelection(NSRange(location: name.location - 3, length: 0))
            reader.finishEvent()
            let withMarks = x()
            XCTAssertGreaterThan(withMarks, withoutMarks + 5)
            reader.showOnDisk(Self.twentyLines + text)
            XCTAssertEqual(x(movedBy: Self.twentyLines.utf16.count), withMarks, accuracy: 0.5, "\(mode)")
            reader.undo()
            XCTAssertEqual(x(), withMarks, accuracy: 0.5, "\(mode), undone")
            reader.close()
        }
    }

    // MARK: - Undo

    /// A desk with `notes/a.md` open, watched, and with the unsaved word "mine" in front.
    private func deskWithBanner(_ theirs: String = "theirs\n") async throws -> Desk {
        let desk = try makeDesk(notes, watches: true)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        desk.editor.setSelection(NSRange(location: 0, length: 0))
        desk.typeKeys("mine ")
        try Data(theirs.utf8).write(to: desk.url("notes/a.md"))
        try await waitUntil("no banner") { desk.editor.conflictBannerState.isVisible }
        return desk
    }

    private func undoManager(_ desk: Desk) -> UndoManager { desk.editor.textView.undoManager! }

    func testUndoBringsBackTheEditsThatAReloadDropped() async throws {
        let desk = try await deskWithBanner()
        desk.editor.conflictBannerView.reloadButton.performClick(nil)
        try await waitUntil { desk.text == "theirs\n" }
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertEqual(undoManager(desk).undoMenuItemTitle, "Undo Reload from Disk")

        undoManager(desk).undo()
        XCTAssertEqual(desk.text, "mine # A\n")
        XCTAssertTrue(desk.controller.isDocumentDirty)
        XCTAssertFalse(desk.editor.conflictBannerState.isVisible)
        undoManager(desk).redo()
        XCTAssertEqual(desk.text, "theirs\n")
        XCTAssertFalse(desk.controller.isDocumentDirty)
        undoManager(desk).undo()

        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "mine # A\n", "saved without a question")
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        XCTAssertFalse(desk.controller.isDocumentDirty)

        undoManager(desk).redo()
        XCTAssertEqual(desk.text, "theirs\n")
        XCTAssertTrue(desk.controller.isDocumentDirty, "the disk holds the other version now")
        undoManager(desk).undo()
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    func testUndoGoesPastAReloadIntoOlderEdits() async throws {
        let desk = try await deskWithBanner()
        undoManager(desk).undo()
        undoManager(desk).redo()
        desk.editor.conflictBannerView.reloadButton.performClick(nil)
        try await waitUntil { desk.text == "theirs\n" }
        desk.editor.setSelection(NSRange(location: 0, length: 0))
        desk.typeKeys("not ")
        XCTAssertEqual(desk.text, "not theirs\n")
        let texts = ["# A\n", "mine # A\n", "theirs\n", "not theirs\n"]
        for text in texts.dropLast().reversed() {
            undoManager(desk).undo()
            XCTAssertEqual(desk.text, text)
        }
        XCTAssertFalse(undoManager(desk).canUndo)
        for text in texts.dropFirst() {
            undoManager(desk).redo()
            XCTAssertEqual(desk.text, text)
        }
        XCTAssertFalse(undoManager(desk).canRedo)
        XCTAssertEqual(desk.editor.documentState.engine.buffer.fullString(), desk.text)
    }

    func testASaveAfterUndoAsksWhenTheDiskChangedAgain() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("mine ")
        try Data("theirs\n".utf8).write(to: desk.url("notes/a.md"))
        _ = try await desk.editor.reloadFromDisk()
        undoManager(desk).undo()
        try Data("theirs again\n".utf8).write(to: desk.url("notes/a.md"))
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "theirs again\n")
        XCTAssertEqual(desk.editor.conflictBannerState.details?.diskText, "theirs again\n")
        XCTAssertEqual(desk.text, "mine # A\n")

        undoManager(desk).redo()
        XCTAssertEqual(desk.text, "theirs\n")
        XCTAssertTrue(desk.controller.isDocumentDirty, "this version is not on disk any more")
        XCTAssertTrue(desk.editor.conflictBannerState.isVisible)
    }

    func testUndoBringsBackEncodingAndLineEndings() async throws {
        let desk = try makeDesk(notes)
        let file = desk.url("notes/a.md")
        let old = try FileCodec.encode("jūra\nzeme\n", metadata: DocumentMetadata(encoding: .utf16LittleEndian, lineEndingProfile: .crlf))
        try old.write(to: file)
        _ = try desk.controller.openStandaloneFile(at: file)
        try Data("jūra\nzeme\n".utf8).write(to: file)
        XCTAssertEqual(chmod(file.path, 0o600), 0)
        _ = try await desk.editor.reloadFromDisk()
        XCTAssertEqual(desk.editor.documentState.metadata.encoding, .utf8)
        undoManager(desk).undo()
        XCTAssertTrue(desk.controller.isDocumentDirty)
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try Data(contentsOf: file), old)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
    }

    func testEveryVersionThatWasOnThePageComesBack() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        let versions = ["# A\n", "one\n", "two\n", "", "two\nthree\n", "four\n"]
        for text in versions.dropFirst() {
            let file = desk.url("notes/a.md")
            let sha256 = FileIdentity.sha256(of: Data(text.utf8))
            desk.editor.applyCleanAutoReload(DocumentSnapshot(
                url: file, canonicalPath: CanonicalFilePath(url: file), text: text,
                metadata: DocumentMetadata(), identity: FileIdentity(inode: 1, sha256: sha256)
            ))
        }
        let steps = versions.filter { !$0.isEmpty }
        for text in steps.dropLast().reversed() {
            undoManager(desk).undo()
            XCTAssertEqual(desk.text, text)
            XCTAssertTrue(desk.controller.isDocumentDirty)
        }
        XCTAssertFalse(undoManager(desk).canUndo)
        for text in steps.dropFirst() {
            undoManager(desk).redo()
            XCTAssertEqual(desk.text, text)
        }
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    func testAFileOpenedThroughALink() async throws {
        let desk = try makeDesk(["notes/a.md": "# A\n", "elsewhere/real.md": "old\n"], watches: true)
        let link = desk.url("notes/link.md")
        let real = desk.url("elsewhere/real.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        _ = try desk.controller.openStandaloneFile(at: real)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: link)
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        try Data("theirs\n".utf8).write(to: real)
        try await waitUntil("no reload") { desk.text == "theirs\n" }
        XCTAssertEqual(desk.editor.currentFileURL?.lastPathComponent, "link.md")
        undoManager(desk).undo()
        XCTAssertEqual(desk.text, "old\n")
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        XCTAssertEqual(try String(contentsOf: real, encoding: .utf8), "old\n")
        XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: link.path))

        _ = try desk.controller.selectWorkspace(atZeroBasedIndex: 0)
        try await waitUntil("the other workspace is behind") { desk.text == "old\n" && !desk.controller.isDocumentDirty }
    }

    // MARK: - Mixed line endings

    private static let mixed = "one\r\ntwo\nthree\rfour\r\n"
    private static let theirs = "1\n2\r\n3\n"

    private func deskWithMixedFile(warmCapacity: Int = 6) throws -> Desk {
        let desk = try makeDesk(["notes/a.md": Self.mixed, "b.md": "# B\n"], warmCapacity: warmCapacity)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        return desk
    }

    private func replace(_ old: String, with new: String, in desk: Desk) {
        desk.editor.textView.insertText(new, replacementRange: (desk.text as NSString).range(of: old))
        desk.editor.textView.breakUndoCoalescing()
    }

    private func assertSaves(_ expected: String, _ desk: Desk, _ what: String = "", line: UInt = #line) async throws {
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), expected, what, line: line)
        XCTAssertFalse(desk.controller.isDocumentDirty, what, line: line)
        XCTAssertTrue(desk.errors.isEmpty, "\(what) \(desk.errors)", line: line)
    }

    func testSavesChangeOnlyTheEditedLinesOfAMixedFile() async throws {
        let desk = try deskWithMixedFile()
        desk.type("new\n")
        replace("two", with: "2", in: desk)
        try await assertSaves("new\r\none\r\n2\nthree\rfour\r\n", desk)
        replace("three\n", with: "", in: desk)
        try await assertSaves("new\r\none\r\n2\nfour\r\n", desk)
        while undoManager(desk).canUndo {
            undoManager(desk).undo()
        }
        try await assertSaves(Self.mixed, desk)
    }

    func testALineThatWasTypedAndSavedKeepsItsEnding() async throws {
        let desk = try deskWithMixedFile()
        replace("one\n", with: "one\nred\nblue\n", in: desk)
        try await assertSaves("one\r\nred\r\nblue\r\ntwo\nthree\rfour\r\n", desk)
        // Going by the file as it was read, "red" and "blue" would take the place of "one" and "two".
        replace("one\n", with: "", in: desk)
        replace("two", with: "2", in: desk)
        try await assertSaves("red\r\nblue\r\n2\nthree\rfour\r\n", desk)
    }

    func testUndoAndRedoOfAReloadBringTheirLineEndings() async throws {
        for isSilent in [false, true] {
            let desk = try deskWithMixedFile()
            replace("one\n", with: "", in: desk)
            try await assertSaves("two\nthree\rfour\r\n", desk)
            try Data(Self.theirs.utf8).write(to: desk.url("notes/a.md"))
            if isSilent {
                let evaluated = try await desk.editor.documentIO.evaluateExternalChange(at: desk.url("notes/a.md"))
                let change = try XCTUnwrap(evaluated)
                desk.editor.handleWatcherEvent(
                    .documentReloaded(url: desk.url("notes/a.md"), outcome: change.outcome, state: change.state)
                )
            } else {
                _ = try await desk.editor.reloadFromDisk()
            }
            XCTAssertEqual(desk.text, "1\n2\n3\n")
            replace("1", with: "one", in: desk)
            try await assertSaves("one\n2\r\n3\n", desk)
            undoManager(desk).undo()
            undoManager(desk).undo()
            try await assertSaves("two\nthree\rfour\r\n", desk, "undone")
            undoManager(desk).undo()
            try await assertSaves(Self.mixed, desk, "the edit before the reload undone")
            undoManager(desk).redo()
            undoManager(desk).redo()
            try await assertSaves(Self.theirs, desk, "redone")
        }
    }

    func testASaveThatIsRefusedOrFailsLeavesTheLineEndingsAlone() async throws {
        let desk = try deskWithMixedFile()
        desk.type("new\n")
        try Data(Self.theirs.utf8).write(to: desk.url("notes/a.md"))
        let before = desk.editor.documentState.metadata
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertTrue(desk.editor.conflictBannerState.isVisible)
        XCTAssertEqual(desk.editor.documentState.metadata, before)
        desk.editor.keepMyEdits()
        desk.errors = []

        XCTAssertEqual(chmod(desk.root.path, 0o555), 0)
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(chmod(desk.root.path, 0o755), 0)
        XCTAssertFalse(desk.errors.isEmpty)
        XCTAssertEqual(desk.editor.documentState.metadata, before)
        desk.errors = []
        try await assertSaves("new\r\n" + Self.mixed, desk)
    }

    func testALineTypedDuringASaveIsNotTakenForASavedOne() async throws {
        let desk = try deskWithMixedFile()
        replace("two\n", with: "", in: desk)
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        desk.type("late\n")
        disk.letGo()
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "one\r\nthree\rfour\r\n")
        try await assertSaves("late\r\none\r\nthree\rfour\r\n", desk)
    }

    func testAReloadUndoneDuringASaveKeepsItsLineEndings() async throws {
        let desk = try deskWithMixedFile()
        try Data(Self.theirs.utf8).write(to: desk.url("notes/a.md"))
        _ = try await desk.editor.reloadFromDisk()
        desk.type("new\n")
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        undoManager(desk).undo()
        undoManager(desk).undo()
        disk.letGo()
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "new\n" + Self.theirs)
        try await assertSaves(Self.mixed, desk)
    }

    func testAHiddenWorkspaceAndSaveAsKeepTheirLineEndings() async throws {
        let desk = try deskWithMixedFile(warmCapacity: 1)
        replace("one\n", with: "", in: desk)
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        _ = try desk.controller.openStandaloneFile(at: desk.url("b.md"))
        disk.letGo()
        try await waitForSaves(desk)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        replace("four", with: "4", in: desk)
        try await assertSaves("two\nthree\r4\r\n", desk)

        replace("two\n", with: "", in: desk)
        saveCopy(desk, to: "copy.md")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("copy.md"), "three\r4\r\n")
        XCTAssertEqual(try desk.contents("notes/a.md"), "two\nthree\r4\r\n")
        while undoManager(desk).canUndo {
            undoManager(desk).undo()
        }
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("copy.md"), Self.mixed)
    }

    /// Each line that came from the disk is there once, and has the same ending in every version.
    func testLinesFromTheDiskKeepTheirEndingInRandomSessions() async throws {
        for seed in 1...UInt64(ProcessInfo.processInfo.environment["SEEDS"] ?? "8")! {
            var random = Dice(state: seed)
            var endings: [String: String] = [:]
            func diskLine() -> String {
                let name = "disk \(endings.count)"
                endings[name] = ["\n", "\r\n", "\r"].randomElement(using: &random)!
                return name + endings[name]!
            }
            let desk = try makeDesk(["notes/a.md": (0..<12).map { _ in diskLine() }.joined()])
            let file = desk.url("notes/a.md")
            _ = try desk.controller.openStandaloneFile(at: file)
            var steps: [String] = []
            for step in 0..<25 {
                let lines = desk.text.components(separatedBy: "\n").dropLast()
                switch Int.random(in: 0..<12, using: &random) {
                case 0...2:
                    steps.append("add")
                    let above = lines.randomElement(using: &random).map { $0 + "\n" } ?? ""
                    replace(above, with: above + "typed \(step)\n", in: desk)
                case 3...4:
                    steps.append("delete")
                    lines.randomElement(using: &random).map { replace($0 + "\n", with: "", in: desk) }
                case 5...6:
                    steps.append("undo")
                    undoManager(desk).undo()
                case 7:
                    steps.append("redo")
                    undoManager(desk).redo()
                case 8:
                    steps.append("reload")
                    let onDisk = FileCodec.decode(try Data(contentsOf: file)).text.components(separatedBy: "\n")
                    var theirs = onDisk.compactMap { line in endings[line].map { line + $0 } }
                    theirs.insert(diskLine(), at: Int.random(in: 0...theirs.count, using: &random))
                    try Data(theirs.joined().utf8).write(to: file)
                    if Bool.random(using: &random) {
                        _ = try await desk.editor.reloadFromDisk()
                    } else {
                        let change = try await desk.editor.documentIO.evaluateExternalChange(at: file)
                        if let change {
                            desk.editor.handleWatcherEvent(
                                .documentReloaded(url: file, outcome: change.outcome, state: change.state)
                            )
                        }
                        if desk.editor.conflictBannerState.isVisible {
                            desk.editor.keepMyEdits()
                        }
                    }
                default:
                    steps.append("save")
                    desk.press("s")
                    try await waitForSaves(desk)
                }
                let saved = FileCodec.decode(try Data(contentsOf: file))
                for (index, line) in saved.text.components(separatedBy: "\n").dropLast().enumerated() {
                    let ending = saved.metadata.lineEndingProfile.ending(forLineAt: index).string
                    if let known = endings[line], known != ending {
                        return XCTFail("seed \(seed): \(line) changed its ending after \(steps)")
                    }
                }
            }
            desk.close()
        }
    }

    // MARK: - A disk that takes its time

    /// Asks for a reload of a file with unsaved edits, and returns while the disk is still busy.
    private func startSlowReload(_ desk: Desk) async throws -> SlowDisk {
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("mine ")
        try Data("theirs\n".utf8).write(to: desk.url("notes/a.md"))
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertTrue(desk.editor.conflictBannerState.isVisible)
        // The save that was refused.
        desk.errors = []
        try Data("theirs again\n".utf8).write(to: desk.url("notes/a.md"))
        let disk = makeSlow(desk.url("notes/a.md"))
        desk.editor.conflictBannerView.reloadButton.performClick(nil)
        try await waitUntil("the reload never reached the disk") { disk.isHoldingASave }
        return disk
    }

    func testTextTypedDuringAReloadStays() async throws {
        let desk = try makeDesk(notes)
        let disk = try await startSlowReload(desk)
        desk.type("more ")
        disk.letGo()
        try await waitUntil { desk.editor.conflictBannerState.details?.diskText == "theirs again\n" }
        XCTAssertEqual(desk.text, "more mine # A\n")
        XCTAssertTrue(desk.controller.isDocumentDirty)

        desk.editor.conflictBannerView.reloadButton.performClick(nil)
        try await waitUntil { desk.text == "theirs again\n" }
        undoManager(desk).undo()
        XCTAssertEqual(desk.text, "more mine # A\n")
    }

    func testAVersionThatComesBeforeTheReloadedOneIsOnThePageIsShown() async throws {
        let desk = try makeDesk(notes)
        let disk = try await startSlowReload(desk)
        disk.letGo()
        // The main thread is busy. By the time it can show what was read, the watcher has already seen the next version.
        usleep(100_000)
        try write(Data("third\n".utf8), to: desk)
        let documentIO = desk.editor.documentIO
        let path = CanonicalFilePath(url: desk.url("notes/a.md"))
        let watcher = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            _ = try? documentIO.evaluateExternalChangeSync(for: path)
            watcher.signal()
        }
        XCTAssertEqual(watcher.wait(timeout: .now() + 10), .success)
        XCTAssertNotEqual(desk.text, "theirs again\n", "the reload came too early for this test")
        try await waitUntil("the third version never came up") {
            desk.text == "third\n" || desk.editor.conflictBannerState.details?.diskText == "third\n"
        }
    }

    func testACompositionDuringAReloadStays() async throws {
        let desk = try makeDesk(notes)
        let disk = try await startSlowReload(desk)
        desk.editor.setSelection(NSRange(location: 0, length: 0))
        desk.compose("かん")
        disk.letGo()
        try await waitUntil { desk.editor.conflictBannerState.details?.diskText == "theirs again\n" }
        XCTAssertEqual(desk.text, "かんmine # A\n")
        XCTAssertEqual(desk.editor.textView.markedRange(), NSRange(location: 0, length: 2))
    }

    func testUndoBringsBackACompositionThatAReloadCutShort() async throws {
        let desk = try await deskWithBanner()
        desk.editor.setSelection(NSRange(location: 0, length: 0))
        desk.compose("かん")
        desk.editor.conflictBannerView.reloadButton.performClick(nil)
        try await waitUntil { desk.text == "theirs\n" }
        XCTAssertFalse(desk.editor.textView.hasMarkedText())
        undoManager(desk).undo()
        XCTAssertEqual(desk.text, "かんmine # A\n")
    }

    func testUndoWhileComposingAfterAReload() async throws {
        let desk = try await deskWithBanner()
        desk.editor.conflictBannerView.reloadButton.performClick(nil)
        try await waitUntil { desk.text == "theirs\n" }
        desk.editor.setSelection(NSRange(location: 6, length: 0))
        desk.compose("かんじ")
        for _ in 0..<4 where undoManager(desk).canUndo && desk.text != "mine # A\n" {
            undoManager(desk).undo()
        }
        XCTAssertEqual(desk.text, "mine # A\n")
        XCTAssertFalse(desk.editor.textView.hasMarkedText())
        desk.type("still ")
        XCTAssertEqual(desk.text, "still mine # A\n")
        XCTAssertEqual(desk.editor.documentState.engine.buffer.fullString(), desk.text)
    }

    func testKeepMyEditsCallsOffAReloadOnItsWay() async throws {
        let desk = try makeDesk(notes)
        let disk = try await startSlowReload(desk)
        desk.editor.conflictBannerView.keepButton.performClick(nil)
        disk.letGo()
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(desk.text, "mine # A\n")
        XCTAssertTrue(desk.controller.isDocumentDirty)
    }

    func testClosingTheFileDuringAReload() async throws {
        let desk = try makeDesk(notes)
        let disk = try await startSlowReload(desk)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/b.md"))
        desk.answers = [.discard]
        try desk.controller.closeWorkspace(id: desk.controller.workspaces[0].id)
        disk.letGo()
        try await giveWrongFollowUpsTime()
        XCTAssertEqual(desk.text, "# B\n")
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
    }

    // MARK: - Everything at once

    private struct Dice: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (state ^ (state >> 29)) &* 0xBF58_476D_1CE4_E5B9
        }
    }

    func testNoTextIsLostInAnyOrderOfEditsReloadsAndSaves() async throws {
        for seed in 1...UInt64(ProcessInfo.processInfo.environment["SEEDS"] ?? "12")! {
            try await playASession(seed)
        }
    }

    private func playASession(_ seed: UInt64) async throws {
        var dice = Dice(state: seed)
        let desk = try makeDesk(["notes/a.md": "Start \(seed)\nzero\none\ntwo\nthree\n"])
        let file = desk.url("notes/a.md")
        _ = try desk.controller.openStandaloneFile(at: file)
        let first = desk.text
        var log: [String] = []

        for step in 1...14 {
            let choice = Int.random(in: 0..<10, using: &dice)
            let conflict = desk.editor.conflictBannerState.isVisible
            let before = desk.text
            switch choice {
            case 0...2:
                log.append("type")
                desk.editor.setSelection(NSRange(location: Int.random(in: 0...before.utf16.count, using: &dice), length: 0))
                desk.editor.textView.insertText("<\(step)>", replacementRange: NSRange(location: NSNotFound, length: 0))
                desk.editor.textView.breakUndoCoalescing()
            case 3...4:
                var lines = first.components(separatedBy: "\n")
                lines[0] = "Disk \(step)"
                lines.insert("new \(step)", at: Int.random(in: 1..<lines.count, using: &dice))
                try Data(lines.joined(separator: "\n").utf8).write(to: file)
                let evaluated = try await desk.editor.documentIO.evaluateExternalChange(at: file)
                log.append("change")
                if let evaluated {
                    let wasDirty = desk.controller.isDocumentDirty
                    desk.editor.handleWatcherEvent(.documentReloaded(url: file, outcome: evaluated.outcome, state: evaluated.state))
                    if wasDirty {
                        XCTAssertEqual(desk.text, before, "\(seed): \(log)")
                        XCTAssertTrue(desk.editor.conflictBannerState.isVisible, "\(seed): \(log)")
                    }
                }
            case 5:
                log.append("click")
                _ = try await desk.editor.reloadFromDisk()
                XCTAssertEqual(desk.text, try desk.contents("notes/a.md"), "\(seed): \(log)")
                undoManager(desk).undo()
                XCTAssertEqual(desk.text, before, "\(seed): \(log)")
                undoManager(desk).redo()
            case 6...7 where undoManager(desk).canUndo:
                log.append("undo")
                undoManager(desk).undo()
                let undone = desk.text
                undoManager(desk).redo()
                XCTAssertEqual(desk.text, before, "\(seed): \(log)")
                undoManager(desk).undo()
                XCTAssertEqual(desk.text, undone, "\(seed): \(log)")
            case 8 where undoManager(desk).canRedo:
                log.append("redo")
                undoManager(desk).redo()
            case 9 where conflict:
                log.append("keep")
                desk.editor.keepMyEdits()
                XCTAssertEqual(desk.text, before, "\(seed): \(log)")
            case 9:
                log.append("save")
                desk.press("s")
                try await waitForSaves(desk)
                XCTAssertEqual(desk.text, before, "\(seed): \(log)")
                XCTAssertEqual(try desk.contents("notes/a.md"), before, "\(seed): \(log)")
            default:
                break
            }
            XCTAssertEqual(desk.editor.documentState.engine.buffer.fullString(), desk.text, "\(seed): \(log)")
            if !desk.controller.isDocumentDirty {
                XCTAssertEqual(desk.text, try desk.contents("notes/a.md"), "clean, but not what is on disk, \(seed): \(log)")
            }
        }

        let last = desk.text
        var texts = [last]
        while undoManager(desk).canUndo {
            undoManager(desk).undo()
            texts.append(desk.text)
        }
        XCTAssertEqual(texts.last, first, "\(seed): \(log)")
        for text in texts.dropLast().reversed() {
            undoManager(desk).redo()
            XCTAssertEqual(desk.text, text, "\(seed): \(log)")
        }
        desk.answers = [.discard]
        desk.controller.window?.close()
    }

    // MARK: - Files that are being written

    private let long = (1...200).map { "Line \($0) of the jūras log, with enough words to be cut in two.\n" }.joined()

    private func watch(_ text: String) throws -> Desk {
        let desk = try makeDesk(["notes/a.md": text, "notes/b.md": "# B\n"], watches: true)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        return desk
    }

    private func write(_ data: Data, to desk: Desk) throws {
        try data.write(to: desk.url("notes/a.md"))
    }

    /// Writes one version after the other. Gives false when a pause came out so long that the app rightly showed a version
    /// in between. A busy Mac sleeps longer than asked.
    private func write(_ versions: [Data], to desk: Desk, pause: Duration) async throws -> Bool {
        var isInTime = true
        var previous: ContinuousClock.Instant?
        for version in versions {
            if previous != nil {
                try await Task.sleep(for: pause)
            }
            let start = ContinuousClock.now
            try write(version, to: desk)
            if let previous, previous.duration(to: .now) >= .seconds(CoordinatedDocumentIO.timeToFinishWriting) {
                isInTime = false
            }
            previous = start
        }
        return isInTime
    }

    private func repeatUntilInTime(_ attempt: () async throws -> Bool) async throws {
        for _ in 0..<5 {
            if try await attempt() {
                return
            }
        }
    }

    /// Everything that was on screen until `isDone`.
    private func textsShown(on desk: Desk, until isDone: @escaping () -> Bool, during writing: () async throws -> Void) async throws -> Set<String> {
        var texts: Set<String> = [desk.text]
        let token = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: desk.editor.textView.galleyTextStorage, queue: nil
        ) { _ in MainActor.assumeIsolated { _ = texts.insert(desk.text) } }
        defer { NotificationCenter.default.removeObserver(token) }
        try await writing()
        try await waitUntil("the finished file never showed") { isDone() }
        return texts
    }

    func testAFileThatIsBeingWrittenIsNotShown() async throws {
        let finished = Data((long + "The end.\n").utf8)
        let cutInALetter = Data(long.utf8).firstRange(of: Data("ū".utf8))!.lowerBound + 1
        for cut in [0, 4_096, cutInALetter] {
            var texts: Set<String> = []
            try await repeatUntilInTime {
                let desk = try watch(long)
                var isInTime = false
                texts = try await textsShown(on: desk, until: { desk.text.hasSuffix("The end.\n") }) {
                    isInTime = try await write([finished.prefix(cut), finished], to: desk, pause: .milliseconds(180))
                }
                return isInTime
            }
            XCTAssertEqual(texts, [long, long + "The end.\n"], "cut at \(cut)")
        }
    }

    func testAFileThatWasReallyEmptiedOrCutShows() async throws {
        for text in ["", String(long.prefix(3_000))] {
            let desk = try watch(long)
            let start = ContinuousClock.now
            try write(Data(text.utf8), to: desk)
            try await waitUntil { desk.text == text }
            XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
            XCTAssertFalse(desk.controller.isDocumentDirty)

            undoManager(desk).undo()
            XCTAssertEqual(desk.text, long)
            XCTAssertTrue(desk.controller.isDocumentDirty)
            desk.press("s")
            try await waitForSaves(desk)
            XCTAssertEqual(try desk.contents("notes/a.md"), long)
            XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        }
    }

    func testTheBannerWaitsForTheRestOfAFile() async throws {
        let finished = Data((long + "The end.\n").utf8)
        var shown: Set<String> = []
        try await repeatUntilInTime {
            let desk = try watch(long)
            desk.type("mine ")
            shown = []
            desk.editor.onSyncStateChange = { _ in shown.formUnion([desk.editor.conflictBannerState.details?.diskText].compactMap { $0 }) }
            let isInTime = try await write([Data(), finished.prefix(5_000), finished], to: desk, pause: .milliseconds(150))
            try await waitUntil { desk.editor.conflictBannerState.isVisible }
            try await giveWrongFollowUpsTime()
            XCTAssertEqual(desk.text, "mine " + long)
            return isInTime
        }
        XCTAssertEqual(shown, [long + "The end.\n"])
    }

    func testOnlyTheUnfinishedFileWaits() async throws {
        let desk = try watch(long)
        let start = ContinuousClock.now
        try write(Data(("New first line\n" + long).utf8), to: desk)
        try await waitUntil { desk.text.hasPrefix("New") }
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(200))

        try write(Data(), to: desk)
        let click = ContinuousClock.now
        _ = try await desk.editor.reloadFromDisk()
        XCTAssertLessThan(click.duration(to: .now), .milliseconds(100))
        XCTAssertEqual(desk.text, "", "a click never waits")
    }

    func testAFileThatIsDeletedOrClosedWhileItIsBeingWritten() async throws {
        let desk = try watch(long)
        try write(Data(), to: desk)
        try await Task.sleep(for: .milliseconds(120))
        try FileManager.default.removeItem(at: desk.url("notes/a.md"))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(desk.text, long)

        try write(Data(long.utf8), to: desk)
        try await Task.sleep(for: .milliseconds(150))
        try write(Data(), to: desk)
        try await Task.sleep(for: .milliseconds(120))
        try desk.controller.openFile(at: desk.url("notes/b.md"))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(desk.text, "# B\n")
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
    }

    func testEveryWorkspaceWaitsForTheRestOfAFile() async throws {
        let desk = try watch(long)
        let editors = try [desk.editor, { _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md")); return desk.editor }()]
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        try write(Data(), to: desk)
        let emptied = ContinuousClock.now
        while true {
            let lengths = editors.map(\.textView.galleyTextStorage.length)
            // Measured after the look, because a busy Mac sleeps longer. A file that stays empty for 200 ms shows.
            guard emptied.duration(to: .now) < .milliseconds(180) else {
                break
            }
            XCTAssertEqual(lengths, [long.utf16.count, long.utf16.count])
            try await Task.sleep(for: .milliseconds(10))
        }
        try write(Data("done\n".utf8), to: desk)
        try await waitUntil { editors.allSatisfy { $0.textView.galleyTextStorage.string == "done\n" } }
    }

    // MARK: - Buttons

    func testViewDiffIsTheOnlyFilledButton() async throws {
        let desk = try await deskWithBanner()
        desk.editor.presentConflictDiffSheet()
        let sheet = try XCTUnwrap(desk.editor.activeDiffSheet)
        let filled = (views(BannerActionButton.self, in: desk.controller.window) + [sheet.closeButton, sheet.keepButton, sheet.reloadButton])
            .compactMap { $0 as? BannerActionButton }
            .filter { $0.style == .primaryAmber && !$0.isHiddenOrHasHiddenAncestor }
        XCTAssertEqual(filled.map(\.title), ["View Diff"])
    }
}
