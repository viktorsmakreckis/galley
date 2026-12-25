import Foundation
import GalleyCore

extension WorkspaceSession {
    /// `nil` without a text in memory.
    var editorInMemory: GalleyEditorController? {
        warmStack?.editorController ?? dehydratedState?.detachedEditorController
    }

    /// Makes the folders between the open one and a deleted file again. The save reports what doesn't work.
    func bringBackFolders(of fileURL: URL) {
        guard let root = workspaceRootURL,
              CanonicalFilePath(url: fileURL.deletingLastPathComponent())
              .isEqualOrDescendant(of: CanonicalFilePath(url: root)),
              let path = WorkspaceCoordinator.writtenPath(for: fileURL, under: root)
        else {
            return
        }
        // One at a time, so that the open folder itself is never made.
        var folder = root
        for name in path.split(separator: "/").dropLast() {
            folder.appendPathComponent(String(name), isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
    }
}

extension WorkspaceCoordinator {
    /// Some apps save by renaming the file to a backup and writing a new one. Galley must not follow the backup.
    private static let timeToWriteItAgain: Duration = .milliseconds(500)

    /// Follows the file that was at `fileURL`, or says that it is gone, unless one is there again soon.
    func lookForFile(at fileURL: URL) {
        let path = CanonicalFilePath(url: fileURL)
        guard !sessions(showing: path).isEmpty, filesBeingLookedFor.insert(path).inserted else {
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.timeToWriteItAgain)
            guard let self else {
                return
            }
            // From here on, a file that disappears needs another look.
            filesBeingLookedFor.remove(path)
            let whereabouts = await documentIO.whereabouts(of: fileURL)
            let sessions = sessions(showing: path)
            // A save has settled on its file already. That can bring the file back. One to another file doesn't matter,
            // and can hang for ever.
            let filesBeingSaved = sessions.flatMap { $0.warmStack?.filesBeingSaved ?? [] }
            guard !filesBeingSaved.map(CanonicalFilePath.init(url:)).contains(path) else {
                lookForFile(at: fileURL)
                return
            }
            for session in sessions {
                switch whereabouts {
                case .inPlace:
                    readAgain(session)
                case .moved(let newURL) where belongs(newURL, to: session):
                    follow(session, to: newURL)
                case .moved, .gone:
                    session.editorInMemory?.fileWentMissing()
                }
            }
        }
    }

    private func sessions(showing path: CanonicalFilePath) -> [WorkspaceSession] {
        workspaces.filter { session in
            session.editorInMemory != nil && session.activeFileURL.map(CanonicalFilePath.init(url:)) == path
        }
    }

    /// A folder has only the files in it. A file that was opened alone can go anywhere, except to one that has a
    /// workspace of its own already.
    private func belongs(_ fileURL: URL, to session: WorkspaceSession) -> Bool {
        if let folder = session.workspaceRootURL {
            return Self.writtenPath(for: fileURL, under: folder) != nil
        }
        let owner = findWorkspace(matchingCanonicalRootPath: CanonicalFilePath(url: fileURL).path)
        return owner == nil || owner === session
    }

    private func follow(_ session: WorkspaceSession, to newURL: URL) {
        session.editorInMemory?.fileWasMoved(to: newURL)
        _ = rebind(session, to: newURL, mayChangeWorkspace: false)
        watchOpenFile(of: session)
        onFileMoved?(session)
        readAgain(session)
    }

    /// The file can have changed too, and the watcher of its new folder may not be running yet.
    func readAgain(_ session: WorkspaceSession) {
        guard let fileURL = session.activeFileURL else {
            return
        }
        Task { @MainActor in
            do {
                if let change = try await documentIO.evaluateExternalChange(at: fileURL) {
                    handleWatcherEvent(
                        .documentReloaded(url: fileURL, outcome: change.outcome, state: change.state),
                        forWorkspaceId: session.id
                    )
                }
            } catch CoordinatedDocumentIOError.fileNotFound {
                lookForFile(at: fileURL)
            } catch {
                // The next change is another chance.
            }
        }
    }
}
