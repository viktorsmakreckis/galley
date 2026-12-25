import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// The sentences of docs/v1.2/SPEC.md section 3 that no other test proves as a whole. `scripts/verify-oracles.sh` lists
/// what proves the rest.
@MainActor
final class V12OraclesTests: FileLifecycleTestCase {
    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-v12-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.resolvingSymlinksInPath()
    }

    // MARK: - 1. Reading

    func testOracle1TheReaderKeepsTheirLineInTheFirstSpec() async throws {
        try await readADocument("v1_SPEC.md")
    }

    func testOracle1TheReaderKeepsTheirLineInTheSecondSpec() async throws {
        try await readADocument("v1.1_SPEC.md")
    }

    func testOracle1TheReaderKeepsTheirLineInTheReadme() async throws {
        try await readADocument("README.md")
    }

    /// One reader does all of it in a row, because each step can leave something behind that only the next one shows.
    private func readADocument(_ name: String) async throws {
        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
            for share in [0.3, 0.6] {
                let file = try makeFolder().appendingPathComponent(name)
                try FileManager.default.copyItem(at: OraclePage.fixtures.appendingPathComponent(name), to: file)
                var page = try OraclePage(file, mode, "\(name), \(mode), at \(share)")
                defer { page.reader.close() }
                try await read(&page, to: share, of: file)
            }
        }
    }

    private func read(_ page: inout OraclePage, to share: Double, of file: URL) async throws {
        let text = try String(contentsOf: file, encoding: .utf8)
        page.assertShowsEveryLine("opened")
        page.turnWheel(toShare: share)
        let line = try XCTUnwrap(page.putALineAtTheTop(), page.name)

        for width in [CGFloat(1_000), 1_440, 860, 1_280] {
            page.setWidth(width)
            page.assertStays(line, "\(width) wide")
        }
        for turn in ["the other view mode", "back in the first view mode"] {
            page.reader.controller.toggleViewMode(nil)
            page.reader.finishEvent()
            page.assertStays(line, turn)
        }

        // The bar covers the first lines.
        let lower = try XCTUnwrap(page.line(below: 120), page.name)
        page.reader.editor.find.open(showingReplace: true)
        page.reader.finishEvent()
        page.assertStays(lower, "Find is open")
        page.reader.editor.find.close()
        page.reader.finishEvent()
        page.assertStays(line, "Find is closed")

        let added = (1...20).map { "Line \($0) from another app.\n" }.joined()
        try (added + text).write(to: file, atomically: true, encoding: .utf8)
        _ = try await page.reader.editor.reloadFromDisk()
        page.reader.finishEvent()
        page.assertStays(line.moved(by: 20), "reloaded with 20 more lines above")

        try page.relaunch { try text.write(to: file, atomically: true, encoding: .utf8) }
        page.assertStays(line, "relaunched, and the 20 lines are gone")

        let symbols = page.reader.controller.symbols
        let symbol = symbols[symbols.count / 2]
        page.reader.editor.reducesMotion = { true }
        page.reader.controller.jumpToSymbol(symbol)
        page.reader.finishEvent()
        page.assertShowsEveryLine("jumped to \(symbol.title)")
        let heading = page.reader.lines.first { $0.number == symbol.line.oneBased }
        XCTAssertEqual(heading?.top ?? -1, 24, accuracy: 1, "\(page.name): the heading after a jump")
    }

    // MARK: - 2. Even space

    /// `LineMetricsAndSpacingTests` proves the same for the caret, the selection and the cards.
    func testOracle2FindHighlightsStandEvenlyAroundTheText() throws {
        // `HHH` has neither descenders nor overshoot, so its ink reaches from the baseline to the capital height.
        let kinds = [
            "Body HHH text", "# Title HHH here", "## Title HHH here", "### Title HHH here", "Some **bold HHH** here",
            "Some *slanted HHH* here", "Some `code HHH` here", "```swift\nlet HHH = 1\n```", "- item HHH here",
            "12. item HHH here", "- [ ] task HHH here", "> quote HHH here", "Some [link HHH](https://a.b) here",
            "| Name HHH | Kind |\n| --- | --- |\n| a | b |", "| Name | Kind |\n| --- | --- |\n| a | cell HHH |",
            "| Name | Kind |\n| --- | --- |\n| a | \(String(repeating: "word ", count: 60))HHH |",
            "---\ntitle: HHH\n---"
        ]
        for mode in EditorChromeMode.allCases {
            for text in kinds {
                let editor = openEditor(text + "\n\nLast line\n")
                defer { editor.window.close() }
                editor.controller.setChromeMode(mode)
                editor.select(NSRange(location: editor.text.utf16.count, length: 0))
                let match = UTF16Range(nsRange: editor.range("HHH"))!
                let shots = [MatchHighlights.none, MatchHighlights(ranges: [match], currentIndex: nil)].map {
                    editor.controller.layoutManagerDelegate.matchHighlights = $0
                    editor.textView.redrawVisibleText()
                    return Shot(of: editor.controller.scrollView, scale: 4)
                }
                let what = "\(mode): \(text.prefix(40))"
                let box = try XCTUnwrap(shots[0].box(differingFrom: shots[1]), "\(what) has no highlight")
                let ground = shots[0].color(box.minX, box.minY + 2)
                let ink = try XCTUnwrap(shots[0].inkOfCapitals(in: box, on: ground), what)
                let space = shots[0].space(around: ink, in: box)
                XCTAssertEqual(space.above, space.below, accuracy: 0.5, what)
                XCTAssertGreaterThan(space.above, 1, what)
            }
        }
    }

    // MARK: - 3. Visible selection

    /// All visible text here is made of letters, and all marks that hide are made of something else.
    private let pagesWithEveryKindOfText = [
        "# Large *heading*\n\n## Second `code` heading\n\n### Third\n\nBody with **bold**, *slanted*, ~~old~~ and `code`,"
            + " and a [link](#1) in it.\n\n> A quote with **bold** and `code`\n\nEnd\n",
        "- item\n\t- child with `code`\n- [ ] open task\n- [x] done task\n\n1. first\n2. second\n\n"
            + "```\nlet boat = harbour\n\tindented\n```\n\n> ```\n> quoted code\n> ```\n\nEnd\n",
        "---\ntitle: front matter\n---\n\n| Name | Kind of `code` |\n| --- | --- |\n| plain | **bold** and `code` |\n"
            + "| [link](#1) | \(String(repeating: "wrapped words ", count: 14))|\n\nEnd\n"
    ]

    func testOracle3EveryLetterInASelectionLooksSelected() {
        for (number, text) in pagesWithEveryKindOfText.enumerated() {
            for mode in EditorChromeMode.allCases {
                for look in [NSAppearance.Name.aqua, .darkAqua] {
                    let editor = openEditor(text)
                    defer { editor.window.close() }
                    editor.window.appearance = NSAppearance(named: look)
                    editor.controller.setChromeMode(mode)
                    editor.select(NSRange(location: editor.text.utf16.count, length: 0))
                    let plain = editor.groundsOfLetters()
                    let nowhere = editor.letters.subtracting(plain.keys).sorted()
                    XCTAssertEqual(nowhere, [], "page \(number), \(mode): letters that are nowhere")
                    for hasFocus in [true, false] {
                        editor.window.isKey = hasFocus
                        editor.select(NSRange(location: 0, length: editor.text.utf16.count))
                        let selected = editor.groundsOfLetters()
                        let header = hasFocus ? 0..<0 : editor.tableHeader
                        let pale = editor.letters.sorted().filter { letter in
                            guard let old = plain[letter], let new = selected[letter] else {
                                return true
                            }
                            return Shot.contrast(old, new) < (header.contains(letter) ? 1.2 : 1.3)
                        }
                        let words = pale.map { (editor.text as NSString).substring(with: NSRange(location: $0, length: 1)) }
                        XCTAssertEqual(words, [], "page \(number), \(mode), \(look.rawValue), focus \(hasFocus)")
                    }
                }
            }
        }
    }

    func testOracle3CopyGivesTheMarkdownBetweenTheTwoEnds() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var dice = OraclePRNG(seed: 3)
        let documents = try OraclePage.documents.map {
            try String(contentsOf: OraclePage.fixtures.appendingPathComponent($0), encoding: .utf8)
        }
        for text in documents + pagesWithEveryKindOfText {
            let desk = try makeDesk(["notes/a.md": text])
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.editor.textView.pasteboard = pasteboard
            desk.controller.window!.makeFirstResponder(desk.editor.textView)
            let length = text.utf16.count
            for _ in 0..<40 {
                let start = dice.nextInt(upperBound: length - 1)
                let end = min(length, start + 1 + dice.nextInt(upperBound: 300))
                let range = (text as NSString).rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
                desk.editor.setSelection(range)
                XCTAssertEqual(desk.editor.textView.selectedRange(), range)
                desk.editor.textView.copy(nil)
                XCTAssertEqual(pasteboard.string(forType: .string), (text as NSString).substring(with: range), "\(range)")
            }
        }
    }

    // MARK: - 4. No lost text

    /// `GALLEY_TEXT_SESSIONS=0..<40` runs other sessions, and `GALLEY_TEXT_STEPS` makes them longer.
    func testOracle4NoLetterIsLostInRandomSessions() async throws {
        let environment = ProcessInfo.processInfo.environment
        let bounds = (environment["GALLEY_TEXT_SESSIONS"] ?? "0..<3").components(separatedBy: "..<").compactMap(Int.init)
        let steps = Int(environment["GALLEY_TEXT_STEPS"] ?? "") ?? 200
        for seed in bounds[0]..<bounds[1] {
            let session = try NoLostTextSession(seed: seed)
            let start = ContinuousClock.now
            do {
                try await session.run(steps: steps)
            } catch {
                XCTFail("\(error)")
            }
            print("[NoLostText] session \(seed): \(ContinuousClock.now - start) \(session.summary)")
        }
    }

    /// Four processes in a row type and save, and each ends with `kill -9`. The next one starts on what is left.
    func testOracle4NoLetterIsLostWhenTheProcessIsKilled() async throws {
        if let value = ProcessInfo.processInfo.environment[KilledGalley.variable] {
            return try await KilledGalley.typeUntilKilled(value)
        }
        let places = KilledGalley.Places(folder: try makeFolder())
        try Data("# Log\n".utf8).write(to: places.file)
        var dice = OraclePRNG(seed: 12)
        var owed: Set<Unicode.Scalar> = []
        var versions: Set<String> = ["# Log\n"]
        for life in 1...4 {
            let time = Duration.milliseconds(1_500 + dice.nextInt(upperBound: 900))
            let (journal, end) = try await KilledGalley.live(
                life, for: time, in: places, test: "GalleyAppTests.V12OraclesTests/testOracle4NoLetterIsLostWhenTheProcessIsKilled"
            )
            owed.formUnion(journal.owed(at: end))
            versions.formUnion(journal.versions)

            let onDisk = try String(contentsOf: places.file, encoding: .utf8)
            XCTAssertTrue(versions.contains(onDisk), "life \(life): the file is no whole version: \(onDisk.suffix(80))")
            let names = try FileManager.default.contentsOfDirectory(atPath: places.recovery.path)
            var left = onDisk
            for name in names where name.hasSuffix(".json") {
                let data = try Data(contentsOf: places.recovery.appendingPathComponent(name))
                left += try JSONDecoder().decode(RecoveryCopy.self, from: data).text
            }
            let lost = owed.subtracting(left.unicodeScalars)
            XCTAssertEqual(lost, [], "life \(life): in no file and in no copy")
        }

        let desk = try KilledGalley.makeDesk(places)
        addTeardownBlock { @MainActor in desk.close() }
        let index = try XCTUnwrap(desk.controller.workspaces.firstIndex { $0.activeFileURL != nil })
        _ = try desk.controller.selectWorkspace(atZeroBasedIndex: index)
        let pages = desk.controller.workspaces.compactMap(\.text).joined()
        let file = try String(contentsOf: places.file, encoding: .utf8)
        let lost = owed.subtracting(pages.unicodeScalars).subtracting(file.unicodeScalars)
        XCTAssertEqual(lost, [], "on no page and not in the file after the last start")
        // A save can be newer than the last copy. Then nothing may replace the file before the user was asked.
        if !owed.subtracting(pages.unicodeScalars).isEmpty {
            XCTAssertFalse(desk.editor.conflictBannerView.isHidden, "the file is newer than the page, and nobody says so")
        }
        XCTAssertGreaterThan(owed.count, 40)
    }

    // MARK: - 5. Lossless files

    func testOracle5OneWordIsAOneLineDiffInALinkedFileWithMixedEndings() async throws {
        let mixed = "\u{FEFF}# Mixed\r\nalpha windows\r\nbravo unix\ncharlie windows  \r\n\ndelta unix\necho \u{1F468}\u{200D}\u{1F33E} last"
        let desk = try makeDesk(["repository/real.md": mixed])
        let repository = desk.url("repository")
        let real = desk.url("repository/real.md")
        let link = desk.url("notes/link.md")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../repository/real.md")
        func git(_ arguments: String...) throws -> String {
            try OracleProcessRunner.runGit(arguments, in: repository).stdout
        }
        _ = try git("init", "-q")
        _ = try git("add", ".")
        _ = try git("-c", "user.name=o", "-c", "user.email=o@example.com", "commit", "-qm", "one")

        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: link)
        var expected = mixed
        for (old, new) in [("alpha", "azure"), ("bravo", "black"), ("charlie", "cyan"), ("delta", "dun"), ("echo", "ecru")] {
            desk.editor.setSelection((desk.text as NSString).range(of: old))
            desk.typeKeys(new)
            desk.press("s")
            try await waitForSaves(desk)
            expected = expected.replacingOccurrences(of: old, with: new)
            XCTAssertEqual(try Data(contentsOf: real), Data(expected.utf8), "\(old) to \(new)")
            XCTAssertEqual(try git("diff", "--numstat"), "1\t1\treal.md\n", "\(old) to \(new)")
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "../repository/real.md")
            _ = try git("-c", "user.name=o", "-c", "user.email=o@example.com", "commit", "-qam", new)
        }
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
    }

    // MARK: - 7. Never stuck

    /// Repeats a round in which the machine itself stood still.
    private func assertNeverStuck(_ what: String, _ round: () async throws -> MainThreadWatch) async throws {
        for attempt in 1...5 {
            let (block, pause) = try await round().stop()
            print("oracle7 \(what): \(block), machine \(pause)")
            if pause < .milliseconds(250) || attempt == 5 {
                return XCTAssertLessThan(block, .seconds(1), "\(what): the main thread stood still")
            }
        }
    }

    private func assertNotBlank(_ controller: MainWindowController, _ moment: String, line: UInt = #line) {
        controller.window!.layoutIfNeeded()
        let shot = Shot(of: controller.window!.contentView!, scale: 1)
        let stage = controller.chromeRootView.editorStageView
        let area = stage.convert(stage.bounds, to: nil)
        let box = shot.box(CGRect(x: area.minX, y: CGFloat(shot.height) - area.maxY, width: area.width, height: area.height))
        XCTAssertGreaterThan(shot.inkedPixels(in: box), 40, "\(moment): the window is blank", line: line)
    }

    func testOracle7AMissingFileAndAMissingFolder() async throws {
        let files = ["notes/a.md": "# A\n\nFirst line of the folder.\n", "c.md": "# C\n\nA file alone.\n"]
        try await assertNeverStuck("missing") {
            let desk = try makeDesk(files)
            try desk.controller.openStandaloneFile(at: desk.url("c.md"))
            try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
            try desk.controller.saveSession()
            try FileManager.default.moveItem(at: desk.root, to: desk.url("away"))
            try FileManager.default.removeItem(at: desk.url("c.md"))

            let watch = MainThreadWatch()
            _ = try desk.controller.restoreSession()
            for (index, name) in ["c.md", "notes"].enumerated() {
                _ = try desk.controller.selectWorkspace(atZeroBasedIndex: index)
                XCTAssertFalse(desk.controller.missingView.isHidden, name)
                XCTAssertEqual(desk.controller.missingView.titleLabel.stringValue, "“\(name)” can’t be found")
                assertNotBlank(desk.controller, name)
                desk.controller.missingView.tryAgainButton.performClick(nil)
                try await waitUntil("Try Again never ended") { desk.controller.activeWorkspace?.isBeingRead == false }
            }
            try FileManager.default.moveItem(at: desk.url("away"), to: desk.root)
            desk.controller.missingView.tryAgainButton.performClick(nil)
            try await waitUntil("the folder never came back") { desk.controller.missingView.isHidden }
            XCTAssertEqual(desk.text, files["notes/a.md"])
            assertNotBlank(desk.controller, "the folder is back")
            return watch
        }
    }

    func testOracle7ASaveThatNeverEnds() async throws {
        try await assertNeverStuck("stuck save") {
            let desk = try makeDesk(["notes/a.md": "# A\n", "notes/b.md": "# B\n"])
            try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
            try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.type("one ")
            let disk = makeSlow(desk.url("notes/a.md"))

            let watch = MainThreadWatch()
            desk.press("s")
            try await waitUntil("the save never reached the disk") { disk.isHoldingASave }
            desk.typeKeys("two ")
            desk.press("s")
            _ = try desk.controller.selectWorkspace(atZeroBasedIndex: 0)
            XCTAssertEqual(desk.text, "# B\n")
            assertNotBlank(desk.controller, "the other Workspace")
            _ = try desk.controller.selectWorkspace(atZeroBasedIndex: 1)
            XCTAssertEqual(desk.text, "one two # A\n")
            saveCopy(desk, to: "elsewhere.md")
            try await waitUntil("Save As waits for the stuck save") {
                (try? desk.contents("elsewhere.md")) == "one two # A\n"
            }
            assertNotBlank(desk.controller, "the stuck document")
            disk.letGo()
            try await waitForSaves(desk)
            return watch
        }
    }

    /// The first two starts ended before Galley was ready, which is what such a document does.
    func testOracle7ADocumentThatEndsGalleyOnOpen() async throws {
        try await assertNeverStuck("safe start") {
            let desk = try makeDesk(["notes/a.md": "# A\n\nThe text.\n"])
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            try desk.controller.saveSession()
            try FileManager.default.copyItem(at: desk.url("session.json"), to: desk.url("app-session.json"))
            let recovery = desk.url("recovery")
            for start in 1...2 {
                let dead = ProcessIdentity(pid: 999_999, startMicroseconds: Int64(start))
                _ = RecoveryStore(folderURL: recovery, process: dead).noteStart()
            }

            let watch = MainThreadWatch()
            let controller = try XCTUnwrap(launch(["--recovery-dir", recovery.path], on: desk).windowController)
            XCTAssertTrue(controller.workspaces.first?.isPendingRestore == true, "the document was opened again")
            let bar = (controller.editorController.scrollView as! GalleyEditorScrollView).recoveryBannerView
            XCTAssertFalse(bar.isHiddenOrHasHiddenAncestor)
            assertNotBlank(controller, "the safe start")
            try XCTUnwrap(bar.buttons.first).performClick(nil)
            try await waitUntil("the button opened nothing") {
                controller.editorController.textView.galleyTextStorage.string == "# A\n\nThe text.\n"
            }
            assertNotBlank(controller, "opened again")
            return watch
        }
    }

    // MARK: - 7. Never stuck, in a stranger's folder

    private func titles(in sidebar: WorktreeSidebarView) -> [String] {
        let outline = sidebar.outlineView
        return (0..<outline.numberOfRows).compactMap { row in
            let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true)
            return cell?.subviews.lazy.compactMap { ($0 as? NSTextField)?.stringValue }.first
        }
    }

    /// Every folder links twice to the next one, so there are 262,144 ways to the last one.
    func testOracle7AFolderWith18LevelsOfLinks() async throws {
        var timeToOpen = Duration.zero
        try await assertNeverStuck("18 levels of links") {
            var files = ["notes/README.md": "# Hello\n\nThe first page.\n"]
            for level in 0...18 {
                files["notes/level\(level)/note\(level).md"] = "A note.\n"
            }
            let desk = try makeDesk(files, watches: true)
            for level in 0..<18 {
                for side in ["left", "right"] {
                    let link = desk.url("notes/level\(level)/\(side)").path
                    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "../level\(level + 1)")
                }
            }
            let sidebar = desk.controller.worktreeSidebarView

            let watch = MainThreadWatch()
            let start = ContinuousClock.now
            try desk.controller.openWorkspace(at: desk.root)
            try await waitUntil("the files never came") { sidebar.outlineView.numberOfRows == 20 }
            timeToOpen = ContinuousClock.now - start
            assertNotBlank(desk.controller, "18 levels of links")
            sidebar.outlineView.expandItem(nil, expandChildren: true)
            let titles = titles(in: sidebar)
            XCTAssertEqual(titles.filter { $0.hasSuffix(".md") }.count, 20, "each file once")
            XCTAssertEqual(titles.filter { $0.contains("→") }.count, 36, "the links are closed entries")
            XCTAssertEqual(desk.text, files["notes/README.md"])
            XCTAssertEqual(desk.errors.count, 0)
            return watch
        }
        print("oracle7 18 levels of links: open after \(timeToOpen)")
        XCTAssertLessThan(timeToOpen, .milliseconds(500))
    }

    func testOracle7AnUnreadableSubfolder() async throws {
        try await assertNeverStuck("unreadable subfolder") {
            let desk = try makeDesk(
                ["notes/a.md": "# A\n\nThe first page.\n", "notes/docs/b.md": "# B\n", "notes/locked/c.md": "# C\n"], watches: true
            )
            let locked = desk.url("notes/locked").path
            XCTAssertEqual(chmod(locked, 0), 0)
            addTeardownBlock { chmod(locked, 0o755) }

            let watch = MainThreadWatch()
            try desk.controller.openWorkspace(at: desk.root)
            try await waitUntil("the folder never opened") { desk.text == "# A\n\nThe first page.\n" }
            let sidebar = desk.controller.worktreeSidebarView
            sidebar.outlineView.expandItem(nil, expandChildren: true)
            XCTAssertTrue(Set(titles(in: sidebar)).isSuperset(of: ["a.md", "docs", "b.md"]), "\(titles(in: sidebar))")
            XCTAssertTrue(desk.controller.missingView.isHidden)
            XCTAssertEqual(desk.errors.count, 0)
            assertNotBlank(desk.controller, "a folder with an unreadable one in it")
            return watch
        }
    }

    /// The log counts only until the question is answered, so the answer here is Cancel.
    func testOracle7AProgramAndA20MBLog() async throws {
        let line = Data("2026-12-25 04:03:39 server: a request came in and was answered\n".utf8)
        var log = Data(capacity: 20_000_000 + line.count)
        while log.count < 20_000_000 {
            log.append(line)
        }
        try await assertNeverStuck("program and log") {
            let page = "# A\n\nThe open page.\n"
            let desk = try makeDesk(["notes/a.md": page])
            try FileManager.default.copyItem(atPath: "/bin/ls", toPath: desk.url("notes/ls").path)
            try log.write(to: desk.url("notes/server.log"))
            let controller = try XCTUnwrap(launch(["--open", desk.root.path], on: desk).windowController)
            let window = try XCTUnwrap(controller.window)
            @MainActor func text() -> String { controller.editorController.textView.galleyTextStorage.string }
            try await waitUntil("the folder never opened") { text() == page }

            let watch = MainThreadWatch()
            for (name, words, button) in [
                ("ls", "“ls” can’t be opened.", "OK"), ("server.log", "Do you want to open “server.log”?", "Cancel")
            ] {
                let outline = controller.worktreeSidebarView.outlineView
                let row = try XCTUnwrap(titles(in: controller.worktreeSidebarView).firstIndex(of: name))
                outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                XCTAssertTrue(outline.sendAction(outline.action, to: outline.target))
                try await waitUntil("\(name): Galley says nothing") { window.attachedSheet != nil }
                // AppKit takes 0.3 s to show an alert and as long to put it away. A person can't click in between.
                try await giveWrongFollowUpsTime()
                XCTAssertTrue(texts(in: window.attachedSheet).contains(words), "\(texts(in: window.attachedSheet))")
                try click(button, in: window.attachedSheet)
                try await waitUntil("\(name): the message stays") { window.attachedSheet == nil }
                try await giveWrongFollowUpsTime()
                XCTAssertEqual(text(), page, name)
                XCTAssertEqual(controller.activeRelativePath, "a.md", name)
                assertNotBlank(controller, name)
            }
            return watch
        }
    }

    // MARK: - Section 1.14. The page never misleads you

    /// Measures the lines between the columns in a picture of the page, at every turn of the wheel.
    func testSection14EveryRowOfALongTableHasTheSameColumns() throws {
        // Only the first 128 rows decide how wide a column is, and the widest names come after them.
        let rows = (1...300).map { row in
            let name = row > 128 ? "Heron, Tern and Plover" : "Heron"
            return switch row > 60 ? row % 4 : 3 {
            case 0: "| Berth \(row) | **\(name)** | Scrape the **whole** hull before the tide |"
            case 1: "| Berth \(row) | `mooring --line` | Coil the rope |"
            case 2: "| Berth \(row) | [\(name)](https://example.com/boats/plover/history) | Oil the winch |"
            default: "| Berth \(row) | Gull | Paint |"
            }
        }
        let text = "# Harbour\n\n| Place | Boat | Work |\n| --- | --- | --- |\n" + rows.joined(separator: "\n") + "\n\nThe end\n"
        for mode in EditorChromeMode.allCases {
            let file = try makeFolder().appendingPathComponent("harbour.md")
            try text.write(to: file, atomically: true, encoding: .utf8)
            let page = try OraclePage(file, mode, "\(mode)")
            defer { page.reader.close() }
            page.reader.window.appearance = NSAppearance(named: .aqua)
            page.reader.finishEvent()
            let first = try XCTUnwrap(page.columnLines(inRows: 3...304)[3], page.name)
            XCTAssertEqual(first.count, 4, "\(mode): both edges of the table and two lines between its columns")
            var seen: Set<Int> = []
            func look(_ moment: String) {
                let lines = page.columnLines(inRows: 3...304)
                XCTAssertEqual(lines.filter { $0.value != first }.map(\.key).sorted(), [], "\(mode), \(moment): rows with other columns")
                seen.formUnion(lines.keys)
            }
            look("opened")
            var turns = 0
            while page.reader.lines.last?.number != page.reader.lineCount, turns < 200 {
                page.reader.turnWheel(by: 240)
                turns += 1
                look("turn \(turns)")
            }
            XCTAssertEqual(seen.count, 301, "\(mode): rows that were never on the page")
            for part in [0.4, 0.8, 0] as [CGFloat] {
                page.reader.jump(to: part)
                look("at \(part)")
            }
        }
    }

    /// The text of v1.1.0, where 57 of 65 matches are in the addresses of links. The file itself grows.
    func testSection14ReplaceAllInTheChangelog() throws {
        let changelog = try String(contentsOf: OraclePage.fixtures.appendingPathComponent("v1.1.0_CHANGELOG.md"), encoding: .utf8)
        func addresses(_ text: String) -> [String] {
            text.matches(of: /\]\(([^)]*)\)/).map { String($0.1) }
        }
        let everything = changelog.replacingOccurrences(of: "galley", with: "harbour", options: .caseInsensitive)
        var inText = ""
        // Every address starts after `](` and ends at the next `)`.
        for (index, part) in changelog.components(separatedBy: "](").enumerated() {
            var words = part[...]
            if index > 0 {
                let end = try XCTUnwrap(part.firstIndex(of: ")"))
                inText.append("](")
                inText.append(contentsOf: part[..<end])
                words = part[end...]
            }
            inText.append(words.replacingOccurrences(of: "galley", with: "harbour", options: .caseInsensitive))
        }
        XCTAssertEqual(addresses(changelog).filter { $0.contains("galley") }.count, 57)

        for (replacesAll, expected, count) in [(false, inText, "8 replaced"), (true, everything, "65 replaced")] {
            let editor = openEditor(changelog)
            editor.openFind("galley", replacement: "harbour")
            XCTAssertEqual(editor.count, "1 of 65, 57 hidden")
            editor.bar.replaceAllButton.performClick(nil)
            editor.finishEvent()
            XCTAssertEqual(editor.text, changelog, "the first press only asks")
            XCTAssertEqual(editor.bar.replaceButton.title, "Replace 8 in Text")
            XCTAssertEqual(editor.bar.replaceAllButton.title, "Replace All 65")
            if replacesAll {
                editor.bar.replaceAllButton.performClick(nil)
                editor.finishEvent()
            } else {
                // Return presses the default button.
                editor.press(.enter)
            }
            XCTAssertEqual(editor.text, expected, count)
            XCTAssertEqual(editor.count, count)
            let kept = addresses(editor.text).filter { $0.contains("viktorsmakreckis/galley") }.count
            XCTAssertEqual(kept, replacesAll ? 0 : 57, count)
            editor.undo()
            XCTAssertEqual(editor.text, changelog, "one Undo brings everything back")
            XCTAssertFalse(editor.textView.undoManager!.canUndo, "one step")
        }
    }
}

private extension OraclePage {
    /// Where the vertical lines of the table stand in each of these lines of the file that is on the page as a whole.
    func columnLines(inRows rows: ClosedRange<Int>) -> [Int: [Int]] {
        let shot = Shot(of: reader.editor.scrollView)
        let clip = reader.editor.scrollView.contentView.frame
        var places: [Int: [Int]] = [:]
        for line in reader.lines where rows.contains(line.number) && line.bottom - line.top > 16 {
            // The room above and below the words. The first and the last row have round corners on one side.
            let heights: [CGFloat] = switch line.number {
            case rows.lowerBound: [line.bottom - 6, line.bottom - 4]
            case rows.upperBound: [line.top + 4, line.top + 6]
            default: [line.top + 4, line.bottom - 4]
            }
            guard line.top >= 0, line.bottom <= reader.pageHeight else {
                continue
            }
            let pixelRows = heights.map { Int((clip.minY + $0) * CGFloat(shot.scale)) }
            let left = Int(clip.minX + reader.textView.textContainerOrigin.x - 8) * shot.scale
            let right = Int(clip.maxX) * shot.scale - 1
            let grounds = pixelRows.map { y -> [Shot.Color] in
                [shot.color(left, y), shot.commonColor(in: (left, right, y, y))]
            }
            func isLine(_ x: Int) -> Bool {
                zip(pixelRows, grounds).allSatisfy { y, grounds in
                    grounds.allSatisfy { Shot.differ(shot.color(x, y), $0, by: 3) }
                }
            }
            places[line.number] = (left + 1...right).filter { isLine($0) && !isLine($0 - 1) }
        }
        return places
    }
}

private extension Shot {
    /// Without the line under a link, which has no gaps as the letters have.
    func inkOfCapitals(in box: Box, on ground: Color) -> Box? {
        var letters = box
        while let ink = ink(in: letters, on: ground, by: 100) {
            let isALine = (ink.minX...ink.maxX).allSatisfy { Self.differ(color($0, ink.maxY), ground, by: 100) }
            guard isALine else {
                return ink
            }
            letters.maxY = ink.maxY - 1
        }
        return nil
    }
}

// MARK: - Letters

private extension EditorHarness {
    var letters: Set<Int> {
        let units = Array(text.utf16)
        // A checkbox stands in the place of this one.
        let checkbox = (text as NSString).range(of: "[x]")
        return Set(units.indices.filter {
            !NSLocationInRange($0, checkbox) && ((65...90).contains(units[$0]) || (97...122).contains(units[$0]))
        })
    }

    var tableHeader: Range<Int> {
        let separator = (text as NSString).range(of: "\n| --- ")
        guard separator.location != NSNotFound else {
            return 0..<0
        }
        return (text as NSString).lineRange(for: NSRange(location: separator.location, length: 0)).lowerBound..<separator.location
    }

    /// The color behind each letter that is on the page, which is the most common one in its box.
    func groundsOfLetters() -> [Int: Shot.Color] {
        let shot = Shot(of: controller.scrollView)
        let origin = textView.textContainerOrigin
        var grounds: [Int: Shot.Color] = [:]
        for letter in letters {
            let storage = textView.galleyContentStorage
            let location = storage.location(storage.documentRange.location, offsetBy: letter)!
            let fragment = textView.galleyTextLayoutManager.textLayoutFragment(for: location) as! GalleyLayoutFragment
            let box = fragment.isRenderedTableRow
                ? fragment.boxes(ofText: letter..<letter + 1, at: fragment.layoutFragmentFrame.origin).first?
                    .offsetBy(dx: origin.x, dy: origin.y)
                : controller.selectionFrames(for: NSRange(location: letter, length: 1)).first
            if let box, box.width > 1.5, box.height > 5 {
                grounds[letter] = shot.commonColor(in: shot.box(box))
            }
        }
        return grounds
    }
}
