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

    func testAnUnattendedAppNeverAsks() throws {
        let desk = try makeDesk(notes)
        let delegate = try launch(on: desk, ["--hold-seconds", "1000000"])
        let controller = try edit(delegate)
        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateNow)
        XCTAssertNil(controller.window?.attachedSheet)
    }
}
