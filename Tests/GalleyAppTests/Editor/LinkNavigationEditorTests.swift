import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
final class LinkNavigationEditorTests: XCTestCase {
    @MainActor
    private final class Browser {
        let root: URL
        let controller: MainWindowController
        var errors: [LinkFollowError] = []
        var openedURLs: [URL] = []
        var questions: [String?] = []
        var answer: UnsavedChangesChoice = .cancel
        var editor: GalleyEditorController { controller.editorController }
        var text: String { editor.textView.galleyTextStorage.string }

        init(files: [String: String]) throws {
            _ = NSApplication.shared
            let base = FileManager.default.temporaryDirectory
                .appendingPathComponent("galley-links-\(UUID().uuidString)", isDirectory: true)
            root = base.appendingPathComponent("work space", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for (path, text) in files {
                let url = root.appendingPathComponent(path).standardizedFileURL
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url)
            }
            controller = MainWindowController(
                contentRect: NSRect(x: 0, y: 0, width: 1_200, height: 760),
                autoWatchFiles: false,
                sessionStore: SessionStore(fileURL: base.appendingPathComponent("session.json"))
            )
            controller.onError = { [unowned self] in errors.append($0 as! LinkFollowError) }
            controller.openExternalURL = { [unowned self] in
                openedURLs.append($0)
                return $0.scheme != "nobody"
            }
            controller.askAboutUnsavedChanges = { [unowned self] _, fileName, completion in
                questions.append(fileName)
                completion(answer)
            }
            _ = try controller.openWorkspace(at: root)
        }

        func open(_ path: String) throws {
            try controller.openFile(at: root.appendingPathComponent(path))
        }

        /// Puts the caret in the link with this source text and presses Follow Link.
        func follow(_ source: String) {
            let range = (text as NSString).range(of: source)
            precondition(range.location != NSNotFound, "'\(source)' is not in the text")
            editor.setSelection(NSRange(location: range.location + 1, length: 0))
            editor.textView.followLink(nil)
        }

        func type(_ text: String) {
            editor.setSelection(NSRange(location: 0, length: 0))
            editor.textView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }

        func contents(of path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }

        /// Where the caret is, as the open file and the text of its line.
        var place: String {
            let line = (text as NSString).substring(
                with: (text as NSString).lineRange(for: NSRange(location: editor.textView.selectedRange().location, length: 0))
            )
            return "\(controller.activeFileURL?.lastPathComponent ?? "-") \(line.trimmingCharacters(in: .newlines))"
        }

        func close() {
            controller.shutdownWorkspaces()
            controller.close()
            try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
        }
    }

    private func makeBrowser(_ files: [String: String]) throws -> Browser {
        let browser = try Browser(files: files)
        addTeardownBlock { @MainActor in browser.close() }
        return browser
    }

    /// The unsaved changes answer is handled in a task on the main actor.
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }

    func testLinksLandOnTheirFileAndHeading() throws {
        let target = "# Target\n\n## Setup\n\ntext\n\n## Setup\n\n## Größe & Co.\n"
        let browser = try makeBrowser([
            "docs/index.md": """
            # Index

            [a](target.md) [b](<../my notes/a b.md#setup-1>) [c](../my%20notes/a%20b.md "Title")
            [d](#details) [e](#) [f](/docs/target.md#gr%C3%B6%C3%9Fe--co) [g][ref] [h](index.md#details)
            [i](./../docs/./target.md#Setup)

            ## Details

            [ref]: target.md#setup
            """,
            "docs/target.md": target,
            "my notes/a b.md": target
        ])
        for (link, place) in [
            ("[a]", "target.md # Target"),
            ("[b]", "a b.md ## Setup"),
            ("[c]", "a b.md # Target"),
            ("[d]", "index.md ## Details"),
            ("[e]", "index.md # Index"),
            ("[f]", "target.md ## Größe & Co."),
            ("[g][ref]", "target.md ## Setup"),
            ("[h]", "index.md ## Details"),
            ("[i]", "target.md ## Setup")
        ] {
            try browser.open("docs/index.md")
            browser.follow(link)
            XCTAssertEqual(browser.place, place, link)
            if link == "[b]" {
                XCTAssertGreaterThan(
                    browser.editor.textView.selectedRange().location,
                    (target as NSString).range(of: "text").location,
                    "setup-1 is the second Setup"
                )
            }
        }
        XCTAssertEqual(browser.errors, [])
        XCTAssertEqual(browser.openedURLs, [])
        XCTAssertEqual(browser.questions, [])
    }

    func testLinksThatLeadNowhereReportWhyAndKeepTheDocument() throws {
        let browser = try makeBrowser([
            "a.md": "# A\n\n[m](gone.md#x) [f](docs) [b](b.bin) [h](#nope) [i](docs/t.md#nope) [s](nobody:thing) [e](empty.md)\n",
            "docs/t.md": "# T\n",
            "b.bin": "PNG\0data",
            "empty.md": ""
        ])
        try browser.open("a.md")
        for link in ["[m]", "[f]", "[b]", "[h]", "[s]"] {
            browser.follow(link)
            XCTAssertEqual(browser.controller.activeFileURL?.lastPathComponent, "a.md", link)
        }
        browser.follow("[i]")
        XCTAssertEqual(browser.place, "t.md # T")
        XCTAssertEqual(browser.errors, [
            .missingFile(path: "gone.md"),
            .folder(path: "docs"),
            .notText(path: "b.bin"),
            .missingHeading(anchor: "nope", fileName: "a.md"),
            .cannotOpen(URL(string: "nobody:thing")!),
            .missingHeading(anchor: "nope", fileName: "t.md")
        ])
        for error in browser.errors {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        try browser.open("a.md")
        browser.follow("[e]")
        XCTAssertEqual(browser.place, "empty.md ")
        XCTAssertEqual(browser.errors.count, 6)
    }

    func testOnlyURLsWithASchemeLeaveGalley() throws {
        let browser = try makeBrowser([
            "a.md": "<https://example.com/x?y=1> [m](mailto:a@example.com) <b@example.com> [r](b.md) [w](www.example.com)\n",
            "b.md": "# B\n"
        ])
        try browser.open("a.md")
        for link in ["https://example", "[m]", "b@example.com", "[w]"] {
            browser.follow(link)
        }
        browser.follow("[r]")
        XCTAssertEqual(browser.place, "b.md # B")
        XCTAssertEqual(
            browser.openedURLs.map(\.absoluteString),
            ["https://example.com/x?y=1", "mailto:a@example.com", "mailto:b@example.com"]
        )
        XCTAssertEqual(browser.errors, [.missingFile(path: "www.example.com")])
    }

    func testAFileURLOpensInGalley() throws {
        let browser = try makeBrowser(["a.md": "# A\n", "b c.md": "# B\n\n## Two\n"])
        let url = browser.root.appendingPathComponent("b c.md")
        try Data("[f](\(url.absoluteString)#two)\n".utf8).write(to: browser.root.appendingPathComponent("a.md"))
        try browser.open("a.md")
        browser.follow("[f]")
        XCTAssertEqual(browser.place, "b c.md ## Two")
        XCTAssertEqual(browser.openedURLs, [])
    }

    func testAnUnsavedDocumentHasNoFolderToReadLinksFrom() {
        XCTAssertThrowsError(try LinkedFile.locate(path: "a.md", from: nil, workspaceRoot: nil)) {
            XCTAssertEqual($0 as? LinkFollowError, .noBaseFolder(path: "a.md"))
        }
    }

    // MARK: Unsaved edits

    private let linked = ["a.md": "[b](b.md#two) [self](#end)\n\n# End\n", "b.md": "# B\n\n## Two\n"]

    func testCancelKeepsTheEditsAndTheirUndo() async throws {
        let browser = try makeBrowser(linked)
        try browser.open("a.md")
        browser.type("edit ")
        browser.follow("[b]")
        try browser.open("b.md")
        try browser.controller.openFile(atRelativePath: "b.md")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(browser.questions, ["a.md", "a.md", "a.md"], "the link, the sidebar and Quick Switcher all ask")
        XCTAssertEqual(browser.controller.activeFileURL?.lastPathComponent, "a.md")
        XCTAssertEqual(browser.text, "edit " + linked["a.md"]!)
        XCTAssertEqual(try browser.contents(of: "a.md"), linked["a.md"])
        browser.editor.textView.undoManager!.undo()
        XCTAssertEqual(browser.text, linked["a.md"])
    }

    func testSaveWritesTheEditsAndThenFollows() async throws {
        let browser = try makeBrowser(linked)
        try browser.open("a.md")
        browser.type("edit ")
        browser.answer = .save
        browser.follow("[b]")
        try await waitUntil { browser.place == "b.md ## Two" }
        XCTAssertEqual(try browser.contents(of: "a.md"), "edit " + linked["a.md"]!)
        XCTAssertFalse(browser.controller.isDocumentDirty)
    }

    func testDontSaveFollowsAndLeavesTheFileAlone() async throws {
        let browser = try makeBrowser(linked)
        try browser.open("a.md")
        browser.type("edit ")
        browser.answer = .discard
        browser.follow("[b]")
        try await waitUntil { browser.place == "b.md ## Two" }
        XCTAssertEqual(try browser.contents(of: "a.md"), linked["a.md"])
        XCTAssertEqual(try browser.contents(of: "b.md"), linked["b.md"])
    }

    func testTypingWhileTheFileIsBeingSavedAsksAgain() async throws {
        let browser = try makeBrowser(linked)
        try browser.open("a.md")
        browser.type("edit ")
        browser.answer = .save
        let markSaved = browser.editor.onSyncStateChange
        browser.editor.onSyncStateChange = { state in
            markSaved?(state)
            if state?.isDirty == false, browser.questions.count == 1 {
                browser.answer = .cancel
                browser.type("more ")
            }
        }
        browser.follow("[b]")
        try await waitUntil { browser.questions.count == 2 }
        XCTAssertEqual(browser.text, "more edit " + linked["a.md"]!)
        XCTAssertEqual(browser.controller.activeFileURL?.lastPathComponent, "a.md")
        XCTAssertEqual(try browser.contents(of: "a.md"), "edit " + linked["a.md"]!)
    }

    func testTextThatWasNeverSavedIsNotReplacedWithoutAsking() async throws {
        let browser = try makeBrowser([:])
        XCTAssertNil(browser.controller.activeFileURL)
        browser.type("[b](b.md#two) typed before any file was open")
        try Data(linked["b.md"]!.utf8).write(to: browser.root.appendingPathComponent("b.md"))
        browser.follow("[b]")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(browser.questions, [nil])
        XCTAssertEqual(browser.text, "[b](b.md#two) typed before any file was open")

        browser.answer = .discard
        browser.follow("[b]")
        try await waitUntil { browser.place == "b.md ## Two" }
    }

    func testAFailedSaveKeepsTheEditsOnScreen() async throws {
        let browser = try makeBrowser(linked)
        var saveErrors: [Error] = []
        browser.controller.onError = { saveErrors.append($0) }
        try browser.open("a.md")
        browser.type("edit ")
        browser.answer = .save
        let folder = browser.root.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        browser.follow("[b]")
        try await waitUntil { !saveErrors.isEmpty }
        XCTAssertEqual(browser.controller.activeFileURL?.lastPathComponent, "a.md")
        XCTAssertEqual(browser.text, "edit " + linked["a.md"]!)
        XCTAssertTrue(browser.controller.isDocumentDirty)
    }

    func testFollowingALinkInsideADirtyDocumentDoesNotAsk() throws {
        let browser = try makeBrowser(linked)
        try browser.open("a.md")
        browser.type("edit ")
        browser.follow("[self]")
        XCTAssertEqual(browser.place, "a.md # End")
        try browser.open("a.md")
        XCTAssertEqual(browser.text, "edit " + linked["a.md"]!)
        XCTAssertEqual(browser.questions, [])
        XCTAssertTrue(browser.controller.isDocumentDirty)
    }
}
