import AppKit
import GalleyCore
import XCTest
@testable import GalleyApp

@MainActor
final class V11OraclesTests: XCTestCase {
    private func makeFolder(_ files: [String: String]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-v11-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: folder)
        }
        for (path, text) in files {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        return folder
    }

    private func makeApp(
        opening folder: URL,
        file: String,
        mode: EditorChromeMode = .technicalIDE,
        appearanceController: AppearanceController = .shared
    ) throws -> HostedOracleApp {
        let app = try HostedOracleApp(initialMode: mode, appearanceController: appearanceController)
        addTeardownBlock { @MainActor in app.tearDown() }
        _ = try app.controller.openWorkspace(
            at: folder,
            initialFileURL: folder.appendingPathComponent(file),
            chromeMode: mode
        )
        app.window.makeFirstResponder(app.controller.editorController.textView)
        app.refreshLayout()
        return app
    }

    func testOracle1NoScreenShowsLeftoverCopy() throws {
        let folder = try makeFolder([
            "README.md": "# Readme\n\n## Usage\n\nText.\n",
            "docs/guide.md": "# Guide\n",
            "docs/other.md": "# Other\n"
        ])
        let leftovers = [
            "TextKit 2", "⌘T Quick Switcher", "⇧⌘P Command Palette", "Focus:", "RESPONDER-VALIDATED",
            "NSUserInterfaceValidations", "Stage DP", "Core DP", "Unvisited", "★"
        ]
        let paths = try String(contentsOf: OracleFixturePaths.resolve().navPaths35kURL, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)

        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
            let app = try makeApp(opening: folder, file: "README.md", mode: mode)
            let panels = app.controller.panelCoordinator
            app.controller.setOutlineVisible(true)
            try app.press("f", [.command, .option])

            func check(_ window: NSWindow, _ screen: String) throws -> [String] {
                window.layoutIfNeeded()
                window.displayIfNeeded()
                let copy = visibleCopy(in: try XCTUnwrap(window.contentView))
                for leftover in leftovers {
                    XCTAssertEqual(copy.filter { $0.contains(leftover) }, [], "\(mode) \(screen): \(leftover)")
                }
                return copy
            }

            let main = try check(app.window, "main window")
            XCTAssertTrue(main.contains("Readme"), "the outline is on screen: \(main)")
            if mode == .monospaceWriter {
                let outline = visibleCopy(in: app.controller.floatingOutlinePopoverView)
                XCTAssertEqual(outline.filter { $0.contains("⌘") || $0.contains("⇧") || $0.contains("\\") }, [])
            }

            try app.controller.openFile(atRelativePath: "docs/guide.md")
            try app.controller.openFile(atRelativePath: "README.md")
            panels.presentQuickSwitcher()
            _ = try check(panels.quickSwitcherPanel.window, "Quick Switcher")
            _ = panels.quickSwitcherPanel.updateQuery("docs")
            let found = try check(panels.quickSwitcherPanel.window, "Quick Switcher with a query")
            XCTAssertEqual(found.filter { $0.contains("just now") || $0.contains("ago") }.count, 1, "only guide.md was visited: \(found)")

            panels.presentQuickSwitcher(overrideIndex: FuzzyIndex(paths: paths))
            let large = try check(panels.quickSwitcherPanel.window, "Quick Switcher with 35,000 files")
            XCTAssertEqual(large.filter { $0.wholeMatch(of: /\d+\.\d\d ms · 35k/) != nil }.count, 1, "\(large)")

            panels.presentCommandPalette()
            let palette = try check(panels.commandPalettePanel.window, "Command Palette")
            XCTAssertEqual(palette.filter { $0 == "↑↓ Navigate   ↵ Run   ⎋ Dismiss" }.count, 1, "\(palette)")
        }
    }

    private func visibleCopy(in view: NSView) -> [String] {
        guard !view.isHidden, !(view is NSTextView) else {
            return []
        }
        if let table = view as? NSTableView {
            for row in 0..<table.numberOfRows {
                _ = table.view(atColumn: 0, row: row, makeIfNecessary: true)
            }
        }
        let shown: Set<String?> = [
            (view as? NSTextField)?.stringValue,
            (view as? NSTextField)?.placeholderString,
            (view as? NSButton)?.title,
            (view as? PanelBadgePillView)?.displayText,
            view.toolTip,
            view.accessibilityLabel(),
            view.accessibilityTitle(),
            view.accessibilityHelp(),
            view.accessibilityValue() as? String
        ]
        return shown.compactMap { $0 }.filter { !$0.isEmpty } + view.subviews.flatMap(visibleCopy)
    }

    func testOracle2SwitchingLiveLooksLikeStartingInThatAppearance() throws {
        let application = NSApplication.shared
        let previous = application.appearance
        addTeardownBlock { @MainActor in application.appearance = previous }
        let defaults = try makeTestDefaults()

        let markdown = """
        ---
        title: Appearance
        ---

        # Heading with `code`

        Prose with **bold**, *italic*, ~~struck~~ and [a link](https://example.com).

        - [ ] open task
        - [x] done task

        > Quote

        ---

        | Key | Value |
        | --- | --- |
        | one | two |

        ```swift
        let fence = true
        ```
        """
        let folder = try makeFolder(["README.md": markdown, "docs/guide.md": "# Guide\n"])

        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
            let appearance = AppearanceController(userDefaults: defaults)
            func start(_ preference: AppearancePreference) throws -> HostedOracleApp {
                appearance.setPreference(preference)
                let app = try makeApp(opening: folder, file: "README.md", mode: mode, appearanceController: appearance)
                try showEverything(in: app, conflictingWith: markdown + "\nChanged on disk.\n")
                return app
            }

            let light = try look(of: start(.light))
            let dark = try look(of: start(.dark))
            let system = try look(of: start(.system))
            for (name, lightWindow) in light {
                let darkWindow = try XCTUnwrap(dark[name])
                XCTAssertGreaterThan(lightWindow.differingPixels(from: darkWindow), 50_000, "\(mode) \(name) looks the same in Light and Dark")
            }

            let app = try start(.light)
            for (preference, expected) in [
                (AppearancePreference.dark, dark), (.light, light), (.dark, dark), (.system, system)
            ] {
                appearance.setPreference(preference)
                let actual = try look(of: app)
                for (name, window) in expected {
                    let switched = try XCTUnwrap(actual[name])
                    XCTAssertEqual(switched.differingLayerColors(from: window), [], "\(mode) \(name) after switching to \(preference)")
                    XCTAssertEqual(switched.differingPixels(from: window), 0, "\(mode) \(name) after switching to \(preference)")
                }
                app.assertTextKit2Clean(context: "\(mode) after switching to \(preference)")
            }
        }
    }

    private func showEverything(in app: HostedOracleApp, conflictingWith diskText: String) throws {
        let controller = app.controller
        let editor = controller.editorController
        controller.setOutlineVisible(true)
        let identity = FileIdentity(inode: 1, sha256: FileIdentity.sha256(of: Data(diskText.utf8)))
        editor.handleWatcherEvent(
            .documentReloaded(
                url: try XCTUnwrap(controller.activeFileURL),
                outcome: .conflictDetected(diskInode: identity.inode, diskSHA256: identity.sha256, diskText: diskText),
                state: .conflict(baseInode: 2, diskInode: identity.inode, diskSHA256: identity.sha256)
            )
        )
        editor.find.open(showingReplace: true)
        editor.presentConflictDiffSheet()
        if controller.layoutState.mode == .technicalIDE {
            controller.panelCoordinator.presentQuickSwitcher()
        } else {
            controller.panelCoordinator.presentCommandPalette()
        }
    }

    private func look(of app: HostedOracleApp) throws -> [String: WindowLook] {
        let controller = app.controller
        let panels = controller.panelCoordinator
        let windows = [
            "main window": app.window,
            "diff sheet": try XCTUnwrap(controller.editorController.activeDiffSheet?.sheetWindow),
            "panel": controller.layoutState.mode == .technicalIDE
                ? panels.quickSwitcherPanel.window
                : panels.commandPalettePanel.window
        ]
        app.refreshLayout()
        return try windows.mapValues { window in
            try WindowLook(of: window, withoutTextIn: ["galley.panel.quickSwitcher.telemetry", "galley.conflictBanner.subtitle"])
        }
    }

    func testOracle3Tier1MarkdownInTheMiddleOf50000Lines() throws {
        let block = """
        Caret rests here.

        - parent item
          * nested item
            + deep item
        1. first number
           2) nested number
        - [ ] open task
        - [x] done task

        ---

        | Key | Value |
        | --- | --- |
        | **bold** | \\| pipe |

        Visit <https://example.com/a> or <team@example.com> for 2 \\* 3.


        """
        let spec = try String(contentsOf: OracleFixturePaths.resolve().hostile50kURL, encoding: .utf8) as NSString
        let middle = spec.range(of: "\n## ", options: [], range: NSRange(location: spec.length / 2, length: spec.length / 2)).location + 1
        let frontmatter = "---\ntitle: \"**raw** <https://example.com>\"\n---\n\n"
        let text = frontmatter + spec.replacingCharacters(in: NSRange(location: middle, length: 0), with: block)
        let folder = try makeFolder(["long.md": text])

        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
            let app = try makeApp(opening: folder, file: "long.md", mode: mode)
            let editor = app.controller.editorController
            let textView = editor.textView

            func offset(of needle: String, _ distance: Int = 0) -> Int {
                (text as NSString).range(of: needle).location + distance
            }
            func moveCaret(to offset: Int) -> CGFloat {
                editor.setSelection(NSRange(location: offset, length: 0))
                app.refreshLayout()
                return editor.scrollView.contentView.bounds.origin.y
            }
            func width(_ location: Int, _ length: Int) -> CGFloat {
                editor.concealedWidth(for: NSRange(location: location, length: length))
            }

            XCTAssertGreaterThan(width(offset(of: "**raw**"), 2), 4, "frontmatter stays literal")

            let rest = offset(of: "Caret rests here.")
            textView.scrollRangeToVisible(NSRange(location: rest, length: block.utf16.count))
            let scrollY = moveCaret(to: rest)
            XCTAssertGreaterThan(scrollY, 100_000)

            for (source, markers, caret) in [
                ("- parent item", 0..<1, 0),
                ("* nested item", 0..<1, 0),
                ("+ deep item", 0..<1, 0),
                ("- [ ] open task", 0..<5, 3),
                ("- [x] done task", 0..<5, 3),
                ("---\n\n| Key", 0..<3, 1),
                ("| **bold**", 0..<4, 5),
                ("<https://example.com/a>", 0..<1, 4),
                ("<team@example.com>", 0..<1, 4),
                ("\\* 3", 0..<1, 1)
            ] {
                let start = offset(of: source)
                XCTAssertLessThanOrEqual(width(start + markers.lowerBound, markers.count), 0.06, "\(mode) \(source) is hidden")
                XCTAssertEqual(moveCaret(to: start + caret), scrollY, "\(mode) \(source): entering scrolled")
                XCTAssertGreaterThan(width(start + markers.lowerBound, markers.count), 2, "\(mode) \(source) is shown")
                XCTAssertEqual(moveCaret(to: rest), scrollY, "\(mode) \(source): leaving scrolled")
                XCTAssertLessThanOrEqual(width(start + markers.lowerBound, markers.count), 0.06, "\(mode) \(source) is hidden again")
            }
            for number in ["1. first number", "2) nested number"] {
                XCTAssertGreaterThan(width(offset(of: number), 2), 4, "\(mode) \(number) keeps its number")
            }

            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                app.window.appearance = NSAppearance(named: appearance)
                app.refreshLayout()
                let context = "\(mode) \(appearance.rawValue)"
                func frame(of needle: String, _ distance: Int = 0) throws -> NSRect {
                    let character = NSRange(location: offset(of: needle, distance), length: 1)
                    return try XCTUnwrap(editor.selectionFrames(for: character).first, needle)
                }
                func drawnMark(before source: String, _ markerLength: Int) throws -> [Pixel] {
                    let text = try frame(of: source, markerLength)
                    let mark = NSRect(x: floor(text.minX) - 20, y: floor(text.midY) - 9, width: 18, height: 18)
                    let drawn = try pixels(in: mark, of: textView)
                    XCTAssertGreaterThan(drawn.count { $0.differs(from: drawn[0]) }, 12, "\(context): no mark before \(source)")
                    return drawn
                }

                for bullet in ["- parent item", "* nested item", "+ deep item"] {
                    _ = try drawnMark(before: bullet, 2)
                }
                let empty = try drawnMark(before: "- [ ] open task", 6)
                let ticked = try drawnMark(before: "- [x] done task", 6)
                XCTAssertGreaterThan(zip(empty, ticked).count { $0.differs(from: $1) }, 40, "\(context): both checkboxes look alike")

                let itemAbove = try frame(of: "- [x] done task", 6)
                let marker = try frame(of: "---\n\n| Key")
                let gap = NSRect(x: ceil(marker.minX), y: ceil(itemAbove.maxY), width: 300, height: ceil(marker.maxY - itemAbove.maxY))
                let drawn = try pixels(in: gap, of: textView)
                let fullRows = stride(from: 0, to: drawn.count, by: Int(gap.width)).count { row in
                    drawn[row..<row + Int(gap.width)].allSatisfy { $0.differs(from: drawn[0]) }
                }
                XCTAssertGreaterThan(fullRows, 0, "\(context): no rule between the list and the table")
            }

            let spoken = try XCTUnwrap(textView.accessibilityValue())
            let start = try XCTUnwrap(spoken.range(of: "Caret rests here."))
            let end = try XCTUnwrap(spoken.range(of: "2 * 3.", range: start.lowerBound..<spoken.endIndex))
            XCTAssertEqual(
                String(spoken[start.lowerBound..<end.upperBound]),
                """
                Caret rests here.

                parent item
                nested item
                deep item
                1. first number
                   2) nested number
                open task
                done task



                | Key | Value |
                | --- | --- |
                | bold | | pipe |

                Visit https://example.com/a or team@example.com for 2 * 3.
                """,
                "\(mode) spoken text"
            )
            XCTAssertTrue(spoken.hasPrefix(frontmatter), "frontmatter is read as written")
            XCTAssertEqual(textView.galleyTextStorage.string, text)
            app.assertTextKit2Clean(context: "Tier 1 in \(mode)")
        }
    }

    private struct Pixel {
        let channels: SIMD4<Int16>

        func differs(from other: Pixel) -> Bool {
            let difference = channels &- other.channels
            return max(difference.max(), (0 &- difference).max()) > 4
        }
    }

    private func pixels(in area: NSRect, of view: NSView) throws -> [Pixel] {
        let width = Int(area.width), height = Int(area.height)
        let bitmap = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: width * 4,
                bitsPerPixel: 32
            )
        )
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: area, to: bitmap)
        }
        let bytes = UnsafeRawPointer(try XCTUnwrap(bitmap.bitmapData))
        return (0..<width * height).map { index -> Pixel in
            let channels = bytes.loadUnaligned(fromByteOffset: index * 4, as: SIMD4<UInt8>.self)
            return Pixel(channels: SIMD4<Int16>(truncatingIfNeeded: channels))
        }
    }

    func testOracle4AnEditingSessionLeavesAMinimalGitDiff() async throws {
        let source = [
            "# Tasks", "", "- [ ] first 👩‍👩‍👧 task", "- [x] second task", "",
            "See [the layout](docs/arch.md#layout), [below](#details) and [the web](https://example.com/a?b=1).", "",
            "## Details", "", "Text without a line break at the end"
        ].joined(separator: "\r\n")
        let folder = try makeFolder(["notes.md": source, "docs/arch.md": "# Architecture\n\n## Layout\n\nText.\n"])
        for arguments in [
            ["init", "-q"], ["add", "."],
            ["-c", "user.name=Galley", "-c", "user.email=oracle@galley.local", "commit", "-q", "-m", "Add notes"]
        ] {
            XCTAssertEqual(try OracleProcessRunner.runGit(arguments, in: folder).exitCode, 0)
        }
        let app = try makeApp(opening: folder, file: "notes.md")
        let controller = app.controller
        let textView = controller.editorController.textView
        var openedURLs: [URL] = []
        controller.openExternalURL = {
            openedURLs.append($0)
            return true
        }

        func assertDiff(_ expected: [String], _ what: String, line: UInt = #line) async throws {
            if controller.isDocumentDirty {
                try app.press("s")
            }
            let saved = await oracleWaitUntil { !controller.isDocumentDirty && controller.activeWorkspace?.isBeingSaved == false }
            XCTAssertTrue(saved, "\(what): not saved", line: line)
            let diff = try OracleProcessRunner.runGit(["diff", "--unified=0"], in: folder).stdout
            // By scalars, because Swift takes "\r\n" for one character.
            let changes = diff.unicodeScalars.split(separator: "\n").map(String.init).filter {
                ($0.hasPrefix("+") || $0.hasPrefix("-")) && !$0.hasPrefix("+++") && !$0.hasPrefix("---")
            }
            XCTAssertEqual(changes, expected, what, line: line)
        }
        func placeCaret(after needle: String) {
            let range = (textView.galleyTextStorage.string as NSString).range(of: needle)
            controller.editorController.setSelection(NSRange(location: NSMaxRange(range), length: 0))
            app.finishEvent()
        }
        func caretLine() -> String {
            let textView = controller.editorController.textView
            let text = textView.galleyTextStorage.string as NSString
            return text.substring(with: text.lineRange(for: textView.selectedRange())).trimmingCharacters(in: .newlines)
        }
        func type(_ text: String) {
            textView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            app.finishEvent()
        }
        func perform(_ selector: Selector) {
            textView.doCommand(by: selector)
            app.finishEvent()
        }
        func undoEverything() {
            while textView.undoManager?.canUndo == true {
                textView.undoManager?.undo()
                app.finishEvent()
            }
        }

        placeCaret(after: "first")
        try app.press("l")
        try await assertDiff(["-- [ ] first 👩‍👩‍👧 task\r", "+- [x] first 👩‍👩‍👧 task\r"], "Cmd+L")
        try app.press("l")
        try await assertDiff([], "Cmd+L again")

        placeCaret(after: "second task")
        perform(#selector(NSResponder.insertNewline(_:)))
        type("third")
        perform(#selector(NSResponder.insertNewline(_:)))
        perform(#selector(NSResponder.insertTab(_:)))
        try app.press("b")
        type("nested")
        try app.press("b")
        try await assertDiff(["+- [ ] third\r", "+  - [ ] **nested**\r"], "Enter, Tab and Cmd+B")
        undoEverything()
        try await assertDiff([], "after undoing the new items")

        try app.press("f", [.command, .option])
        let find = controller.editorController.find
        find.bar.query = "task"
        find.findBarQueryDidChange(find.bar)
        find.bar.replacementField.stringValue = "job"
        let searched = await oracleWaitUntil { find.isUpToDate }
        XCTAssertTrue(searched)
        app.assertTextKit2Clean(context: "with matches highlighted")
        find.bar.replaceAllButton.performClick(nil)
        app.finishEvent()
        try await assertDiff(
            [
                "-# Tasks\r", "+# jobs\r",
                "-- [ ] first 👩‍👩‍👧 task\r", "-- [x] second task\r",
                "+- [ ] first 👩‍👩‍👧 job\r", "+- [x] second job\r"
            ],
            "Replace All"
        )
        textView.undoManager?.undo()
        app.finishEvent()
        try await assertDiff([], "one undo after Replace All")
        app.window.makeFirstResponder(textView)

        placeCaret(after: "[the we")
        try app.press("\r", keyCode: 36)
        XCTAssertEqual(openedURLs.map(\.absoluteString), ["https://example.com/a?b=1"])
        placeCaret(after: "[bel")
        try app.press("\r", keyCode: 36)
        XCTAssertEqual(caretLine(), "## Details")
        placeCaret(after: "[the lay")
        try app.press("\r", keyCode: 36)
        XCTAssertEqual(controller.activeRelativePath, "docs/arch.md")
        XCTAssertEqual(caretLine(), "## Layout")
        app.assertTextKit2Clean(context: "after following links")
    }

    /// Oracle 7 of docs/v1.2/SPEC.md. Galley 1.1 froze for minutes on this paragraph.
    func testA64KBParagraphThatIsSlowToParseNeverBlocksTheApp() throws {
        let slow = String(repeating: "**a __b ", count: 8_192)
        let folder = try makeFolder(["note.md": "Note\n", "slow.md": "Before **bold**.\n\n\(slow)\n\nAfter\n"])
        let app = try makeApp(opening: folder, file: "note.md")
        let editor = app.controller.editorController
        func measure(_ name: String, _ action: () throws -> Void) rethrows {
            let start = ContinuousClock.now
            try action()
            app.refreshLayout()
            let milliseconds = EditorBenchRunner.milliseconds(from: start.duration(to: .now))
            print("oracle7 64KB \(name) \(milliseconds) ms")
            XCTAssertLessThan(milliseconds, 1_000, name)
        }
        try measure("open") { try app.controller.openFile(at: folder.appendingPathComponent("slow.md")) }
        let start = (editor.textView.string as NSString).range(of: slow).location
        for (name, location) in [("above", 0), ("inside", start + 32_768)] {
            measure("key \(name)") { editor.textView.insertText("x", replacementRange: NSRange(location: location, length: 0)) }
        }
        XCTAssertEqual(editor.textView.string.utf16.count, "Before **bold**.\n\n\n\nAfter\n".utf16.count + slow.utf16.count + 2)
    }

    func testFarCaretMovesLeaveTheTextInBetweenAlone() throws {
        let text = try String(contentsOf: OracleFixturePaths.resolve().hostile50kURL, encoding: .utf8) as NSString
        let carets = [0.9, 0.2].map { part in
            let start = Int(Double(text.length) * part)
            return text.range(of: "- Item", options: [], range: NSRange(location: start, length: text.length - start)).upperBound
        }
        let app = try HostedOracleApp(warmCapacity: 1)
        addTeardownBlock { @MainActor in app.tearDown() }
        let controller = app.controller
        func moveCaret(to location: Int) {
            controller.editorController.setSelection(NSRange(location: location, length: 0))
            controller.editorController.textView.scrollRangeToVisible(NSRange(location: location, length: 0))
        }
        let ids = try carets.map { caret in
            let folder = try makeFolder(["long.md": text as String])
            let session = try controller.openWorkspace(at: folder, initialFileURL: folder.appendingPathComponent("long.md"))
            moveCaret(to: caret)
            app.refreshLayout()
            return session.id
        }

        var redrawn = 0
        let observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification,
            object: nil,
            queue: nil
        ) { notification in
            nonisolated(unsafe) let storage = notification.object as? NSTextStorage
            MainActor.assumeIsolated {
                if let storage, storage.editedMask == .editedAttributes {
                    redrawn += storage.editedRange.length
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let length = text.length
        var milliseconds: [String: [Double]] = [:]
        func measure(_ name: String, endingAt caret: Int, _ move: () throws -> Void) rethrows {
            redrawn = 0
            let start = ContinuousClock.now
            try move()
            app.refreshLayout()
            milliseconds[name, default: []].append(EditorBenchRunner.milliseconds(from: start.duration(to: .now)))
            XCTAssertEqual(controller.editorController.textView.selectedRange().location, caret, name)
            XCTAssertLessThan(redrawn, 20_000, "\(name) to \(caret): redrew \(redrawn) of \(length)")
        }
        for _ in 1...3 {
            for (id, caret) in zip(ids, carets) {
                try measure("Workspace.hostile_50k.return_to_unloaded", endingAt: caret) {
                    XCTAssertFalse(try controller.selectWorkspace(id: id).wasWarmHit, "the document was unloaded")
                }
                for target in carets.filter({ $0 != caret }) + [caret] {
                    measure("GalleyEditor.hostile_50k.far_caret_jump", endingAt: target) { moveCaret(to: target) }
                }
            }
        }
        for (name, samples) in milliseconds {
            let summary = EditorBenchRunner.summarize(
                name: name,
                warmupCount: 0,
                samplesMilliseconds: samples,
                errorCount: 0,
                workItemCount: samples.count,
                checksum: 0
            )
            print(summary.formattedSummary)
        }
    }
}
