import Foundation
import GalleyCore

extension WorkspaceCoordinator {
    /// The other workspace that shows `fileURL`, if there is one.
    func workspace(showing fileURL: URL, besides session: WorkspaceSession) -> WorkspaceSession? {
        let target = CanonicalFilePath(url: fileURL)
        return workspaces.first {
            $0 !== session && $0.activeFileURL.map(CanonicalFilePath.init(url:)) == target
        }
    }

    /// Records that the text in `session` was just written to `fileURL`, and returns the workspace
    /// that shows it now.
    ///
    /// With `findsItsPlace`, a new note that was saved into the open folder it came from joins that
    /// folder's workspace, and a file saved outside its folder gets a workspace of its own. The
    /// editor moves along with its undo history.
    func rebind(_ session: WorkspaceSession, to fileURL: URL, findsItsPlace: Bool) -> WorkspaceSession {
        let previousURL = session.activeFileURL
        let owner = findsItsPlace ? moveToItsPlace(session, savedTo: fileURL) : session

        owner.activeFileURL = fileURL
        owner.fallbackDocumentTitle = fileURL.lastPathComponent
        owner.scratchDirty = false
        owner.untitledSaveFolder = nil

        if case .directory(let rootURL) = owner.kind {
            owner.activeRelativePath = Self.relativePath(for: fileURL, under: rootURL)
            let path = CanonicalFilePath(url: fileURL).path
            if let snapshot = try? owner.worktreeSnapshot?.applying(changedPaths: [path]) {
                owner.worktreeSnapshot = snapshot
            }
        } else {
            owner.kind = .standaloneFile(fileURL: fileURL)
            if autoWatchFiles {
                startWatchingIfNeeded(session: owner, rootURL: fileURL.deletingLastPathComponent())
            }
        }

        // The editor stopped tracking its old file, which another workspace may still show.
        makeSharedDocumentIOGuard(for: previousURL, excluding: owner.id)?()
        return owner
    }

    private func moveToItsPlace(_ session: WorkspaceSession, savedTo fileURL: URL) -> WorkspaceSession {
        guard let stack = session.warmStack, let index = workspaces.firstIndex(where: { $0 === session }) else {
            return session
        }

        if case .directory(let rootURL) = session.kind {
            guard Self.relativePath(for: fileURL, under: rootURL) == nil else {
                return session
            }
            let standalone = WorkspaceSession(
                kind: .standaloneFile(fileURL: fileURL),
                residency: .warm(stack),
                chromeMode: session.chromeMode
            )
            workspaces.insert(standalone, at: index + 1)
            session.residency = .pendingRestore(reopeningState(of: session, stack: stack, rootURL: rootURL))
            handOver(stack, from: session, to: standalone)
            return standalone
        }

        guard let folder = session.untitledSaveFolder,
              Self.relativePath(for: fileURL, under: folder) != nil,
              let folderWorkspace = findWorkspace(matchingCanonicalRootPath: CanonicalFilePath(url: folder).path),
              !folderWorkspace.isDirty
        else {
            return session
        }
        releaseEditor(of: folderWorkspace)
        workspaces.remove(at: index)
        session.watcherBox.stopAndShutdown()
        folderWorkspace.residency = .warm(stack)
        folderWorkspace.chromeMode = session.chromeMode
        handOver(stack, from: session, to: folderWorkspace)
        return folderWorkspace
    }

    private func handOver(_ stack: WarmWorkspaceStack, from session: WorkspaceSession, to owner: WorkspaceSession) {
        warmCache.remove(session.id)
        warmCache.insert(stack, for: owner.id)
        if activeWorkspaceId == session.id {
            activeWorkspaceId = owner.id
        }
        refreshSessionMetadata(for: owner, stack: stack)
    }

    /// What `session` needs to open its folder and the file it showed again from disk.
    private func reopeningState(
        of session: WorkspaceSession,
        stack: WarmWorkspaceStack,
        rootURL: URL
    ) -> PendingSessionRestoreState {
        let scrollY = max(0, stack.editorController.scrollView.contentView.bounds.origin.y)
        let activeFile = session.activeFileURL.flatMap {
            PersistedActiveFile(path: CanonicalFilePath(url: $0).path, verticalScrollOffset: scrollY)
        }
        return PendingSessionRestoreState(
            persisted: PersistedWorkspace(
                id: session.id,
                rootPath: CanonicalFilePath(url: rootURL).path,
                activeFile: activeFile
            )!,
            targetScrollY: scrollY
        )
    }
}
