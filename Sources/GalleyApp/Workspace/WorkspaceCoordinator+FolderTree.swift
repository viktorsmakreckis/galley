import Foundation
import GalleyCore

/// The files of a Workspace, as far as Galley knows them.
enum FolderTree {
    /// There is no folder, or nobody has asked for its files.
    case unknown
    /// Only for as long as an answer is on its way. Every read ends with `read` or `unreadable`, also one that finds
    /// nothing new.
    case reading
    case read(WorktreeSnapshot)
    case unreadable(UnavailableItem)
}

extension WorkspaceSession {
    public var worktreeSnapshot: WorktreeSnapshot? {
        if case .read(let snapshot) = folderTree {
            return snapshot
        }
        return nil
    }

    var isReadingTree: Bool {
        if case .reading = folderTree {
            return true
        }
        return false
    }

    /// Keeps the files that are known until the answer is there.
    func treeIsBeingRead() {
        if workspaceRootURL != nil, worktreeSnapshot == nil {
            folderTree = .reading
        }
    }

    /// A folder that isn't there is neither read nor watched.
    func folderIsMissing(_ item: UnavailableItem) {
        if workspaceRootURL != nil {
            watcherBox.stop()
            folderTree = .unreadable(item)
        }
    }

    /// The folder can't be read, so its page takes the place of an empty editor.
    fileprivate func becomeMissing(_ item: UnavailableItem) {
        if let rootPath = kind.rootPath, let persisted = PersistedWorkspace(id: id, rootPath: rootPath, activeFile: nil) {
            residency = .pendingRestore(PendingSessionRestoreState(persisted: persisted))
            setMissing(.workspace(item))
        }
    }
}

extension WorkspaceCoordinator {
    /// Reads the folder of `session` in the background and watches it, or watches the file that was opened alone.
    /// A folder that is watched already is only read again.
    func startWatching(_ session: WorkspaceSession) {
        guard let rootURL = session.workspaceRootURL else {
            watchOpenFile(of: session)
            return
        }
        session.treeIsBeingRead()
        if let watcher = session.watcherBox.watcher(of: CanonicalFilePath(url: rootURL)) {
            guard autoWatchFiles, !watcher.watchesChanges else {
                watcher.readTreeAgain()
                return
            }
            // macOS refused to watch the folder before, and is asked again.
            session.watcherBox.stop()
        }
        startWatching(rootURL, readsTree: true, in: session.watcherBox, for: session.id)
    }

    func take(_ tree: WorktreeSnapshot, in session: WorkspaceSession) {
        guard let rootURL = session.workspaceRootURL, CanonicalFilePath(url: rootURL).path == tree.rootPath else {
            return
        }
        session.folderTree = .read(tree)
        session.gitBranch = StatusStripModel.readGitBranch(workspaceRootURL: rootURL)
        openFirstFile(of: session)
    }

    /// Once the tree and the editor are there. Whatever the user has opened or typed by then stays.
    func openFirstFile(of session: WorkspaceSession) {
        guard session.awaitsFirstFile, let tree = session.worktreeSnapshot, let stack = session.warmStack else {
            return
        }
        session.awaitsFirstFile = false
        guard session.activeFileURL == nil, session.holdsNoText, !session.isBeingSaved else {
            return
        }
        // A look at a file takes no time, except on a slow disk, and a folder can hold thousands of programs.
        let deadline = ContinuousClock.now + .milliseconds(250)
        var triedFiles = 0
        for fileURL in StartupTarget.initialFiles(in: tree, while: { triedFiles < 20 || ContinuousClock.now < deadline }) {
            triedFiles += 1
            do {
                try loadFile(fileURL, into: session, stack: stack)
                sessionDidChange()
                return
            } catch CoordinatedDocumentIOError.binaryFile, CoordinatedDocumentIOError.largeNonMarkdownFile {
                // Nobody asked for this one, so there is nothing to say about it.
                continue
            } catch {
                onError?(error)
                return
            }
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
