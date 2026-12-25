import AppKit
import GalleyCore
import os

extension WorkspaceCoordinator {
    /// How long the start waits for the files of the recovered texts. With their answer the right bar is there from the
    /// first frame on. What takes longer is waited for in the background.
    private static let timeForTheDisk = DispatchTimeInterval.milliseconds(200)

    /// Opens all text that ended processes have left behind. Returns the Workspace with the one that was written last.
    func openRecoveredText(stageFrame: NSRect) -> WorkspaceSession? {
        var documents: [(copy: RecoveryCopy, session: WorkspaceSession)] = []
        for copy in recovery?.writer.store.takeOver() ?? [] {
            // Two Galleys can have had the same text open.
            if documents.contains(where: { $0.copy.filePath == copy.filePath && $0.copy.text == copy.text }) {
                recovery?.writer.remove(copy.id)
            } else {
                documents.append((copy, show(copy, besides: documents.map(\.session), stageFrame: stageFrame)))
            }
        }

        let reads = DispatchGroup()
        let answers = OSAllocatedUnfairLock<[UUID: WorkspaceContents]>(initialState: [:])
        for (copy, session) in documents {
            guard let rootPath = session.kind.rootPath,
                  let file = copy.filePath.flatMap({ PersistedActiveFile(path: $0, verticalScrollOffset: 0) }),
                  let persisted = PersistedWorkspace(id: session.id, rootPath: rootPath, activeFile: file)
            else {
                continue
            }
            session.treeIsBeingRead()
            let kind = session.kind
            let readContents = readContents
            DispatchQueue.global(qos: .userInitiated).async(group: reads) { [weak self] in
                let contents = readContents(persisted, kind)
                answers.withLock { $0[copy.id] = contents }
                DispatchQueue.main.async { [weak self] in
                    self?.compareRecovered(copy, in: session, with: answers.withLock { $0.removeValue(forKey: copy.id) })
                }
            }
        }
        _ = reads.wait(timeout: .now() + Self.timeForTheDisk)
        for (copy, session) in documents {
            compareRecovered(copy, in: session, with: answers.withLock { $0.removeValue(forKey: copy.id) })
        }
        return documents.first?.session
    }

    private func show(_ copy: RecoveryCopy, besides taken: [WorkspaceSession], stageFrame: NSRect) -> WorkspaceSession {
        let place = place(for: copy, besides: taken)
        if let session = place.session {
            releaseEditor(of: session)
        }
        let stack = acquireStackForNewWorkspace(
            chromeMode: place.session?.chromeMode ?? place.kind.defaultChromeMode,
            stageFrame: stageFrame,
            reusableEmptyStack: nil
        ).stack
        let editor = stack.editorController
        let session = place.session ?? WorkspaceSession(id: place.id, kind: place.kind, residency: .warm(stack))
        session.kind = place.kind
        session.residency = .warm(stack)
        session.awaitsFirstFile = false
        warmCache.insert(stack, for: session.id)
        if place.session == nil {
            workspaces.append(session)
        }

        if session.kind == .scratch {
            editor.loadRecovered(copy, asNote: true)
            session.isRecoveredNote = true
            session.scratchDirty = !copy.text.isEmpty
            session.untitledOriginFolder = (copy.noteFolderPath ?? copy.filePath.map { ($0 as NSString).deletingLastPathComponent })
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
        } else {
            editor.loadRecovered(copy, asNote: false)
        }
        stack.undoController.bind(to: editor, resetHistory: true)
        editor.goBack(to: copy.place)

        session.activeFileURL = editor.currentFileURL
        session.activeRelativePath = nil
        if let fileURL = editor.currentFileURL {
            session.fallbackDocumentTitle = fileURL.lastPathComponent
            session.activeRelativePath = session.workspaceRootURL.flatMap { Self.relativePath(for: fileURL, under: $0) }
        }
        refreshSessionMetadata(for: session, stack: stack)
        recovery?.adopt(copy.id, for: session, in: editor)
        return session
    }

    /// The Workspace the text comes from. When that is not in the list, or shows other unsaved text, `session` is `nil`
    /// and the text gets a new one. One file can be open in a folder and alone. A third text for it becomes a note.
    private func place(
        for copy: RecoveryCopy,
        besides taken: [WorkspaceSession]
    ) -> (session: WorkspaceSession?, kind: WorkspaceKind, id: WorkspaceID) {
        guard let filePath = copy.filePath, let origin = copy.workspace else {
            return (nil, .scratch, WorkspaceID())
        }
        func isFree(_ session: WorkspaceSession) -> Bool {
            !session.hasUnfinishedWork && !taken.contains { $0 === session }
        }
        let alone = WorkspaceKind.standaloneFile(fileURL: URL(fileURLWithPath: filePath, isDirectory: false).standardizedFileURL)
        let kind = origin.rootPath == filePath
            ? alone
            : .directory(rootURL: URL(fileURLWithPath: origin.rootPath, isDirectory: true).standardizedFileURL)

        let sameID = workspace(for: origin.id)
        if let sameID, isFree(sameID) {
            return (sameID, kind, sameID.id)
        }
        for kind in [kind, alone] {
            guard let open = kind.canonicalRootPath.flatMap(findWorkspace(matchingCanonicalRootPath:)) else {
                return (nil, kind, sameID == nil ? origin.id : WorkspaceID())
            }
            if isFree(open) {
                return (open, open.kind, open.id)
            }
        }
        return (nil, .scratch, WorkspaceID())
    }

    /// `contents` is `nil` when the disk hasn't answered yet, or when its answer was used already.
    private func compareRecovered(_ copy: RecoveryCopy, in session: WorkspaceSession, with contents: WorkspaceContents?) {
        guard let contents, workspace(for: session.id) === session else {
            return
        }
        // A save finds out about the version on disk by itself, and what was read before it is out of date.
        let isUpToDate = !session.isBeingSaved && session.editorInMemory?.holdsRecovered(copy) == true
        let item = contents.missing?.item
        let isNowhere = item?.isNowhere == true
        let isNotShown = item?.isTooLarge == true || item?.reason == .notText
        if let file = contents.file {
            if session.warmStack == nil {
                catchUp(session)
            } else if isUpToDate {
                session.editorInMemory?.compareRecoveredText(with: file)
            }
        } else if isUpToDate, isNowhere {
            session.editorInMemory?.fileWentMissing()
        } else if isNotShown {
            session.warmStack == nil ? catchUp(session) : session.editorInMemory?.lookForNewerVersion()
        }
        if case .workspace(let item) = contents.missing, !isNotShown {
            let folder = session.workspaceRootURL ?? session.activeFileURL?.deletingLastPathComponent()
            guard isNowhere, folder.map({ FileManager.default.fileExists(atPath: $0.path) }) == true else {
                session.folderIsMissing(item)
                onFolderMissing?(session)
                return
            }
        }
        startWatching(session)
        watchLinkedFile(of: session)
    }
}
