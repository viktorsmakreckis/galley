import Foundation
import GalleyCore

extension WorkspaceCoordinator {
    /// Whether a workspace other than `session` shows `fileURL` or is writing its document there right now.
    func isInUse(_ fileURL: URL, besides session: WorkspaceSession? = nil) -> Bool {
        let target = CanonicalFilePath(url: fileURL)
        return workspaces.contains { other in
            let files = [other.activeFileURL].compactMap { $0 } + (other.warmStack?.filesBeingSaved ?? [])
            return other !== session && files.contains { CanonicalFilePath(url: $0) == target }
        }
    }

    func workspace(holding document: WarmWorkspaceStack) -> WorkspaceSession? {
        workspaces.first { $0.warmStack === document }
    }

    /// Records that the text in `session` was just written to `fileURL`, and returns the workspace
    /// that shows it now.
    ///
    /// With `mayChangeWorkspace`, a new note that was saved into the open folder it came from joins that
    /// folder's workspace, unless that one is on screen or has unsaved work. A file saved outside its
    /// folder gets a workspace of its own. The editor moves along with its undo history.
    func rebind(_ session: WorkspaceSession, to fileURL: URL, mayChangeWorkspace: Bool) -> WorkspaceSession {
        let previousURL = session.activeFileURL
        if previousURL != fileURL {
            session.rememberPlace()
        }
        let owner = mayChangeWorkspace ? moveToItsPlace(session, savedTo: fileURL) : session

        owner.activeFileURL = fileURL
        owner.fallbackDocumentTitle = fileURL.lastPathComponent
        owner.scratchDirty = false
        owner.untitledOriginFolder = nil

        if case .directory(let rootURL) = owner.kind {
            owner.activeRelativePath = Self.relativePath(for: fileURL, under: rootURL)
            addToTree(CanonicalFilePath(url: fileURL).path, of: owner)
        } else {
            owner.kind = .standaloneFile(fileURL: fileURL)
            startWatching(owner)
        }

        if owner !== session, let rootURL = session.workspaceRootURL,
           let path = Self.writtenPath(for: fileURL, under: rootURL)
        {
            // It was saved through a link, and nobody watches the folder behind that.
            addToTree(path, of: session)
        }

        makeSharedDocumentIOGuard(for: previousURL, excluding: owner.id)?()
        sessionDidChange()
        return owner
    }

    private func addToTree(_ path: String, of session: WorkspaceSession) {
        guard let tree = session.worktreeSnapshot else {
            return
        }
        // One file is added at once. If a folder has to be read for it, that happens in the background.
        if let snapshot = try? tree.applying(changedPaths: [path], isCancelled: { true }) {
            session.folderTree = .read(snapshot)
        } else {
            startWatching(session)
        }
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
                residency: .warm(stack)
            )
            workspaces.insert(standalone, at: index + 1)
            session.residency = .pendingRestore(reopeningState(of: session, stack: stack, rootURL: rootURL))
            handOver(stack, from: session, to: standalone)
            return standalone
        }

        guard let folder = session.untitledOriginFolder,
              Self.relativePath(for: fileURL, under: folder) != nil,
              let folderWorkspace = findWorkspace(matchingCanonicalRootPath: CanonicalFilePath(url: folder).path),
              folderWorkspace.id != activeWorkspaceId,
              !folderWorkspace.hasUnfinishedWork,
              bringBackFolder(folderWorkspace)
        else {
            return session
        }
        releaseEditor(of: folderWorkspace)
        workspaces.remove(at: index)
        session.watcherBox.stopAndShutdown()
        folderWorkspace.residency = .warm(stack)
        handOver(stack, from: session, to: folderWorkspace)
        return folderWorkspace
    }

    private func handOver(_ stack: WarmWorkspaceStack, from session: WorkspaceSession, to owner: WorkspaceSession) {
        stack.editorController.setChromeMode(owner.chromeMode)
        warmCache.remove(session.id)
        warmCache.insert(stack, for: owner.id)
        if activeWorkspaceId == session.id {
            activeWorkspaceId = owner.id
        }
        refreshSessionMetadata(for: owner, stack: stack)
    }

    private func reopeningState(
        of session: WorkspaceSession,
        stack: WarmWorkspaceStack,
        rootURL: URL
    ) -> PendingSessionRestoreState {
        let activeFile = session.activeFileURL.flatMap {
            PersistedActiveFile(
                path: CanonicalFilePath(url: $0).path,
                verticalScrollOffset: stack.editorController.verticalScrollOffset,
                place: stack.editorController.place
            )
        }
        return PendingSessionRestoreState(
            persisted: PersistedWorkspace(
                id: session.id,
                rootPath: CanonicalFilePath(url: rootURL).path,
                activeFile: activeFile
            )!
        )
    }
}
