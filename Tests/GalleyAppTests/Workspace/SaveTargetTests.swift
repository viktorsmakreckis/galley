import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// A save only writes over what was at its path when the user asked for it.
@MainActor
final class SaveTargetTests: FileLifecycleTestCase {
    private func makeNote(_ text: String, savedTo path: String, on desk: Desk) {
        desk.press("n")
        desk.type(text)
        desk.saveTo = desk.url(path)
        desk.press("s")
    }

    func testAFileThatChangedSinceTheSaveWasAskedForIsKept() async throws {
        typealias Change = (_ file: URL) throws -> Void
        let write: Change = { try Data("theirs\n".utf8).write(to: $0) }
        let replace: Change = { try Data("theirs\n".utf8).write(to: $0, options: .atomic) }
        let delete: Change = { try FileManager.default.removeItem(at: $0) }
        let cases: [(target: String, change: Change, onDisk: String?, reason: SaveFailure.Reason)] = [
            ("notes/a.md", write, "theirs\n", .changedOnDisk),
            ("notes/a.md", replace, "theirs\n", .changedOnDisk),
            ("notes/a.md", delete, nil, .goneMeanwhile),
            ("notes/b.md", write, "theirs\n", .nameTakenMeanwhile),
            ("notes/b.md", replace, "theirs\n", .nameTakenMeanwhile),
            ("notes/b.md", delete, nil, .goneMeanwhile),
            ("new.md", write, "theirs\n", .nameTakenMeanwhile)
        ]
        for (index, (target, change, onDisk, reason)) in cases.enumerated() {
            let what = "case \(index)"
            let desk = try makeDesk(notes)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.type("mine ")
            let disk = makeSlow(desk.url(target))
            if target == "notes/a.md" {
                desk.press("s")
            } else {
                saveCopy(desk, to: target)
            }
            try await waitUntil(what) { disk.isHoldingASave }
            try change(desk.url(target))
            disk.letGo()
            try await waitForSaves(desk)

            XCTAssertEqual(try? desk.contents(target), onDisk, what)
            XCTAssertEqual(desk.errors as? [SaveFailure], [SaveFailure(fileName: desk.url(target).lastPathComponent, reason: reason)], what)
            XCTAssertEqual(desk.text, "mine # A\n", what)
            XCTAssertTrue(desk.controller.isDocumentDirty, what)
            XCTAssertEqual(desk.openFiles, ["a.md"], what)
            XCTAssertEqual(desk.editor.conflictBannerState.isVisible, reason == .changedOnDisk, what)

            if reason != .changedOnDisk {
                saveCopy(desk, to: target)
                try await waitForSaves(desk)
                XCTAssertEqual(try desk.contents(target), "mine # A\n", "\(what): asking again is a new decision")
            }
        }
    }

    func testACopyThatWaitedDoesNotReplaceALaterFile() async throws {
        let desk = try makeDesk(notes)
        let stuck = makeSlow(desk.url("q.md"))
        makeNote("old", savedTo: "q.md", on: desk)
        try await waitUntil { stuck.isHoldingASave }
        saveCopy(desk, to: "q.md")
        try Data("later".utf8).write(to: desk.url("q.md"))
        stuck.letGo()
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("q.md"), "later")
        XCTAssertEqual(desk.errors as? [SaveFailure], [SaveFailure(fileName: "q.md", reason: .nameTakenMeanwhile)])
        XCTAssertEqual(desk.openFiles, ["untitled"])
        XCTAssertEqual(desk.text, "old")
        XCTAssertTrue(desk.controller.isDocumentDirty)
    }

    func testALaterNoteDoesNotReplaceACopyMadeWhileASaveIsStuck() async throws {
        let desk = try makeDesk(notes)
        let stuck = makeSlow(desk.url("x.md"))
        makeNote("old", savedTo: "x.md", on: desk)
        try await waitUntil { stuck.isHoldingASave }
        saveCopy(desk, to: "q.md")
        makeNote("later", savedTo: "q.md", on: desk)
        try await waitUntil { !desk.errors.isEmpty }
        stuck.letGo()
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("q.md"), "old")
        XCTAssertEqual(try desk.contents("x.md"), "old")
        XCTAssertEqual(desk.errors as? [SaveFailure], [SaveFailure(fileName: "q.md", reason: .openInAnotherWorkspace)])
        XCTAssertEqual(desk.openFiles, ["q.md", "untitled"])
        XCTAssertEqual(desk.text, "later")
        XCTAssertTrue(desk.controller.isDocumentDirty)
    }

    func testADocumentMayReplaceWhatItsOwnEarlierSavesWrote() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("one ")
        let disk = makeSlow(desk.url("notes/a.md"))
        desk.press("s")
        try await waitUntil { disk.isHoldingASave }
        for path in ["new.md", "notes/b.md", "notes/a.md", "new.md", "notes/b.md"] {
            saveCopy(desk, to: path)
        }
        desk.type("two ")
        desk.press("s")
        disk.letGo()
        try await waitForSaves(desk)
        XCTAssertTrue(desk.errors.isEmpty, "\(desk.errors)")
        // Each save has the text of its moment, and the last one went to the last place.
        XCTAssertEqual(try desk.contents("new.md"), "one # A\n")
        XCTAssertEqual(try desk.contents("notes/a.md"), "one # A\n")
        XCTAssertEqual(try desk.contents("notes/b.md"), "two one # A\n")
        XCTAssertEqual(desk.openFiles, ["b.md"])
        XCTAssertFalse(desk.controller.isDocumentDirty)
    }

    func testAnOwnVersionThatAnotherAppBroughtBackIsKept() async throws {
        for reloadsBySaving in [true, false] {
            let desk = try makeDesk(notes)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.type("mine ")
            desk.press("s")
            try await waitForSaves(desk)
            try Data("theirs\n".utf8).write(to: desk.url("notes/a.md"))
            if reloadsBySaving {
                desk.press("s")
                try await waitForSaves(desk)
            } else {
                _ = try await desk.editor.reloadFromDisk()
            }
            XCTAssertEqual(desk.text, "theirs\n", "nothing was typed, so the newer version is shown")

            try Data("mine # A\n".utf8).write(to: desk.url("notes/a.md"))
            desk.type("new ")
            desk.press("s")
            try await waitForSaves(desk)
            XCTAssertEqual(try desk.contents("notes/a.md"), "mine # A\n")
            XCTAssertTrue(desk.editor.conflictBannerState.isVisible)
        }
    }

    func testASaveInAnOpenFolderRemovesWhatACrashLeftThere() async throws {
        for isInFolder in [true, false] {
            let leftover = "notes/.galley-tmp-\(UUID().uuidString).tmp"
            let desk = try makeDesk(["notes/a.md": "# A\n", leftover: "half"])
            let twoDaysAgo = Date(timeIntervalSinceNow: -48 * 60 * 60)
            try FileManager.default.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: desk.url(leftover).path)
            _ = isInFolder
                ? try desk.controller.openWorkspace(at: desk.root, initialFileURL: desk.url("notes/a.md"))
                : try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.type("edit ")
            desk.press("s")
            try await waitForSaves(desk)
            if isInFolder {
                try await waitUntil { !FileManager.default.fileExists(atPath: desk.url(leftover).path) }
            } else {
                try await giveWrongFollowUpsTime()
                XCTAssertTrue(FileManager.default.fileExists(atPath: desk.url(leftover).path), "macOS could ask about the folder")
            }
            XCTAssertEqual(try desk.contents("notes/a.md"), "edit # A\n")
        }
    }

    func testPressingSaveTwiceKeepsAVersionThatWasNeverShown() async throws {
        let desk = try makeDesk(notes)
        _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
        desk.type("mine ")
        try Data("theirs\n".utf8).write(to: desk.url("notes/a.md"))
        desk.press("s")
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "theirs\n")
        XCTAssertEqual(desk.errors.count, 1, "one message is enough")
        XCTAssertTrue(desk.editor.conflictBannerState.isVisible)

        try Data("theirs again\n".utf8).write(to: desk.url("notes/a.md"))
        desk.editor.keepMyEdits()
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "theirs again\n", "the banner was about another version")
        XCTAssertEqual(desk.errors.count, 2)
        XCTAssertTrue(desk.editor.conflictBannerState.isVisible)

        desk.editor.keepMyEdits()
        desk.press("s")
        try await waitForSaves(desk)
        XCTAssertEqual(try desk.contents("notes/a.md"), "mine # A\n")
        XCTAssertEqual(desk.errors.count, 2)
    }

    func testTwoSpellingsOfANewFileAreOneFile() async throws {
        for (first, second) in [("New.md", "new.md"), ("n\u{e9}.md", "ne\u{301}.md")] {
            let desk = try makeDesk(notes)
            let disks = [makeSlow(desk.url(first)), makeSlow(desk.url(second))]
            makeNote("first", savedTo: first, on: desk)
            try await waitUntil { disks[0].isHoldingASave }
            makeNote("second", savedTo: second, on: desk)
            try await waitUntil { !desk.errors.isEmpty }
            disks.forEach { $0.letGo() }
            try await waitForSaves(desk)
            XCTAssertEqual(desk.errors as? [SaveFailure], [SaveFailure(fileName: second, reason: .openInAnotherWorkspace)])
            XCTAssertEqual(try desk.contents(first), "first")
            XCTAssertEqual(desk.controller.workspaces.map(\.isDirty), [false, true])
        }
    }

    /// APFS also takes ß for ss, which `lowercased()` doesn't, so here only the volume knows.
    func testTheVolumeHasTheLastWordOnNames() async throws {
        let desk = try makeDesk(notes)
        let disks = [makeSlow(desk.url("stra\u{df}e.md")), makeSlow(desk.url("STRASSE.md"))]
        makeNote("first", savedTo: "stra\u{df}e.md", on: desk)
        makeNote("second", savedTo: "STRASSE.md", on: desk)
        try await waitUntil { disks.allSatisfy(\.isHoldingASave) }
        disks.forEach { $0.letGo() }
        try await waitForSaves(desk)
        let onDisk = try FileManager.default.contentsOfDirectory(at: desk.base, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
        try XCTSkipIf(onDisk.count == 2, "this volume keeps the two names apart")
        XCTAssertEqual((desk.errors as? [SaveFailure])?.map(\.reason), [.nameTakenMeanwhile])
        XCTAssertEqual(desk.controller.workspaces.filter(\.isDirty).count, 1)
    }

    func testOtherKindsOfVolumes() async throws {
        for (format, ignoresCase) in [("Case-sensitive APFS", false), ("ExFAT", true)] {
            let volume = try makeVolume(format)
            let desk = try makeDesk(notes, in: volume)
            let file = desk.url("notes/a.md")
            let date = Date(timeIntervalSince1970: 1_577_923_200)
            try FileManager.default.setAttributes([.creationDate: date], ofItemAtPath: file.path)
            _ = try desk.controller.openStandaloneFile(at: file)
            desk.type("mine ")
            desk.press("s")
            try await waitForSaves(desk)
            XCTAssertEqual(try desk.contents("notes/a.md"), "mine # A\n", format)
            XCTAssertEqual(try file.resourceValues(forKeys: [.creationDateKey]).creationDate, date, format)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: desk.root.path).sorted(), ["a.md", "b.md"], format)
            XCTAssertTrue(desk.errors.isEmpty, "\(format) \(desk.errors)")

            makeNote("first", savedTo: "New.md", on: desk)
            try await waitForSaves(desk)
            makeNote("second", savedTo: "new.md", on: desk)
            try await waitForSaves(desk)
            XCTAssertEqual(try desk.contents("New.md"), "first", format)
            XCTAssertEqual(try desk.contents("new.md"), ignoresCase ? "first" : "second", format)
            XCTAssertEqual(desk.errors.count, ignoresCase ? 1 : 0, "\(format) \(desk.errors)")

            // Behind a save that hangs, file coordination hands out the first name for the second file too,
            // even where they differ. Then the second save must be refused.
            let disks = [makeSlow(desk.url("Slow.md")), makeSlow(desk.url("slow.md"))]
            makeNote("first", savedTo: "Slow.md", on: desk)
            try await waitUntil(format) { disks[0].isHoldingASave }
            makeNote("second", savedTo: "slow.md", on: desk)
            try await giveWrongFollowUpsTime()
            disks.forEach { $0.letGo() }
            try await waitForSaves(desk)
            XCTAssertEqual(try desk.contents("Slow.md"), "first", format)
            XCTAssertTrue(desk.controller.isDocumentDirty || (try? desk.contents("slow.md")) == "second", format)

            let taken = makeSlow(desk.url("taken.md"))
            makeNote("mine", savedTo: "taken.md", on: desk)
            try await waitUntil(format) { taken.isHoldingASave }
            try Data("theirs".utf8).write(to: desk.url("taken.md"))
            taken.letGo()
            try await waitForSaves(desk)
            XCTAssertEqual(try desk.contents("taken.md"), "theirs", format)
        }
    }

    /// Mounts an empty disk image without showing it in the Finder.
    private func makeVolume(_ format: String) throws -> URL {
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

    func testTextTypedAfterDontSaveIsAskedAboutAgain() async throws {
        for typesMore in [true, false] {
            let desk = try makeDesk(notes.merging(["c.md": "# C\n"]) { $1 }, warmCapacity: 1)
            _ = try desk.controller.openStandaloneFile(at: desk.url("notes/a.md"))
            desk.type("edit ")
            let disk = makeSlow(desk.url("notes/a.md"))
            desk.press("s")
            try await waitUntil { disk.isHoldingASave }
            for path in ["notes/b.md", "c.md"] {
                _ = try desk.controller.openStandaloneFile(at: desk.url(path))
                desk.type("drop this ")
            }
            desk.answers = [.discard, .discard, .cancel]
            XCTAssertEqual(desk.quit(), .terminateLater)
            XCTAssertEqual(desk.questions.count, 2)
            if typesMore {
                desk.type("keep this ")
            }
            let shown = desk.text
            disk.letGo()
            try await waitUntil { !desk.replies.isEmpty }
            XCTAssertEqual(desk.questions.count, typesMore ? 3 : 2)
            XCTAssertEqual(desk.replies, [!typesMore])
            XCTAssertTrue(desk.controller.workspaces.contains { $0.text == shown })
        }
    }
}

private func hdiutil(_ arguments: String...) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    process.arguments = arguments + ["-quiet"]
    guard (try? process.run()) != nil else {
        return false
    }
    process.waitUntilExit()
    return process.terminationStatus == 0
}
