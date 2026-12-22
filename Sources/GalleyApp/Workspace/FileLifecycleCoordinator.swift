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
    private var writers: [CanonicalFilePath: WarmWorkspaceStack] = [:]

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
        guard !isAsking else {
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
            return .terminateCancel
        }
        guard controller.workspaces.contains(where: \.hasUnfinishedWork) else {
            return .terminateNow
        }

        let workspaceForNextLaunch = controller.activeWorkspaceId
        var decision: Bool?
        var isWaiting = false
        perform { finish in
            self.settleAll(discarded: []) { mayQuit in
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
            return
        }
        isAsking = true
        hasSaveFailedSinceAsking = false
        work { self.isAsking = false }
    }

    /// Documents that are being saved come last, so a save that never ends doesn't keep the user from
    /// saving the others.
    private func settleAll(discarded: Set<WorkspaceID>, then finish: @escaping (Bool) -> Void) {
        guard !hasSaveFailedSinceAsking else {
            finish(false)
            return
        }
        guard let controller else {
            finish(true)
            return
        }
        let unsettled = controller.workspaces.filter { $0.hasUnfinishedWork && !discarded.contains($0.id) }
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
                self.settleAll(discarded: discarded.union([next.id]), then: finish)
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
            documentsAfterThis: documentsAfterThis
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
        guard let fileURL = session.activeFileURL else {
            askWhereToSave(document) { fileURL in
                finish(fileURL.map { self.write(document, to: $0) } ?? false)
            }
            return
        }
        guard !session.hasConflict else {
            report(SaveFailure(fileName: fileURL.lastPathComponent, reason: .changedOnDisk))
            finish(false)
            return
        }
        finish(write(document))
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
            finish(chosenURL.map(Self.resolvingLink))
        }
    }

    /// Saves `document` to `chosenURL`, or to its own file, after the saves it was asked for earlier.
    /// An unfinished composition is not text yet, so nothing is written until the user commits it.
    @discardableResult
    private func write(_ document: WarmWorkspaceStack, to chosenURL: URL? = nil) -> Bool {
        guard !document.editorController.textView.hasMarkedText() else {
            return false
        }
        document.unfinishedSaves += 1
        let earlierSave = document.lastSave
        document.lastSave = Task { @MainActor in
            await earlierSave?.value
            let wentWell = await self.writeNow(document, to: chosenURL)
            document.unfinishedSaves -= 1
            if !wentWell {
                self.hasSaveFailedSinceAsking = true
            }
            if let wait = self.wait, wait.document === document, !wentWell || document.unfinishedSaves == 0 {
                self.end(wait, wentWell: wentWell)
            }
        }
        return true
    }

    private func writeNow(_ document: WarmWorkspaceStack, to chosenURL: URL?) async -> Bool {
        guard let workspaceCoordinator = controller?.workspaceCoordinator,
              let fileURL = chosenURL ?? workspaceCoordinator.workspace(holding: document)?.activeFileURL
        else {
            return true
        }
        document.fileBeingSaved = fileURL
        defer { document.fileBeingSaved = nil }
        let path = CanonicalFilePath(url: fileURL)
        do {
            // Two documents can head for the same file. The later one waits, and then finds that the file
            // is open in the other workspace or has changed.
            while true {
                guard let session = workspaceCoordinator.workspace(holding: document) else {
                    return true
                }
                if chosenURL != nil, workspaceCoordinator.workspace(showing: fileURL, besides: session) != nil {
                    throw SaveFailure(fileName: fileURL.lastPathComponent, reason: .openInAnotherWorkspace)
                }
                guard let writer = writers[path] else {
                    break
                }
                await writer.lastSave?.value
            }
            writers[path] = document
            defer { writers[path] = nil }

            let editor = document.editorController
            guard chosenURL != nil else {
                try await editor.saveDocument()
                return true
            }
            try await editor.saveDocument(as: fileURL)
            if editor.currentFileURL == fileURL, let session = workspaceCoordinator.workspace(holding: document) {
                controller?.documentWasSaved(
                    session,
                    to: fileURL,
                    mayChangeWorkspace: documentBeingLeft !== document
                )
            }
            return true
        } catch {
            report(SaveFailure(fileName: fileURL.lastPathComponent, error: error))
            return false
        }
    }

    private func report(_ failure: SaveFailure) {
        controller?.onError?(failure)
    }

    /// The file a symbolic link chosen in the save panel points to. Writing replaces what is at the
    /// path, which would turn the link into a separate file.
    private static func resolvingLink(at fileURL: URL) -> URL {
        let isLink = (try? fileURL.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink ?? false
        return isLink ? CanonicalFilePath(url: fileURL).url : fileURL.standardizedFileURL
    }
}
