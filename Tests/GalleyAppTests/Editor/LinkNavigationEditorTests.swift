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
        var linkQuestions: [String] = []
        var agreesToLinks = false
        var answer: UnsavedChangesChoice = .cancel
        var editor: GalleyEditorController { controller.editorController }
        var text: String { editor.textView.galleyTextStorage.string }

        init(files: [String: String]) throws {
            TestApplication.start()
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
            controller.nameOfAppOpening = { $0.scheme == "nobody" ? nil : "Some App" }
            controller.askAboutExternalLink = { [unowned self] _, question, appName, completion in
                linkQuestions.append("\(question.address) in \(appName), not \(question.falseHost ?? "-")")
                completion(agreesToLinks)
            }
            controller.askAboutUnsavedChanges = { [unowned self] _, question, completion in
                questions.append(question.fileName)
                completion(answer)
            }
            _ = try controller.openWorkspace(at: root)
        }

        func open(_ path: String) throws {
            try controller.openFile(at: root.appendingPathComponent(path))
        }

        func follow(_ source: String, line: UInt = #line) {
            let range = (text as NSString).range(of: source)
            guard range.location != NSNotFound else {
                return XCTFail("'\(source)' is not in the text", line: line)
            }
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

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() {
                return
            }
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
            // Names no heading, so it goes back to where [b] left the file.
            ("[c]", "a b.md ## Setup"),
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
            "a.md": "# A\n\n[m](gone.md#x) [f](docs) [h](#nope) [i](docs/t.md#nope) [s](nobody:thing) [e](empty.md)\n",
            "docs/t.md": "# T\n",
            "empty.md": ""
        ])
        try browser.open("a.md")
        for link in ["[m]", "[f]", "[h]", "[s]"] {
            browser.follow(link)
            XCTAssertEqual(browser.controller.activeFileURL?.lastPathComponent, "a.md", link)
        }
        browser.follow("[i]")
        XCTAssertEqual(browser.place, "t.md # T")
        XCTAssertEqual(browser.errors, [
            .missingFile(path: "gone.md"),
            .folder(path: "docs"),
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
        XCTAssertEqual(browser.errors.count, 5)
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

    func testLinksToOtherAppsAndDisguisedLinksAskBeforeTheyOpen() throws {
        let browser = try makeBrowser(["a.md": """
        [safe](https://example.com) [https://apple.com](https://evil.example) [share](smb://host/share) \
        [run](shortcuts://run-shortcut?name=x) [term][t] [https://apple.com](b.md)

        [t]: ssh://host
        """, "b.md": "# B\n"])
        let asking = [
            ("[https://apple.com](https", "https://evil.example in Some App, not apple.com"),
            ("[share]", "smb://host/share in Some App, not -"),
            ("[run]", "shortcuts://run-shortcut?name=x in Some App, not -"),
            ("[term]", "ssh://host in Some App, not -")
        ]
        try browser.open("a.md")
        for agrees in [false, true] {
            browser.agreesToLinks = agrees
            browser.linkQuestions = []
            for (link, _) in asking {
                browser.follow(link)
            }
            XCTAssertEqual(browser.linkQuestions, asking.map(\.1))
            XCTAssertEqual(browser.openedURLs.count, agrees ? asking.count : 0)
        }
        XCTAssertEqual(browser.openedURLs.map(\.scheme), ["https", "smb", "shortcuts", "ssh"])
        browser.linkQuestions = []
        browser.follow("[safe]")
        XCTAssertEqual(browser.openedURLs.last?.absoluteString, "https://example.com")
        browser.follow("[https://apple.com](b.md)")
        XCTAssertEqual(browser.place, "b.md # B", "a file in Galley needs no question")
        XCTAssertEqual(browser.linkQuestions, [])
        XCTAssertEqual(browser.errors, [])
    }

    func testTheLinkQuestionOnScreen() async throws {
        let browser = try makeBrowser(["a.md": "[share](smb://host/share) [apple.com](https://evil.example/login)\n"])
        browser.controller.askAboutExternalLink = ExternalLinkPrompt.showSheet
        let window = browser.controller.window!
        window.orderBack(nil)
        try browser.open("a.md")
        func ask(_ link: String) throws -> NSWindow {
            browser.openedURLs = []
            browser.follow(link)
            return try XCTUnwrap(window.attachedSheet, link)
        }
        func pressEscape(in sheet: NSWindow) {
            sheet.sendEvent(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: sheet.windowNumber, context: nil, characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
            )!)
        }
        let share = "Open “smb://host/share” in Some App?"
        let disguised = ["This link doesn’t go to apple.com.", "Open “https://evil.example/login” in Some App?"]
        for (link, texts, buttonForReturn) in [("[share]", [share], "Open"), ("[apple.com]", disguised, "Cancel")] {
            for (button, opens) in [("Cancel", false), ("Open", true)] {
                let sheet = try ask(link)
                XCTAssertTrue(Set(self.texts(in: sheet)).isSuperset(of: texts), "\(self.texts(in: sheet))")
                try click(button, in: sheet)
                try await waitUntil { window.attachedSheet == nil }
                XCTAssertEqual(browser.openedURLs.count, opens ? 1 : 0, "\(link) \(button)")
            }
            let sheet = try ask(link)
            // Return presses this one, but not in a test, where the app is never active.
            XCTAssertEqual(sheet.defaultButtonCell?.title, buttonForReturn, link)
            pressEscape(in: sheet)
            try await waitUntil { window.attachedSheet == nil }
            XCTAssertEqual(browser.openedURLs.count, 0, "\(link) Escape")
        }

        let sheet = try ask("[share]")
        browser.follow("[apple.com]")
        XCTAssertEqual(window.sheets, [sheet], "one question at a time")
        try click("Cancel", in: sheet)
        try await waitUntil { window.attachedSheet == nil }
        XCTAssertEqual(browser.openedURLs, [])
    }

    private func texts(in sheet: NSWindow) -> [String] {
        func texts(under view: NSView) -> [String] {
            ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts)
        }
        return sheet.contentView.map(texts) ?? []
    }

    func testTheTipSaysWhereALinkLeads() throws {
        let browser = try makeBrowser(["docs/a.md": "# A\n", "top.md": "# T\n"])
        try browser.open("docs/a.md")
        let root = (browser.root.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        let folder = root.hasSuffix("/") ? String(root.dropLast()) : root
        for (destination, address) in [
            ("https://example.com/a?b#c", "https://example.com/a?b#c"),
            ("//example.com", "https://example.com"),
            ("https:\\\\example.com/a", "https://example.com/a"),
            ("smb://host/share", "smb://host/share"),
            ("b%20c.md#two", folder + "/docs/b c.md#two"),
            ("../gone.md", folder + "/gone.md"),
            ("/top.md", folder + "/top.md"),
            ("/etc/hosts", "/etc/hosts"),
            ("file:///etc/hosts#x", "/etc/hosts#x"),
            ("#caf%C3%A9", "#café"),
            ("#", "#"),
            ("x%E2%80%AEgpj.md", folder + "/docs/x%E2%80%AEgpj.md")
        ] {
            let target = try XCTUnwrap(LinkTargetResolver.target(forDestination: destination))
            XCTAssertEqual(browser.controller.address(of: target), address, destination)
        }
        let long = browser.controller.address(of: .relativeFile(path: String(repeating: "folder/", count: 100) + "end.md", anchor: nil))
        XCTAssertEqual(long.count, 300)
        XCTAssertTrue(long.hasSuffix("/end.md"))
    }

    func testTheAddressThatTheTipShowsIsTheOneThatOpens() throws {
        let browser = try makeBrowser(["a.md": "[docs](https:///evil.example/x)\n"])
        try browser.open("a.md")
        browser.follow("[docs]")
        XCTAssertEqual(browser.openedURLs.map(\.absoluteString), ["https://evil.example/x"])
        let target = try XCTUnwrap(LinkTargetResolver.target(forDestination: "https:///evil.example/x"))
        XCTAssertEqual(browser.controller.address(of: target), "https://evil.example/x")
    }

    func testAFileURLOpensInGalley() throws {
        let browser = try makeBrowser(["a.md": "# A\n", "b c.md": "# B\n\n## Two\n", "d.md": "# D\n"])
        let url = browser.root.appendingPathComponent("b c.md")
        try Data("[f](\(url.absoluteString)#two)\n".utf8).write(to: browser.root.appendingPathComponent("d.md"))
        try browser.open("d.md")
        browser.follow("[f]")
        XCTAssertEqual(browser.place, "b c.md ## Two")
        XCTAssertEqual(browser.openedURLs, [])
    }

    func testAPipeIsNotOpened() throws {
        let browser = try makeBrowser(["a.md": "# A\n"])
        let pipe = browser.root.appendingPathComponent("pipe.md")
        XCTAssertEqual(mkfifo(pipe.path(percentEncoded: false), 0o644), 0)
        let document = browser.root.appendingPathComponent("a.md")
        let answered = expectation(description: "answers without waiting for a writer")
        Thread.detachNewThread {
            do {
                let url = try LinkedFile.locate(path: "pipe.md", from: document, workspaceRoot: nil)
                try TextFileCheck.check(url, allowsLargeFile: false)
                XCTFail("opened \(url)")
            } catch CoordinatedDocumentIOError.notRegularFile {
                // What the sidebar and Finder say too.
            } catch {
                XCTFail("\(error)")
            }
            answered.fulfill()
        }
        wait(for: [answered], timeout: 1)
    }

    func testTheDefaultOpenerHandsAURLToTheAppThatTakesIt() throws {
        let browser = try makeBrowser(["a.md": "[w](https://example.com/x)\n"])
        browser.controller.openExternalURL = MainWindowController(autoWatchFiles: false).openExternalURL
        try browser.open("a.md")

        let safari = URL(fileURLWithPath: "/Applications/Safari.app")
        XCTAssertEqual(
            withLaunchServices(handler: safari) { browser.follow("[w]") }.map(\.absoluteString),
            ["https://example.com/x"]
        )
        XCTAssertEqual(browser.errors, [])

        XCTAssertEqual(withLaunchServices(handler: nil) { browser.follow("[w]") }, [])
        XCTAssertEqual(browser.errors, [.cannotOpen(URL(string: "https://example.com/x")!)])
    }

    /// Replaces the two `NSWorkspace` methods while `body` runs, so nothing really opens.
    /// Returns the URLs that would have.
    private func withLaunchServices(handler: URL?, _ body: () -> Void) -> [URL] {
        var opened: [URL] = []
        let findHandler: @convention(block) (NSWorkspace, URL) -> URL? = { _, _ in handler }
        let open: @convention(block) (NSWorkspace, URL) -> Bool = { _, url in
            opened.append(url)
            return true
        }
        let replacements: [(Selector, Any)] = [
            (NSSelectorFromString("URLForApplicationToOpenURL:"), findHandler),
            (NSSelectorFromString("openURL:"), open)
        ]
        let originals = replacements.map { selector, block in
            let method = class_getInstanceMethod(type(of: NSWorkspace.shared), selector)!
            return (method, method_setImplementation(method, imp_implementationWithBlock(block)))
        }
        defer {
            for (method, implementation) in originals {
                method_setImplementation(method, implementation)
            }
        }
        body()
        return opened
    }

    func testAnUnsavedDocumentHasNoFolderToReadLinksFrom() {
        XCTAssertThrowsError(try LinkedFile.locate(path: "a.md", from: nil, workspaceRoot: nil)) {
            XCTAssertEqual($0 as? LinkFollowError, .noBaseFolder(path: "a.md"))
        }
    }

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

    func testTextTypedInTheEmptyEditorIsKeptWhateverOpensNext() throws {
        let openers: [(String, (Browser) throws -> Void)] = [
            ("path link", { $0.follow("[path]") }),
            ("file URL link", { $0.follow("[url]") }),
            ("open file", { try $0.open("b.md") }),
            ("File > Open", { try $0.controller.openStartupTarget(.resolve(path: $0.root.appendingPathComponent("b.md").path)) }),
            ("Open Folder", { _ = try $0.controller.openWorkspace(at: $0.root.appendingPathComponent("folder")) }),
            ("untitled document", { _ = $0.controller.openScratchDocument(text: "# B\n") })
        ]
        for (name, open) in openers {
            let browser = try makeBrowser(["b.md": "# B\n", "folder/README.md": "# B\n"])
            _ = try browser.controller.closeActiveWorkspace()
            XCTAssertTrue(browser.controller.workspaces.isEmpty)
            let file = browser.root.appendingPathComponent("b.md")
            let typed = "notes [path](<\(file.path(percentEncoded: false))>) [url](\(file.absoluteString))"
            browser.type(typed)

            try open(browser)
            XCTAssertEqual(browser.text, "# B\n", name)
            XCTAssertEqual(browser.controller.workspaces.count, 2, name)

            _ = try browser.controller.selectWorkspace(atZeroBasedIndex: 0)
            XCTAssertEqual(browser.text, typed, name)
            XCTAssertTrue(browser.controller.isDocumentDirty, name)
            browser.editor.textView.undoManager!.undo()
            XCTAssertEqual(browser.text, "", name)
            XCTAssertFalse(browser.controller.isDocumentDirty, name)
            XCTAssertEqual(browser.questions, [], name)
            XCTAssertEqual(browser.errors, [], name)
        }
    }

    func testTextTypedInTheEmptyEditorStaysOnScreenWhenTheOpenFails() throws {
        let browser = try makeBrowser(["b.md": "# B\n"])
        _ = try browser.controller.closeActiveWorkspace()
        browser.type("notes")
        XCTAssertThrowsError(try browser.open("gone.md"))
        XCTAssertThrowsError(try browser.open("gone.md"))
        XCTAssertEqual(browser.text, "notes")
        browser.type("more ")
        XCTAssertEqual(browser.text, "more notes")
        try browser.open("b.md")
        XCTAssertEqual(browser.controller.workspaces.count, 2)
    }

    func testTheUntouchedEmptyEditorIsReused() throws {
        let browser = try makeBrowser(["b.md": "# B\n"])
        _ = try browser.controller.closeActiveWorkspace()
        let empty = browser.editor
        try browser.open("b.md")
        XCTAssertTrue(browser.editor === empty)
        XCTAssertEqual(browser.controller.workspaces.count, 1)
    }

    func testSaveDuringCompositionWritesNothingAndStays() async throws {
        let browser = try makeBrowser(linked)
        try browser.open("a.md")
        browser.type("edit ")
        browser.editor.textView.setMarkedText(
            "k",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        browser.answer = .save
        try browser.open("b.md")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(try browser.contents(of: "a.md"), linked["a.md"])
        XCTAssertEqual(browser.controller.activeFileURL?.lastPathComponent, "a.md")
        XCTAssertTrue(browser.editor.textView.hasMarkedText())

        browser.editor.textView.insertText("か", replacementRange: NSRange(location: NSNotFound, length: 0))
        try browser.open("b.md")
        try await waitUntil { browser.controller.activeFileURL?.lastPathComponent == "b.md" }
        XCTAssertEqual(try browser.contents(of: "a.md"), "edit か" + linked["a.md"]!)
    }

    func testDiscardingDuringCompositionLeavesNoneOfItInTheNextFile() async throws {
        let browser = try makeBrowser(linked)
        try browser.open("a.md")
        browser.type("edit ")
        browser.editor.textView.setMarkedText(
            "k",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        browser.answer = .discard
        try browser.open("b.md")
        try await waitUntil { browser.controller.activeFileURL?.lastPathComponent == "b.md" }
        XCTAssertFalse(browser.editor.textView.hasMarkedText())
        browser.editor.textView.insertText("か", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(browser.text, "か" + linked["b.md"]!)
    }

    func testTheSheetButtonsDoWhatTheySay() async throws {
        for (button, openFile, savedText) in [
            ("Save", "b.md", "edit " + linked["a.md"]!),
            ("Don’t Save", "b.md", linked["a.md"]!),
            ("Cancel", "a.md", linked["a.md"]!)
        ] {
            let browser = try makeBrowser(linked)
            browser.controller.askAboutUnsavedChanges = MainWindowController(autoWatchFiles: false).askAboutUnsavedChanges
            let window = browser.controller.window!
            window.orderBack(nil)
            try browser.open("a.md")
            browser.type("edit ")
            browser.follow("[b]")
            let sheet = try XCTUnwrap(window.attachedSheet, button)

            try browser.open("b.md")
            XCTAssertEqual(window.sheets, [sheet], "a second open doesn't add a sheet")
            try click(button, in: sheet)
            try await waitUntil { browser.controller.activeFileURL?.lastPathComponent == openFile && window.sheets.isEmpty }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertNil(window.attachedSheet, button)
            XCTAssertEqual(browser.controller.activeFileURL?.lastPathComponent, openFile, button)
            XCTAssertEqual(try browser.contents(of: "a.md"), savedText, button)
            XCTAssertEqual(browser.text, button == "Cancel" ? "edit " + linked["a.md"]! : linked["b.md"], button)
        }
    }

    func testTheSheetForNeverSavedText() async throws {
        for (button, text) in [("Cancel", "typed"), ("Don’t Save", "# B\n\n## Two\n")] {
            let browser = try makeBrowser([:])
            browser.controller.askAboutUnsavedChanges = MainWindowController(autoWatchFiles: false).askAboutUnsavedChanges
            let window = browser.controller.window!
            window.orderBack(nil)
            browser.type("typed")
            try Data(linked["b.md"]!.utf8).write(to: browser.root.appendingPathComponent("b.md"))
            try browser.open("b.md")
            let sheet = try XCTUnwrap(window.attachedSheet, button)
            XCTAssertEqual(buttons(in: sheet).map(\.title).filter { !$0.isEmpty }.sorted(), ["Cancel", "Don’t Save", "Save…"])
            try click(button, in: sheet)
            try await waitUntil { browser.text == text && window.sheets.isEmpty }
        }
    }

    private func buttons(in sheet: NSWindow) -> [NSButton] {
        func buttons(under view: NSView) -> [NSButton] {
            (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons)
        }
        return sheet.contentView.map(buttons) ?? []
    }

    private func click(_ title: String, in sheet: NSWindow) throws {
        try XCTUnwrap(buttons(in: sheet).first { $0.title == title }, "no \(title) button").performClick(nil)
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
