import AppKit
import GalleyCore

enum UnsavedWorkOutcome {
    case saved
    case discarded
    case cancelled
}

@MainActor
private final class SaveWait {
    let document: WarmWorkspaceStack
    let finish: (_ wentWell: Bool) -> Void
    var closeSheet: (() -> Void)?

    init(document: WarmWorkspaceStack, finish: @escaping (_ wentWell: Bool) -> Void) {
        self.document = document
        self.finish = finish
    }
}

/// The one path for saving, closing and quitting. A document here is an editor with its text and undo
/// history, not a workspace, because a save can move it to another workspace.
@MainActor
final class FileLifecycleCoordinator {
    private weak var controller: MainWindowController?

    private(set) var isAsking = false
    private var documentBeingLeft: WarmWorkspaceStack?
    private var wait: SaveWait?
    private var hasSaveFailedSinceAsking = false

    /// Tells the user that a command was ignored because a question has to be answered first.
    var signalIgnoredCommand: () -> Void = { NSSound.beep() }

    init(controller: MainWindowController) {
        self.controller = controller
    }

    func save(_ session: WorkspaceSession) {
        guard let document = session.warmStack else {
            return
        }
        // During its first save a note is about to get a file, so there is nothing to ask.
        guard session.activeFileURL != nil || session.isBeingSaved else {
            saveAs(session)
            return
        }
        // While something only waits for earlier saves, this one joins them.
        guard !isAsking || wait != nil else {
            signalIgnoredCommand()
            return
        }
        write(document)
    }

    func saveAs(_ session: WorkspaceSession) {
        guard let document = session.warmStack else {
            return
        }
        perform { finish in
            self.askWhereToSave(document) { fileURL in
                finish()
                if let fileURL {
                    self.write(document, to: fileURL)
                }
            }
        }
    }

    /// Runs `proceed` once `session` has nothing left to lose. That is right away when it has no
    /// unfinished work, and never when the user cancels, stops waiting or a save fails.
    func settleUnsavedWork(in session: WorkspaceSession, then proceed: @escaping () -> Void) {
        guard !isAsking else {
            signalIgnoredCommand()
            return
        }
        guard session.hasUnfinishedWork else {
            proceed()
            return
        }
        guard let document = session.warmStack else {
            return
        }
        perform { finish in
            self.documentBeingLeft = document
            self.settle(document) { outcome in
                self.documentBeingLeft = nil
                finish()
                if outcome == .saved || outcome == .discarded {
                    proceed()
                }
            }
        }
    }

    /// Asks about every document with unsaved work. When that takes a while the answer is
    /// `.terminateLater`, and `reply` gets the decision exactly once.
    func prepareToQuit(reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply {
        guard let controller else {
            return .terminateNow
        }
        guard !isAsking else {
            signalIgnoredCommand()
            return .terminateCancel
        }
        guard controller.workspaces.contains(where: \.hasUnfinishedWork) else {
            return .terminateNow
        }

        let workspaceForNextLaunch = controller.activeWorkspaceId
        var decision: Bool?
        var isWaiting = false
        perform { finish in
            self.settleAll(discarded: [:]) { mayQuit in
                finish()
                if mayQuit, let workspaceForNextLaunch {
                    _ = try? self.controller?.selectWorkspace(id: workspaceForNextLaunch)
                }
                if isWaiting {
                    reply(mayQuit)
                } else {
                    decision = mayQuit
                }
            }
        }
        isWaiting = true
        return decision.map { $0 ? .terminateNow : .terminateCancel } ?? .terminateLater
    }

    private func perform(_ work: (_ finish: @escaping () -> Void) -> Void) {
        guard !isAsking else {
            signalIgnoredCommand()
            return
        }
        isAsking = true
        hasSaveFailedSinceAsking = false
        work { self.isAsking = false }
    }

    /// Documents that are being saved come last, so a save that never ends doesn't keep the user from
    /// saving the others. `discarded` holds the text each "Don’t Save" was the answer for. What the
    /// user types after that is asked about again.
    private func settleAll(discarded: [WorkspaceID: String], then finish: @escaping (Bool) -> Void) {
        guard !hasSaveFailedSinceAsking else {
            finish(false)
            return
        }
        guard let controller else {
            finish(true)
            return
        }
        let unsettled = controller.workspaces.filter { $0.hasUnfinishedWork && discarded[$0.id] != $0.text }
        let unsaved = unsettled.filter { !$0.isBeingSaved }
        guard let next = unsaved.first(where: { $0.id == controller.activeWorkspaceId }) ?? unsaved.first else {
            guard let documentBeingSaved = unsettled.first?.warmStack else {
                finish(true)
                return
            }
            waitForSaves(of: documentBeingSaved) { wentWell in
                if wentWell {
                    self.settleAll(discarded: discarded, then: finish)
                } else {
                    finish(false)
                }
            }
            return
        }
        do {
            _ = try controller.selectWorkspace(id: next.id)
        } catch {
            controller.onError?(error)
            finish(false)
            return
        }
        guard let document = next.warmStack else {
            finish(false)
            return
        }
        settle(document, documentsAfterThis: unsaved.count - 1) { outcome in
            switch outcome {
            case .saved:
                self.settleAll(discarded: discarded, then: finish)
            case .discarded:
                var discarded = discarded
                discarded[next.id] = next.text
                self.settleAll(discarded: discarded, then: finish)
            case .cancelled:
                finish(false)
            }
        }
    }

    private func settle(
        _ document: WarmWorkspaceStack,
        documentsAfterThis: Int = 0,
        then finish: @escaping (UnsavedWorkOutcome) -> Void
    ) {
        guard document.unfinishedSaves == 0 else {
            waitForSaves(of: document) { wentWell in
                if wentWell {
                    self.settle(document, documentsAfterThis: documentsAfterThis, then: finish)
                } else {
                    finish(.cancelled)
                }
            }
            return
        }
        guard let controller, let session = controller.workspaceCoordinator.workspace(holding: document) else {
            finish(.cancelled)
            return
        }
        guard session.isDirty else {
            finish(.saved)
            return
        }
        guard session === controller.activeWorkspace else {
            finish(.cancelled)
            return
        }
        let question = UnsavedChangesQuestion(
            fileName: session.activeFileURL?.lastPathComponent,
            documentsAfterThis: documentsAfterThis,
            isFileMissing: document.editorController.isFileMissing
        )
        controller.askAboutUnsavedChanges(controller, question) { choice in
            switch choice {
            case .cancel:
                finish(.cancelled)
            case .discard:
                finish(.discarded)
            case .save:
                self.saveBeforeLettingGo(of: document, in: session) { hasStarted in
                    if hasStarted {
                        self.settle(document, documentsAfterThis: documentsAfterThis, then: finish)
                    } else {
                        finish(.cancelled)
                    }
                }
            }
        }
    }

    private func saveBeforeLettingGo(
        of document: WarmWorkspaceStack,
        in session: WorkspaceSession,
        then finish: @escaping (_ hasStarted: Bool) -> Void
    ) {
        guard session.activeFileURL != nil else {
            askWhereToSave(document) { chosenURL in
                if let chosenURL {
                    self.write(document, to: chosenURL, then: finish)
                } else {
                    finish(false)
                }
            }
            return
        }
        write(document, then: finish)
    }

    /// Runs `finish` once, when the saves of `document` have ended, one of them has failed or the user
    /// stops waiting. A wait of more than a second shows a sheet.
    private func waitForSaves(of document: WarmWorkspaceStack, then finish: @escaping (_ wentWell: Bool) -> Void) {
        let wait = SaveWait(document: document, finish: finish)
        self.wait = wait
        Task { @MainActor in
            // Another sheet can be in the way, so this tries again until there is room.
            while wait.closeSheet == nil {
                try? await Task.sleep(for: .seconds(1))
                guard wait === self.wait, let controller = self.controller else {
                    return
                }
                let fileName = document.fileBeingSaved?.lastPathComponent ?? "Untitled"
                wait.closeSheet = SavePrompts.showSlowSaveSheet(in: controller, fileName: fileName) {
                    self.end(wait, wentWell: false)
                }
            }
        }
    }

    private func end(_ wait: SaveWait, wentWell: Bool) {
        guard wait === self.wait else {
            return
        }
        self.wait = nil
        wait.closeSheet?()
        wait.finish(wentWell)
    }

    private func askWhereToSave(_ document: WarmWorkspaceStack, then finish: @escaping (URL?) -> Void) {
        guard let controller,
              let session = controller.workspaceCoordinator.workspace(holding: document),
              !document.editorController.textView.hasMarkedText()
        else {
            finish(nil)
            return
        }
        let suggestion = SaveLocationSuggestion(
            folder: session.activeFileURL?.deletingLastPathComponent()
                ?? session.workspaceRootURL
                ?? session.untitledOriginFolder,
            fileName: session.activeFileURL?.lastPathComponent ?? "Untitled.md"
        )
        document.unfinishedSaves += 1
        controller.askWhereToSave(controller, suggestion) { chosenURL in
            document.unfinishedSaves -= 1
            finish(chosenURL)
        }
    }

    /// Saves `document` to `chosenURL`, or to its own file, after the saves it was asked for earlier.
    /// An unfinished composition is not text yet, so nothing is written until the user commits it.
    private func write(
        _ document: WarmWorkspaceStack,
        to chosenURL: URL? = nil,
        then finish: @escaping (_ hasStarted: Bool) -> Void = { _ in }
    ) {
        let editor = document.editorController
        guard !editor.textView.hasMarkedText() else {
            finish(false)
            return
        }
        let newFileURL = chosenURL.map(Self.resolvingLink)
        guard let fileURL = newFileURL ?? editor.currentFileURL else {
            // The document gets its file from an earlier save.
            enqueueSave(of: document, to: nil, replacing: ReplaceableFile())
            finish(true)
            return
        }
        do {
            try editor.checkThatVersionIsChosen(for: fileURL)
        } catch {
            report(SaveFailure(fileName: fileURL.lastPathComponent, error: error), about: document)
            finish(false)
            return
        }
        if editor.isFileMissing, newFileURL == nil {
            controller?.workspaceCoordinator.workspace(holding: document)?.bringBackFolders(of: fileURL)
        }
        let replaceable = editor.replaceableFile(at: fileURL)
        askWhetherLinkIsMeant(replaceable, chosenURL: chosenURL, for: document) { isMeant in
            if isMeant {
                self.enqueueSave(of: document, to: newFileURL, replacing: replaceable)
            }
            finish(isMeant)
        }
    }

    /// Answers `true` without a question unless a link takes the save out of the open folder. The save
    /// then writes the file in the question or nothing, even if somebody changes the link meanwhile.
    private func askWhetherLinkIsMeant(
        _ replaceable: ReplaceableFile,
        chosenURL: URL?,
        for document: WarmWorkspaceStack,
        then finish: @escaping (Bool) -> Void
    ) {
        guard let controller,
              let session = controller.workspaceCoordinator.workspace(holding: document),
              let place = replaceable.fileURL.map(CanonicalFilePath.init(url:))
        else {
            finish(true)
            return
        }
        guard !session.agreedSavePlaces.contains(place),
              controller.workspaceCoordinator.linkLeadsOut(to: place, chosenURL: chosenURL, in: session)
        else {
            session.agreedSavePlaces.insert(place)
            finish(true)
            return
        }
        // A sheet about a slow save may be up, and there is no room for a second one.
        guard wait == nil else {
            signalIgnoredCommand()
            finish(false)
            return
        }
        let question = LinkQuestion(
            fileName: (chosenURL ?? session.activeFileURL ?? place.url).lastPathComponent,
            realPath: place.path
        )
        let wasAsking = isAsking
        isAsking = true
        document.unfinishedSaves += 1
        controller.askAboutLink(controller, question) { isMeant in
            document.unfinishedSaves -= 1
            self.isAsking = wasAsking
            if isMeant {
                session.agreedSavePlaces.insert(place)
            }
            finish(isMeant)
        }
    }

    private func enqueueSave(
        of document: WarmWorkspaceStack,
        to chosenURL: URL?,
        replacing replaceable: ReplaceableFile
    ) {
        let editor = document.editorController
        document.unfinishedSaves += 1
        let earlierSave = document.lastSave
        document.lastSave = Task { @MainActor in
            await earlierSave?.value
            let wentWell = await self.writeNow(document, to: chosenURL, replacing: replaceable)
            if let workspaceCoordinator = self.controller?.workspaceCoordinator,
               let fileURL = editor.currentFileURL
            {
                workspaceCoordinator.catchUp(on: fileURL)
                if let session = workspaceCoordinator.workspace(holding: document) {
                    workspaceCoordinator.watchLinkedFile(of: session)
                }
            }
            document.unfinishedSaves -= 1
            if document.unfinishedSaves == 0 {
                document.writtenVersions = [:]
                document.lastSaveFailure = nil
            }
            if !wentWell {
                self.hasSaveFailedSinceAsking = true
            }
            if let wait = self.wait, wait.document === document, !wentWell || document.unfinishedSaves == 0 {
                self.end(wait, wentWell: wentWell)
            }
        }
    }

    private func writeNow(
        _ document: WarmWorkspaceStack,
        to chosenURL: URL?,
        replacing replaceable: ReplaceableFile
    ) async -> Bool {
        guard let workspaceCoordinator = controller?.workspaceCoordinator,
              let session = workspaceCoordinator.workspace(holding: document),
              let fileURL = chosenURL ?? session.activeFileURL
        else {
            return true
        }
        document.fileBeingSaved = fileURL
        defer { document.fileBeingSaved = nil }
        do {
            guard chosenURL == nil || !workspaceCoordinator.isInUse(fileURL, besides: session) else {
                throw SaveFailure(fileName: fileURL.lastPathComponent, reason: .openInAnotherWorkspace)
            }
            let path = CanonicalFilePath(url: fileURL)
            var replaceable = replaceable
            if let ownVersion = document.writtenVersions[path] {
                replaceable.addKnownVersion(sha256: ownVersion)
            }
            let editor = document.editorController
            let written = try await editor.saveDocument(as: chosenURL, replacing: replaceable)
            document.writtenVersions[path] = written.identity.sha256
            if chosenURL != nil,
               editor.currentFileURL == fileURL,
               let session = workspaceCoordinator.workspace(holding: document)
            {
                controller?.documentWasSaved(
                    session,
                    to: fileURL,
                    mayChangeWorkspace: documentBeingLeft !== document
                )
            }
            return true
        } catch {
            let failure = SaveFailure(fileName: fileURL.lastPathComponent, error: error)
            if failure != document.lastSaveFailure {
                report(failure, about: document)
            }
            document.lastSaveFailure = failure
            return false
        }
    }

    /// The sheet with the differences already asks which version to keep, so a sound is enough there. A
    /// message would only come up once the user has chosen.
    private func report(_ failure: SaveFailure, about document: WarmWorkspaceStack) {
        if failure.reason == .changedOnDisk, document.editorController.activeDiffSheet != nil {
            signalIgnoredCommand()
        } else {
            controller?.onError?(failure)
        }
    }

    /// The file a symbolic link chosen in the save panel leads to. That becomes the document's file.
    private static func resolvingLink(at fileURL: URL) -> URL {
        let isLink = (try? fileURL.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink ?? false
        return isLink ? CanonicalFilePath(url: fileURL).url : fileURL.standardizedFileURL
    }
}
