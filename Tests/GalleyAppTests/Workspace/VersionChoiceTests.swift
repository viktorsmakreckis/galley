import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// While the banner asks which version of a file to keep, no save answers that for the user.
@MainActor
final class VersionChoiceTests: FileLifecycleTestCase {
    private let mine = "mine [b](b.md)\n"
    private let refusal = SaveFailure(fileName: "a.md", reason: .changedOnDisk)

    private func makeDeskWithBanner() async throws -> Desk {
        let desk = try makeDesk(["notes/a.md": "[b](b.md)\n", "notes/b.md": "# B\n"], watches: true)
        try FileManager.default.createSymbolicLink(at: desk.url("notes/link.md"), withDestinationURL: desk.url("notes/a.md"))
        _ = try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        desk.editor.setSelection(NSRange(location: 0, length: 0))
        desk.typeKeys("mine ")
        try await letThemWrite("theirs\n", on: desk)
        return desk
    }

    private func letThemWrite(_ text: String, on desk: Desk) async throws {
        try Data(text.utf8).write(to: desk.url("notes/a.md"))
        try await waitUntil("no banner about \(text)") { desk.editor.conflictBannerState.details?.diskText == text }
    }

    private func expectRefusal(_ count: Int, on desk: Desk, keeping theirs: String, _ what: String = "", line: UInt = #line) async throws {
        try await waitUntil(what, line: line) { desk.errors.count >= count }
        try await waitForSaves(desk)
        XCTAssertEqual(desk.errors as? [SaveFailure], Array(repeating: refusal, count: count), what, line: line)
        XCTAssertEqual(try desk.contents("notes/a.md"), theirs, what, line: line)
        XCTAssertEqual(desk.text, mine, what, line: line)
        XCTAssertTrue(desk.controller.isDocumentDirty, what, line: line)
        XCTAssertTrue(desk.editor.conflictBannerState.isVisible, what, line: line)
        XCTAssertEqual(desk.openFiles, ["a.md"], what, line: line)
        XCTAssertFalse(desk.controller.fileLifecycle.isAsking, what, line: line)
    }

    func testNoWayToSaveReplacesTheOtherVersion() async throws {
        let saveAs: (String) -> (Desk) -> Void = { path in { self.saveCopy($0, to: path) } }
        let ways: [(name: String, save: (Desk) -> Void)] = [
            ("Cmd+S", { $0.press("s") }),
            ("Save As onto itself", saveAs("notes/a.md")),
            ("Save As through a link", saveAs("notes/link.md")),
            ("Cmd+W", { $0.press("w") }),
            ("Cmd+Q", { XCTAssertEqual($0.quit(), .terminateCancel) }),
            ("following a link", { desk in
                desk.editor.setSelection(NSRange(location: 6, length: 0))
                desk.press("\r")
            })
        ]
        for (name, save) in ways {
            let desk = try await makeDeskWithBanner()
            desk.answers = [.save]
            save(desk)
            try await expectRefusal(1, on: desk, keeping: "theirs\n", name)
            save(desk)
            try await expectRefusal(2, on: desk, keeping: "theirs\n", "\(name), again")
            try await letThemWrite("theirs again\n", on: desk)
            save(desk)
            try await expectRefusal(3, on: desk, keeping: "theirs again\n", "\(name), after another change")

            desk.editor.conflictBannerView.keepButton.performClick(nil)
            desk.press("s")
            try await waitUntil(name) { !desk.controller.isDocumentDirty }
            XCTAssertEqual(try desk.contents("notes/a.md"), mine, name)
            XCTAssertFalse(desk.editor.conflictBannerState.isVisible, name)
            XCTAssertEqual(desk.errors.count, 3, name)
        }
    }

    func testASaveWhileTheDiffIsOpenOnlyMakesASound() async throws {
        let desk = try await makeDeskWithBanner()
        desk.editor.conflictBannerView.viewDiffButton.performClick(nil)
        let diff = try XCTUnwrap(desk.editor.activeDiffSheet)
        desk.press("s")
        saveCopy(desk, to: "notes/a.md")
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(desk.ignoredCommands, 3)
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        XCTAssertTrue(desk.editor.activeDiffSheet === diff)
        XCTAssertTrue(desk.editor.conflictBannerState.isVisible)
        XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n")
        XCTAssertEqual(desk.text, mine)
        XCTAssertTrue(desk.controller.isDocumentDirty)

        diff.keepButton.performClick(nil)
        desk.press("s")
        try await waitUntil { !desk.controller.isDocumentDirty }
        XCTAssertEqual(try desk.contents("notes/a.md"), mine)
        XCTAssertEqual(desk.ignoredCommands, 3)
    }

    func testKeepMyEditsIsOnlyAboutTheVersionInTheBanner() async throws {
        for isBannerUpAgain in [true, false] {
            let desk = try await makeDeskWithBanner()
            desk.editor.conflictBannerView.keepButton.performClick(nil)
            XCTAssertFalse(desk.editor.conflictBannerState.isVisible)
            if isBannerUpAgain {
                try await letThemWrite("theirs again\n", on: desk)
            } else {
                try Data("theirs again\n".utf8).write(to: desk.url("notes/a.md"))
            }
            desk.press("s")
            try await expectRefusal(1, on: desk, keeping: "theirs again\n", "banner up: \(isBannerUpAgain)")
        }
    }

    func testAfterReloadThereIsNothingToSave() async throws {
        let desk = try await makeDeskWithBanner()
        desk.editor.conflictBannerView.reloadButton.performClick(nil)
        try await waitUntil { desk.text == "theirs\n" }
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertFalse(desk.editor.conflictBannerState.isVisible)
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n")
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        XCTAssertEqual(desk.quit(), .terminateNow)
    }

    func testSaveAsUnderAnotherNameStaysAllowed() async throws {
        let desk = try await makeDeskWithBanner()
        saveCopy(desk, to: "notes/mine.md")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/mine.md"), mine)
        XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n")
        XCTAssertEqual(desk.openFiles, ["mine.md"])
        XCTAssertFalse(desk.editor.conflictBannerState.isVisible)
        XCTAssertFalse(desk.controller.isDocumentDirty)

        desk.typeKeys("more ")
        desk.press("s")
        try await waitUntil { !desk.controller.isDocumentDirty }
        XCTAssertEqual(try desk.contents("notes/mine.md"), desk.text)
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
    }

    /// The banner comes up while a save hangs.
    private func makeDeskWithBannerDuringASave() async throws -> (Desk, SlowDisk) {
        let desk = try makeDesk(["notes/a.md": "[b](b.md)\n"])
        let file = desk.url("notes/a.md")
        _ = try desk.controller.openStandaloneFile(at: file)
        desk.editor.setSelection(NSRange(location: 0, length: 0))
        desk.typeKeys("mine ")
        try Data("theirs\n".utf8).write(to: file)
        let evaluated = try await desk.controller.workspaceCoordinator.documentIO.evaluateExternalChange(at: file)
        let theirs = try XCTUnwrap(evaluated)
        let disk = try await startSlowSave(desk, of: "notes/a.md")
        desk.editor.handleWatcherEvent(.documentReloaded(url: file, outcome: theirs.outcome, state: theirs.state))
        XCTAssertTrue(desk.editor.conflictBannerState.isVisible)
        return (desk, disk)
    }

    func testAnEarlierSaveLeavesTheDiffOpen() async throws {
        let (desk, disk) = try await makeDeskWithBannerDuringASave()
        desk.editor.conflictBannerView.viewDiffButton.performClick(nil)
        let diff = try XCTUnwrap(desk.editor.activeDiffSheet)
        disk.letGo()
        try await waitForSaves(desk)
        XCTAssertTrue(desk.editor.activeDiffSheet === diff)
        XCTAssertEqual(desk.ignoredCommands, 1)
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n")
        XCTAssertTrue(desk.controller.isDocumentDirty)
    }

    func testARefusedSaveIsNotMadeUpForLater() async throws {
        let (desk, disk) = try await makeDeskWithBannerDuringASave()
        desk.press("s")
        XCTAssertEqual(desk.errors as? [SaveFailure], [refusal], "the message doesn't wait for the slow disk")
        desk.editor.keepMyEdits()
        disk.letGo()
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n", "Cmd+S was pressed before the user had chosen")
        XCTAssertTrue(desk.controller.isDocumentDirty)

        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), mine)
        XCTAssertFalse(desk.controller.isDocumentDirty)
        XCTAssertEqual(desk.errors.count, 1)
    }
}
