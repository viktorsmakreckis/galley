import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// Where the open file is can change while it is open, and Galley watches the new place.
@MainActor
final class WatchedPlacesTests: FileLifecycleTestCase {
    private let files = FileManager.default

    private func write(_ text: String, to path: String, on desk: Desk) throws {
        try Data(text.utf8).write(to: desk.url(path))
    }

    private func waitForText(_ text: String, on desk: Desk, _ what: String, line: UInt = #line) async throws {
        try await waitUntil("\(what): \(desk.text)", line: line) { desk.text == text }
    }

    // MARK: - When the watcher is late

    func testAChangeToTheOpenFileDoesNotWaitForTheFolder() async throws {
        let desk = try makeDesk(["notes/README.md": "# Hello\n"], watches: true)
        // `notes` takes many seconds to read.
        let rules = (0..<20_000).map { "**/a\($0)/**/b/**/c*\n" }.joined()
        try write(rules, to: "notes/.gitignore", on: desk)
        for index in 0..<2_000 {
            try write("", to: "notes/file\(index).md", on: desk)
        }
        let session = try desk.controller.openWorkspace(at: desk.root)
        let folder = CanonicalFilePath(url: desk.root)
        try await waitUntil("no watcher") { session.watcherBox.isWatching(rootPath: folder) }
        try await Task.sleep(for: .milliseconds(200))

        try write("# Changed\n", to: "notes/README.md", on: desk)
        try await waitForText("# Changed\n", on: desk, "the change")
        XCTAssertNil(session.worktreeSnapshot, "the folder was read too fast to tell")
    }
}
