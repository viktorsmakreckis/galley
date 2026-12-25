import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
class FileLifecycleTestCase: XCTestCase {
    @MainActor
    final class Desk {
        let base: URL
        let root: URL
        let controller: MainWindowController
        let coordinator: GalleyInputCoordinator
        var questions: [UnsavedChangesQuestion] = []
        var suggestions: [SaveLocationSuggestion] = []
        var linkQuestions: [LinkQuestion] = []
        var agreesToLinks = true
        var conversionQuestions: [SaveFailure] = []
        var agreesToConvert = false
        var errors: [any Error] = []
        var replies: [Bool] = []
        var ignoredCommands = 0
        var answers: [UnsavedChangesChoice] = [.cancel]
        var saveTo: URL?
        var whileAsking: (() -> Void)?

        var editor: GalleyEditorController { controller.editorController }
        /// A copy, made in one go. Swift compares the string of the storage itself letter by letter, and a test that waits
        /// for a text then keeps the main thread from showing it.
        var text: String {
            let string = editor.textView.galleyTextStorage.mutableString
            var letters = [UInt16](repeating: 0, count: string.length)
            string.getCharacters(&letters, range: NSRange(location: 0, length: letters.count))
            return String(decoding: letters, as: UTF16.self)
        }
        var openFiles: [String] {
            controller.workspaces.map { $0.activeFileURL?.lastPathComponent ?? "untitled" }
        }

        init(
            files: [String: String] = [:],
            in folder: URL = FileManager.default.temporaryDirectory,
            warmCapacity: Int = 6,
            watches: Bool = false,
            recovery: RecoveryStore? = nil,
            documentIO: CoordinatedDocumentIO = CoordinatedDocumentIO()
        ) throws {
            TestApplication.start()
            base = folder
                .appendingPathComponent("galley-lifecycle-\(UUID().uuidString)", isDirectory: true)
            root = base.appendingPathComponent("notes", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for (path, text) in files {
                let url = base.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url)
            }
            controller = MainWindowController(
                contentRect: NSRect(x: 0, y: 0, width: 1_200, height: 760),
                documentIO: documentIO,
                autoWatchFiles: watches,
                sessionStore: SessionStore(fileURL: base.appendingPathComponent("session.json")),
                recoveryStore: recovery,
                warmCapacity: warmCapacity
            )
            coordinator = GalleyInputCoordinator(builtMainMenu: MainMenuBuilder.build(registry: .default))
            coordinator.attach(to: controller, installEventMonitor: false)
            controller.onError = { [weak self] in self?.errors.append($0) }
            controller.fileLifecycle.signalIgnoredCommand = { [weak self] in self?.ignoredCommands += 1 }
            controller.askAboutUnsavedChanges = { [weak self] _, question, completion in
                guard let self else { return }
                questions.append(question)
                whileAsking?()
                completion(answers.count > 1 ? answers.removeFirst() : answers[0])
            }
            controller.askWhereToSave = { [weak self] _, suggestion, completion in
                guard let self else { return }
                suggestions.append(suggestion)
                completion(saveTo)
            }
            controller.askAboutLink = { [weak self] _, question, completion in
                guard let self else { return }
                linkQuestions.append(question)
                completion(agreesToLinks)
            }
            controller.askToConvert = { [weak self] _, failure, completion in
                guard let self else { return completion(false) }
                conversionQuestions.append(failure)
                completion(agreesToConvert)
            }
        }

        func url(_ path: String) -> URL {
            base.appendingPathComponent(path).standardizedFileURL
        }

        func contents(_ path: String) throws -> String {
            try String(contentsOf: url(path), encoding: .utf8)
        }

        func type(_ text: String) {
            editor.setSelection(NSRange(location: 0, length: 0))
            editor.textView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.textView.breakUndoCoalescing()
        }

        /// Types at the caret like a keyboard does. "\u{7F}" is the Delete key.
        func typeKeys(_ keys: String) {
            let window = controller.window!
            window.makeFirstResponder(editor.textView)
            for key in keys.map(String.init) {
                for kind in [NSEvent.EventType.keyDown, .keyUp] {
                    window.sendEvent(
                        NSEvent.keyEvent(
                            with: kind, location: .zero, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: window.windowNumber, context: nil,
                            characters: key, charactersIgnoringModifiers: key, isARepeat: false,
                            keyCode: key == "\u{7F}" ? 51 : 0
                        )!
                    )
                }
                finishEvent()
            }
        }

        /// Between two real events, AppKit ends the undo group.
        func finishEvent() {
            RunLoop.current.run(until: Date())
        }

        func compose(_ text: String) {
            editor.textView.setMarkedText(
                text,
                selectedRange: NSRange(location: (text as NSString).length, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
        }

        func press(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command) {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: controller.window!.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0
            )!
            XCTAssertTrue(coordinator.dispatchKeyEvent(event), "nothing took \(key)")
        }

        func quit() -> NSApplication.TerminateReply {
            controller.prepareToQuit { [weak self] in self?.replies.append($0) }
        }

        func close() {
            // What a test put here often holds this desk, which holds the controller.
            whileAsking = nil
            controller.askAboutUnsavedChanges = { _, _, completion in completion(.cancel) }
            controller.askWhereToSave = { _, _, completion in completion(nil) }
            controller.askAboutLink = { _, _, completion in completion(false) }
            controller.askToConvert = { _, _, completion in completion(false) }
            coordinator.detach()
            controller.shutdownWorkspaces()
            controller.close()
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: base)
        }
    }

    func makeDesk(
        _ files: [String: String] = [:],
        in folder: URL = FileManager.default.temporaryDirectory,
        warmCapacity: Int = 6,
        watches: Bool = false,
        recovery: RecoveryStore? = nil,
        documentIO: CoordinatedDocumentIO = CoordinatedDocumentIO()
    ) throws -> Desk {
        let desk = try Desk(
            files: files, in: folder, warmCapacity: warmCapacity, watches: watches, recovery: recovery, documentIO: documentIO
        )
        addTeardownBlock { @MainActor in desk.close() }
        return desk
    }

    /// Starts the whole app on `app-session.json`.
    func launch(_ arguments: [String], on desk: Desk) throws -> GalleyAppDelegate {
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

    /// Mounts an empty disk image without showing it in the Finder.
    func makeVolume(_ format: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("galley-volume-\(UUID().uuidString)")
        let volume = folder.appendingPathComponent("volume", isDirectory: true)
        try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appendingPathComponent("volume.dmg").path
        try XCTSkipUnless(
            hdiutil("create", "-size", "20m", "-fs", format, "-volname", "Galley", image)
                && hdiutil("attach", "-nobrowse", "-mountpoint", volume.path, image),
            "no \(format) volume here"
        )
        addTeardownBlock { _ = hdiutil("detach", "-force", volume.path) }
        return volume
    }

    func makeSlow(_ fileURL: URL) -> SlowDisk {
        let disk = SlowDisk(fileURL)
        addTeardownBlock { disk.remove() }
        return disk
    }

    /// Presses Cmd+S on the document on screen, and returns when its save is stuck on the slow disk.
    func startSlowSave(_ desk: Desk, of path: String) async throws -> SlowDisk {
        let disk = makeSlow(desk.url(path))
        desk.press("s")
        try await waitUntil("the save never reached the disk") { disk.isHoldingASave }
        return disk
    }

    /// Afterwards the save has ended, but nothing on the main thread has heard of it yet.
    func blockTheMainThread(until isWritten: () throws -> Bool) rethrows {
        for _ in 0..<1_000 {
            if try isWritten() {
                break
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        Thread.sleep(forTimeInterval: 0.05)
    }

    func saveCopy(_ desk: Desk, to path: String) {
        desk.saveTo = desk.url(path)
        desk.press("S", [.command, .shift])
    }

    func waitUntil(
        _ what: String = "",
        line: UInt = #line,
        _ condition: @escaping () -> Bool
    ) async throws {
        for _ in 0..<500 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), what, line: line)
    }

    func waitForSaves(_ desk: Desk) async throws {
        try await waitUntil("a save never ended") { !desk.controller.workspaces.contains(where: \.isBeingSaved) }
    }

    func letTheSaveStart() async {
        await Task.yield()
    }

    func giveWrongFollowUpsTime() async throws {
        try await Task.sleep(for: .milliseconds(100))
    }

    func letTheWatchersStart(_ desk: Desk) async throws {
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        for session in desk.controller.workspaces {
            if let fileURL = session.activeFileURL {
                // Waits for the bookmark, which is made on the same queue.
                _ = await desk.controller.workspaceCoordinator.documentIO.whereabouts(of: fileURL)
            }
        }
        try await giveWrongFollowUpsTime()
    }

    let notes = ["notes/a.md": "# A\n", "notes/b.md": "# B\n"]

    /// Opens the Quick Switcher, and returns what it says when it has no files.
    func emptyQuickSwitcher(_ desk: Desk) -> String? {
        desk.controller.openQuickSwitcher(nil)
        let panel = desk.controller.panelCoordinator.quickSwitcherPanel
        let words = views(NSTextField.self, in: panel.window).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
        return words.first { ["Reading the folder…", "No files in workspace"].contains($0) }
    }

    func views<View: NSView>(_ type: View.Type, in sheet: NSWindow?) -> [View] {
        func found(under view: NSView) -> [View] {
            (view as? View).map { [$0] } ?? view.subviews.flatMap(found)
        }
        return sheet?.contentView.map(found) ?? []
    }

    func texts(in sheet: NSWindow?) -> [String] {
        views(NSTextField.self, in: sheet).map(\.stringValue)
    }

    func click(_ title: String, in sheet: NSWindow?) throws {
        try XCTUnwrap(views(NSButton.self, in: sheet).first { $0.title == title }, "no \(title) button").performClick(nil)
    }
}

/// Another app that has a file open and doesn't give it up right away, like a slow share or a sync client.
final class SlowDisk: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let gate = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var hasBeenAsked = false

    var isHoldingASave: Bool {
        lock.withLock { hasBeenAsked }
    }

    init(_ fileURL: URL) {
        presentedItemURL = fileURL
        super.init()
        NSFileCoordinator.addFilePresenter(self)
    }

    func relinquishPresentedItem(toReader reader: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
        waitForTheDisk()
        reader(nil)
    }

    func relinquishPresentedItem(toWriter writer: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
        waitForTheDisk()
        writer(nil)
    }

    func letGo() {
        gate.signal()
    }

    func remove() {
        letGo()
        NSFileCoordinator.removeFilePresenter(self)
    }

    private func waitForTheDisk() {
        lock.withLock { hasBeenAsked = true }
        gate.wait()
        gate.signal()
    }
}

func hdiutil(_ arguments: String...) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    process.arguments = arguments + ["-quiet"]
    guard (try? process.run()) != nil else {
        return false
    }
    process.waitUntilExit()
    return process.terminationStatus == 0
}
