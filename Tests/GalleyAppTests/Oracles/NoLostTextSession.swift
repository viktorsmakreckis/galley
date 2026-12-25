import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// One person types, deletes, undoes, saves, reloads, closes and quits, Galley crashes, and a second app writes, renames,
/// empties and deletes the same files. No letter is typed twice, so after every step the session can say where each of
/// them is: on a page, in a file, or in Undo. After a crash it has to be in a file or in the recovery folder.
///
/// The seed decides the steps. How far a save or a reload has come at the next step also depends on the machine.
@MainActor
final class NoLostTextSession {
    typealias Desk = FileLifecycleTestCase.Desk
    typealias Letters = Set<Unicode.Scalar>

    struct Fault: Error, CustomStringConvertible {
        let description: String
    }

    /// No process has this number, so each start finds that the one before has crashed.
    private static let crashed = ProcessIdentity(pid: 999_999, startMicroseconds: 1)

    private let seed: Int
    private var dice: OraclePRNG
    private let home: URL
    private var files: URL { home.appendingPathComponent("files", isDirectory: true) }
    private var notes: URL { files.appendingPathComponent("notes", isDirectory: true) }
    private var recovery: URL
    private var desk: Desk
    private var log: [String] = []
    private var count = 0
    private var letterCount = 0
    private var savedNames = 0
    private var starts = 0

    /// Letters that nobody gave up.
    private var owed: Letters = []
    /// Letters the user has undone. The next edit ends Redo, and that is the user's choice.
    private var takenBack: Letters = []
    /// Letters that were saved, and that the other app has removed from the file since.
    private var removedByOthers: Letters = []
    /// Found in Undo since the last time a document was closed.
    private var seenInHistory: Letters = []
    private var halfWritten: [(file: URL, text: String)] = []
    private var deleted: [(file: URL, text: String)] = []
    private var tally: [String: Int] = [:]
    var summary: String { tally.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") }

    init(seed: Int) throws {
        self.seed = seed
        dice = OraclePRNG(seed: UInt64(seed) &* 7_919 &+ 11)
        home = FileManager.default.temporaryDirectory.appendingPathComponent("galley-text-\(UUID().uuidString)", isDirectory: true)
        recovery = home.appendingPathComponent("recovery-0", isDirectory: true)
        desk = try Self.makeDesk(recovery)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        for name in ["notes/a.md", "notes/b.md", "c.md"] {
            try Data("# \(name)\n\nFirst line.\n\nLast line.\n".utf8).write(to: files.appendingPathComponent(name))
        }
    }

    func run(steps: Int) async throws {
        defer {
            desk.close()
            try? FileManager.default.removeItem(at: home)
        }
        _ = try desk.controller.openWorkspace(at: notes, initialFileURL: notes.appendingPathComponent("a.md"))
        _ = try desk.controller.openStandaloneFile(at: files.appendingPathComponent("c.md"))
        try await letTheWatchersStart()
        for _ in 1...steps {
            count += 1
            try await takeStep()
            try check()
            let pause = [0, 0, 0, 1, 5, 20, 80][below(7)]
            pause == 0 ? await Task.yield() : try await Task.sleep(for: .milliseconds(pause))
            if count % 25 == 0 {
                try await settle()
            }
        }
        try await settle()
        try await crash(afterTheCopyIsWritten: true)
        try await quit(.save)
    }

    // MARK: - Steps

    private func takeStep() async throws {
        if desk.controller.workspaces.isEmpty {
            note("open")
            try open()
            return
        }
        switch below(100) {
        case 0..<32: type()
        case 32..<35: deleteBackward()
        case 35..<42: undo()
        case 42..<46: redo()
        case 46..<58: save()
        case 58..<60: saveAs()
        case 60..<62: newNote()
        case 62..<66: try switchWorkspace()
        case 66..<72: try await answerTheBar()
        case 72..<74: try await close()
        case 74..<77: try await openAnother()
        case 77..<79: try await crash(afterTheCopyIsWritten: below(2) == 0)
        case 79..<80: try await quit([UnsavedChangesChoice.save, .discard, .cancel][below(3)])
        default: try changeAFile()
        }
    }

    private func type() {
        guard desk.controller.activeWorkspace?.missing == nil else {
            return
        }
        if below(3) > 0 {
            placeCaret()
        }
        var letters = ""
        for _ in 0...below(5) {
            letters.unicodeScalars.append(nextLetter())
        }
        note("type \(letters)")
        owed.formUnion(letters.unicodeScalars)
        desk.typeKeys(below(6) == 0 ? letters + "\r" : letters)
    }

    private func deleteBackward() {
        guard desk.controller.activeWorkspace?.missing == nil else {
            return
        }
        placeCaret()
        note("delete")
        desk.typeKeys("\u{7F}")
    }

    private func undo() {
        guard let undoManager = desk.editor.textView.undoManager else {
            return
        }
        for _ in 0...below(3) where undoManager.canUndo {
            let before = Self.letters(in: desk.text)
            undoManager.undo()
            let after = Self.letters(in: desk.text)
            takenBack.formUnion(before.subtracting(after))
            takenBack.subtract(after)
            note("undo")
        }
    }

    private func redo() {
        guard let undoManager = desk.editor.textView.undoManager else {
            return
        }
        for _ in 0...below(2) where undoManager.canRedo {
            undoManager.redo()
            note("redo")
        }
    }

    private func save() {
        note("save \(name(of: desk.controller.activeWorkspace))")
        desk.press("s")
    }

    private func saveAs() {
        note("save as")
        desk.press("S", [.command, .shift])
    }

    private func newNote() {
        guard desk.controller.workspaces.count < 5 else {
            return
        }
        note("new note")
        desk.press("n")
    }

    private func switchWorkspace() throws {
        let index = below(desk.controller.workspaces.count)
        note("go to \(name(of: desk.controller.workspaces[index]))")
        _ = try desk.controller.selectWorkspace(atZeroBasedIndex: index)
    }

    private func answerTheBar() async throws {
        let page = desk.editor.scrollView as! GalleyEditorScrollView
        let missing = desk.controller.missingView
        if !desk.editor.conflictBannerView.isHidden {
            let reloads = below(2) == 0
            note(reloads ? "click Reload from Disk" : "click Keep My Edits")
            let banner = desk.editor.conflictBannerView
            (reloads ? banner.reloadButton : banner.keepButton).performClick(nil)
        } else if !page.fileDeletedBannerView.isHidden {
            if below(4) > 0 {
                note("click Save Again")
                page.fileDeletedBannerView.saveAgainButton.performClick(nil)
            } else {
                try await leave("click Close", answering: randomAnswer()) {
                    page.fileDeletedBannerView.closeButton.performClick(nil)
                }
            }
        } else if !page.recoveryBannerView.isHidden, let button = pick(page.recoveryBannerView.buttons) {
            note("click \(button.title)")
            button.performClick(nil)
        } else if !missing.isHidden, !missing.tryAgainButton.isHidden {
            note("click Try Again")
            missing.tryAgainButton.performClick(nil)
        }
    }

    private func close() async throws {
        try await leave("close \(name(of: desk.controller.activeWorkspace))", answering: randomAnswer()) {
            desk.press("w")
        }
    }

    /// Another file in the place of the open one, or next to it.
    private func openAnother() async throws {
        if desk.controller.workspaceRootURL != nil, below(2) == 0 {
            let names = markdownFiles().filter { $0.deletingLastPathComponent().path == notes.path }.map(\.lastPathComponent)
            guard let name = pick(names) else {
                return
            }
            try await leave("open \(name) in the folder", answering: randomAnswer()) {
                try? desk.controller.openFile(atRelativePath: name)
            }
        } else if desk.controller.workspaces.count < 5 {
            note("open alone")
            try open()
        }
        try await letTheWatchersStart()
    }

    private func open() throws {
        if below(3) == 0 {
            _ = try desk.controller.openWorkspace(at: notes, initialFileURL: nil)
        } else if let file = pick(markdownFiles()) {
            _ = try desk.controller.openStandaloneFile(at: file)
        } else {
            desk.press("n")
        }
    }

    // MARK: - The other app

    private func changeAFile() throws {
        if !halfWritten.isEmpty, below(2) == 0 {
            let (file, text) = halfWritten.removeFirst()
            try others("finish \(file.lastPathComponent)") { try overwrite(file, with: text) }
            return
        }
        if !deleted.isEmpty, below(4) == 0 {
            let (file, text) = deleted.removeFirst()
            guard !FileManager.default.fileExists(atPath: file.path) else {
                return
            }
            try others("bring back \(file.lastPathComponent)") { try overwrite(file, with: text) }
            return
        }
        let free = markdownFiles().filter { file in !halfWritten.contains { $0.file == file } }
        guard let file = pick(free), let text = try? String(contentsOf: file, encoding: .utf8) else {
            return
        }
        let name = file.lastPathComponent
        switch below(20) {
        case 0..<5:
            try others("append to \(name)") { try overwrite(file, with: text + "Added in step \(count).\n") }
        case 5..<8:
            try others("replace \(name) with an insert at the top") {
                try replace(file, with: "Inserted in step \(count).\n" + text)
            }
        case 8..<11:
            try others("rewrite \(name)") { try overwrite(file, with: "# Rewritten in step \(count)\n\nOther text.\n") }
        case 11..<13:
            try others("empty \(name)") { try overwrite(file, with: "") }
        case 13..<15:
            halfWritten.append((file, text + "Written in two parts, step \(count).\n"))
            try others("begin \(name)") { try overwrite(file, with: String(text.prefix(text.count / 2))) }
        case 15..<17:
            let folder = below(2) == 0 ? file.deletingLastPathComponent() : [files, notes][below(2)]
            let newFile = folder.appendingPathComponent("moved-\(count).md")
            try others("rename \(name) to \(newFile.lastPathComponent)") {
                try FileManager.default.moveItem(at: file, to: newFile)
                return ""
            }
        case 17..<18:
            try others("save \(name) through a backup") {
                let backup = file.appendingPathExtension("bak")
                try? FileManager.default.removeItem(at: backup)
                try FileManager.default.moveItem(at: file, to: backup)
                let old = try String(contentsOf: backup, encoding: .utf8)
                return try old + overwrite(file, with: text + "Saved through a backup, step \(count).\n")
            }
        default:
            deleted.append((file, text))
            try others("delete \(name)") {
                // Under another name first, so that nothing can come between the look and the end.
                let gone = file.appendingPathExtension("gone")
                try FileManager.default.moveItem(at: file, to: gone)
                defer { try? FileManager.default.removeItem(at: gone) }
                return try String(contentsOf: gone, encoding: .utf8)
            }
        }
    }

    /// Writes into the file that has this name now, and returns what was in it. A save of Galley puts a new file in its
    /// place, so none can come between the look and the write.
    private func overwrite(_ file: URL, with text: String) throws -> String {
        let handle = FileHandle(fileDescriptor: Darwin.open(file.path, O_RDWR | O_CREAT, 0o644), closeOnDealloc: true)
        let old = try handle.readToEnd() ?? Data()
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
        return String(decoding: old, as: UTF8.self)
    }

    /// Changes places with the file in one step, and returns what was in it at that moment.
    private func replace(_ file: URL, with text: String) throws -> String {
        let new = file.appendingPathExtension("new")
        try Data(text.utf8).write(to: new)
        guard renamex_np(new.path, file.path, UInt32(RENAME_SWAP)) == 0 else {
            throw fault("the other app could not replace \(file.lastPathComponent)")
        }
        defer { try? FileManager.default.removeItem(at: new) }
        return try String(contentsOf: new, encoding: .utf8)
    }

    /// What the other app removes from a file that Galley doesn't have open is not Galley's to keep. `change` returns
    /// what it wrote over, because a save can reach the disk right before it.
    private func others(_ what: String, _ change: () throws -> String) throws {
        note("OTHER APP: \(what)")
        let before = lettersOnDisk()
        let screen = lettersOnScreen()
        var atRisk = owed.intersection(before).subtracting(screen).subtracting(seenInHistory)
        if !atRisk.isEmpty {
            atRisk.subtract(try lettersInHistory())
        }
        let removed = before.union(Self.letters(in: try change()))
        let after = lettersOnDisk()
        removedByOthers.formUnion(removed.subtracting(after))
        owed.subtract(atRisk.subtracting(after))
    }

    // MARK: - Ends

    private func randomAnswer() -> UnsavedChangesChoice {
        [UnsavedChangesChoice.save, .save, .discard, .cancel][below(4)]
    }

    /// Ends the undo history of the open document, unless the user cancels. Whatever was on its page has to be in a file
    /// then, or the user was asked and didn't want it.
    private func leave(_ what: String, answering answer: UnsavedChangesChoice, _ action: () -> Void) async throws {
        try check()
        guard let session = desk.controller.activeWorkspace else {
            return
        }
        note("\(what), answer \(answer)")
        let file = session.activeFileURL
        let onlyInHistory = try lettersThatEndWithTheHistory(answering: answer)
        let page = Self.letters(in: session.text ?? "")
        let wasUnsaved = session.hasUnfinishedWork
        let state = "dirty \(session.isDirty), being saved \(session.isBeingSaved), conflict \(desk.controller.hasDocumentConflict)"
        desk.questions = []
        desk.answers = [answer]
        action()
        try await wait("a question never ended") { !self.desk.controller.fileLifecycle.isAsking }
        try await waitForSaves()
        let isGone = !desk.controller.workspaces.contains { $0 === session } || session.activeFileURL != file
        guard isGone else {
            return
        }
        var allowed = onlyInHistory
        if desk.questions.isEmpty, !wasUnsaved {
            allowed.formUnion(removedByOthers)
        } else if !desk.questions.isEmpty, answer == .discard {
            allowed.formUnion(page)
        }
        try giveUp(allowed, after: "\(what) (\(state), \(desk.questions.count) questions)")
    }

    /// Besides what is only in Undo, a save takes out of a file what the user has deleted on its page.
    private func lettersThatEndWithTheHistory(answering answer: UnsavedChangesChoice) throws -> Letters {
        let hidden = owed.subtracting(lettersOnScreen())
        var letters = hidden.subtracting(lettersOnDisk())
        if answer == .save {
            let unsaved = Set(desk.controller.workspaces.filter(\.isDirty).compactMap { $0.activeFileURL?.standardizedFileURL.path })
            let deleted = hidden.subtracting(letters).subtracting(lettersOnDisk { !unsaved.contains($0.standardizedFileURL.path) })
            if !deleted.isEmpty {
                letters.formUnion(deleted.intersection(try lettersInHistory()))
            }
        }
        return letters
    }

    /// The letters in `allowed` may be gone now. Any other has to be somewhere.
    private func giveUp(_ allowed: Letters, after what: String) throws {
        seenInHistory = []
        var gone = owed.subtracting(lettersOnScreen()).subtracting(lettersOnDisk()).subtracting(takenBack)
        if !gone.isEmpty {
            gone.subtract(try lettersInHistory())
        }
        guard gone.isSubset(of: allowed) else {
            throw fault("\(what) lost \(Self.text(gone.subtracting(allowed)))")
        }
        owed.subtract(gone)
        try forgetWhatUnsavedPagesLeaveOut()
    }

    /// Once its undo history has ended, an unsaved page is all that the user wants of its file. Letters that are still in
    /// the file and not on the page go with the next save.
    private func forgetWhatUnsavedPagesLeaveOut() throws {
        var leftOut = Letters()
        for session in desk.controller.workspaces where session.isDirty {
            if let file = session.activeFileURL, let text = try? String(contentsOf: file, encoding: .utf8) {
                leftOut.formUnion(Self.letters(in: text))
            }
        }
        leftOut = owed.intersection(leftOut).subtracting(lettersOnScreen())
        if !leftOut.isEmpty {
            owed.subtract(leftOut.subtracting(try lettersInHistory()))
        }
    }

    private func quit(_ answer: UnsavedChangesChoice) async throws {
        try check()
        note("quit, answer \(answer)")
        let onlyInHistory = try lettersThatEndWithTheHistory(answering: answer)
        let unsaved = lettersOnScreen { $0.hasUnfinishedWork }
        let saved = lettersOnScreen { !$0.hasUnfinishedWork }
        desk.answers = [answer]
        desk.replies = []
        let reply = desk.quit()
        if reply == .terminateLater {
            try await wait("the quit never ended") { !self.desk.replies.isEmpty }
        }
        try await waitForSaves()
        guard reply == .terminateNow || desk.replies == [true] else {
            note("still open")
            return
        }
        desk.controller.workspaceCoordinator.recovery?.end()
        guard copies(in: recovery).isEmpty else {
            throw fault("a quit left a copy behind")
        }
        var allowed = onlyInHistory.union(removedByOthers.intersection(saved)).union(takenBack)
        if answer == .discard {
            allowed.formUnion(unsaved)
        }
        let gone = owed.subtracting(lettersOnDisk())
        guard gone.isSubset(of: allowed) else {
            throw fault("the quit lost \(Self.text(gone.subtracting(allowed)))")
        }
        try await restart(in: try whatACrashLeaves(), keeping: owed.subtracting(gone))
    }

    /// What a crash leaves is what is in the recovery folder at that moment. A letter typed right before may be missing.
    private func crash(afterTheCopyIsWritten isWritten: Bool) async throws {
        note(isWritten ? "crash after a pause" : "crash")
        try await waitForSaves()
        if isWritten {
            try await wait("the unsaved text was never written") {
                let unsaved = self.desk.controller.workspaces.filter(\.isDirty).compactMap(\.text)
                return self.copies(in: self.recovery).map(\.text).sorted() == unsaved.sorted()
            }
        }
        try check()
        let next = try whatACrashLeaves()
        let kept = copies(in: next).reduce(into: lettersOnDisk()) { $0.formUnion(Self.letters(in: $1.text)) }
        try await restart(in: next, keeping: owed.intersection(kept))
    }

    /// The recovery folder as it is now, in a folder of its own. Galley may be writing in it, so a file can go away
    /// between the list and the read.
    private func whatACrashLeaves() throws -> URL {
        starts += 1
        let next = home.appendingPathComponent("recovery-\(starts)", isDirectory: true)
        try FileManager.default.createDirectory(at: next, withIntermediateDirectories: true)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: recovery.path)) ?? [] {
            if let data = FileManager.default.contents(atPath: recovery.appendingPathComponent(name).path) {
                try data.write(to: next.appendingPathComponent(name))
            }
        }
        return next
    }

    private func restart(in next: URL, keeping letters: Letters) async throws {
        let left = copies(in: next)
        try desk.controller.saveSession()
        let session = try Data(contentsOf: desk.url("session.json"))
        desk.close()

        recovery = next
        desk = try Self.makeDesk(next)
        try session.write(to: desk.url("session.json"))
        _ = try desk.controller.restoreSession()
        try await letTheWatchersStart()
        owed = letters
        takenBack = []
        seenInHistory = []
        let screen = lettersOnScreen()
        for copy in left {
            let lost = Self.letters(in: copy.text).subtracting(screen)
            guard lost.isEmpty else {
                throw fault("\(Self.text(lost)) was in the recovery folder and is on no page after the start")
            }
        }
        let lost = owed.subtracting(screen).subtracting(lettersOnDisk())
        guard lost.isEmpty else {
            throw fault("\(Self.text(lost)) is gone after the start")
        }
        try forgetWhatUnsavedPagesLeaveOut()
    }

    // MARK: - Checks

    private func check() throws {
        let screen = lettersOnScreen()
        let disk = lettersOnDisk()
        takenBack.subtract(screen)
        removedByOthers.subtract(disk)
        owed.formUnion(screen)
        var missing = owed.subtracting(screen).subtracting(disk).subtracting(takenBack)
        missing.subtract(seenInHistory)
        guard !missing.isEmpty else {
            return
        }
        let history = try lettersInHistory()
        seenInHistory.formUnion(history)
        missing.subtract(history)
        guard missing.isEmpty else {
            throw fault("\(Self.text(missing)) is on no page, in no file and not in Undo")
        }
    }

    /// Lets every save, reload and wait end. A page without unsaved text then shows what is in its file.
    private func settle() async throws {
        while let (file, text) = halfWritten.popLast() {
            try others("finish \(file.lastPathComponent)") { try overwrite(file, with: text) }
        }
        try await waitForSaves()
        for session in desk.controller.workspaces {
            try await wait("“\(name(of: session))” counts as saved, but its file holds something else") {
                guard let file = session.activeFileURL, let text = session.text, !session.isDirty else {
                    return true
                }
                return (try? String(contentsOf: file, encoding: .utf8)) == text
            }
        }
        seenInHistory = []
        try check()
    }

    private func lettersOnScreen(where isIncluded: (WorkspaceSession) -> Bool = { _ in true }) -> Letters {
        desk.controller.workspaces.filter(isIncluded).reduce(into: Letters()) {
            $0.formUnion(Self.letters(in: $1.text ?? ""))
        }
    }

    private func lettersOnDisk(where isIncluded: (URL) -> Bool = { _ in true }) -> Letters {
        markdownFiles().filter(isIncluded).reduce(into: Letters()) {
            $0.formUnion(Self.letters(in: (try? String(contentsOf: $1, encoding: .utf8)) ?? ""))
        }
    }

    /// Takes every step back and forward again, in each Workspace, and ends where it began.
    private func lettersInHistory() throws -> Letters {
        var letters = Letters()
        let active = desk.controller.activeWorkspaceId
        for session in desk.controller.workspaces where session.isWarm {
            _ = try desk.controller.selectWorkspace(id: session.id)
            guard let undoManager = desk.editor.textView.undoManager else {
                continue
            }
            let before = desk.text
            var undone = 0
            var redone = 0
            while undoManager.canUndo {
                undoManager.undo()
                undone += 1
                letters.formUnion(Self.letters(in: desk.text))
            }
            while undoManager.canRedo {
                undoManager.redo()
                redone += 1
                letters.formUnion(Self.letters(in: desk.text))
            }
            while redone > undone {
                undoManager.undo()
                redone -= 1
            }
            guard desk.text == before else {
                throw fault("\(undone) undos and as many redos changed the text from \(before.debugDescription)")
            }
        }
        if let active {
            _ = try desk.controller.selectWorkspace(id: active)
        }
        return letters
    }

    private func copies(in folder: URL) -> [RecoveryCopy] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.compactMap { name in
            let data = FileManager.default.contents(atPath: folder.appendingPathComponent(name).path)
            return data.flatMap { try? JSONDecoder().decode(RecoveryCopy.self, from: $0) }
        }
    }

    private func markdownFiles() -> [URL] {
        let paths = FileManager.default.enumerator(atPath: files.path)?.allObjects as? [String] ?? []
        return paths.filter { $0.hasSuffix(".md") && !$0.contains(".galley-tmp") }.sorted().map { files.appendingPathComponent($0) }
    }

    // MARK: - Tools

    private static func makeDesk(_ recovery: URL) throws -> Desk {
        let desk = try Desk(watches: true, recovery: RecoveryStore(folderURL: recovery, process: crashed))
        desk.controller.workspaceCoordinator.recovery!.delays = (.milliseconds(60), .milliseconds(400))
        return desk
    }

    /// Nobody changes a file in the few milliseconds in which it is being opened.
    private func letTheWatchersStart() async throws {
        desk.controller.askWhereToSave = { [weak self] _, _, completion in
            guard let self else {
                return
            }
            savedNames += 1
            completion(below(5) == 0 ? nil : files.appendingPathComponent("saved-\(savedNames).md"))
        }
        desk.controller.workspaceCoordinator.waitForPendingWatcherStartups()
        for session in desk.controller.workspaces {
            if let file = session.activeFileURL {
                _ = await desk.controller.workspaceCoordinator.documentIO.whereabouts(of: file)
            }
        }
    }

    private func waitForSaves() async throws {
        try await wait("a save never ended") { !self.desk.controller.workspaces.contains(where: \.isBeingSaved) }
    }

    private func wait(_ fault: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                throw self.fault(fault)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func placeCaret() {
        let place = below(desk.text.utf16.count + 1)
        desk.editor.setSelection(NSRange(location: place, length: 0))
    }

    private func below(_ bound: Int) -> Int {
        dice.nextInt(upperBound: bound)
    }

    private func pick<Element>(_ elements: [Element]) -> Element? {
        elements.isEmpty ? nil : elements[below(elements.count)]
    }

    private func nextLetter() -> Unicode.Scalar {
        letterCount += 1
        return Unicode.Scalar(UInt32(0x4E00 + letterCount))!
    }

    private static func letters(in text: String) -> Letters {
        Letters(text.unicodeScalars.filter { (0x4E00..<0xA000).contains($0.value) })
    }

    private static func text(_ letters: Letters) -> String {
        "“" + letters.sorted().map(String.init).joined() + "”"
    }

    private func name(of session: WorkspaceSession?) -> String {
        session?.activeFileURL?.lastPathComponent ?? "note"
    }

    private func note(_ step: String) {
        log.append("\(count). \(step)")
        let kind = step.split(separator: " ").prefix(step.hasPrefix("OTHER") ? 3 : 1).joined(separator: " ")
        tally[kind, default: 0] += 1
    }

    private func fault(_ what: String) -> Fault {
        let pages = desk.controller.workspaces.map { session in
            "  \(name(of: session))\(session.isDirty ? ", unsaved" : ""): \((session.text ?? "not opened yet").debugDescription)"
        }
        let disk = markdownFiles().map { file in
            "  \(file.lastPathComponent): \(((try? String(contentsOf: file, encoding: .utf8)) ?? "").debugDescription)"
        }
        return Fault(description: """
        Session \(seed), step \(count): \(what)
        \(log.suffix(40).joined(separator: "\n"))
        Pages
        \(pages.joined(separator: "\n"))
        Files
        \(disk.joined(separator: "\n"))
        Errors \(desk.errors.map(\.localizedDescription))
        """)
    }
}
