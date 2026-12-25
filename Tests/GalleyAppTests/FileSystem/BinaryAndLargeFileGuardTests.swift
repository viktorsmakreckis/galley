import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// A program is refused and a very large file asks first, whichever way it opens.
@MainActor
final class BinaryAndLargeFileGuardTests: FileLifecycleTestCase {
    private let limit = TextFileCheck.largestSizeWithoutAsking
    private let program = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0, 0, 1])
    private var questions: [LargeFileQuestion] = []
    private var agrees = false

    override func setUp() async throws {
        questions = []
        agrees = false
    }

    /// The folder `notes` with `a.md` open, a program and a large log.
    private func makeGuardedDesk(_ more: [String: String] = [:], watches: Bool = false) throws -> Desk {
        let links = "[p](tool) [l](big.log)\n"
        let desk = try makeDesk(["notes/a.md": links, "b.md": links].merging(more) { $1 }, watches: watches)
        try program.write(to: desk.url("notes/tool"))
        try makeLarge(desk.url("notes/big.log"))
        answerQuestions(of: desk)
        try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        return desk
    }

    private func answerQuestions(of desk: Desk) {
        desk.controller.askAboutLargeFile = { [weak self] _, question, completion in
            guard let self else { return }
            questions.append(question)
            completion(agrees)
        }
    }

    /// Only the start is on the disk, so this takes no time.
    private func makeLarge(_ url: URL, byteCount: Int = 6 * 1024 * 1024) throws {
        try Data(String(repeating: "a line of text\n", count: 1_000).utf8).write(to: url)
        XCTAssertEqual(truncate(url.path, off_t(byteCount)), 0)
    }

    /// One that can be shown quickly.
    private func makeLargeText(_ url: URL) throws {
        let line = String(repeating: "word ", count: 2_000) + "\n"
        try Data(String(repeating: line, count: limit / line.utf8.count + 1).utf8).write(to: url)
    }

    private func follow(_ link: String, on desk: Desk) {
        let range = (desk.text as NSString).range(of: link)
        XCTAssertNotEqual(range.location, NSNotFound, link)
        desk.editor.setSelection(NSRange(location: range.location + 1, length: 0))
        desk.editor.textView.followLink(nil)
    }

    private func pickInQuickSwitcher(_ name: String, on desk: Desk) {
        desk.controller.openQuickSwitcher(nil)
        let panel = desk.controller.panelCoordinator.quickSwitcherPanel
        panel.updateQuery(name)
        XCTAssertEqual(panel.currentSnapshot.rows.first?.relativePath, name)
        XCTAssertTrue(panel.activateSelectedRow())
        XCTAssertFalse(panel.window.isVisible)
    }

    private func clickInSidebar(_ name: String, on desk: Desk) throws {
        let outline = desk.controller.worktreeSidebarView.outlineView
        let row = try XCTUnwrap((0..<outline.numberOfRows).first { self.title(ofRow: $0, in: outline) == name }, name)
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        XCTAssertTrue(outline.sendAction(outline.action, to: outline.target))
    }

    private func title(ofRow row: Int, in outline: NSOutlineView) -> String? {
        let cell = row < 0 ? nil : outline.view(atColumn: 0, row: row, makeIfNecessary: true)
        return cell?.subviews.lazy.compactMap { ($0 as? NSTextField)?.stringValue }.first
    }

    private func selectedName(_ desk: Desk) -> String? {
        let outline = desk.controller.worktreeSidebarView.outlineView
        return title(ofRow: outline.selectedRow, in: outline)
    }

    private func reasons(_ desk: Desk) -> [UnavailableItem.Reason?] {
        desk.errors.map { UnavailableItem($0)?.reason }
    }

    private typealias Way = (name: String, open: (String, Desk) throws -> Void)

    private var ways: [Way] {
        [
            ("sidebar", { try self.clickInSidebar($0, on: $1) }),
            ("Quick Switcher", { self.pickInQuickSwitcher($0, on: $1) }),
            ("link", { self.follow($0 == "tool" ? "[p]" : "[l]", on: $1) }),
            ("Finder", { name, desk in
                do {
                    try desk.controller.openStartupTarget(.standaloneFile(fileURL: desk.url("notes/" + name)))
                } catch {
                    desk.controller.onError?(error)
                }
            })
        ]
    }

    // MARK: - The rule

    func testWhichFilesAreRefusedOrAskFirst() async throws {
        enum Answer { case opens, asks, isRefused }
        let desk = try makeDesk()
        let text = Data(repeating: 0x61, count: 8 * 1024)
        let utf16 = "text".data(using: .utf16LittleEndian)!
        let cases: [(name: String, start: Data, byteCount: Int?, answer: Answer)] = [
            ("program", program, nil, .isRefused),
            ("last-of-8-KB.txt", text.dropLast() + [0], nil, .isRefused),
            ("after-8-KB.txt", text + [0], nil, .opens),
            ("empty", Data(), nil, .opens),
            ("little.txt", Data([0xFF, 0xFE]) + utf16, nil, .opens),
            ("big-endian.txt", Data([0xFE, 0xFF, 0, 0x61]), nil, .opens),
            ("marked.txt", Data([0xEF, 0xBB, 0xBF, 0x61, 0]), nil, .opens),
            ("unmarked-utf16.txt", utf16, nil, .isRefused),
            ("damaged.txt", Data([0x61, 0xFF, 0xC3, 0x28, 0x80]), nil, .opens),
            ("exact.log", text, limit, .opens),
            ("one-more.log", text, limit + 1, .asks),
            ("no-extension", text, limit + 1, .asks),
            ("large-program", program, limit + 1, .isRefused),
            ("BOOK.MD", text, 6 * 1024 * 1024, .opens),
            ("book.markdown", text, limit + 1, .opens),
            ("book.mkdn", text, limit + 1, .opens)
        ]
        for (name, start, byteCount, answer) in cases {
            let url = desk.url(name)
            try start.write(to: url)
            if let byteCount {
                XCTAssertEqual(truncate(url.path, off_t(byteCount)), 0)
            }
            let expected: CoordinatedDocumentIOError? = switch answer {
            case .opens: nil
            case .asks: .largeNonMarkdownFile(path: url.path, byteCount: Int64(byteCount ?? 0))
            case .isRefused: .binaryFile(path: url.path)
            }
            // The editor reads on its own when a file opens, and the file system layer when it changes.
            var failures: [CoordinatedDocumentIOError?] = []
            do {
                _ = try GalleyEditorController.read(url)
                failures.append(nil)
            } catch {
                failures.append(error as? CoordinatedDocumentIOError)
            }
            do {
                _ = try await CoordinatedDocumentIO().load(url: url)
                failures.append(nil)
            } catch {
                failures.append(error as? CoordinatedDocumentIOError)
            }
            XCTAssertEqual(failures.map(\.?.kind), [expected?.kind, expected?.kind], name)
            if answer == .asks {
                XCTAssertNoThrow(try GalleyEditorController.read(url, allowsLargeFile: true), name)
            }
        }
        try FileManager.default.createSymbolicLink(at: desk.url("link.md"), withDestinationURL: desk.url("program"))
        XCTAssertThrowsError(try GalleyEditorController.read(desk.url("link.md"))) {
            XCTAssertEqual($0 as? CoordinatedDocumentIOError, .binaryFile(path: desk.url("link.md").path))
        }
    }

    // MARK: - Every way to open

    func testEveryWayRefusesAProgramAndKeepsTheDocument() throws {
        let desk = try makeGuardedDesk()
        desk.type("unsaved ")
        let text = desk.text
        for (name, open) in ways {
            desk.errors = []
            try open("tool", desk)
            XCTAssertEqual(reasons(desk), [.notText], name)
            XCTAssertEqual(desk.text, text, name)
            XCTAssertEqual(desk.controller.activeFileURL, desk.url("notes/a.md"), name)
            XCTAssertEqual(selectedName(desk), "a.md", name)
            XCTAssertEqual(desk.controller.workspaces.count, 1, name)
        }
        XCTAssertEqual(desk.questions, [], "nothing takes the place of the unsaved text")
        XCTAssertEqual(questions, [])
    }

    func testEveryWayAsksBeforeAVeryLargeFileAndCancelKeepsTheDocument() throws {
        let desk = try makeGuardedDesk()
        desk.type("unsaved ")
        let text = desk.text
        for (name, open) in ways {
            questions = []
            try open("big.log", desk)
            XCTAssertEqual(questions.map(\.byteCount), [6 * 1024 * 1024], name)
            XCTAssertEqual(questions.first.map { ($0.path as NSString).lastPathComponent }, "big.log", name)
            XCTAssertEqual(desk.text, text, name)
            XCTAssertEqual(selectedName(desk), "a.md", name)
            XCTAssertEqual(desk.controller.workspaces.count, 1, name)
        }
        XCTAssertEqual(desk.errors.count, 0)
        XCTAssertEqual(desk.questions, [])
    }

    func testAVeryLargeFileOpensOnceTheUserAgrees() throws {
        let desk = try makeGuardedDesk()
        try makeLargeText(desk.url("notes/big.log"))
        agrees = true
        desk.type("unsaved ")
        try clickInSidebar("big.log", on: desk)
        XCTAssertEqual(questions.count, 1)
        XCTAssertEqual(desk.questions.map(\.fileName), ["a.md"], "then the unsaved text needs an answer, and that was Cancel")
        XCTAssertEqual(desk.controller.activeFileURL, desk.url("notes/a.md"))

        desk.answers = [.discard]
        try clickInSidebar("big.log", on: desk)
        XCTAssertEqual(desk.controller.activeFileURL, desk.url("notes/big.log"))
        XCTAssertGreaterThan(desk.editor.textView.galleyTextStorage.length, limit)
        XCTAssertEqual(selectedName(desk), "big.log")

        questions = []
        try clickInSidebar("big.log", on: desk)
        XCTAssertEqual(questions, [], "it is open already")
        XCTAssertEqual(desk.errors.count, 0)
    }

    func testAFileThatWasOpenedAloneFollowsLinksByTheSameRule() throws {
        let desk = try makeDesk(["b.md": "[p](notes/tool) [l](notes/big.log)\n"])
        try program.write(to: desk.url("notes/tool"))
        try makeLarge(desk.url("notes/big.log"))
        answerQuestions(of: desk)
        try desk.controller.openStandaloneFile(at: desk.url("b.md"))
        follow("[p]", on: desk)
        follow("[l]", on: desk)
        XCTAssertEqual(reasons(desk), [.notText])
        XCTAssertEqual(questions.count, 1)
        XCTAssertEqual(desk.openFiles, ["b.md"])
    }

    // MARK: - Files nobody asked for

    func testAFolderStartsWithAFileThatCanBeShown() throws {
        let desk = try makeDesk(["notes/c.txt": "text\n"])
        for name in ["README.md", "book.md", "a.dat"] {
            try program.write(to: desk.url("notes/" + name))
        }
        try makeLarge(desk.url("notes/b.log"))
        answerQuestions(of: desk)
        try desk.controller.openWorkspace(at: desk.root)
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        XCTAssertEqual(desk.openFiles, ["c.txt"])

        try desk.controller.closeWorkspace(id: XCTUnwrap(desk.controller.activeWorkspaceId))
        try FileManager.default.removeItem(at: desk.url("notes/c.txt"))
        try desk.controller.openWorkspace(at: desk.root)
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        XCTAssertEqual(desk.openFiles, ["untitled"])
        XCTAssertEqual(desk.text, "")
        XCTAssertEqual(desk.errors.count, 0)
        XCTAssertEqual(questions, [])
    }

    func testARelaunchShowsAPageAndAsksNothing() async throws {
        let desk = try makeDesk(["notes/a.log": "small\n", "b.log": "small\n"])
        answerQuestions(of: desk)
        try desk.controller.openStandaloneFile(at: desk.url("b.log"))
        try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.log"))
        try desk.controller.saveSession()
        let page = desk.controller.missingView

        try program.write(to: desk.url("notes/a.log"))
        try desk.controller.restoreSession()
        XCTAssertFalse(page.isHidden)
        XCTAssertEqual(page.titleLabel.stringValue, "“a.log” can’t be opened")
        XCTAssertEqual(page.reasonLabel.stringValue, "It isn’t a text file.")
        XCTAssertEqual(page.tryAgainButton.title, "Try Again")

        try makeLargeText(desk.url("notes/a.log"))
        page.tryAgainButton.performClick(nil)
        try await waitUntil { page.tryAgainButton.title == "Open" }
        XCTAssertEqual(page.titleLabel.stringValue, "“a.log” wasn’t opened")
        XCTAssertTrue(page.reasonLabel.stringValue.hasPrefix("It is 5.3 MB. "), page.reasonLabel.stringValue)
        XCTAssertEqual(page.accessibilityLabel(), "\(page.titleLabel.stringValue). \(page.reasonLabel.stringValue)")

        // Every start is the same.
        for _ in 0..<2 {
            try desk.controller.saveSession()
            try desk.controller.restoreSession()
            XCTAssertEqual(page.tryAgainButton.title, "Open")
            XCTAssertFalse(page.isHidden)
        }
        desk.press("1")
        XCTAssertEqual(desk.text, "small\n")
        desk.press("2")
        XCTAssertFalse(page.isHidden)
        page.tryAgainButton.performClick(nil)
        try await waitUntil("not opened") { page.isHidden }
        XCTAssertEqual(desk.controller.activeFileURL, desk.url("notes/a.log"))
        XCTAssertGreaterThan(desk.editor.textView.galleyTextStorage.length, limit)
        XCTAssertEqual(questions, [])
        XCTAssertEqual(desk.errors.count, 0)
    }

    // MARK: - The open file changes

    func testAnOpenFileThatBecomesAProgramKeepsItsText() async throws {
        let desk = try makeDesk(["notes/a.txt": "one\n"], watches: true)
        try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.txt"))
        try await letTheWatchersStart(desk)
        try program.write(to: desk.url("notes/a.txt"))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(desk.text, "one\n")
        XCTAssertEqual(desk.errors.count, 0)

        desk.type("mine ")
        desk.press("s")
        try await waitForSaves(desk)
        let failure = try XCTUnwrap(desk.errors.first as? SaveFailure)
        XCTAssertEqual(
            failure.recoverySuggestion,
            "Another app replaced the file, and it isn’t text any more. Your text is still in Galley."
        )
        XCTAssertEqual(try Data(contentsOf: desk.url("notes/a.txt")), program, "not overwritten")
        XCTAssertEqual(desk.text, "mine one\n")

        try Data("theirs\n".utf8).write(to: desk.url("notes/a.txt"))
        try await waitUntil("text again, and nobody asks") { desk.controller.hasDocumentConflict }
        XCTAssertEqual(desk.text, "mine one\n")
    }

    func testAnOpenFileThatBecomesVeryLargeKeepsItsText() async throws {
        let desk = try makeDesk(["notes/a.log": "one\n"], watches: true)
        answerQuestions(of: desk)
        try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.log"))
        try await letTheWatchersStart(desk)
        try makeLarge(desk.url("notes/a.log"))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(desk.text, "one\n")
        XCTAssertEqual(questions, [])

        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual((desk.errors.first as? SaveFailure)?.reason, .other("Another app changed the file, and it is very large now"))
        XCTAssertEqual(desk.text, "one\n", "a save puts no large file on the page")

        desk.errors = []
        desk.type("mine ")
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual((desk.errors.first as? SaveFailure)?.reason, .changedOnDisk)
        XCTAssertTrue(desk.controller.hasDocumentConflict)
        XCTAssertEqual(desk.text, "mine one\n")

        desk.coordinator.reloadFromDisk(nil)
        try await waitUntil("a reload asks too") { self.questions.count == 1 }
        XCTAssertEqual(desk.text, "mine one\n")
        XCTAssertTrue(desk.controller.hasDocumentConflict)

        desk.editor.keepMyEdits()
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.log"), "mine one\n")
    }

    func testRecoveredTextComesBackWhateverItsFileIsNow() async throws {
        for isProgram in [true, false] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("galley-guard-\(UUID().uuidString)")
            addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
            let desk = try makeDesk(["b.txt": "one\n"])
            let fileURL = desk.url("b.txt")
            let path = CanonicalFilePath(url: fileURL).path
            let copy = RecoveryCopy(
                id: UUID(), text: "mine one\n", filePath: path,
                baseSHA256: FileIdentity.sha256(of: Data("one\n".utf8)), metadata: DocumentMetadata(),
                workspace: RecoveryCopy.Workspace(id: WorkspaceID(), rootPath: path)
            )
            let crashed = ProcessIdentity(pid: 999_999, startMicroseconds: 1)
            try RecoveryStore(folderURL: folder, process: crashed).write(copy)
            isProgram ? try program.write(to: fileURL) : try makeLarge(fileURL)

            let next = try makeDesk(recovery: RecoveryStore(folderURL: folder))
            answerQuestions(of: next)
            try next.controller.restoreSession()
            XCTAssertEqual(next.text, "mine one\n")
            XCTAssertTrue(next.controller.missingView.isHidden)
            XCTAssertTrue(next.controller.isDocumentDirty)
            XCTAssertEqual(next.errors.count, 0)
            XCTAssertEqual(questions, [])
        }
    }

    // MARK: - The messages

    private func escape(_ sheet: NSWindow) {
        sheet.sendEvent(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: sheet.windowNumber, context: nil, characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
        )!)
    }

    func testTheMessageAboutAProgram() async throws {
        let desk = try makeGuardedDesk()
        let delegate = try launch(["--open", desk.root.path], on: desk)
        let controller = try XCTUnwrap(delegate.windowController)
        let window = try XCTUnwrap(controller.window)
        var shown: [URL] = []
        controller.showInFinder = { shown.append($0) }
        func refuse() throws -> NSWindow {
            controller.worktreeSidebarView.onSelectFile?("tool")
            return try XCTUnwrap(window.attachedSheet)
        }

        let sheet = try refuse()
        let words = texts(in: sheet).joined(separator: "\n")
        XCTAssertTrue(words.contains("“tool” can’t be opened."), words)
        XCTAssertTrue(words.contains("It isn’t a text file."), words)
        XCTAssertEqual(sheet.defaultButtonCell?.title, "OK")
        controller.worktreeSidebarView.onSelectFile?("tool")
        XCTAssertEqual(window.sheets, [sheet], "said once")
        try click("OK", in: sheet)
        try await waitUntil { window.attachedSheet == nil }
        XCTAssertEqual(shown, [])

        escape(try refuse())
        try await waitUntil("Escape does nothing") { window.attachedSheet == nil }
        XCTAssertEqual(shown, [])

        try click("Show in Finder", in: refuse())
        try await waitUntil { window.attachedSheet == nil }
        XCTAssertEqual(shown.map(\.lastPathComponent), ["tool"])
        // The folder was still being read when the first click came.
        try await waitUntil("no first file") { controller.activeRelativePath == "a.md" }
    }

    func testTheQuestionAboutAVeryLargeFile() async throws {
        let desk = try makeGuardedDesk()
        let longName = String(repeating: "long", count: 60) + ".log"
        try makeLarge(desk.url("notes/" + longName), byteCount: 20 * 1024 * 1024)
        // A path from the command line is asked about once the window is there.
        let delegate = try launch(["--open", desk.url("notes/big.log").path], on: desk)
        let controller = try XCTUnwrap(delegate.windowController)
        let window = try XCTUnwrap(controller.window)
        XCTAssertNil(window.attachedSheet)
        try await waitUntil("no question") { window.attachedSheet != nil }
        var sheet = try XCTUnwrap(window.attachedSheet)
        let words = texts(in: sheet).joined(separator: "\n")
        let size = ByteCountFormatter.string(fromByteCount: 6 * 1024 * 1024, countStyle: .file)
        XCTAssertTrue(words.contains("Do you want to open “big.log”?"), words)
        XCTAssertTrue(words.contains("It is \(size)."), words)
        XCTAssertEqual(sheet.defaultButtonCell?.title, "Open")

        // Finder sends the same file again, and another one with a very long name.
        delegate.application(NSApplication.shared, open: [desk.url("notes/big.log")])
        delegate.application(NSApplication.shared, open: [desk.url("notes/" + longName)])
        escape(sheet)
        try await waitUntil("the second question never came") {
            self.texts(in: window.attachedSheet).contains { $0.contains("…") }
        }
        sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertLessThan(sheet.frame.height, 400)
        try click("Cancel", in: sheet)
        try await waitUntil { window.attachedSheet == nil }
        XCTAssertTrue(controller.workspaces.isEmpty)
        XCTAssertTrue(controller.editorController.textView.isEditable, "an empty window, ready for a note")

        try makeLargeText(desk.url("notes/big.log"))
        delegate.application(NSApplication.shared, open: [desk.url("notes/big.log")])
        try click("Open", in: window.attachedSheet)
        try await waitUntil("not opened") { controller.activeFileURL?.lastPathComponent == "big.log" }
        XCTAssertEqual(controller.workspaces.count, 1)
    }
}

private extension CoordinatedDocumentIOError {
    /// The coordinator can spell a path in the temporary folder in another way.
    var kind: String {
        switch self {
        case .binaryFile: "binary"
        case .largeNonMarkdownFile(_, let byteCount): "large \(byteCount)"
        default: "\(self)"
        }
    }
}
