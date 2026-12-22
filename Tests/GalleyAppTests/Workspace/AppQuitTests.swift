import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
final class AppQuitTests: FileLifecycleTestCase {
    private func launch(on desk: Desk, _ arguments: [String] = []) throws -> GalleyAppDelegate {
        let keymap = desk.url("keymap.json")
        try Data("{}".utf8).write(to: keymap)
        let delegate = GalleyAppDelegate(
            configuration: .parse(arguments: [
                "--open", desk.url("notes/a.md").path,
                "--session-file", desk.url("app-session.json").path,
                "--keymap-file", keymap.path
            ] + arguments),
            launchStart: .now
        )
        let menu = NSApplication.shared.mainMenu
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        addTeardownBlock { @MainActor in
            delegate.windowController?.window?.orderOut(nil)
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            NSApplication.shared.mainMenu = menu
        }
        return delegate
    }

    private func edit(_ delegate: GalleyAppDelegate) throws -> MainWindowController {
        let controller = try XCTUnwrap(delegate.windowController)
        controller.editorController.textView.insertText("edit ", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(controller.isDocumentDirty)
        return controller
    }

    func testTheAppAsksBeforeItQuits() async throws {
        let desk = try makeDesk(notes)
        let delegate = try launch(on: desk)
        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateNow)
        let controller = try edit(delegate)
        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
        XCTAssertTrue(texts(in: window.attachedSheet).contains { $0.contains("“a.md”") })
        try click("Cancel", in: window.attachedSheet)
        try await waitUntil { window.attachedSheet == nil }
        XCTAssertTrue(controller.isDocumentDirty)
    }

    func testTheCloseButtonAsksToQuitOnlyOnce() async throws {
        let desk = try makeDesk(notes)
        let delegate = try launch(on: desk)
        var quits = 0
        delegate.terminate = { quits += 1 }
        let controller = try edit(delegate)
        let window = try XCTUnwrap(controller.window)
        window.performClose(nil)
        XCTAssertEqual(quits, 1)
        XCTAssertTrue(window.isVisible)

        let disk = SlowDisk(desk.url("notes/a.md"))
        addTeardownBlock { disk.remove() }
        controller.saveDocument(nil)
        try await waitUntil { disk.isHoldingASave }
        controller.editorController.textView.insertText("late ", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
        window.performClose(nil)
        XCTAssertEqual(quits, 1, "a second terminate would exit without waiting for the save")
        try await waitUntil { self.texts(in: window.attachedSheet).contains("“a.md” is still being saved.") }
        window.performClose(nil)
        XCTAssertEqual(window.delegate?.windowShouldClose?(window), false)
        XCTAssertEqual(quits, 1)

        disk.letGo()
        try await waitUntil { self.texts(in: window.attachedSheet).contains { $0.contains("changes you made to “a.md”") } }
        try click("Cancel", in: window.attachedSheet)
        try await waitUntil { window.attachedSheet == nil }
        window.performClose(nil)
        XCTAssertEqual(quits, 2, "after a cancelled quit the button works again")
    }

    func testARefusedSaveShowsOneMessageAtATime() async throws {
        let desk = try makeDesk(notes)
        let delegate = try launch(on: desk)
        let controller = try edit(delegate)
        let editor = controller.editorController
        let window = try XCTUnwrap(controller.window)
        let menuKeys = try XCTUnwrap(window.delegate as? GalleyInputCoordinator)
        func press(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 1
            ))
            XCTAssertTrue(menuKeys.dispatchKeyEvent(event))
        }
        var sounds = 0
        controller.fileLifecycle.signalIgnoredCommand = { sounds += 1 }
        controller.workspaceCoordinator.waitForPendingWatcherStartups()
        try Data("theirs\n".utf8).write(to: desk.url("notes/a.md"))
        try await waitUntil { editor.conflictBannerState.isVisible }

        for _ in 1...2 {
            for _ in 1...3 {
                try press("s")
            }
            try await waitUntil { self.texts(in: window.attachedSheet).contains("“a.md” couldn’t be saved.") }
            XCTAssertTrue(texts(in: window.attachedSheet).contains(
                "Another app changed the file. Choose which version to keep in the bar above the text."
            ))
            try press("s")
            try click("OK", in: window.attachedSheet)
            try await waitUntil { window.attachedSheet == nil }
            try await giveWrongFollowUpsTime()
            XCTAssertNil(window.attachedSheet, "one message is enough")
            XCTAssertTrue(editor.conflictBannerState.isVisible)
        }
        XCTAssertEqual(sounds, 0)

        editor.conflictBannerView.viewDiffButton.performClick(nil)
        let diff = try XCTUnwrap(editor.activeDiffSheet)
        try press("s")
        XCTAssertEqual(sounds, 1)
        try press("S", [.command, .shift])
        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateCancel)
        XCTAssertTrue(editor.activeDiffSheet === diff)
        XCTAssertTrue(window.attachedSheet === diff.sheetWindow)
        XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n")
        XCTAssertTrue(controller.isDocumentDirty)

        diff.closeButton.performClick(nil)
        try await waitUntil { window.attachedSheet == nil }
        try await giveWrongFollowUpsTime()
        XCTAssertNil(window.attachedSheet, "no message is left over from the time the diff was open")
    }

    func testAnUnattendedAppNeverAsks() throws {
        let desk = try makeDesk(notes)
        let delegate = try launch(on: desk, ["--hold-seconds", "1000000"])
        let controller = try edit(delegate)
        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateNow)
        XCTAssertNil(controller.window?.attachedSheet)
    }
}
