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
            XCTAssertEqual(questions.map { Int($0.byteCount) }, [6 * 1024 * 1024], name)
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

    /// The question about unsaved edits comes first, and another app writes on meanwhile.
    func testAFileThatGrowsVeryLargeDuringTheQuestionAboutUnsavedEdits() throws {
        for answersLater in [false, true] {
            for agreesToOpen in [false, true] {
                questions = []
                agrees = agreesToOpen
                let desk = try makeGuardedDesk(["notes/small.log": "one\n"])
                desk.type("mine ")
                var answer: ((UnsavedChangesChoice) -> Void)?
                desk.controller.askAboutUnsavedChanges = { [self] _, _, completion in
                    try? makeLarge(desk.url("notes/small.log"), byteCount: limit + 1)
                    if answersLater { answer = completion } else { completion(.discard) }
                }
                try desk.controller.openFile(atRelativePath: "small.log")
                answer?(.discard)
                XCTAssertEqual(questions.map(\.byteCount), [Int64(limit + 1)])
                XCTAssertEqual(desk.openFiles, [agreesToOpen ? "small.log" : "a.md"])
                XCTAssertEqual(desk.text.hasPrefix("mine "), !agreesToOpen)
                XCTAssertEqual(desk.errors.count, 0, "\(desk.errors)")
            }
        }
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

    func testAFolderStartsWithTheOnlyFileThatCanBeShown() throws {
        let desk = try makeDesk(["notes/z.txt": "text\n"])
        for number in 0..<60 {
            try program.write(to: desk.url("notes/\(number).md"))
            try program.write(to: desk.url("notes/\(number).txt"))
        }
        try desk.controller.openWorkspace(at: desk.root)
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        XCTAssertEqual(desk.openFiles, ["z.txt"])
        XCTAssertEqual(desk.errors.count, 0)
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

    private enum Bar {
        case deleted, conflict, recovered, newer
    }

    private func newerBar(_ desk: Desk) -> NoticeBannerView {
        (desk.editor.scrollView as! GalleyEditorScrollView).newerVersionBannerView
    }

    private func bars(_ desk: Desk) -> [Bar] {
        let scrollView = desk.editor.scrollView as! GalleyEditorScrollView
        let all: [(bar: Bar, view: NSView)] = [
            (.deleted, scrollView.fileDeletedBannerView), (.conflict, scrollView.conflictBannerView),
            (.recovered, scrollView.recoveryBannerView), (.newer, scrollView.newerVersionBannerView)
        ]
        return all.filter { !$0.view.isHidden }.map(\.bar)
    }

    private func waitFor(_ expected: [Bar], on desk: Desk, _ what: String = "", line: UInt = #line) async throws {
        try await waitUntil("\(what) \(bars(desk))", line: line) { self.bars(desk) == expected }
    }

    /// Longer than the watcher needs, and than Galley looks for a file that is gone.
    private func letItDecide() async throws {
        try await Task.sleep(for: .milliseconds(900))
    }

    private func append(_ text: String, to path: String, on desk: Desk) throws {
        let file = try FileHandle(forWritingTo: desk.url(path))
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: Data(text.utf8))
    }

    private func start(of url: URL) -> String? {
        let file = try? FileHandle(forReadingFrom: url)
        defer { try? file?.close() }
        return (try? file?.read(upToCount: 4)).map { String(decoding: $0, as: UTF8.self) }
    }

    private func openWatched(_ path: String, alone: Bool = false, on desk: Desk) async throws {
        answerQuestions(of: desk)
        if alone {
            try desk.controller.openStandaloneFile(at: desk.url(path), allowsLargeFile: true)
        } else {
            try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url(path), allowsLargeFile: true)
        }
        try await letTheWatchersStart(desk)
    }

    /// Its size is fine when Galley opens it, and another app is still writing.
    func testALogThatGrowsVeryLargeWhileItIsReadIsNotLoaded() async throws {
        let desk = try makeDesk(["notes/a.log": ""])
        let url = desk.url("notes/a.log")
        let line = Data((String(repeating: "word ", count: 2_000) + "\n").utf8)
        var start = Data()
        while start.count + line.count <= limit { start.append(line) }
        // To open it, and to load it again after a change.
        let readers: [(String, (Bool) async throws -> DocumentSnapshot)] = [
            ("open", { try GalleyEditorController.read(url, allowsLargeFile: $0) }),
            ("reload", { try await CoordinatedDocumentIO().load(url: url, track: false, allowsLargeFile: $0) })
        ]
        for (name, read) in readers {
            for round in 0..<80 {
                try start.write(to: url)
                let writer = Task.detached {
                    let file = try FileHandle(forWritingTo: url)
                    defer { try? file.close() }
                    try file.seekToEnd()
                    usleep(UInt32(round % 40 * 50))
                    for _ in 0..<20 { try file.write(contentsOf: line) }
                }
                do {
                    let length = try await read(false).text.utf8.count
                    XCTAssertLessThanOrEqual(length, limit, "\(name), round \(round)")
                } catch CoordinatedDocumentIOError.largeNonMarkdownFile {
                    // It was seen in time.
                }
                try await writer.value
            }
            let length = try await read(true).text.utf8.count
            XCTAssertGreaterThan(length, limit, name)
        }
    }

    func testTheQuestionNamesTheSizeOfAFileThatGrewWhileItWasRead() async throws {
        let desk = try makeDesk(["notes/a.log": ""])
        let url = desk.url("notes/a.log")
        let start = Data(repeating: 0x61, count: limit)
        let size = Int64(limit + 3 * 1024 * 1024)
        var questions = 0
        for round in 0..<40 {
            try start.write(to: url)
            let writer = Task.detached {
                usleep(UInt32(round * 50))
                truncate(url.path, off_t(size))
            }
            do {
                _ = try GalleyEditorController.read(url)
            } catch CoordinatedDocumentIOError.largeNonMarkdownFile(_, let byteCount) {
                XCTAssertEqual(byteCount, size, "round \(round)")
                questions += 1
            }
            _ = await writer.value
        }
        XCTAssertGreaterThan(questions, 0)
    }

    func testALogThatGrowsVeryLargeSaysThatThePageIsOld() async throws {
        for alone in [false, true] {
            let desk = try makeDesk(["notes/a.log": "one\n"], watches: true)
            try await openWatched("notes/a.log", alone: alone, on: desk)
            try makeLargeText(desk.url("notes/a.log"))
            try await waitFor([.newer], on: desk, "no sign")
            XCTAssertEqual(desk.text, "one\n")
            let bar = newerBar(desk)
            XCTAssertEqual(bar.label.stringValue, "This file has changed, and the page shows the version from before.")
            XCTAssertEqual(bar.accessibilityLabel(), bar.label.stringValue)
            XCTAssertEqual(bar.buttons.map(\.title), ["Reload from Disk"])

            try XCTUnwrap(bar.buttons.first).performClick(nil)
            try await waitFor([], on: desk, "not reloaded")
            XCTAssertGreaterThan(desk.editor.textView.galleyTextStorage.length, limit)
            XCTAssertFalse(desk.controller.isDocumentDirty)

            try append("another line\n", to: "notes/a.log", on: desk)
            try await waitFor([.newer], on: desk, "a very large file that was opened goes old too")
            XCTAssertFalse(desk.text.hasSuffix("another line\n"))
            XCTAssertEqual(truncate(desk.url("notes/a.log").path, off_t(desk.text.utf8.count)), 0)
            try await waitFor([], on: desk, "the page has the newest version again")
            XCTAssertEqual(questions, [])
            XCTAssertEqual(desk.errors.count, 0)
        }
    }

    /// The disk answers after Save As, or the user does.
    func testAYesAboutTheFileThatSaveAsLeftReloadsNothing() async throws {
        for isDiskSlow in [true, false] {
            let desk = try makeDesk(["notes/a.txt": "old\n"], watches: true)
            try await openWatched("notes/a.txt", on: desk)
            desk.type("mine ")
            try Data(repeating: 0x61, count: limit + 1).write(to: desk.url("notes/a.txt"))
            try await waitUntil("no bar") { desk.editor.conflictBannerState.isVisible }
            var answers: [(Bool) -> Void] = []
            desk.controller.askAboutLargeFile = { _, _, completion in answers.append(completion) }
            let disk = isDiskSlow ? makeSlow(desk.url("notes/a.txt")) : nil
            desk.editor.conflictBannerView.reloadButton.performClick(nil)
            try await waitUntil("no reload") { disk?.isHoldingASave ?? !answers.isEmpty }
            saveCopy(desk, to: "x.txt")
            try await waitUntil("no Save As") { desk.editor.currentFileURL == desk.url("x.txt") }
            desk.type("later ")
            disk?.letGo()
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(answers.count, isDiskSlow ? 0 : 1)
            answers.forEach { $0(true) }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(desk.text, "later mine old\n", "slow disk: \(isDiskSlow)")
            XCTAssertTrue(desk.controller.isDocumentDirty)
            XCTAssertEqual(desk.errors.count, 0)
        }
    }

    func testAnOpenFileThatBecomesAProgramKeepsItsText() async throws {
        let desk = try makeDesk(["notes/a.txt": "one\n"], watches: true)
        try await openWatched("notes/a.txt", on: desk)
        try program.write(to: desk.url("notes/a.txt"))
        try await waitFor([.newer], on: desk)
        XCTAssertEqual(desk.errors.count, 0)

        try XCTUnwrap(newerBar(desk).buttons.first).performClick(nil)
        try await waitUntil("no refusal") { !desk.errors.isEmpty }
        XCTAssertEqual(reasons(desk), [.notText])
        XCTAssertEqual(desk.text, "one\n")
        XCTAssertEqual(bars(desk), [.newer])

        desk.errors = []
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
        try await letItDecide()
        XCTAssertEqual(bars(desk), [.newer], "there is no other text to choose")

        try Data("one\n".utf8).write(to: desk.url("notes/a.txt"))
        try await waitFor([], on: desk, "the file is what it was")
        try program.write(to: desk.url("notes/a.txt"))
        try await waitFor([.newer], on: desk)
        try Data("theirs\n".utf8).write(to: desk.url("notes/a.txt"))
        try await waitFor([.conflict], on: desk, "text again")
        XCTAssertEqual(desk.text, "mine one\n")
    }

    func testAnOpenFileThatBecomesVeryLargeKeepsItsText() async throws {
        for typesFirst in [false, true] {
            let desk = try makeDesk(["notes/a.log": "one\n"], watches: true)
            try await openWatched("notes/a.log", on: desk)
            if typesFirst {
                desk.type("mine ")
            }
            try makeLarge(desk.url("notes/a.log"))
            if !typesFirst {
                try await waitFor([.newer], on: desk)
                desk.press("s")
                try await waitForSaves(desk)
                XCTAssertEqual(
                    (desk.errors.first as? SaveFailure)?.reason, .other("Another app changed the file, and it is very large now")
                )
                XCTAssertEqual(desk.text, "one\n", "a save puts no large file on the page")
                XCTAssertEqual(bars(desk), [.newer])
                desk.errors = []
                desk.type("mine ")
            }
            try await waitFor([.conflict], on: desk, "two versions")
            XCTAssertTrue(desk.controller.hasDocumentConflict)
            try append("more\n", to: "notes/a.log", on: desk)
            try await letItDecide()
            XCTAssertEqual(bars(desk), [.conflict])
            XCTAssertEqual(desk.text, "mine one\n")
            XCTAssertEqual(questions, [])

            desk.coordinator.reloadFromDisk(nil)
            try await waitUntil("a reload asks too") { self.questions.count == 1 }
            XCTAssertEqual(desk.text, "mine one\n")
            questions = []

            desk.editor.keepMyEdits()
            desk.press("s")
            try await waitForSaves(desk)
            if desk.controller.hasDocumentConflict {
                // The version that came while the bar was up has to be known too.
                XCTAssertEqual((desk.errors.first as? SaveFailure)?.reason, .changedOnDisk)
                desk.editor.keepMyEdits()
                desk.press("s")
                try await waitForSaves(desk)
            }
            XCTAssertEqual(try desk.contents("notes/a.log"), "mine one\n")
            try await letItDecide()
            XCTAssertEqual(bars(desk), [])
        }
    }

    func testTheBarBelongsToItsFile() async throws {
        for warmCapacity in [6, 1] {
            let desk = try makeDesk(
                ["notes/a.log": "one\n", "notes/b.md": "b\n", "c.md": "c\n"], warmCapacity: warmCapacity, watches: true
            )
            try await openWatched("c.md", alone: true, on: desk)
            try await openWatched("notes/a.log", on: desk)
            try makeLargeText(desk.url("notes/a.log"))
            try await waitFor([.newer], on: desk)

            desk.press("1")
            XCTAssertEqual(bars(desk), [])
            desk.press("2")
            XCTAssertEqual(desk.text, "one\n")
            try await waitFor([.newer], on: desk, "\(warmCapacity) warm")
            try desk.controller.openFile(atRelativePath: "b.md")
            try await letItDecide()
            XCTAssertEqual(bars(desk), [], "another file")

            // It happens while the Workspace is away.
            try Data("one\n".utf8).write(to: desk.url("notes/a.log"))
            try desk.controller.openFile(atRelativePath: "a.log")
            try await letTheWatchersStart(desk)
            desk.press("1")
            try makeLargeText(desk.url("notes/a.log"))
            try await letItDecide()
            desk.press("2")
            try await waitFor([.newer], on: desk, "\(warmCapacity) warm")

            try FileManager.default.removeItem(at: desk.url("notes/a.log"))
            try await waitFor([.deleted], on: desk)
            try makeLargeText(desk.url("notes/a.log"))
            try await waitFor([.newer], on: desk, "it came back, and it isn’t what the page shows")
            XCTAssertEqual(desk.errors.count, 0)
            XCTAssertEqual(questions, [])
        }
    }

    func testAVeryLargeFileThatOnlyGalleyChangesStaysQuiet() async throws {
        for warmCapacity in [6, 1] {
            // The first save is in the file long before Galley hears that it has ended.
            let gate = DispatchSemaphore(value: 0)
            let io = CoordinatedDocumentIO(flush: { _ in
                gate.wait()
                gate.signal()
            })
            let desk = try makeDesk(["c.md": "c\n"], warmCapacity: warmCapacity, watches: true, documentIO: io)
            try makeLargeText(desk.url("notes/big.log"))
            try await openWatched("c.md", alone: true, on: desk)
            try await openWatched("notes/big.log", on: desk)
            let editor = desk.editor
            var shown: Set<String> = []
            let watch = Task { @MainActor in
                while !Task.isCancelled {
                    let scrollView = editor.scrollView as! GalleyEditorScrollView
                    if !scrollView.newerVersionBannerView.isHidden { shown.insert("newer") }
                    if !scrollView.conflictBannerView.isHidden { shown.insert("conflict") }
                    if !scrollView.fileDeletedBannerView.isHidden { shown.insert("deleted") }
                    try? await Task.sleep(for: .milliseconds(5))
                }
            }
            defer { watch.cancel() }

            desk.type("mine ")
            desk.press("s")
            try await waitUntil("never written") { self.start(of: desk.url("notes/big.log")) == "mine" }
            desk.type("more ")
            // News from before the save can be so late that the disk has the new version and the page doesn't know it.
            desk.editor.lookForNewerVersion()
            try await letItDecide()
            XCTAssertTrue(desk.controller.workspaces.contains(where: \.isBeingSaved))
            XCTAssertEqual(bars(desk), [])
            gate.signal()
            try await waitForSaves(desk)
            desk.press("s")
            try await waitForSaves(desk)
            try await letItDecide()
            XCTAssertFalse(desk.controller.isDocumentDirty)

            XCTAssertEqual(rename(desk.url("notes/big.log").path, desk.url("notes/new.log").path), 0)
            try await waitUntil("not followed") { desk.controller.activeFileURL == desk.url("notes/new.log") }
            XCTAssertEqual(utimes(desk.url("notes/new.log").path, nil), 0)
            try await letItDecide()

            desk.press("1")
            XCTAssertEqual(utimes(desk.url("notes/new.log").path, nil), 0)
            try await letItDecide()
            desk.press("2")
            try await letItDecide()
            XCTAssertTrue(desk.text.hasPrefix("more mine word"))
            XCTAssertEqual(shown, [], "\(warmCapacity) warm")
            XCTAssertEqual(bars(desk), [])
            XCTAssertEqual(questions, [])
            XCTAssertEqual(desk.errors.count, 0, "\(desk.errors)")

            desk.type("last ")
            desk.press("s")
            try await waitForSaves(desk)
            XCTAssertTrue(try desk.contents("notes/new.log").hasPrefix("last more mine word"))
        }
    }

    func testAVeryLargeFileInTwoWorkspaces() async throws {
        let desk = try makeDesk(watches: true)
        try makeLargeText(desk.url("notes/big.log"))
        try await openWatched("notes/big.log", alone: true, on: desk)
        try await openWatched("notes/big.log", on: desk)
        desk.type("mine ")
        desk.press("s")
        try await waitForSaves(desk)
        try await letItDecide()
        XCTAssertEqual(bars(desk), [])
        desk.press("1")
        try await waitFor([.newer], on: desk, "saved in the other one")
        XCTAssertFalse(newerBar(desk).label.stringValue.contains("Another app"))
        try XCTUnwrap(newerBar(desk).buttons.first).performClick(nil)
        try await waitFor([], on: desk)
        XCTAssertTrue(desk.text.hasPrefix("mine "))
        XCTAssertEqual(questions, [])
        XCTAssertEqual(desk.errors.count, 0)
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

            let next = try makeDesk(watches: true, recovery: RecoveryStore(folderURL: folder))
            answerQuestions(of: next)
            try next.controller.restoreSession()
            XCTAssertEqual(next.text, "mine one\n")
            XCTAssertTrue(next.controller.missingView.isHidden)
            XCTAssertTrue(next.controller.isDocumentDirty)
            try await waitFor(isProgram ? [.recovered] : [.conflict], on: next)
            if isProgram {
                let bar = (next.editor.scrollView as! GalleyEditorScrollView).recoveryBannerView
                bar.buttons.first { $0.title == "Keep" }?.performClick(nil)
                try await waitFor([.newer], on: next)
            }
            XCTAssertEqual(next.text, "mine one\n")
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

    func testFinderGetsTheQuestionWhileTheWindowIsAway() async throws {
        let desk = try makeGuardedDesk()
        let delegate = try launch(["--open", desk.url("notes/a.md").path], on: desk)
        let controller = try XCTUnwrap(delegate.windowController)
        let window = try XCTUnwrap(controller.window)
        let ways: [(name: String, leave: () -> Void)] = [
            ("in the Dock", { window.miniaturize(nil) }),
            ("hidden app", { NSApplication.shared.hide(nil) })
        ]
        for way in ways {
            way.leave()
            try await waitUntil("\(way.name): still there") { !window.isVisible }
            delegate.application(NSApplication.shared, open: [desk.url("notes/big.log")])
            try await waitUntil("\(way.name): no question") { window.attachedSheet != nil }
            try await waitUntil("\(way.name): not back") { window.isVisible && !window.isMiniaturized }
            try click("Cancel", in: window.attachedSheet)
            try await waitUntil { window.attachedSheet == nil }
            XCTAssertEqual(controller.activeFileURL?.lastPathComponent, "a.md", way.name)
        }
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
