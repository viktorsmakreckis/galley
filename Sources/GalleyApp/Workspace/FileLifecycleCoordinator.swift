import AppKit
import GalleyCore

/// What asking about one document's unsaved work came to.
enum UnsavedWorkOutcome {
    /// The file holds all of the text.
    case saved
    case discarded
    case cancelled
    /// The save didn't work. The user was told why, and the text is still in the editor.
    case failed
}

/// Saves documents, and asks about unsaved work before anything replaces it, closes it or quits.
@MainActor
final class FileLifecycleCoordinator {
    private weak var controller: MainWindowController?

    /// A question, a save panel or the save that follows is still open.
    private(set) var isAsking = false
    private var runningSave: Task<Void, Never>?

    init(controller: MainWindowController) {
        self.controller = controller
    }

    func save(_ session: WorkspaceSession) {
        guard session.activeFileURL != nil else {
            saveAs(session)
            return
        }
        guard !isAsking, let editor = editorReadyToSave(session) else {
            return
        }
        saveToItsFile(session, editor: editor) { _ in }
    }

    func saveAs(_ session: WorkspaceSession) {
        perform { finish in
            self.askWhereToSave(session) { fileURL in
                finish()
                if let fileURL {
                    self.write(session, to: fileURL, findsItsPlace: true) { _ in }
                }
            }
        }
    }

    /// Runs `proceed` once `session` has nothing left to lose. That is right away when it has no
    /// unsaved edits, and never when the user cancels or the save fails.
    func settleUnsavedWork(in session: WorkspaceSession, then proceed: @escaping () -> Void) {
        guard !isAsking else {
            return
        }
        guard session.isDirty else {
            proceed()
            return
        }
        perform { finish in
            self.settle(session, findsItsPlace: false) { outcome in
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
        guard runningSave != nil || controller.workspaces.contains(where: \.isDirty) else {
            return .terminateNow
        }

        let activeWorkspaceId = controller.activeWorkspaceId
        var decision: Bool?
        var isWaiting = false
        perform { finish in
            self.settleAll(discarded: []) { mayQuit in
                finish()
                if mayQuit, let activeWorkspaceId {
                    // The session file remembers the workspace the user was in.
                    _ = try? self.controller?.selectWorkspace(id: activeWorkspaceId)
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
        afterRunningSave {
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
            self.settle(next, documentsAfterThis: unsettled.count - 1, findsItsPlace: true) { outcome in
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
        _ session: WorkspaceSession,
        documentsAfterThis: Int = 0,
        findsItsPlace: Bool,
        then finish: @escaping (UnsavedWorkOutcome) -> Void
    ) {
        afterRunningSave {
            guard session.isDirty else {
                finish(.saved)
                return
            }
            guard let controller = self.controller, session === controller.activeWorkspace else {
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
                    self.saveBeforeLettingGo(of: session, findsItsPlace: findsItsPlace) { outcome in
                        guard outcome == .saved else {
                            finish(outcome)
                            return
                        }
                        // Text typed while the file was being written isn't in it yet.
                        self.settle(
                            session,
                            documentsAfterThis: documentsAfterThis,
                            findsItsPlace: findsItsPlace,
                            then: finish
                        )
                    }
                }
            }
        }
    }

    private func saveBeforeLettingGo(
        of session: WorkspaceSession,
        findsItsPlace: Bool,
        then finish: @escaping (UnsavedWorkOutcome) -> Void
    ) {
        guard let editor = editorReadyToSave(session) else {
            finish(.cancelled)
            return
        }
        guard let fileURL = session.activeFileURL else {
            askWhereToSave(session) { fileURL in
                guard let fileURL else {
                    finish(.cancelled)
                    return
                }
                self.write(session, to: fileURL, findsItsPlace: findsItsPlace, then: finish)
            }
            return
        }
        // Cmd+S overwrites the version the conflict banner shows. This question didn't mention that
        // version, so its Save must not.
        if session.hasConflict {
            report(SaveFailure(fileName: fileURL.lastPathComponent, reason: .changedOnDisk))
            finish(.failed)
            return
        }
        saveToItsFile(session, editor: editor, then: finish)
    }

    private func askWhereToSave(_ session: WorkspaceSession, then finish: @escaping (URL?) -> Void) {
        guard let controller, editorReadyToSave(session) != nil else {
            finish(nil)
            return
        }
        let suggestion = SaveLocationSuggestion(
            folder: session.activeFileURL?.deletingLastPathComponent()
                ?? session.workspaceRootURL
                ?? session.untitledSaveFolder,
            fileName: session.activeFileURL?.lastPathComponent ?? "Untitled.md"
        )
        controller.askWhereToSave(controller, suggestion) { chosenURL in
            finish(chosenURL.map(Self.writableTarget))
        }
    }

    private func saveToItsFile(
        _ session: WorkspaceSession,
        editor: GalleyEditorController,
        then finish: @escaping (UnsavedWorkOutcome) -> Void
    ) {
        run(fileName: session.activeFileURL?.lastPathComponent ?? "", then: finish) {
            try await editor.saveDocument()
        }
    }

    private func write(
        _ session: WorkspaceSession,
        to fileURL: URL,
        findsItsPlace: Bool,
        then finish: @escaping (UnsavedWorkOutcome) -> Void
    ) {
        guard let controller, let editor = editorReadyToSave(session) else {
            finish(.cancelled)
            return
        }
        run(fileName: fileURL.lastPathComponent, then: finish) {
            guard controller.workspaceCoordinator.workspace(showing: fileURL, besides: session) == nil else {
                throw SaveFailure(fileName: fileURL.lastPathComponent, reason: .openInAnotherWorkspace)
            }
            try await editor.saveDocument(as: fileURL)
            // When the editor loaded another version or file during the write, it stays with that one.
            if editor.currentFileURL == fileURL {
                controller.documentWasSaved(session, to: fileURL, findsItsPlace: findsItsPlace)
            }
        }
    }

    private func run(
        fileName: String,
        then finish: @escaping (UnsavedWorkOutcome) -> Void,
        save: @escaping () async throws -> Void
    ) {
        afterRunningSave {
            self.runningSave = Task { @MainActor in
                var outcome = UnsavedWorkOutcome.saved
                do {
                    try await save()
                } catch {
                    outcome = .failed
                    self.report(SaveFailure(fileName: fileName, error: error))
                }
                self.runningSave = nil
                finish(outcome)
            }
        }
    }

    private func report(_ failure: SaveFailure) {
        controller?.onError?(failure)
    }

    private func afterRunningSave(_ work: @escaping () -> Void) {
        guard let runningSave else {
            work()
            return
        }
        Task { @MainActor in
            await runningSave.value
            self.afterRunningSave(work)
        }
    }

    /// An unfinished composition is not text yet, so nothing is written until the user commits it.
    private func editorReadyToSave(_ session: WorkspaceSession) -> GalleyEditorController? {
        guard let editor = session.warmStack?.editorController, !editor.textView.hasMarkedText() else {
            return nil
        }
        return editor
    }

    /// Writing replaces the file at its path, which would turn a symbolic link into a separate file.
    private static func writableTarget(of fileURL: URL) -> URL {
        let isLink = (try? fileURL.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink ?? false
        return isLink ? CanonicalFilePath(url: fileURL).url : fileURL.standardizedFileURL
    }
}
