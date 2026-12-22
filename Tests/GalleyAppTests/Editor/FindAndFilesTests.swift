import AppKit
import XCTest
@testable import GalleyApp

/// The find bar together with the commands that save, close and switch files.
@MainActor
final class FindAndFilesTests: FileLifecycleTestCase {
    private let files = ["notes/a.md": EditorHarness.slowText, "notes/b.md": "cat b\n"]

    /// Shows `a.md` in a folder, with `b.md` in a workspace of its own behind it.
    private func makeTwoWorkspaces() throws -> Desk {
        let desk = try makeDesk(files)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/b.md"))
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        return desk
    }

    private func replaceAllAfterASlowSearch(in desk: Desk) -> FindController {
        let find = desk.editor.find
        find.startSlowSearch(replacement: "dog")
        find.findBarReplaceAll(find.bar)
        return find
    }

    private func isInFindField(_ desk: Desk) -> Bool {
        (desk.controller.window?.firstResponder as? NSView)?.isDescendant(of: desk.editor.find.bar.queryField) == true
    }

    func testLeavingADocumentDropsAReplacementThatWaits() async throws {
        let ways: [(name: String, leave: (Desk) throws -> Void)] = [
            ("opening another file", { try $0.controller.openFile(atRelativePath: "b.md") }),
            ("closing", { $0.press("w") })
        ]
        for (name, leave) in ways {
            for hasEdits in [false, true] {
                let what = "\(name), unsaved edits: \(hasEdits)"
                let desk = try makeTwoWorkspaces()
                desk.answers = [.discard]
                if hasEdits {
                    desk.type("edit ")
                }
                _ = replaceAllAfterASlowSearch(in: desk)
                try leave(desk)
                XCTAssertEqual(desk.questions.count, hasEdits ? 1 : 0, what)
                XCTAssertEqual(desk.text, "cat b\n", what)
                try await Task.sleep(for: .seconds(2))
                XCTAssertEqual(desk.text, "cat b\n", what)
                XCTAssertFalse(desk.controller.workspaces.contains(where: \.isDirty), what)
                XCTAssertEqual(try desk.contents("notes/a.md"), files["notes/a.md"], what)
                XCTAssertTrue(desk.errors.isEmpty, what)
            }
        }
    }

    func testAReplacementThatEndsBehindTheSaveQuestionIsSavedToo() async throws {
        let desk = try makeTwoWorkspaces()
        desk.type("edit ")
        var answer: ((UnsavedChangesChoice) -> Void)?
        desk.controller.askAboutUnsavedChanges = { _, _, completion in answer = completion }
        let find = replaceAllAfterASlowSearch(in: desk)
        desk.press("w")
        try await waitUntil { find.isUpToDate && desk.text.hasSuffix("dog dog\n") }
        answer?(.save)
        try await waitUntil { desk.openFiles == ["b.md"] }
        XCTAssertEqual(try desk.contents("notes/a.md"), "edit " + EditorHarness.slowText.replacingOccurrences(of: "cat", with: "dog"))
        XCTAssertEqual(desk.text, "cat b\n")
    }

    func testSavingFromTheFindField() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.type("edit ")
        desk.press("f")
        XCTAssertTrue(isInFindField(desk))
        desk.press("s")
        try await waitUntil { !desk.controller.isDocumentDirty }
        XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
        XCTAssertTrue(isInFindField(desk))

        saveCopy(desk, to: "notes/c.md")
        try await waitUntil { desk.controller.activeFileURL?.lastPathComponent == "c.md" }
        XCTAssertEqual(try desk.contents("notes/c.md"), "edit # A\n")
        XCTAssertTrue(desk.editor.find.isOpen)
        XCTAssertTrue(desk.errors.isEmpty)
    }

    func testCancellingTheSaveSheetGoesBackToTheFindField() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.controller.askAboutUnsavedChanges = SavePrompts.showUnsavedChangesSheet
        desk.type("edit ")
        desk.press("f")
        desk.press("w")
        let window = try XCTUnwrap(desk.controller.window)
        XCTAssertTrue(texts(in: window.attachedSheet).contains { $0.contains("a.md") })
        try click("Cancel", in: window.attachedSheet)
        try await waitUntil { window.sheets.isEmpty }
        XCTAssertEqual(desk.openFiles, ["a.md"])
        XCTAssertTrue(desk.editor.find.isOpen)
        XCTAssertTrue(isInFindField(desk))
        XCTAssertEqual(desk.text, "edit # A\n")
    }
}
