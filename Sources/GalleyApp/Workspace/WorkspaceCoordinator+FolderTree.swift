import Foundation
import GalleyCore

extension WorkspaceSession {
    var isReadingTree: Bool {
        workspaceRootURL != nil && worktreeSnapshot == nil && treeFailure == nil
    }

    /// The folder can't be read, so its page takes the place of an empty editor.
    fileprivate func becomeMissing(_ item: UnavailableItem) {
        if let rootPath = kind.rootPath, let persisted = PersistedWorkspace(id: id, rootPath: rootPath, activeFile: nil) {
            residency = .pendingRestore(PendingSessionRestoreState(persisted: persisted, missing: .workspace(item)))
        }
    }
}

extension WorkspaceCoordinator {
    /// Reads the folder of `session` in the background and watches it, or watches the file that was opened alone.
    /// A folder that is watched already is only read again.
    func startWatching(_ session: WorkspaceSession) {
        guard let rootURL = session.kind.watchRootURL else {
            return
        }
        guard session.workspaceRootURL != nil else {
            if autoWatchFiles {
                startWatching(rootURL, readsTree: false, in: session.watcherBox, for: session.id)
            }
            return
        }
        session.treeFailure = nil
        if let watcher = session.watcherBox.watcher(of: CanonicalFilePath(url: rootURL)) {
            watcher.readTreeAgain()
        } else {
            startWatching(rootURL, readsTree: true, in: session.watcherBox, for: session.id)
        }
    }

    func take(_ tree: WorktreeSnapshot, in session: WorkspaceSession) {
        guard let rootURL = session.workspaceRootURL, CanonicalFilePath(url: rootURL).path == tree.rootPath else {
            return
        }
        session.worktreeSnapshot = tree
        session.treeFailure = nil
        session.gitBranch = StatusStripModel.readGitBranch(workspaceRootURL: rootURL)
        openFirstFile(of: session)
    }

    /// Once the tree and the editor are there. Whatever the user has opened or typed by then stays.
    func openFirstFile(of session: WorkspaceSession) {
        guard session.awaitsFirstFile, let tree = session.worktreeSnapshot, let stack = session.warmStack else {
            return
        }
        session.awaitsFirstFile = false
        guard session.activeFileURL == nil, session.holdsNoText, !session.isBeingSaved,
              let fileURL = StartupTarget.selectInitialFile(in: tree)
        else {
            return
        }
        do {
            try loadFile(fileURL, into: session, stack: stack)
            sessionDidChange()
        } catch {
            onError?(error)
        }
    }

    /// Whether the page about a missing folder can take the place of `session`'s editor without hiding anything.
    func canBecomeMissing(_ session: WorkspaceSession) -> Bool {
        session.isPendingRestore || session.activeFileURL == nil && session.holdsNoText && !session.isBeingSaved
    }

    func becomeMissing(_ session: WorkspaceSession, _ item: UnavailableItem) {
        releaseEditor(of: session)
        session.becomeMissing(item)
    }
}
