import AppKit
import GalleyCore

enum UnsavedWorkOutcome {
    case saved
    case discarded
    case cancelled
    case failed
}

/// The one path for saving, closing and quitting. A document here is an editor with its text and undo
/// history, not a workspace, because a save can move it to another workspace.
@MainActor
final class FileLifecycleCoordinator {
    private weak var controller: MainWindowController?

    private(set) var isAsking = false
    private var documentBeingLeft: WarmWorkspaceStack?

    /// Saves run one at a time, in the order they were asked for. The value says whether this save and
    /// the ones it waited for went well.
    private var lastSave: Task<Bool, Never>?
    private var queuedSaves = 0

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
        write(document) { _ in }
    }

    func saveAs(_ session: WorkspaceSession) {
        guard let document = session.warmStack else {
            return
        }
        perform { finish in
            self.askWhereToSave(document) { fileURL in
                finish()
                if let fileURL {
                    self.write(document, to: fileURL) { _ in }
                }
            }
        }
    }

    /// Runs `proceed` once `session` has nothing left to lose. That is right away when it has no
    /// unfinished work, and never when the user cancels or a save fails.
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
        guard lastSave != nil || controller.workspaces.contains(where: \.isDirty) else {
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
        work { self.isAsking = false }
    }

    private func settleAll(discarded: Set<WorkspaceID>, then finish: @escaping (Bool) -> Void) {
        afterQueuedSaves { wentWell in
            guard wentWell else {
                finish(false)
                return
            }
            guard let controller = self.controller else {
                finish(true)
                return
            }
            let unsettled = controller.workspaces.filter { $0.isDirty && !discarded.contains($0.id) }
            guard let next = unsettled.first(where: { $0.id == controller.activeWorkspaceId }) ?? unsettled.first else {
                finish(true)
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
            self.settle(document, documentsAfterThis: unsettled.count - 1) { outcome in
                switch outcome {
                case .saved:
                    self.settleAll(discarded: discarded, then: finish)
                case .discarded:
                    self.settleAll(discarded: discarded.union([next.id]), then: finish)
                case .cancelled, .failed:
                    finish(false)
                }
            }
        }
    }

    private func settle(
        _ document: WarmWorkspaceStack,
        documentsAfterThis: Int = 0,
        then finish: @escaping (UnsavedWorkOutcome) -> Void
    ) {
        afterQueuedSaves { wentWell in
            guard wentWell else {
                finish(.failed)
                return
            }
            guard let controller = self.controller,
                  let session = controller.workspaceCoordinator.workspace(holding: document)
            else {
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
                    self.saveBeforeLettingGo(of: document, in: session) { outcome in
                        guard outcome == .saved else {
                            finish(outcome)
                            return
                        }
                        self.settle(document, documentsAfterThis: documentsAfterThis, then: finish)
                    }
                }
            }
        }
    }

    private func saveBeforeLettingGo(
        of document: WarmWorkspaceStack,
        in session: WorkspaceSession,
        then finish: @escaping (UnsavedWorkOutcome) -> Void
    ) {
        guard let fileURL = session.activeFileURL else {
            askWhereToSave(document) { fileURL in
                guard let fileURL else {
                    finish(.cancelled)
                    return
                }
                self.write(document, to: fileURL, then: finish)
            }
            return
        }
        if session.hasConflict {
            report(SaveFailure(fileName: fileURL.lastPathComponent, reason: .changedOnDisk))
            finish(.failed)
            return
        }
        write(document, then: finish)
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

    /// Saves `document` to `chosenURL`, or to its own file. An unfinished composition is not text yet,
    /// so nothing is written until the user commits it.
    private func write(
        _ document: WarmWorkspaceStack,
        to chosenURL: URL? = nil,
        then finish: @escaping (UnsavedWorkOutcome) -> Void
    ) {
        guard !document.editorController.textView.hasMarkedText() else {
            finish(.cancelled)
            return
        }
        document.unfinishedSaves += 1
        queuedSaves += 1
        let earlierSaves = lastSave
        lastSave = Task { @MainActor in
            let earlierWentWell = await earlierSaves?.value ?? true
            let outcome = await self.writeNow(document, to: chosenURL)
            document.unfinishedSaves -= 1
            self.queuedSaves -= 1
            if self.queuedSaves == 0 {
                self.lastSave = nil
            }
            finish(outcome)
            return earlierWentWell && outcome != .failed
        }
    }

    private func writeNow(_ document: WarmWorkspaceStack, to chosenURL: URL?) async -> UnsavedWorkOutcome {
        guard let controller,
              let session = controller.workspaceCoordinator.workspace(holding: document),
              let fileURL = chosenURL ?? session.activeFileURL
        else {
            return .cancelled
        }
        let editor = document.editorController
        do {
            guard chosenURL != nil else {
                try await editor.saveDocument()
                return .saved
            }
            guard controller.workspaceCoordinator.workspace(showing: fileURL, besides: session) == nil else {
                throw SaveFailure(fileName: fileURL.lastPathComponent, reason: .openInAnotherWorkspace)
            }
            try await editor.saveDocument(as: fileURL)
            if editor.currentFileURL == fileURL {
                controller.documentWasSaved(
                    session,
                    to: fileURL,
                    mayChangeWorkspace: documentBeingLeft !== document
                )
            }
            return .saved
        } catch {
            report(SaveFailure(fileName: fileURL.lastPathComponent, error: error))
            return .failed
        }
    }

    private func report(_ failure: SaveFailure) {
        controller?.onError?(failure)
    }

    private func afterQueuedSaves(_ work: @escaping (_ wentWell: Bool) -> Void) {
        guard let lastSave else {
            work(true)
            return
        }
        Task { @MainActor in
            guard await lastSave.value else {
                work(false)
                return
            }
            self.afterQueuedSaves(work)
        }
    }

    /// The file a symbolic link chosen in the save panel points to. Writing replaces what is at the
    /// path, which would turn the link into a separate file.
    private static func resolvingLink(at fileURL: URL) -> URL {
        let isLink = (try? fileURL.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink ?? false
        return isLink ? CanonicalFilePath(url: fileURL).url : fileURL.standardizedFileURL
    }
}
