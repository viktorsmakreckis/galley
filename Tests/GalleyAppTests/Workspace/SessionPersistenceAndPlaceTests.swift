import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

private extension Reader {
    var text: NSString { textView.galleyTextStorage.string as NSString }
    var topLine: Line? { lines.first { $0.top >= -0.5 } }

    func start(ofLine number: Int) -> Int {
        editor.documentState.engine.bridge.lineUTF16Range(for: DocumentLineIndex(oneBased: number)!)!.lowerBound.rawValue
    }

    /// With the wheel, as a person does it.
    func scroll(toLine number: Int) {
        textView.scrollRangeToVisible(NSRange(location: start(ofLine: number), length: 0))
        finishEvent()
        for _ in 0..<3 {
            if let line = lines.first(where: { $0.number == number }) {
                turnWheel(by: Int(line.top.rounded(.down)))
            }
        }
    }

    func saveAndReopen(width: CGFloat? = nil, meanwhile: () throws -> Void = {}) throws -> Reader {
        let session = try controller.saveSession()
        XCTAssertFalse(session.workspaces.isEmpty)
        let size = window.contentView!.frame.size
        let file = controller.workspaceCoordinator.sessionStore.fileURL
        close()
        try meanwhile()
        return try Reader(session: file, size: NSSize(width: width ?? size.width, height: size.height)) {
            _ = try $0.restoreSession()
        }
    }
}

@MainActor
final class SessionPersistenceAndPlaceTests: FileLifecycleTestCase {
    private static let spec = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/v1.1_SPEC.md")

    private static let tenLines = (1...10).map { "New line \($0).\n" }.joined()

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("galley-session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func assertSame(_ line: Reader.Line?, movedBy lines: Int = 0, as old: Reader.Line?, _ moment: String) {
        guard let line, let old else {
            return XCTFail("\(moment): an empty page")
        }
        XCTAssertEqual(line.number, old.number + lines, moment)
        XCTAssertEqual(line.top, old.top, accuracy: 1, moment)
    }

    // MARK: - Relaunch

    func testARelaunchComesBackToTheLineAndTheCaret() throws {
        for (number, isChanged) in [(122, false), (180, false), (180, true)] {
            let file = try makeFolder().appendingPathComponent("spec.md")
            try FileManager.default.copyItem(at: Self.spec, to: file)
            let before = try Reader(file, mode: .monospaceWriter)
            before.scroll(toLine: number)
            before.editor.setSelection(NSRange(location: before.start(ofLine: number + 5) + 7, length: 0))
            before.finishEvent()
            let top = before.topLine
            XCTAssertEqual(top?.number, number)

            let added = isChanged ? 10 : 0
            let after = try before.saveAndReopen {
                if isChanged {
                    try (Self.tenLines + String(contentsOf: file, encoding: .utf8)).write(to: file, atomically: true, encoding: .utf8)
                }
            }
            defer { after.close() }
            assertSame(after.topLine, movedBy: added, as: top, "line \(number), \(added) lines more")
            after.type("x")
            XCTAssertEqual(after.textView.selectedRange().location, after.start(ofLine: number + 5 + added) + 8)
            XCTAssertEqual(after.text.substring(with: NSRange(location: after.textView.selectedRange().location - 1, length: 1)), "x")
        }
    }

    /// A line in the middle of a long paragraph is other text once the window has another width.
    func testARelaunchInAnotherWidthComesBackToTheSameWords() throws {
        let file = try makeFolder().appendingPathComponent("long.md")
        let paragraphs = (1...40).map { day in
            (1...60).map { "Day \(day) went well for boat \($0)." }.joined(separator: " ")
        }
        try paragraphs.joined(separator: "\n\n").write(to: file, atomically: true, encoding: .utf8)
        let before = try Reader(file, mode: .monospaceWriter, size: NSSize(width: 800, height: 700))
        before.jump(to: 0.5)
        before.turnWheel(by: 9)
        let place = try XCTUnwrap(before.editor.readingPosition)
        XCTAssertNotEqual(before.text.paragraphRange(for: NSRange(location: place.character, length: 0)).location, place.character)

        let after = try before.saveAndReopen(width: 1_280)
        defer { after.close() }
        XCTAssertLessThanOrEqual(after.editor.drift(from: place), 1)
        XCTAssertFalse(after.lines.isEmpty)
    }

    func testASessionFromGalley11StillComesBackToItsOffset() throws {
        let folder = try makeFolder()
        let file = folder.appendingPathComponent("spec.md")
        try FileManager.default.copyItem(at: Self.spec, to: file)
        let session = folder.appendingPathComponent("session.json")
        try Data("""
            {"activeWorkspaceId":"a","workspaces":[{"activeFile":{"path":"\(file.path)",\
            "verticalScrollOffset":900},"id":"a","rootPath":"\(file.path)"}]}
            """.utf8).write(to: session)
        let reader = try Reader(session: session) { _ = try $0.restoreSession() }
        defer { reader.close() }
        XCTAssertEqual(reader.editor.verticalScrollOffset, 900, accuracy: 1)
        XCTAssertFalse(reader.lines.isEmpty)
    }

    // MARK: - Files of a Workspace

    private func openFolder(with files: [String: String]) throws -> (Reader, URL) {
        let folder = try makeFolder().appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in files {
            try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let session = folder.deletingLastPathComponent().appendingPathComponent("session.json")
        let reader = try Reader(session: session) {
            try $0.openWorkspace(at: folder, initialFileURL: folder.appendingPathComponent("spec.md"))
        }
        addTeardownBlock { @MainActor in reader.close() }
        return (reader, folder)
    }

    func testAFileOfTheFolderComesBackToItsPlace() throws {
        let spec = try String(contentsOf: Self.spec, encoding: .utf8)
        let (reader, folder) = try openFolder(with: ["spec.md": spec, "other.md": "# Other\n\n[See](spec.md#2-architecture)\n"])
        let sidebar = reader.controller.worktreeSidebarView
        reader.scroll(toLine: 180)
        let selection = NSRange(location: reader.start(ofLine: 182) + 2, length: 6)
        reader.editor.setSelection(selection)
        reader.finishEvent()
        let top = reader.topLine

        _ = sidebar.activateItem(atRelativePath: "other.md")
        reader.finishEvent()
        XCTAssertEqual(reader.textView.selectedRange(), NSRange(location: 0, length: 0), "a file nobody opened yet starts at the top")
        _ = sidebar.activateItem(atRelativePath: "spec.md")
        reader.finishEvent()
        assertSame(reader.topLine, as: top, "back again")
        XCTAssertEqual(reader.textView.selectedRange(), selection)
        XCTAssertEqual(reader.controller.cursorCoordinates.line, 182)

        _ = sidebar.activateItem(atRelativePath: "other.md")
        try (Self.tenLines + spec).write(to: folder.appendingPathComponent("spec.md"), atomically: true, encoding: .utf8)
        _ = sidebar.activateItem(atRelativePath: "spec.md")
        reader.finishEvent()
        assertSame(reader.topLine, movedBy: 10, as: top, "after another app added lines")
        XCTAssertEqual(reader.textView.selectedRange().location, selection.location + Self.tenLines.utf16.count)

        let heading = try XCTUnwrap(reader.controller.symbols.dropFirst(3).first)
        _ = sidebar.activateItem(atRelativePath: "other.md")
        reader.editor.textView.onFollowLink?(.relativeFile(path: "spec.md", anchor: heading.slug))
        reader.finishEvent()
        XCTAssertEqual(reader.controller.activeRelativePath, "spec.md")
        XCTAssertEqual(reader.controller.cursorCoordinates.line, heading.line.rawValue + 1, "a link to a heading wins")
    }

    func testOpeningTheOpenFileChangesNothing() throws {
        let (reader, folder) = try openFolder(with: ["spec.md": try String(contentsOf: Self.spec, encoding: .utf8)])
        reader.scroll(toLine: 122)
        reader.editor.setSelection(NSRange(location: reader.start(ofLine: 124), length: 0))
        reader.type("x")
        reader.undo()
        XCTAssertFalse(reader.controller.isDocumentDirty)
        let top = reader.topLine
        let selection = reader.textView.selectedRange()

        _ = reader.controller.worktreeSidebarView.activateItem(atRelativePath: "spec.md")
        try reader.controller.openFile(at: folder.appendingPathComponent("spec.md"))
        reader.finishEvent()
        assertSame(reader.topLine, as: top, "the same file")
        XCTAssertEqual(reader.textView.selectedRange(), selection)
        XCTAssertEqual(reader.textView.undoManager?.canRedo, true)
    }

    // MARK: - Sidebar

    /// Goes to the file with the arrow keys and presses Return. A test process is not active, so macOS drops its clicks.
    private func open(_ name: String, in reader: Reader) throws {
        let outline = reader.controller.worktreeSidebarView.outlineView
        let row = try XCTUnwrap((0..<outline.numberOfRows).first { row in
            names(in: outline.view(atColumn: 0, row: row, makeIfNecessary: true)).contains(name)
        })
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        outline.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: reader.window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        )))
        reader.finishEvent()
    }

    private func highlighted(in reader: Reader) -> [String] {
        let outline = reader.controller.worktreeSidebarView.outlineView
        return outline.selectedRowIndexes.flatMap { names(in: outline.view(atColumn: 0, row: $0, makeIfNecessary: true)) }
    }

    private func names(in view: NSView?) -> [String] {
        (view?.subviews ?? []).compactMap { ($0 as? NSTextField)?.stringValue }
    }

    func testTheSidebarHighlightsOnlyAFileThatIsOpen() throws {
        let (reader, folder) = try openFolder(with: ["spec.md": "# Spec\n", "locked.md": "secret\n", "other.md": "# Other\n"])
        var errors = 0
        reader.controller.onError = { _ in errors += 1 }
        XCTAssertEqual(highlighted(in: reader), ["spec.md"])
        let locked = folder.appendingPathComponent("locked.md").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)

        try open("locked.md", in: reader)
        XCTAssertEqual(errors, 1)
        XCTAssertEqual(reader.controller.activeRelativePath, "spec.md")
        XCTAssertEqual(highlighted(in: reader), ["spec.md"])
        XCTAssertEqual(reader.controller.worktreeSidebarView.activeRelativePath, "spec.md")

        var answer: ((UnsavedChangesChoice) -> Void)?
        reader.controller.askAboutUnsavedChanges = { _, _, reply in answer = reply }
        reader.type("x")
        try open("other.md", in: reader)
        XCTAssertNotNil(answer)
        XCTAssertEqual(highlighted(in: reader), ["spec.md"], "while Galley asks about the edits")
        answer?(.discard)
        reader.finishEvent()
        XCTAssertEqual(reader.controller.activeRelativePath, "other.md")
        XCTAssertEqual(highlighted(in: reader), ["other.md"])
    }

    // MARK: - The session file

    private func launch(_ arguments: [String], on desk: Desk) throws -> GalleyAppDelegate {
        let keymap = desk.url("keymap.json")
        try Data("{}".utf8).write(to: keymap)
        let delegate = GalleyAppDelegate(
            configuration: .parse(arguments: [
                "--session-file", desk.url("app-session.json").path, "--keymap-file", keymap.path
            ] + arguments),
            launchStart: .now
        )
        let menu = NSApplication.shared.mainMenu
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        addTeardownBlock { @MainActor in
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            delegate.windowController?.close()
            NSApplication.shared.mainMenu = menu
        }
        return delegate
    }

    private func savedFiles(on desk: Desk) -> [String] {
        let session = SessionStore(fileURL: desk.url("app-session.json")).load().snapshot
        return session.workspaces.map { workspace in
            let name = URL(fileURLWithPath: workspace.activeFile?.path ?? workspace.rootPath).lastPathComponent
            return workspace.id == session.activeWorkspaceId ? "[\(name)]" : name
        }
    }

    private let files = ["notes/a.md": "# A\n", "notes/b.md": "# B\n", "c.md": "# C\n", "d.md": "# D\n"]

    /// Nobody quits here, as in a crash.
    func testEveryChangeReachesTheDiskByItself() async throws {
        let desk = try makeDesk(files)
        let controller = try XCTUnwrap(launch(["--open", desk.root.path, "--open-file", "a.md"], on: desk).windowController)
        try await waitUntil("opened") { self.savedFiles(on: desk) == ["[a.md]"] }
        try controller.openFile(atRelativePath: "b.md")
        try await waitUntil("another file") { self.savedFiles(on: desk) == ["[b.md]"] }
        try controller.openStandaloneFile(at: desk.url("c.md"))
        try await waitUntil("another Workspace") { self.savedFiles(on: desk) == ["b.md", "[c.md]"] }
        try controller.selectWorkspace(atZeroBasedIndex: 0)
        try await waitUntil("active") { self.savedFiles(on: desk) == ["[b.md]", "c.md"] }
        try controller.closeActiveWorkspace()
        try await waitUntil("closed") { self.savedFiles(on: desk) == ["[c.md]"] }
    }

    func testTheCaretReachesTheDiskWhenGalleyGoesToTheBackground() async throws {
        let desk = try makeDesk(files)
        let delegate = try launch(["--open", desk.url("c.md").path], on: desk)
        try await waitUntil { self.savedFiles(on: desk) == ["[c.md]"] }
        delegate.windowController?.editorController.setSelection(NSRange(location: 3, length: 0))
        delegate.applicationDidResignActive(Notification(name: NSApplication.didResignActiveNotification))
        let store = SessionStore(fileURL: desk.url("app-session.json"))
        try await waitUntil {
            store.load().snapshot.workspaces.first?.activeFile?.place?.selection(in: "# C\n") == NSRange(location: 3, length: 0)
        }
    }

    func testAPathAtTheStartComesOnTopOfTheWorkspaces() throws {
        let desk = try makeDesk(files)
        let first = try launch(["--open", desk.url("notes").path], on: desk)
        try first.windowController?.openStandaloneFile(at: desk.url("c.md"))
        first.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))

        let second = try launch(["--open", desk.url("d.md").path], on: desk)
        let controller = try XCTUnwrap(second.windowController)
        XCTAssertEqual(controller.workspaces.map { $0.activeFileURL?.lastPathComponent }, ["a.md", "c.md", "d.md"])
        XCTAssertEqual(controller.activeFileURL?.lastPathComponent, "d.md")
    }

    /// The events right before the end leave no time for the write that they ask for.
    func testAQuitRightAfterAChangeSavesIt() throws {
        let desk = try makeDesk(files)
        let delegate = try launch(["--open", desk.root.path, "--open-file", "a.md"], on: desk)
        let controller = try XCTUnwrap(delegate.windowController)
        try controller.openStandaloneFile(at: desk.url("c.md"))
        try controller.selectWorkspace(atZeroBasedIndex: 0)
        try controller.openFile(atRelativePath: "b.md")
        controller.editorController.setSelection(NSRange(location: 2, length: 0))
        controller.editorController.textView.insertText("typed ", replacementRange: NSRange(location: NSNotFound, length: 0))
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        XCTAssertEqual(savedFiles(on: desk), ["[b.md]", "c.md"])
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(savedFiles(on: desk), ["[b.md]", "c.md"], "closing the Workspaces for the quit is no change")
        let place = SessionStore(fileURL: desk.url("app-session.json")).load().snapshot.workspaces.first?.activeFile?.place
        XCTAssertEqual(place?.selection(in: "# typed B\n"), NSRange(location: 8, length: 0))
    }

    func testProbesLeaveTheSessionAlone() throws {
        let desk = try makeDesk(files)
        try desk.controller.openStandaloneFile(at: desk.url("c.md"))
        desk.controller.workspaceCoordinator.sessionDidChange()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: desk.url("session.json").path))

        func parse(_ arguments: String...) -> LaunchConfiguration {
            .parse(arguments: arguments)
        }
        XCTAssertTrue(parse("--open", "x").keepsSession)
        XCTAssertFalse(parse("--open", "x", "--hold-seconds", "5").keepsSession)
        XCTAssertTrue(parse("--hold-seconds", "5", "--session-file", "x").keepsSession)
        for probe in ["--smoke-exit", "--live-probe", "--chrome-live-probe", "--workspace-live-probe", "--input-live-probe",
                      "--appearance-live-probe"] {
            XCTAssertFalse(parse(probe, "--session-file", "x").keepsSession, probe)
        }
        XCTAssertFalse(parse("--workspace-relaunch-probe", "x", "--session-file", "x").keepsSession)

        XCTAssertNotNil(parse("--workspace-live-probe").mistake)
        XCTAssertNil(parse("--workspace-live-probe", "--session-file", "x").mistake)
        XCTAssertNil(parse("--open", "x").mistake)
    }
}
