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
    /// The text each "Don’t Save" was the answer for during a quit. What the user types after that is asked about again.
    private var discarded: [WorkspaceID: String] = [:]
    /// Set while a quit is on its way.
    private var endQuit: ((_ mayQuit: Bool) -> Void)?
    /// The process ends although a save hasn't, so nothing may wait for the disk any more.
    private(set) var isQuittingAnyway = false

    /// Where the user agreed that a link leads out of an open folder, by the path of that link. Another link to the same
    /// file can come from somebody else.
    private var agreedPlaces: [String: CanonicalFilePath] = [:]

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
            let end = { (mayQuit: Bool) in
                self.endQuit = nil
                finish()
                if mayQuit, !self.isQuittingAnyway, let workspaceForNextLaunch {
                    _ = try? self.controller?.selectWorkspace(id: workspaceForNextLaunch)
                }
                if isWaiting {
                    reply(mayQuit)
                } else {
                    decision = mayQuit
                }
            }
            self.discarded = [:]
            self.endQuit = end
            self.settleAll(then: end)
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
    /// saving the others.
    private func settleAll(then finish: @escaping (Bool) -> Void) {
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
                    self.settleAll(then: finish)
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
                self.settleAll(then: finish)
            case .discarded:
                self.discarded[next.id] = next.text
                self.settleAll(then: finish)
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
        showSheet(for: wait)
    }

    private func showSheet(for wait: SaveWait) {
        Task { @MainActor in
            // Another sheet can be in the way, so this tries again until there is room.
            while wait.closeSheet == nil {
                try? await Task.sleep(for: .seconds(1))
                guard wait === self.wait, let controller = self.controller else {
                    return
                }
                wait.closeSheet = SavePrompts.showSlowSaveSheet(
                    in: controller,
                    fileName: wait.document.filesBeingSaved.first?.lastPathComponent ?? "Untitled",
                    offersQuit: self.endQuit != nil && controller.workspaceCoordinator.recovery != nil
                ) { choice in
                    switch choice {
                    case .stopWaiting:
                        self.end(wait, wentWell: false)
                    case .saveCopy:
                        self.saveCopy(during: wait)
                    case .quitAnyway:
                        self.quitAnyway(during: wait)
                    }
                }
            }
        }
    }

    /// The copy counts as one more save to wait for. The sheet comes back if that isn't all by then.
    private func saveCopy(during wait: SaveWait) {
        wait.closeSheet = nil
        askWhereToSave(wait.document, isCopy: true) { chosenURL in
            let finish = {
                if wait.document.unfinishedSaves == 0 {
                    self.end(wait, wentWell: true)
                }
                self.showSheet(for: wait)
            }
            if let chosenURL {
                self.write(wait.document, to: chosenURL, isCopy: true) { _ in finish() }
            } else {
                finish()
            }
        }
    }

    /// All unsaved text goes to the recovery folder and comes back at the next start.
    private func quitAnyway(during wait: SaveWait) {
        guard wait === self.wait, let controller, let endQuit else {
            return
        }
        let discarded = controller.workspaces.filter { self.discarded[$0.id] != nil && self.discarded[$0.id] == $0.text }
        do {
            try controller.workspaceCoordinator.recovery?.leaveForNextStart(without: Set(discarded.map(\.id)))
        } catch {
            end(wait, wentWell: false)
            controller.onError?(UnkeptTextError(reason: error.localizedDescription))
            return
        }
        self.wait = nil
        isQuittingAnyway = true
        endQuit(true)
    }

    private func end(_ wait: SaveWait, wentWell: Bool) {
        guard wait === self.wait else {
            return
        }
        self.wait = nil
        wait.closeSheet?()
        wait.finish(wentWell)
    }

    private func askWhereToSave(
        _ document: WarmWorkspaceStack,
        isCopy: Bool = false,
        then finish: @escaping (URL?) -> Void
    ) {
        guard let controller,
              let session = controller.workspaceCoordinator.workspace(holding: document),
              !document.editorController.textView.hasMarkedText()
        else {
            finish(nil)
            return
        }
        let ownFolder = session.activeFileURL?.deletingLastPathComponent()
            ?? session.workspaceRootURL
            ?? session.untitledOriginFolder
        // The disk with the own folder can be the one that doesn't answer.
        let otherFolder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        let suggestion = SaveLocationSuggestion(
            folder: isCopy ? otherFolder : ownFolder,
            fileName: session.activeFileURL?.lastPathComponent ?? "Untitled.md"
        )
        document.unfinishedSaves += 1
        controller.askWhereToSave(controller, suggestion) { chosenURL in
            document.unfinishedSaves -= 1
            finish(chosenURL)
        }
    }

    /// Saves `document` to `chosenURL`, or to its own file, after the saves to the same place it was asked for
    /// earlier. An unfinished composition is not text yet, so nothing is written until the user commits it.
    /// With `isCopy` the document keeps its own file and stays as unsaved as it is. `earlierRequest` is for a save that
    /// couldn't go where it was meant to.
    private func write(
        _ document: WarmWorkspaceStack,
        to chosenURL: URL? = nil,
        isCopy: Bool = false,
        as earlierRequest: SaveRequest? = nil,
        then finish: @escaping (_ hasStarted: Bool) -> Void = { _ in }
    ) {
        let editor = document.editorController
        guard earlierRequest != nil || !editor.textView.hasMarkedText() else {
            finish(false)
            return
        }
        let request = earlierRequest ?? editor.requestSave()
        let newFileURL = chosenURL.map(Self.resolvingLink)
        // While a Save As is on its way, the document gets its file from that.
        guard let fileURL = newFileURL ?? (document.nextFile == nil ? editor.currentFileURL : nil) else {
            enqueueSave(request, of: document, to: nil, replacing: nil)
            finish(true)
            return
        }
        do {
            let ownFiles = document.filesBeingSaved + [editor.currentFileURL].compactMap { $0 }
            if isCopy, ownFiles.map(CanonicalFilePath.init(url:)).contains(CanonicalFilePath(url: fileURL)) {
                throw SaveFailure(
                    fileName: fileURL.lastPathComponent,
                    reason: .other("A copy needs another name or folder than the file itself")
                )
            }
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
                self.enqueueSave(request, of: document, to: newFileURL, isCopy: isCopy, replacing: replaceable)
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
        let link = chosenURL ?? session.activeFileURL ?? place.url
        let linkPath = link.standardizedFileURL.path(percentEncoded: false)
        guard agreedPlaces[linkPath] != place,
              controller.workspaceCoordinator.linkLeadsOut(to: place, chosenURL: chosenURL, in: session)
        else {
            finish(true)
            return
        }
        // A sheet about a slow save may be up, and there is no room for a second one.
        guard wait?.closeSheet == nil else {
            signalIgnoredCommand()
            finish(false)
            return
        }
        let question = LinkQuestion(fileName: link.lastPathComponent, realPath: place.path)
        let wasAsking = isAsking
        isAsking = true
        document.unfinishedSaves += 1
        controller.askAboutLink(controller, question) { isMeant in
            document.unfinishedSaves -= 1
            self.isAsking = wasAsking
            if isMeant {
                self.agreedPlaces[linkPath] = place
            }
            finish(isMeant)
        }
    }

    /// Without `replaceable`, the save goes to the file the document has by then and replaces the version it knows.
    private func enqueueSave(
        _ request: SaveRequest,
        of document: WarmWorkspaceStack,
        to chosenURL: URL?,
        isCopy: Bool = false,
        replacing replaceable: ReplaceableFile?
    ) {
        let editor = document.editorController
        let ownFile = editor.currentFileURL
        let path = chosenURL.map(CanonicalFilePath.init(url:))
            ?? document.nextFile
            ?? ownFile.map(CanonicalFilePath.init(url:))
        let saveAs = chosenURL == nil || isCopy ? nil : request.number
        if saveAs != nil, let path {
            document.beginSaveAs(request.number, to: path)
        }
        document.unfinishedSaves += 1
        if let workspaceCoordinator = controller?.workspaceCoordinator,
           let session = workspaceCoordinator.workspace(holding: document)
        {
            workspaceCoordinator.recovery?.saveBegins(in: session)
        }
        let earlierSave = path.flatMap { document.lastSaves[$0] }
        // While this one waits, the user may have saved the text in another place, and it goes on from there. Then a save
        // to the file from before writes nothing.
        let isWanted = {
            let isForAnotherFile = chosenURL == nil && replaceable != nil
                && editor.currentFileURL != ownFile && ownFile.map(editor.isCurrentFile) == false
            return !isForAnotherFile && saveAs.map(document.isOnItsWay) ?? true
        }
        let save = Task { @MainActor in
            await earlierSave?.value
            var wentWell = true
            if chosenURL == nil, replaceable == nil, editor.currentFileURL.map(CanonicalFilePath.init(url:)) != path {
                // The Save As it waited for has failed. The file the document has can have saves of its own to wait for.
                wentWell = await withCheckedContinuation { continuation in
                    self.write(document, as: request) { continuation.resume(returning: $0) }
                }
            } else if isWanted() {
                wentWell = await self.writeNow(
                    request,
                    of: document,
                    to: chosenURL,
                    isCopy: isCopy,
                    saveAs: saveAs,
                    replacing: replaceable,
                    isWanted: isWanted
                )
            }
            if let workspaceCoordinator = self.controller?.workspaceCoordinator,
               let fileURL = editor.currentFileURL
            {
                workspaceCoordinator.catchUp(on: fileURL)
                if let session = workspaceCoordinator.workspace(holding: document) {
                    workspaceCoordinator.watchLinkedFile(of: session)
                }
            }
            document.unfinishedSaves -= 1
            if let saveAs {
                document.endSaveAs(saveAs, wentWell: wentWell)
            }
            if document.unfinishedSaves == 0 {
                document.lastSaves = [:]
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
        if let path {
            document.lastSaves[path] = save
        }
    }

    private func writeNow(
        _ request: SaveRequest,
        of document: WarmWorkspaceStack,
        to chosenURL: URL?,
        isCopy: Bool,
        saveAs: Int?,
        replacing replaceable: ReplaceableFile?,
        convertingTo encoding: TextEncoding? = nil,
        isWanted: () -> Bool
    ) async -> Bool {
        guard let workspaceCoordinator = controller?.workspaceCoordinator,
              let session = workspaceCoordinator.workspace(holding: document),
              let fileURL = chosenURL ?? session.activeFileURL
        else {
            return true
        }
        let writeID = UUID()
        document.filesBeingSaved.append(fileURL)
        defer {
            if let index = document.filesBeingSaved.firstIndex(of: fileURL) {
                document.filesBeingSaved.remove(at: index)
            }
            // A copy, or the file of a document that has another one by now.
            if !workspaceCoordinator.isInUse(fileURL) {
                workspaceCoordinator.documentIO.unregisterBuffer(url: fileURL)
            }
            workspaceCoordinator.recovery?.endWrite(writeID)
        }
        do {
            guard chosenURL == nil || !workspaceCoordinator.isInUse(fileURL, besides: session) else {
                throw SaveFailure(fileName: fileURL.lastPathComponent, reason: .openInAnotherWorkspace)
            }
            let path = CanonicalFilePath(url: fileURL)
            var replaceable = replaceable
            if let ownVersion = document.writtenVersions[path] {
                guard ownVersion.save < request.number else {
                    // A later save was faster, and the file has newer text.
                    return true
                }
                replaceable?.addKnownVersion(sha256: ownVersion.sha256)
            }
            let editor = document.editorController
            let recovery = workspaceCoordinator.recovery
            let metadata = editor.documentState.metadata.converted(to: encoding)
            // A write into the file itself can stop halfway. Then this copy has the text.
            let keepText: CoordinatedDocumentIO.KeepText = {
                do {
                    guard let recovery else {
                        throw CocoaError(.featureUnsupported)
                    }
                    try await recovery.keepText(request.text, metadata: metadata, of: document, for: writeID, to: fileURL)
                } catch {
                    let reason = SaveFailure.Reason.textNotKept(error.localizedDescription)
                    throw SaveFailure(fileName: fileURL.lastPathComponent, reason: reason)
                }
            }
            guard !isCopy else {
                _ = try await workspaceCoordinator.documentIO.saveDocument(
                    text: request.text,
                    metadata: metadata,
                    to: fileURL,
                    replacing: replaceable,
                    keepingText: keepText
                )
                return true
            }
            if let saveAs, editor.isCurrentFile(fileURL) {
                document.forgetSaveAs(before: saveAs)
            }
            let written = try await editor.saveDocument(
                request,
                as: chosenURL,
                replacing: replaceable,
                convertingTo: encoding,
                keepingText: keepText
            )
            document.writtenVersions[path] = (request.number, written.identity.sha256)
            workspaceCoordinator.removeLeftovers(nextTo: fileURL, in: session)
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
            // Text that is in the document's own file needs no copy, and the one made for this save goes away.
            let isTextKept = workspaceCoordinator.workspace(holding: document)?.isDirty == true
            let failure = SaveFailure(fileName: fileURL.lastPathComponent, error: error, isTextKept: isTextKept)
            if failure != document.lastSaveFailure {
                if case .unsupportedCharacter = failure.reason, isWanted() {
                    if await isConversionWanted(after: failure) {
                        guard isWanted() else {
                            return true
                        }
                        return await writeNow(
                            request,
                            of: document,
                            to: chosenURL,
                            isCopy: isCopy,
                            saveAs: saveAs,
                            replacing: replaceable,
                            convertingTo: .utf8,
                            isWanted: isWanted
                        )
                    }
                    // Nobody heard of a change to the file while the question was open.
                    document.editorController.lookForNewerVersion()
                } else {
                    report(failure, about: document)
                }
            }
            document.lastSaveFailure = failure
            return false
        }
    }

    /// Until the answer, the save counts as not finished. So a quit or a close that waits for it goes on afterwards.
    private func isConversionWanted(after failure: SaveFailure) async -> Bool {
        guard let controller else {
            return false
        }
        let waiting = wait
        let closeSheet = waiting?.closeSheet
        waiting?.closeSheet = nil
        closeSheet?()
        let isWanted = await withCheckedContinuation { continuation in
            controller.askToConvert(controller, failure) { continuation.resume(returning: $0) }
        }
        if let waiting, closeSheet != nil {
            showSheet(for: waiting)
        }
        return isWanted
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

private struct UnkeptTextError: LocalizedError {
    let reason: String

    var errorDescription: String? {
        "The unsaved text couldn’t be kept for the next start."
    }

    var recoverySuggestion: String? {
        "\(reason)\n\nGalley stays open. Save the text in another place before you quit."
    }
}
