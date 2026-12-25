import AppKit
import Darwin
import Dispatch
import GalleyCore
import os
import OSLog
import QuartzCore

public enum GalleyEditorIOError: Error, Sendable, Equatable {
    case noDocumentURL
    case watcherError(String)
    case changedOnDisk(fileName: String)
}

struct ReloadDuringSaveAs: LocalizedError, Equatable {
    let fileName: String
    let newFile: URL

    var errorDescription: String? {
        "“\(fileName)” can’t be reloaded now."
    }

    var recoverySuggestion: String? {
        let newName = newFile.lastPathComponent
        let place = newName == fileName
            ? "in the folder “\(newFile.deletingLastPathComponent().lastPathComponent)”"
            : "as “\(newName)”"
        return "The text on the page is still being saved \(place). The version on the disk stays where it is."
    }
}

/// What the user asked to save, as it was at that moment.
struct SaveRequest {
    /// Goes up with each request.
    let number: Int
    let text: String
    let buffer: UTF8GapBuffer
    let editRevision: UInt64
}

extension BufferSyncState {
    var knownDiskSHA256: Data {
        switch self {
        case .clean(_, let sha256), .dirty(_, let sha256), .conflict(_, _, let sha256):
            return sha256
        }
    }
}

private final class EditorWatcherLifecycleBox: Sendable {
    private struct State: Sendable {
        var watcher: WorktreeFSEventsWatcher?
        var generation: UInt64 = 0
        var isDeallocated = false
        var trackedURL: URL?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func currentWatcher() -> WorktreeFSEventsWatcher? {
        lock.withLock { $0.watcher }
    }

    func setTrackedURL(_ url: URL?) -> URL? {
        lock.withLock { state in
            let previous = state.trackedURL
            state.trackedURL = url
            return previous
        }
    }

    func beginNewGeneration() -> UInt64 {
        let (oldWatcher, generation) = lock.withLock { state -> (WorktreeFSEventsWatcher?, UInt64) in
            state.generation &+= 1
            let old = state.watcher
            state.watcher = nil
            return (old, state.generation)
        }
        oldWatcher?.stop()
        return generation
    }

    func installIfCurrent(_ watcher: WorktreeFSEventsWatcher, generation: UInt64) -> Bool {
        let outcome = lock.withLock { state -> (installed: Bool, displaced: WorktreeFSEventsWatcher?) in
            guard !state.isDeallocated, state.generation == generation else {
                return (false, nil)
            }
            let previous = state.watcher
            state.watcher = watcher
            return (true, previous)
        }
        outcome.displaced?.stop()
        if !outcome.installed {
            watcher.stop()
        }
        return outcome.installed
    }

    func isCurrent(generation: UInt64) -> Bool {
        lock.withLock { !$0.isDeallocated && $0.generation == generation }
    }

    func stopCurrent() {
        let old = lock.withLock { state -> WorktreeFSEventsWatcher? in
            state.generation &+= 1
            let previous = state.watcher
            state.watcher = nil
            return previous
        }
        old?.stop()
    }

    func shutdownForDeinit() -> (watcher: WorktreeFSEventsWatcher?, trackedURL: URL?) {
        lock.withLock { state in
            state.isDeallocated = true
            state.generation &+= 1
            let previousWatcher = state.watcher
            state.watcher = nil
            let previousURL = state.trackedURL
            state.trackedURL = nil
            return (previousWatcher, previousURL)
        }
    }
}

@MainActor
public final class GalleyEditorController: NSObject, NSTextStorageDelegate, NSTextViewDelegate {
    public let scrollView: NSScrollView
    public let textView: GalleyTextView
    public let documentState: EditorDocumentState
    public let contentStorageDelegate: GalleyContentStorageDelegate
    public let layoutManagerDelegate: GalleyLayoutManagerDelegate
    public let atomicNavigator: GalleyAtomicNavigator
    public let documentIO: CoordinatedDocumentIO

    public var conflictBannerView: ConflictBannerView {
        editorScrollView.conflictBannerView
    }

    public private(set) lazy var find = FindController(editor: self, scrollView: editorScrollView)
    private var jumpTask: Task<Void, Never>?
    /// From the start of a jump until the page stands still.
    private(set) var isJumping = false
    var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    public private(set) var syncPhase: EditorSyncPhase = .idle
    public private(set) var currentFileURL: URL?
    public private(set) var bufferSyncState: BufferSyncState? {
        didSet {
            onUnsavedTextChange?(isDirty == false)
            if isDirty == true, !editorScrollView.newerVersionBannerView.isHidden {
                // Now there are two versions to choose from.
                lookForNewerVersion()
            }
        }
    }
    /// The document that is being compared with its file, by `documentLoadGeneration`.
    private var documentBeingCompared: UInt64?
    private var needsAnotherLook = false
    private var filesBeingSaved: [URL] = []
    public private(set) var conflictBannerState: ConflictBannerState = .hidden
    /// The file was deleted, or moved to where Galley doesn't follow it. The text on screen can be the last copy.
    public private(set) var isFileMissing = false {
        didSet { onUnsavedTextChange?(isDirty == false) }
    }
    /// `nil` for text that has no file.
    var isDirty: Bool? {
        isFileMissing ? true : bufferSyncState?.isDirty
    }
    public private(set) var activeDiffSheet: ConflictDiffSheetController?

    public var onSyncStateChange: ((BufferSyncState?) -> Void)?
    public var onSaveError: ((Error) -> Void)?
    /// Takes over Cmd+S, including for a document that has no file yet.
    public var onSaveRequested: (() -> Void)?
    public var onReloadError: ((Error) -> Void)?
    var onCloseRequested: (() -> Void)?
    var onOpenThemAgain: (() -> Void)?

    internal struct AppearanceRefreshTimings: Sendable {
        var applyThemeMs: Double = 0
        var markDisplayMs: Double = 0
    }

    internal var lastAppearanceRefreshTimings = AppearanceRefreshTimings()

    private let editorScrollView: GalleyEditorScrollView
    private let autoWatchOpenedFiles: Bool
    private let editorUndoManager = UndoManager()
    private let watcherBox = EditorWatcherLifecycleBox()
    private let watcherStartupQueue = DispatchQueue(
        label: "com.galley.editor.watcher-startup",
        qos: .userInitiated
    )

    private var undoCleanTracker = UndoCleanTracker()
    /// The text NSTextView just put back or took out for Undo or Redo.
    private var restoredTyping: NSRange?
    private(set) var editRevision: UInt64 = 0 {
        didSet { onUnsavedTextChange?(false) }
    }
    /// The recovery folder follows the text with this. Unlike the other callbacks it stays when the editor leaves the
    /// screen. `isSaved` says that the file has the text by now.
    var onUnsavedTextChange: ((_ isSaved: Bool) -> Void)?
    private var documentLoadGeneration: UInt64 = 0
    private var openRequestGeneration: UInt64 = 0
    private var saveCount = 0
    /// What a Save As that is on its way gives the document.
    var nextFile: CanonicalFilePath?
    /// Until that Save As has ended, no version of the old file comes on the page. It would count as text of the new one.
    private var isLeavingFile: Bool {
        nextFile != nil && nextFile != currentFileURL.map(CanonicalFilePath.init(url:))
    }
    /// The number of the save that gave the document its file.
    private var lastSaveAs = 0
    /// Goes up when the user asks for a reload, and when they decide against it while the disk is still answering.
    private var reloadRequest: UInt64 = 0
    /// The last reload nobody asked for, and the `editRevision` it left.
    private var silentReload: (step: Reload, revision: UInt64)?

    private var isUpdatingSelectionProgrammatically = false
    private var isKeepingTextInPlace = false
    /// The page can stand anywhere for a moment.
    private var isLookingForTarget = false
    /// The place that was last given back, and where its line came to stand, which can be lower near the end.
    /// Gone for good once the reader scrolls or edits.
    private var restored: (position: ReadingPosition, y: CGFloat)?

    /// Where the last heading starts. The room below the text depends on it.
    private(set) var lastHeading: Int? {
        didSet {
            guard lastHeading != oldValue else {
                return
            }
            // Not at once, because this can come in the middle of an edit.
            textView.needsLayout = true
        }
    }
    /// An edit can turn the last heading into text. Its line then keeps the room until it is off the page, or the page
    /// would move.
    private var formerHeading: Int?
    /// Called after the page has moved.
    var onDidScroll: (() -> Void)?
    private enum Movable {
        case caret, page
        /// After Page Down, for example, and in a text that was just opened: the page counts once the caret is not on it.
        case caretWhileOnPage
    }
    /// What a person moved last. The outline marks the section of that.
    private var lastMoved = Movable.caret
    private var reportsAfterLayout = false
    private var pendingPostEditDirtyRanges: [NSRange] = []
    private var isAsyncPostEditFlushScheduled = false
    private var activeEditInterval: (state: OSSignpostIntervalState, start: ContinuousClock.Instant)?
    private var lastEditToFrameMilliseconds: Double = 0
    nonisolated(unsafe) private var notificationTokens: [NSObjectProtocol] = []

    public init(
        frame: NSRect = NSRect(x: 0, y: 0, width: 1080, height: 720),
        chromeMode: EditorChromeMode = .monospaceWriter,
        documentIO: CoordinatedDocumentIO = CoordinatedDocumentIO(),
        autoWatchOpenedFiles: Bool = true
    ) {
        let state = EditorDocumentState(chromeMode: chromeMode)
        let contentDelegate = GalleyContentStorageDelegate(documentState: state)
        let layoutDelegate = GalleyLayoutManagerDelegate(documentState: state)
        let navigator = GalleyAtomicNavigator()

        let scroll = GalleyEditorScrollView(frame: frame)
        let theme = GalleyEditorTheme.theme(for: chromeMode)
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = theme.canvasColor
        scroll.autoresizingMask = [.width, .height]

        let textFrame = NSRect(origin: .zero, size: scroll.contentSize)
        let editorView = GalleyTextView(
            frame: textFrame,
            documentState: state,
            contentStorageDelegate: contentDelegate,
            layoutManagerDelegate: layoutDelegate,
            atomicNavigator: navigator
        )

        self.documentState = state
        self.contentStorageDelegate = contentDelegate
        self.layoutManagerDelegate = layoutDelegate
        self.atomicNavigator = navigator
        self.documentIO = documentIO
        self.autoWatchOpenedFiles = autoWatchOpenedFiles
        self.editorScrollView = scroll
        self.scrollView = scroll
        self.textView = editorView

        super.init()

        scroll.documentView = editorView
        editorView.delegate = self
        editorView.galleyTextStorage.delegate = self

        scroll.conflictBannerView.onAction = { [weak self] action in
            self?.handleBannerAction(action)
        }
        scroll.fileDeletedBannerView.onSaveAgain = { [weak self] in
            self?.finishComposition()
            self?.saveDocumentAction(nil)
        }
        scroll.fileDeletedBannerView.onClose = { [weak self] in
            self?.onCloseRequested?()
        }
        for bar in [scroll.recoveryBannerView, scroll.newerVersionBannerView] {
            bar.onAction = { [weak self] action in
                self?.handleNoticeAction(action)
            }
        }
        scroll.shouldAllowTextMutatingCommand = { [weak self] in
            guard let self else {
                return false
            }
            return !self.textView.hasMarkedText() && (self.currentFileURL != nil || self.onSaveRequested != nil)
        }
        scroll.onSaveDocument = { [weak self] in
            self?.saveDocumentAction(nil)
        }

        editorView.onAtomicSelectionChange = { [weak self] destination in
            self?.setSelection(destination)
        }
        editorView.onToggleTaskCheckbox = { [weak self] checkbox in
            self?.toggleTaskCheckbox(checkbox)
        }
        editorView.onMarkdownEdit = { [weak self] plan, actionName in
            self?.applyMarkdownEdit(plan, actionName: actionName)
        }
        editorView.onDidChangeText = { [weak self] in
            self?.flushPendingPostEditDirtyRanges()
        }
        editorView.onDidDrawFrame = { [weak self] in
            self?.completeEditToFrameInterval()
        }
        editorView.onEffectiveAppearanceDidChange = { [weak self] in
            self?.refreshVisibleAppearance()
        }
        editorView.onContainerWidthDidChange = { [weak self] newWidth in
            self?.handleContainerWidthDidChange(newWidth)
        }
        let keepTextInPlace: (() -> Void) -> Void = { [weak self] change in
            if let self {
                keepingTextInPlace(change)
            } else {
                change()
            }
        }
        editorView.keepTextInPlace = keepTextInPlace
        scroll.keepTextInPlace = keepTextInPlace
        editorView.roomForText = { [weak self] heightOfText in
            self?.room(below: heightOfText)
        }
        editorView.onDidLayOut = { [weak self] in
            self?.handleDidLayOut()
        }
        editorView.onScrollToEnd = { [weak self] in
            if let self {
                scrollToEnd(withRoom: isAtEndOfText)
            }
        }
        editorView.moveToEnd = { [weak self] move in
            let wasAtEnd = self?.isAtEndOfText == true
            move()
            // AppKit goes by a guess of the height, and takes the room below the text for text.
            if let self, !wasAtEnd || !isAtEndOfText {
                scrollToEnd(withRoom: false)
            }
        }
        editorView.onScrollByKey = { [weak self] in
            if self?.lastMoved == .caret {
                self?.lastMoved = .caretWhileOnPage
            }
        }
        layoutDelegate.onDidDrawFragment = { [weak self] in
            self?.completeEditToFrameInterval()
        }

        scroll.contentView.postsBoundsChangedNotifications = true
        let center = NotificationCenter.default
        let boundsToken = center.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scroll.contentView,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleViewportBoundsDidChange()
            }
        }
        let scrollTokens = [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification].map { name in
            center.addObserver(forName: name, object: scroll, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleScrollByHand(hasMoved: name == NSScrollView.didLiveScrollNotification)
                }
            }
        }
        let openGroupToken = center.addObserver(
            forName: .NSUndoManagerDidOpenUndoGroup,
            object: editorUndoManager,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleUndoGroupOpened()
            }
        }
        let willUndoTokens = [Notification.Name.NSUndoManagerWillUndoChange, .NSUndoManagerWillRedoChange].map { name in
            center.addObserver(forName: name, object: editorUndoManager, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    // The steps were made without it, so their places in the text only fit once it is gone.
                    self?.textView.removePrediction()
                }
            }
        }
        let undoToken = center.addObserver(
            forName: .NSUndoManagerDidUndoChange,
            object: editorUndoManager,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleUndoPerformed()
            }
        }
        let redoToken = center.addObserver(
            forName: .NSUndoManagerDidRedoChange,
            object: editorUndoManager,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleRedoPerformed()
            }
        }
        notificationTokens = [boundsToken, openGroupToken, undoToken, redoToken] + willUndoTokens + scrollTokens
    }

    deinit {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        let (watcher, trackedURL) = watcherBox.shutdownForDeinit()
        watcher?.stop()
        if let trackedURL {
            documentIO.unregisterBuffer(url: trackedURL)
        }
    }

    public func undoManager(for view: NSTextView) -> UndoManager? {
        editorUndoManager
    }

    public func loadDocument(
        text: String,
        metadata: DocumentMetadata = DocumentMetadata(),
        stabilize: Bool = true
    ) {
        openRequestGeneration &+= 1
        documentLoadGeneration &+= 1
        editRevision &+= 1

        stopWatching()
        if let previousURL = watcherBox.setTrackedURL(nil) {
            documentIO.unregisterBuffer(url: previousURL)
        }

        currentFileURL = nil
        bufferSyncState = nil
        dismissConflictDiffSheet()
        hideBanners()
        showRecoveryNotice(nil)
        undoCleanTracker.resetToClean()
        find.reset()

        replaceEditorContents(text: text, metadata: metadata, stabilize: stabilize)
        updateWindowDirtyAppearance()
        onSyncStateChange?(nil)
    }

    public func loadFile(at url: URL) throws {
        load(try Self.read(url))
    }

    func load(_ snapshot: DocumentSnapshot) {
        let url = snapshot.url
        openRequestGeneration &+= 1
        documentLoadGeneration &+= 1
        editRevision &+= 1

        stopWatching()
        if let previousURL = watcherBox.setTrackedURL(url),
           CanonicalFilePath(url: previousURL) != snapshot.canonicalPath
        {
            documentIO.unregisterBuffer(url: previousURL)
        }

        let cleanState: BufferSyncState = .clean(
            inode: snapshot.identity.inode,
            sha256: snapshot.identity.sha256
        )
        documentIO.registerBuffer(
            url: url,
            state: cleanState,
            contents: DecodedDocument(text: snapshot.text, metadata: snapshot.metadata)
        )

        currentFileURL = url
        bufferSyncState = cleanState
        dismissConflictDiffSheet()
        hideBanners()
        undoCleanTracker.resetToClean()

        replaceEditorContents(
            text: snapshot.text,
            metadata: snapshot.metadata,
            stabilize: true
        )
        updateWindowDirtyAppearance()
        onSyncStateChange?(cleanState)

        if autoWatchOpenedFiles {
            let watchRoot = url.deletingLastPathComponent()
            startWatchingInBackground(rootURL: watchRoot, fileURL: url)
        }
    }

    public func openFile(at url: URL, watchRootURL: URL? = nil) async throws {
        openRequestGeneration &+= 1
        let capturedOpenGeneration = openRequestGeneration

        let snapshot = try await documentIO.load(url: url, track: true)
        guard openRequestGeneration == capturedOpenGeneration else {
            if currentFileURL.map(CanonicalFilePath.init(url:)) != snapshot.canonicalPath {
                documentIO.unregisterBuffer(url: url)
            }
            return
        }

        documentLoadGeneration &+= 1
        editRevision &+= 1

        stopWatching()
        if let previousURL = watcherBox.setTrackedURL(url),
           CanonicalFilePath(url: previousURL) != snapshot.canonicalPath
        {
            documentIO.unregisterBuffer(url: previousURL)
        }

        let cleanState: BufferSyncState = .clean(
            inode: snapshot.identity.inode,
            sha256: snapshot.identity.sha256
        )
        currentFileURL = url
        bufferSyncState = cleanState
        dismissConflictDiffSheet()
        hideBanners()
        undoCleanTracker.resetToClean()

        replaceEditorContents(
            text: snapshot.text,
            metadata: snapshot.metadata,
            stabilize: true
        )
        updateWindowDirtyAppearance()
        onSyncStateChange?(cleanState)

        let resolvedWatchRoot = watchRootURL ?? (autoWatchOpenedFiles ? url.deletingLastPathComponent() : nil)
        if let resolvedWatchRoot {
            try await startWatching(rootURL: resolvedWatchRoot, fileURL: url)
        }
    }

    public func stopWatching() {
        watcherBox.stopCurrent()
    }

    /// What a save to `fileURL` may replace if the user asks for it now. For the document's own file
    /// that is the version the user knows, not one another app has written since.
    public func replaceableFile(at fileURL: URL) -> ReplaceableFile {
        var file = ReplaceableFile(path: fileURL.path(percentEncoded: false))
        if isCurrentFile(fileURL), let bufferSyncState {
            file.limitToKnownVersion(sha256: bufferSyncState.knownDiskSHA256)
        }
        return file
    }

    /// Throws while the banner asks which version of `fileURL` to keep. A save would answer for the user.
    func checkThatVersionIsChosen(for fileURL: URL) throws {
        guard bufferSyncState?.hasConflict == true, isCurrentFile(fileURL) else {
            return
        }
        throw GalleyEditorIOError.changedOnDisk(fileName: fileURL.lastPathComponent)
    }

    func isCurrentFile(_ fileURL: URL) -> Bool {
        currentFileURL.map(CanonicalFilePath.init(url:)) == CanonicalFilePath(url: fileURL)
    }

    /// Writes the text to `newURL` and makes that the document's file, or to the file it has. The undo
    /// history stays, and the file the document had before isn't touched. When the editor loads
    /// something else during the write, it stays with that. Of two saves under new names, the one that was
    /// asked for last decides, whichever ends first. While the conflict banner is up, only a save
    /// under another name goes through.
    ///
    /// `replaceable` is what was there when the user asked for the save, if that wasn't just now.
    @discardableResult
    public func saveDocument(
        as newURL: URL? = nil,
        replacing replaceable: ReplaceableFile? = nil
    ) async throws -> AtomicWriteResult {
        try await saveDocument(requestSave(), as: newURL, replacing: replaceable, keepingText: nil)
    }

    /// The text without a prediction from macOS that is on the page. This is the text to save, to recover and to compare
    /// with a file.
    var textToKeep: UTF8GapBuffer {
        var buffer = documentState.engine.buffer
        if let prediction = textView.predictionRange.flatMap(UTF16Range.init(nsRange:)),
           let bytes = documentState.engine.bridge.utf8Range(for: prediction, in: buffer)
        {
            _ = buffer.replaceBytes(in: bytes, with: [])
        }
        return buffer
    }

    /// For a click that needs the whole text.
    private func finishComposition() {
        textView.removePrediction()
        _ = textView.commitMarkedText()
    }

    /// Call this at the moment the user asks. The save itself may have to wait for another one.
    func requestSave() -> SaveRequest {
        textView.removePrediction()
        textView.breakUndoCoalescing()
        saveCount += 1
        return SaveRequest(
            number: saveCount,
            text: textView.galleyTextStorage.string,
            buffer: documentState.engine.buffer,
            editRevision: editRevision
        )
    }

    func saveDocument(
        _ request: SaveRequest,
        as newURL: URL?,
        replacing replaceable: ReplaceableFile?,
        convertingTo encoding: TextEncoding? = nil,
        keepingText keepText: CoordinatedDocumentIO.KeepText?
    ) async throws -> AtomicWriteResult {
        guard let fileURL = newURL ?? currentFileURL else {
            throw GalleyEditorIOError.noDocumentURL
        }
        let isOwnFile = isCurrentFile(fileURL)
        if newURL != nil, isOwnFile {
            // The user chose to stay, so an earlier Save As that is still running takes the document nowhere.
            lastSaveAs = request.number
        }
        try checkThatVersionIsChosen(for: fileURL)

        let metadataBefore = documentState.metadata
        // The document only gets another encoding together with its file. After a failed save it is what it was.
        let metadataToSave = metadataBefore.converted(to: encoding)
        let capturedLoadGeneration = documentLoadGeneration
        let capturedFileURL = currentFileURL
        filesBeingSaved.append(fileURL)
        defer {
            if let index = filesBeingSaved.firstIndex(of: fileURL) {
                filesBeingSaved.remove(at: index)
            }
            lookForNewerVersion()
        }
        // A save that takes long can end when the document has another file.
        func isStillOpen() -> Bool {
            documentLoadGeneration == capturedLoadGeneration && currentFileURL == capturedFileURL
        }

        let result: AtomicWriteResult
        let savedMetadata: DocumentMetadata
        do {
            (result, savedMetadata) = try await documentIO.saveDocument(
                text: request.text,
                metadata: metadataToSave,
                to: fileURL,
                replacing: replaceable ?? replaceableFile(at: fileURL),
                keepingText: keepText
            )
        } catch let error as CoordinatedDocumentIOError {
            if case .atomicWriteError(.leftDamaged) = error, isOwnFile, isStillOpen() {
                fileWasLeftDamaged()
            }
            guard case .atomicWriteError(.targetChanged) = error, isOwnFile, isStillOpen() else {
                throw error
            }
            // Unsaved text only gets the bar that asks which version to keep. Anything else would put the file on the page.
            let newerVersion = try await documentIO.load(url: fileURL, allowsLargeFile: isDirty == true)
            guard isStillOpen(), !isLeavingFile else {
                throw error
            }
            showVersionOnDisk(newerVersion)
            try checkThatVersionIsChosen(for: fileURL)
            return AtomicWriteResult(
                identity: newerVersion.identity,
                bytesWritten: 0,
                posixPermissions: newerVersion.metadata.posixPermissions ?? 0o644
            )
        }

        let isLatest = newURL == nil
            ? isStillOpen()
            : documentLoadGeneration == capturedLoadGeneration && request.number >= lastSaveAs
        guard isLatest else {
            return result
        }
        if newURL != nil {
            lastSaveAs = request.number
        }
        // A reload, or Undo of one, can have put another version on the page meanwhile. It keeps its own line endings.
        if documentState.metadata == metadataBefore {
            documentState.metadata = savedMetadata
        }

        if let previousURL = watcherBox.setTrackedURL(fileURL),
           CanonicalFilePath(url: previousURL) != CanonicalFilePath(url: fileURL)
        {
            documentIO.unregisterBuffer(url: previousURL)
        }
        currentFileURL = fileURL
        dismissConflictDiffSheet()
        hideBanners()

        // Typing and undoing it during the save changes nothing in the end. The text of the request is no good
        // for this: an optimized build turns `text as NSString` back into the text storage it came from, which
        // equals itself, and comparing it as a `String` is slow.
        let holdsWhatWasSaved = editRevision == request.editRevision
            || textToKeep == request.buffer
        if holdsWhatWasSaved {
            textView.breakUndoCoalescing()
            let cleanState: BufferSyncState = .clean(
                inode: result.identity.inode,
                sha256: result.identity.sha256
            )
            documentIO.markBufferRevertedToBase(url: fileURL)
            bufferSyncState = cleanState
            undoCleanTracker.resetToClean()
            updateWindowDirtyAppearance()
            onSyncStateChange?(cleanState)
        } else {
            documentIO.markBufferEdited(url: fileURL)
            let dirtyState: BufferSyncState = .dirty(
                baseInode: result.identity.inode,
                baseSHA256: result.identity.sha256
            )
            bufferSyncState = dirtyState
            undoCleanTracker.invalidateCleanPoint()
            updateWindowDirtyAppearance()
            onSyncStateChange?(dirtyState)
        }

        return result
    }

    @objc public func saveDocumentAction(_ sender: Any?) {
        guard !textView.hasMarkedText() else {
            return
        }
        if let onSaveRequested {
            onSaveRequested()
            return
        }
        guard currentFileURL != nil else {
            return
        }
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            do {
                _ = try await self.saveDocument()
            } catch {
                self.onSaveError?(error)
            }
        }
    }

    /// Shows `snapshot` unless it is known already. With unsaved edits the conflict banner comes up.
    func showVersionOnDisk(_ snapshot: DocumentSnapshot) {
        guard !isFileMissing else {
            fileCameBack(with: snapshot)
            return
        }
        let identity = snapshot.identity
        guard bufferSyncState?.knownDiskSHA256 != identity.sha256 else {
            return
        }
        handleWatcherEvent(
            .documentReloaded(
                url: snapshot.url,
                outcome: .autoReloaded(snapshot),
                state: .clean(inode: identity.inode, sha256: identity.sha256)
            )
        )
    }

    /// The text on the page is the only whole one now, also when it was saved before.
    private func fileWasLeftDamaged() {
        guard let fileURL = currentFileURL, let left = documentIO.syncState(for: fileURL) else {
            return
        }
        let dirtyState: BufferSyncState = .dirty(baseInode: left.baseInode, baseSHA256: left.knownDiskSHA256)
        documentIO.registerBuffer(url: fileURL, state: dirtyState)
        bufferSyncState = dirtyState
        undoCleanTracker.invalidateCleanPoint()
        updateWindowDirtyAppearance()
        onSyncStateChange?(dirtyState)
    }

    // MARK: - A file that moves or disappears

    /// Another app moved or renamed the file. Everything else about the document stays.
    func fileWasMoved(to newURL: URL) {
        guard let oldURL = currentFileURL, let bufferSyncState else {
            return
        }
        documentIO.moveBuffer(from: oldURL, to: newURL, state: bufferSyncState)
        _ = watcherBox.setTrackedURL(newURL)
        currentFileURL = newURL
        setFileMissing(false)
        if case .visible(let details) = conflictBannerState {
            conflictBannerState = .visible(details.about(newURL))
        }
        if activeDiffSheet != nil {
            presentConflictDiffSheet()
        }
        onSyncStateChange?(bufferSyncState)
    }

    func fileWentMissing() {
        guard currentFileURL != nil, !isFileMissing else {
            return
        }
        if case .conflict(let baseInode, _, _) = bufferSyncState {
            // The other version is gone, so there is nothing to choose. No version is known, so any that comes back asks again.
            bufferSyncState = .dirty(baseInode: baseInode, baseSHA256: Data())
        }
        dismissConflictDiffSheet()
        if conflictBannerState.isVisible {
            setConflictBannerState(.hidden)
        }
        setFileMissing(true)
        onSyncStateChange?(bufferSyncState)
    }

    func fileCameBack() {
        guard isFileMissing else {
            return
        }
        setFileMissing(false)
        onSyncStateChange?(bufferSyncState)
    }

    private func fileCameBack(with snapshot: DocumentSnapshot) {
        fileCameBack()
        if bufferSyncState?.isDirty == true, wouldSave(snapshot.identity.sha256), let fileURL = currentFileURL {
            let cleanState: BufferSyncState = .clean(inode: snapshot.identity.inode, sha256: snapshot.identity.sha256)
            documentIO.registerBuffer(url: fileURL, state: cleanState)
            bufferSyncState = cleanState
            undoCleanTracker.resetToClean()
            showRecoveryNotice(nil)
            updateWindowDirtyAppearance()
            onSyncStateChange?(cleanState)
        }
        showVersionOnDisk(snapshot)
    }

    private func wouldSave(_ sha256: Data) -> Bool {
        let text = textToKeep.fullString()
        let bytes = try? FileCodec.encode(text, metadata: documentState.metadata)
        return bytes.map(FileIdentity.sha256(of:)) == sha256
    }

    private func setFileMissing(_ isMissing: Bool) {
        guard isFileMissing != isMissing else {
            return
        }
        isFileMissing = isMissing
        let banner = editorScrollView.fileDeletedBannerView
        let showBanner = {
            banner.fileName = isMissing ? self.currentFileURL?.lastPathComponent : nil
            if isMissing {
                self.editorScrollView.newerVersionBannerView.apply(nil)
            }
            // “Discard” has nothing to go back to now. When the file is the same one again, the question is too.
            self.editorScrollView.recoveryBannerView.isHidden = isMissing || self.recoveryNotice == nil
        }
        // Without a text view, another workspace has the memory of this one, and there is no text to keep in place.
        if scrollView.documentView == nil {
            showBanner()
        } else {
            keepingTextInPlace(showBanner)
        }
        updateWindowDirtyAppearance()
    }

    private func hideBanners() {
        setConflictBannerState(.hidden)
        setFileMissing(false)
        showNewerVersionNotice(false)
    }

    // MARK: - A newer version that isn't on the page

    /// Says so when the file holds a version that Galley doesn't show by itself. With unsaved edits, the conflict banner
    /// comes up instead, unless that version is no text.
    func lookForNewerVersion() {
        guard documentBeingCompared != documentLoadGeneration else {
            needsAnotherLook = true
            return
        }
        needsAnotherLook = false
        guard let fileURL = currentFileURL, let bufferSyncState, !bufferSyncState.hasConflict, !isFileMissing,
              // The page doesn't know its own version until the save ends. Then this runs again.
              !filesBeingSaved.contains(where: isCurrentFile)
        else {
            return
        }
        let document = documentLoadGeneration
        documentBeingCompared = document
        Task { @MainActor [weak self] in
            await self?.compare(with: fileURL, knowing: bufferSyncState.knownDiskSHA256)
            guard let self, documentBeingCompared == document else {
                return
            }
            documentBeingCompared = nil
            if needsAnotherLook {
                lookForNewerVersion()
            }
        }
    }

    private func compare(with fileURL: URL, knowing sha256: Data) async {
        let document = documentLoadGeneration
        func isUpToDate() -> Bool {
            guard documentLoadGeneration == document else {
                return false
            }
            guard currentFileURL == fileURL, bufferSyncState?.knownDiskSHA256 == sha256,
                  bufferSyncState?.hasConflict == false, !isFileMissing, !filesBeingSaved.contains(where: isCurrentFile)
            else {
                needsAnotherLook = true
                return false
            }
            return true
        }

        let reason = await documentIO.reasonNotToShow(fileURL, unlessItIs: sha256)
        guard isUpToDate() else {
            return
        }
        guard case .largeNonMarkdownFile = reason, isDirty == true, scrollView.documentView != nil else {
            // “Not saved” matters more, and that text is no version from before.
            showNewerVersionNotice(reason != nil && recoveryNotice != .unsavedText)
            return
        }
        let snapshot = try? await documentIO.load(url: fileURL, track: false, allowsLargeFile: true)
        guard isUpToDate() else {
            return
        }
        guard isDirty == true, scrollView.documentView != nil else {
            needsAnotherLook = true
            return
        }
        guard let snapshot else {
            showNewerVersionNotice(true)
            return
        }
        if recoveryNotice == .unsavedText {
            compareRecoveredText(with: snapshot)
        } else {
            showVersionOnDisk(snapshot)
        }
    }

    private func showNewerVersionNotice(_ isShown: Bool) {
        let banner = editorScrollView.newerVersionBannerView
        guard banner.isHidden == isShown else {
            return
        }
        let change = { banner.apply(isShown ? .newerVersionNotShown : nil) }
        // Another workspace can have the memory of this one, as for `setFileMissing`.
        if scrollView.documentView == nil {
            change()
        } else {
            keepingTextInPlace(change)
        }
    }

    public func handleWatcherEvent(_ event: WorktreeWatcherEvent) {
        switch event {
        case .worktreeUpdated, .treeUnreadable:
            return
        case .documentMissing, .linkChanged:
            // `WorkspaceCoordinator` looks for the file. It knows which places belong to the workspace.
            return
        case .watcherError(let message):
            onReloadError?(GalleyEditorIOError.watcherError(message))
            return
        case .documentReloaded(let url, let outcome, let reportedState):
            guard let activeURL = currentFileURL,
                  CanonicalFilePath(url: activeURL) == CanonicalFilePath(url: url),
                  !isLeavingFile
            else {
                return
            }

            switch outcome {
            case .echoIgnored:
                lookForNewerVersion()

            case .autoReloaded(let snapshot):
                // The user can have reloaded this version while the watcher was still reading it.
                guard snapshot.identity.sha256 != bufferSyncState?.knownDiskSHA256 else {
                    return
                }
                if let currentState = bufferSyncState, currentState.isDirty {
                    let conflictState: BufferSyncState = .conflict(
                        baseInode: currentState.baseInode,
                        diskInode: snapshot.identity.inode,
                        diskSHA256: snapshot.identity.sha256
                    )
                    if documentIO.syncState(for: activeURL) != conflictState {
                        documentIO.registerBuffer(url: activeURL, state: conflictState)
                    }
                    enterConflictState(
                        conflictState,
                        fileURL: activeURL,
                        diskInode: snapshot.identity.inode,
                        diskSHA256: snapshot.identity.sha256,
                        diskText: snapshot.text
                    )
                } else {
                    applyCleanAutoReload(snapshot)
                }

            case .conflictDetected(let diskInode, let diskSHA256, let diskText):
                if case .clean(_, sha256: diskSHA256) = bufferSyncState {
                    return
                }
                let resolvedState: BufferSyncState
                if case .conflict = reportedState {
                    resolvedState = reportedState
                } else {
                    let baseInode = bufferSyncState?.baseInode ?? diskInode
                    resolvedState = .conflict(
                        baseInode: baseInode,
                        diskInode: diskInode,
                        diskSHA256: diskSHA256
                    )
                }
                if documentIO.syncState(for: activeURL) != resolvedState {
                    documentIO.registerBuffer(url: activeURL, state: resolvedState)
                }
                enterConflictState(
                    resolvedState,
                    fileURL: activeURL,
                    diskInode: diskInode,
                    diskSHA256: diskSHA256,
                    diskText: diskText
                )
            }
        }
    }

    // MARK: - Reload

    /// A whole version of the document, and where the reader was in it.
    private struct Version {
        let text: String
        var metadata: DocumentMetadata
        var position: ReadingPosition?
        var selection: NSRange
    }

    /// One undo step. Undo and Redo both put `other` on the page and register the version they replace.
    private final class Reload {
        let other: Version
        /// Where the step left the reader. Somebody who is still there gets the exact place of `other` back.
        var position: ReadingPosition?
        var selection = NSRange()

        init(replacing other: Version) {
            self.other = other
        }
    }

    private var currentVersion: Version {
        Version(
            // The storage hands out a string that can change with it.
            text: documentState.engine.buffer.fullString(),
            metadata: documentState.metadata,
            position: readingPosition,
            selection: textView.selectedRange()
        )
    }

    public func applyCleanAutoReload(_ snapshot: DocumentSnapshot) {
        reload(snapshot, isSilent: true)
    }

    private func reload(_ snapshot: DocumentSnapshot, isSilent: Bool) {
        textView.removePrediction()
        let current = currentVersion
        // A file that was empty or cut off for a while is no version to come back to, for Undo or for the place.
        let unfinished = silentReload.flatMap { last in
            isSilent && last.revision == editRevision && last.step.other.text.utf8.starts(with: current.text.utf8)
                ? last.step : nil
        }
        var next = Version(text: snapshot.text, metadata: snapshot.metadata, selection: current.selection)
        follow(current, since: unfinished, to: &next)

        let step = unfinished ?? Reload(replacing: current)
        if unfinished == nil {
            textView.breakUndoCoalescing()
            // A group that ends here, so that what is typed next in the same event is a step of its own.
            editorUndoManager.groupsByEvent = false
            editorUndoManager.beginUndoGrouping()
            registerUndo(of: step)
            editorUndoManager.endUndoGrouping()
            editorUndoManager.groupsByEvent = true
        }
        replaceDocument(with: next)
        step.position = readingPosition
        step.selection = textView.selectedRange()
        silentReload = isSilent ? (step, editRevision) : nil
        undoCleanTracker.resetToClean()

        let cleanState: BufferSyncState = .clean(
            inode: snapshot.identity.inode,
            sha256: snapshot.identity.sha256
        )
        currentFileURL = currentFileURL ?? snapshot.url
        bufferSyncState = cleanState
        dismissConflictDiffSheet()
        hideBanners()
        updateWindowDirtyAppearance()
        onSyncStateChange?(cleanState)
    }

    private func registerUndo(of step: Reload) {
        editorUndoManager.registerUndo(withTarget: self) { editor in
            MainActor.assumeIsolated {
                editor.undo(step)
            }
        }
        editorUndoManager.setActionName("Reload from Disk")
    }

    /// Also redoes it. The file on disk stays the one that was read last, so the next save knows what it replaces.
    private func undo(_ step: Reload) {
        let current = currentVersion
        var next = step.other
        next.metadata.posixPermissions = current.metadata.posixPermissions
        follow(current, since: step, to: &next)

        let reversed = Reload(replacing: current)
        registerUndo(of: reversed)
        replaceDocument(with: next)
        reversed.position = readingPosition
        reversed.selection = textView.selectedRange()
    }

    /// Finds the reader's line and the selection of `current` in `next`. What hasn't moved since `step` counts from the
    /// version before it.
    private func follow(_ current: Version, since step: Reload?, to next: inout Version) {
        let text = next.text
        lazy var fromCurrent = BufferDiff.lineMap(from: current.text, to: text)
        lazy var fromOther = BufferDiff.lineMap(from: step?.other.text ?? "", to: text)
        let other = step?.other

        if let other, step?.position == current.position,
           let position = other.position, fromOther.place(of: position.character)?.old == position.character
        {
            next.position = follow(position, through: fromOther, isOnPage: false)
        } else {
            next.position = current.position.map { follow($0, through: fromCurrent, isOnPage: true) }
        }
        if let other, step?.selection == current.selection, let selection = follow(other.selection, through: fromOther) {
            next.selection = selection
        } else {
            next.selection = follow(current.selection, through: fromCurrent) ?? current.selection
        }
    }

    private func follow(_ position: ReadingPosition, through map: LineMap, isOnPage: Bool) -> ReadingPosition {
        guard let place = map.place(of: position.character) else {
            return ReadingPosition(character: map.placeByShare(of: position.character), y: position.y)
        }
        // A line next to the one that is gone keeps its own height, so that the rest of the page stands still.
        if isOnPage, place.old != position.character,
           let y = y(ofLineWith: place.old), abs(y - position.y) < scrollView.contentView.bounds.height
        {
            return ReadingPosition(character: place.new, y: y)
        }
        return ReadingPosition(character: place.new, y: position.y)
    }

    private func follow(_ selection: NSRange, through map: LineMap) -> NSRange? {
        guard let start = map.place(of: selection.location) else {
            return nil
        }
        guard selection.length > 0, let last = map.place(of: NSMaxRange(selection) - 1) else {
            return NSRange(location: start.new, length: 0)
        }
        let end = last.old == NSMaxRange(selection) - 1 ? last.new + 1 : last.new
        return NSRange(location: start.new, length: max(0, end - start.new))
    }

    /// Runs in the phase `.replacingDocument`. No offset from before is good for anything afterwards.
    private func replaceDocument(with version: Version) {
        editRevision &+= 1
        restored = nil
        keepingText(at: version.position) {
            exchangeText(
                version.text,
                metadata: version.metadata,
                stabilize: true,
                selection: Self.clampedSafeUTF16Selection(version.selection, in: version.text as NSString)
            )
            syncPhase = .idle
        }
        find.documentWasReplaced()
    }

    /// Text that is typed while the disk takes its time stays. The banner then asks again, about the version just read.
    @discardableResult
    public func reloadFromDisk(allowsLargeFile: Bool = false) async throws -> DocumentSnapshot {
        guard let fileURL = currentFileURL else {
            throw GalleyEditorIOError.noDocumentURL
        }
        if isLeavingFile, let nextFile {
            throw ReloadDuringSaveAs(fileName: fileURL.lastPathComponent, newFile: nextFile.url)
        }
        // Undo has to bring this text back too.
        finishComposition()
        reloadRequest &+= 1
        let capturedRequest = reloadRequest
        let capturedEditRevision = editRevision
        let capturedLoadGeneration = documentLoadGeneration

        let snapshot = try await documentIO.load(url: fileURL, track: false, allowsLargeFile: allowsLargeFile)
        guard documentLoadGeneration == capturedLoadGeneration,
              reloadRequest == capturedRequest,
              isCurrentFile(fileURL),
              !isLeavingFile,
              // Another workspace took the memory of this one.
              scrollView.documentView != nil
        else {
            return snapshot
        }
        guard editRevision == capturedEditRevision else {
            showVersionOnDisk(snapshot)
            return snapshot
        }

        documentIO.registerBuffer(
            url: fileURL,
            state: .clean(inode: snapshot.identity.inode, sha256: snapshot.identity.sha256),
            contents: DecodedDocument(text: snapshot.text, metadata: snapshot.metadata)
        )
        reload(snapshot, isSilent: false)
        // A version that came after the one just read was compared with the text from before, and nobody saw it.
        if let newer = try? await documentIO.evaluateExternalChange(at: fileURL),
           documentLoadGeneration == capturedLoadGeneration,
           scrollView.documentView != nil
        {
            handleWatcherEvent(.documentReloaded(url: fileURL, outcome: newer.outcome, state: newer.state))
        }
        return snapshot
    }

    public func keepMyEdits() {
        guard let fileURL = currentFileURL, var updatedState = bufferSyncState else {
            return
        }
        reloadRequest &+= 1
        if case .conflict(_, let diskInode, let diskSHA256) = updatedState {
            updatedState = .dirty(baseInode: diskInode, baseSHA256: diskSHA256)
        }
        if documentIO.keepMyEdits(url: fileURL) == nil {
            documentIO.registerBuffer(url: fileURL, state: updatedState)
        }

        bufferSyncState = updatedState
        undoCleanTracker.invalidateCleanPoint()
        dismissConflictDiffSheet()
        setConflictBannerState(.hidden)
        updateWindowDirtyAppearance()
        onSyncStateChange?(updatedState)
    }

    public func presentConflictDiffSheet() {
        guard case .visible(let details) = conflictBannerState else {
            return
        }
        let fileName = details.fileURL.lastPathComponent
        let memoryText = textToKeep.fullString()

        if let existing = activeDiffSheet {
            existing.update(fileName: fileName, diskText: details.diskText, memoryText: memoryText)
            return
        }

        let sheet = ConflictDiffSheetController(
            fileName: fileName,
            diskText: details.diskText,
            memoryText: memoryText
        )
        activeDiffSheet = sheet

        let actionHandler: (ConflictBannerAction) -> Void = { [weak self] action in
            self?.handleBannerAction(action)
        }
        let dismissHandler: () -> Void = { [weak self, weak sheet] in
            guard let self else {
                return
            }
            if self.activeDiffSheet === sheet {
                self.activeDiffSheet = nil
            }
            if let window = self.scrollView.window, window.firstResponder !== self.textView {
                window.makeFirstResponder(self.textView)
            }
        }

        if let window = scrollView.window {
            sheet.present(on: window, onAction: actionHandler, onDismiss: dismissHandler)
        } else {
            sheet.configureHandlers(onAction: actionHandler, onDismiss: dismissHandler)
        }
    }

    public func dismissConflictDiffSheet() {
        guard let sheet = activeDiffSheet else {
            return
        }
        activeDiffSheet = nil
        sheet.dismiss()
    }

    internal func flushOwnedWatcherForTesting() {
        watcherBox.currentWatcher()?.flushSync()
    }

    /// Leaves `syncPhase` at `.replacingDocument`, for what the caller still has to put right.
    private func exchangeText(_ text: String, metadata: DocumentMetadata, stabilize: Bool, selection: NSRange) {
        completeEditToFrameInterval()
        pendingPostEditDirtyRanges.removeAll()

        syncPhase = .replacingDocument
        textView.forgetPrediction()
        formerHeading = nil
        documentState.replaceDocument(text: text, metadata: metadata, stabilize: stabilize)
        // Before AppKit lays out the line of the caret, or the line would hide its marks.
        _ = documentState.updateSelection(UTF16Range(nsRange: selection))
        layoutManagerDelegate.resetTrackedFragments()

        let storage = textView.galleyTextStorage
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: text)
        storage.endEditing()

        textView.applyTheme(GalleyEditorTheme.theme(for: documentState.chromeMode))
        textView.clearSelectionAnchor()
        textView.linkTip.pointerLeft()

        isUpdatingSelectionProgrammatically = true
        textView.setSelectedRange(selection)
        isUpdatingSelectionProgrammatically = false
    }

    private func replaceEditorContents(
        text: String,
        metadata: DocumentMetadata,
        stabilize: Bool
    ) {
        find.documentWillUnload()
        exchangeText(text, metadata: metadata, stabilize: stabilize, selection: NSRange(location: 0, length: 0))
        let storage = textView.galleyTextStorage
        editorUndoManager.removeAllActions()
        silentReload = nil
        // The caret was at the end of the new text for a moment, and AppKit laid out the empty last line in the
        // style of typed text. It would get another height and indent after the next edit.
        if let lastCharacter = makeTextRange(for: NSRange(location: max(0, storage.length - 1), length: 1)) {
            textView.galleyTextLayoutManager.invalidateLayout(for: lastCharacter)
        }

        syncPhase = .idle

        stopJump()
        restored = nil
        lastMoved = .caretWhileOnPage
        textView.setRoomBelowText(0)
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        layoutVisibleViewport()
        find.documentWasReplaced()
    }

    private func startWatchingInBackground(rootURL: URL, fileURL: URL) {
        let generation = watcherBox.beginNewGeneration()
        let io = documentIO
        let box = watcherBox
        let startupQueue = watcherStartupQueue

        startupQueue.async { [weak self] in
            guard box.isCurrent(generation: generation) else {
                return
            }
            do {
                let watcher = try WorktreeFSEventsWatcher(
                    rootURL: rootURL,
                    documentIO: io,
                    deliveryQueue: .main
                ) { [weak self] event in
                    MainActor.assumeIsolated {
                        self?.handleWatcherEvent(event)
                    }
                }
                guard box.isCurrent(generation: generation) else {
                    return
                }
                try watcher.start()
                guard box.installIfCurrent(watcher, generation: generation) else {
                    return
                }
                Task { [weak self] in
                    guard box.isCurrent(generation: generation) else {
                        return
                    }
                    if let evaluated = try? await io.evaluateExternalChange(at: fileURL) {
                        await MainActor.run { [weak self] in
                            guard let self, box.isCurrent(generation: generation) else {
                                return
                            }
                            self.handleWatcherEvent(
                                .documentReloaded(
                                    url: fileURL,
                                    outcome: evaluated.outcome,
                                    state: evaluated.state
                                )
                            )
                        }
                    }
                }
            } catch {
                Task { @MainActor [weak self] in
                    guard let self, box.isCurrent(generation: generation) else {
                        return
                    }
                    self.onReloadError?(error)
                }
            }
        }
    }

    private func startWatching(rootURL: URL, fileURL: URL) async throws {
        let generation = watcherBox.beginNewGeneration()
        let io = documentIO
        let box = watcherBox
        let startupQueue = watcherStartupQueue

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            startupQueue.async { [weak self] in
                guard box.isCurrent(generation: generation) else {
                    continuation.resume(returning: ())
                    return
                }
                do {
                    let watcher = try WorktreeFSEventsWatcher(
                        rootURL: rootURL,
                        documentIO: io,
                        deliveryQueue: .main
                    ) { [weak self] event in
                        MainActor.assumeIsolated {
                            self?.handleWatcherEvent(event)
                        }
                    }
                    guard box.isCurrent(generation: generation) else {
                        continuation.resume(returning: ())
                        return
                    }
                    try watcher.start()
                    _ = box.installIfCurrent(watcher, generation: generation)
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        guard box.isCurrent(generation: generation) else {
            return
        }
        if let evaluated = try? await io.evaluateExternalChange(at: fileURL),
           box.isCurrent(generation: generation)
        {
            handleWatcherEvent(
                .documentReloaded(
                    url: fileURL,
                    outcome: evaluated.outcome,
                    state: evaluated.state
                )
            )
        }
    }

    private func enterConflictState(
        _ state: BufferSyncState,
        fileURL: URL,
        diskInode: UInt64,
        diskSHA256: Data,
        diskText: String
    ) {
        bufferSyncState = state
        undoCleanTracker.invalidateCleanPoint()

        let details = DiskConflictDetails(
            fileURL: fileURL,
            diskInode: diskInode,
            diskSHA256: diskSHA256,
            diskText: diskText
        )
        setConflictBannerState(.visible(details))

        if let diffSheet = activeDiffSheet {
            diffSheet.update(
                fileName: fileURL.lastPathComponent,
                diskText: diskText,
                memoryText: textToKeep.fullString()
            )
        }

        updateWindowDirtyAppearance()
        onSyncStateChange?(state)
    }

    /// Whoever calls this knows how the text stands to its file, so the bar about text from before a crash is done too.
    private func setConflictBannerState(_ newState: ConflictBannerState) {
        let wasVisible = conflictBannerState.isVisible
        conflictBannerState = newState
        let banner = editorScrollView.conflictBannerView
        let endsRecovery = recoveryNotice == .unsavedText
        guard wasVisible != newState.isVisible || endsRecovery else {
            banner.apply(state: newState)
            return
        }
        keepingTextInPlace {
            banner.apply(state: newState)
            if endsRecovery {
                showRecoveryNotice(nil)
            }
            if newState.isVisible {
                showNewerVersionNotice(false)
            }
        }
        if newState.isVisible {
            banner.layoutSubtreeIfNeeded()
        }
    }

    private func handleBannerAction(_ action: ConflictBannerAction) {
        switch action {
        case .reloadFromDisk:
            startReload()
        case .keepMyEdits:
            keepMyEdits()
        case .viewDiff:
            presentConflictDiffSheet()
        }
    }

    private func startReload(allowsLargeFile: Bool = false) {
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            do {
                _ = try await self.reloadFromDisk(allowsLargeFile: allowsLargeFile)
            } catch {
                self.onReloadError?(error)
            }
        }
    }

    // MARK: - Recovery

    var recoveryNotice: BannerNotice? {
        editorScrollView.recoveryBannerView.notice
    }

    func showRecoveryNotice(_ notice: BannerNotice?) {
        guard notice != recoveryNotice else {
            return
        }
        keepingTextInPlace {
            editorScrollView.recoveryBannerView.apply(notice)
        }
    }

    /// Shows text that was never saved. Its file isn't read here, because the disk can be what ended Galley.
    /// `compareRecoveredText` catches up on that.
    func loadRecovered(_ copy: RecoveryCopy, asNote isNote: Bool) {
        loadDocument(text: copy.text, metadata: copy.metadata)
        if let fileURL = Self.fileURL(of: copy), !isNote {
            let state = Self.stateOfRecovered(copy)
            _ = watcherBox.setTrackedURL(fileURL)
            documentIO.registerBuffer(url: fileURL, state: state)
            currentFileURL = fileURL
            bufferSyncState = state
            undoCleanTracker.invalidateCleanPoint()
            updateWindowDirtyAppearance()
            onSyncStateChange?(state)
        }
        showRecoveryNotice(.unsavedText)
    }

    /// Whether the text still stands to its file the way it did when it was recovered.
    func holdsRecovered(_ copy: RecoveryCopy) -> Bool {
        !isFileMissing && currentFileURL == Self.fileURL(of: copy) && bufferSyncState == Self.stateOfRecovered(copy)
    }

    private static func fileURL(of copy: RecoveryCopy) -> URL? {
        copy.filePath.map { URL(fileURLWithPath: $0, isDirectory: false).standardizedFileURL }
    }

    private static func stateOfRecovered(_ copy: RecoveryCopy) -> BufferSyncState {
        // Without a base, whatever is on the disk is news.
        .dirty(baseInode: 0, baseSHA256: copy.baseSHA256 ?? Data())
    }

    /// `snapshot` is what the disk has. That can be the recovered text itself, when its save got through after all.
    func compareRecoveredText(with snapshot: DocumentSnapshot) {
        let mine = documentState.metadata
        let isSame = textToKeep == UTF8GapBuffer(snapshot.text)
            && mine.encoding == snapshot.metadata.encoding
            && mine.hasUTF8BOM == snapshot.metadata.hasUTF8BOM
            && mine.lineEndingProfile == snapshot.metadata.lineEndingProfile
        guard isSame else {
            showVersionOnDisk(snapshot)
            return
        }
        let state: BufferSyncState = .clean(inode: snapshot.identity.inode, sha256: snapshot.identity.sha256)
        documentIO.registerBuffer(
            url: snapshot.url,
            state: state,
            contents: DecodedDocument(text: snapshot.text, metadata: snapshot.metadata)
        )
        documentState.metadata = snapshot.metadata
        bufferSyncState = state
        undoCleanTracker.resetToClean()
        setConflictBannerState(.hidden)
        updateWindowDirtyAppearance()
        onSyncStateChange?(state)
    }

    private func handleNoticeAction(_ action: BannerNoticeAction) {
        switch action {
        case .keep:
            showRecoveryNotice(nil)
            lookForNewerVersion()
        case .discard where currentFileURL != nil:
            handleBannerAction(.reloadFromDisk)
        case .discard:
            finishComposition()
            perform(
                UndoableEdit(
                    range: NSRange(location: 0, length: textView.galleyTextStorage.length),
                    text: "",
                    selection: (before: textView.selectedRange(), after: NSRange()),
                    actionName: "Discard"
                )
            )
            showRecoveryNotice(nil)
        case .openThemAgain:
            onOpenThemAgain?()
        case .reloadFromDisk:
            // The bar is about a file that isn't shown by itself, so the click is the answer.
            startReload(allowsLargeFile: true)
        }
    }

    private func markCurrentBufferDirtyIfClean(url: URL) {
        guard case .clean(let inode, let sha256) = bufferSyncState else {
            return
        }
        // Other workspaces share the record in `documentIO`, so it can name a version not shown here.
        documentIO.markBufferEdited(url: url)
        bufferSyncState = .dirty(baseInode: inode, baseSHA256: sha256)
        updateWindowDirtyAppearance()
        onSyncStateChange?(bufferSyncState)
    }

    private func handleUndoGroupOpened() {
        guard syncPhase != .replacingDocument,
              editorUndoManager.groupingLevel == 1,
              !editorUndoManager.isUndoing,
              !editorUndoManager.isRedoing
        else {
            return
        }
        undoCleanTracker.recordEditGroup()
    }

    private func handleUndoPerformed() {
        // An undo does not always end in `didChangeText`, and a frame with the old look could come first.
        flushPendingPostEditDirtyRanges()
        let returnedToClean = undoCleanTracker.recordUndo()
        applyUndoCleanTransition(returnedToClean: returnedToClean)
        showRestoredTyping()
    }

    private func handleRedoPerformed() {
        flushPendingPostEditDirtyRanges()
        let returnedToClean = undoCleanTracker.recordRedo()
        applyUndoCleanTransition(returnedToClean: returnedToClean)
        showRestoredTyping()
    }

    /// NSTextView leaves the scroll position alone, and with TextKit 2 the caret too. `perform` does both itself.
    private func showRestoredTyping() {
        guard let range = restoredTyping else {
            return
        }
        restoredTyping = nil
        let caret = NSRange(location: NSMaxRange(range), length: 0)
        setSelection(caret)
        jump(to: caret, placing: .onPage)
    }

    private func applyUndoCleanTransition(returnedToClean: Bool) {
        guard let fileURL = currentFileURL, let currentState = bufferSyncState else {
            return
        }
        switch currentState {
        case .conflict:
            return
        case .dirty(let baseInode, let baseSHA256):
            if returnedToClean {
                documentIO.markBufferRevertedToBase(url: fileURL)
                let updated: BufferSyncState = .clean(inode: baseInode, sha256: baseSHA256)
                bufferSyncState = updated
                updateWindowDirtyAppearance()
                onSyncStateChange?(updated)
            }
        case .clean(let inode, let sha256):
            if !returnedToClean {
                documentIO.markBufferEdited(url: fileURL)
                let updated: BufferSyncState = .dirty(baseInode: inode, baseSHA256: sha256)
                bufferSyncState = updated
                updateWindowDirtyAppearance()
                onSyncStateChange?(updated)
            }
        }
    }

    private func updateWindowDirtyAppearance() {
        guard let window = scrollView.window else {
            return
        }
        let isDirty = isDirty ?? false
        window.isDocumentEdited = isDirty

        guard let fileName = currentFileURL?.lastPathComponent, !fileName.isEmpty else {
            return
        }
        let editedTitle = "\(fileName) — Edited"
        if window.title == fileName || window.title == editedTitle {
            window.title = isDirty ? editedTitle : fileName
        }
    }

    internal static func clampedSafeUTF16Selection(_ range: NSRange, in text: NSString) -> NSRange {
        let length = text.length
        guard length > 0 else {
            return NSRange(location: 0, length: 0)
        }
        var start = min(max(0, range.location), length)
        var end = min(max(start, range.location + max(0, range.length)), length)

        if start > 0 && start < length {
            let unit = text.character(at: start)
            if unit >= 0xDC00 && unit <= 0xDFFF {
                start -= 1
            }
        }
        if end < start {
            end = start
        }
        if end > 0 && end < length {
            let unit = text.character(at: end)
            if unit >= 0xDC00 && unit <= 0xDFFF {
                end -= 1
            }
        }
        if end < start {
            end = start
        }
        return NSRange(location: start, length: end - start)
    }

    nonisolated static func read(_ url: URL, allowsLargeFile: Bool = false) throws -> DocumentSnapshot {
        guard url.isFileURL, !url.hasDirectoryPath else {
            throw CoordinatedDocumentIOError.invalidFileURL(url)
        }
        return try CoordinatedDocumentIO.readFile(
            url: url,
            readPath: url.path(percentEncoded: false),
            allowsLargeFile: allowsLargeFile
        ).snapshot
    }

    public func refreshVisibleAppearance() {
        guard syncPhase != .replacingDocument else {
            return
        }

        var timings = AppearanceRefreshTimings()

        func ms(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1_000.0 + Double(duration.components.attoseconds) / 1e15
        }

        let t0 = ContinuousClock.now
        let theme = GalleyEditorTheme.theme(for: documentState.chromeMode)
        textView.insertionPointColor = theme.insertionPointColor
        textView.applySelectionColor()
        let t1 = ContinuousClock.now
        timings.applyThemeMs = ms(t0.duration(to: t1))

        textView.redrawVisibleText()
        let t2 = ContinuousClock.now
        timings.markDisplayMs = ms(t1.duration(to: t2))

        lastAppearanceRefreshTimings = timings
    }

    public func setChromeMode(_ mode: EditorChromeMode) {
        guard documentState.chromeMode != mode else {
            return
        }

        keepingTextInPlace {
            applyChromeMode(mode)
        }
        textView.setNeedsDisplay(textView.visibleRect)
    }

    private func applyChromeMode(_ mode: EditorChromeMode) {
        pendingPostEditDirtyRanges.removeAll()
        let savedSelection = textView.selectedRange()

        documentState.chromeMode = mode
        let theme = GalleyEditorTheme.theme(for: mode)
        textView.applyTheme(theme)
        scrollView.backgroundColor = theme.canvasColor

        let storage = textView.galleyTextStorage
        if storage.length > 0 {
            // Dropping the layout first makes the switch about 1 ms faster.
            textView.galleyTextLayoutManager.invalidateLayout(
                for: textView.galleyContentStorage.documentRange
            )

            let previousPhase = syncPhase
            syncPhase = .refreshingAttributes
            storage.beginEditing()
            storage.edited(.editedAttributes, range: NSRange(location: 0, length: storage.length), changeInLength: 0)
            storage.endEditing()
            syncPhase = previousPhase
        }

        let clampedLoc = min(max(0, savedSelection.location), storage.length)
        let clampedLen = min(max(0, savedSelection.length), storage.length - clampedLoc)
        let clampedSelection = NSRange(location: clampedLoc, length: clampedLen)

        isUpdatingSelectionProgrammatically = true
        textView.setSelectedRange(clampedSelection)
        isUpdatingSelectionProgrammatically = false
    }

    /// Selected text leaves a finished table row as it is. A match opens it, because the row may hide the match.
    public func setSelection(_ range: NSRange, openingTableRow: Bool = false) {
        let storageLength = textView.galleyTextStorage.length
        let clampedLoc = min(max(0, range.location), storageLength)
        let clampedLen = min(max(0, range.length), storageLength - clampedLoc)
        let clampedRange = NSRange(location: clampedLoc, length: clampedLen)

        if textView.selectedRange() != clampedRange {
            isUpdatingSelectionProgrammatically = true
            textView.setSelectedRange(clampedRange)
            isUpdatingSelectionProgrammatically = false
        }

        flushPendingPostEditDirtyRanges()
        applySelectionConcealmentUpdate(clampedRange, openingTableRow: openingTableRow)
    }

    /// Leaves the caret alone. Moving it into the task would reveal its raw Markdown.
    func toggleTaskCheckbox(_ checkbox: TaskCheckboxHitTarget) {
        let task = UTF16Range(emptyAt: checkbox.bracketRange.lowerBound)
        guard let plan = textView.editAssistant.toggleTask(selection: task) else {
            return
        }
        perform(
            UndoableEdit(
                range: plan.replacementRange.nsRange,
                text: plan.replacementText,
                selection: nil,
                actionName: "Toggle Task"
            )
        )
    }

    func applyMarkdownEdit(_ plan: MarkdownEditPlan, actionName: String) {
        let newSelection = plan.newSelection.nsRange
        guard !plan.onlyMovesCaret else {
            setSelection(newSelection)
            scrollIntoView(newSelection)
            return
        }
        perform(
            UndoableEdit(
                range: plan.replacementRange.nsRange,
                text: plan.replacementText,
                selection: (before: textView.selectedRange(), after: newSelection),
                actionName: actionName
            )
        )
    }

    /// Returns `false` and changes nothing when the text is not the one the edit was computed for. The lengths
    /// differ while the document is unloaded, because the storage is empty then.
    func applySearchEdit(
        _ edit: DocumentSearchEdit,
        computedFor revision: UInt64,
        actionName: String,
        selection: NSRange
    ) -> Bool {
        guard revision == editRevision,
              textView.galleyTextStorage.length == documentState.engine.bridge.utf16CodeUnitCount
        else {
            return false
        }
        perform(
            UndoableEdit(
                range: edit.range.nsRange,
                text: edit.replacement,
                selection: (before: textView.selectedRange(), after: selection),
                actionName: actionName
            )
        )
        return true
    }

    private struct UndoableEdit {
        let range: NSRange
        let text: String
        /// `nil` leaves the caret where the user has it.
        let selection: (before: NSRange, after: NSRange)?
        let actionName: String

        var editedRange: NSRange {
            NSRange(location: range.location, length: text.utf16.count)
        }

        func reversed(restoring previousText: String) -> UndoableEdit {
            UndoableEdit(
                range: editedRange,
                text: previousText,
                selection: selection.map { (before: $0.after, after: $0.before) },
                actionName: actionName
            )
        }
    }

    /// Registers its own undo step. The one NSTextView would register selects the restored text
    /// instead of what the user had selected.
    private func perform(_ edit: UndoableEdit) {
        let storage = textView.galleyTextStorage
        let reversed = edit.reversed(restoring: (storage.string as NSString).substring(with: edit.range))
        let selection = edit.selection?.after ?? textView.selectedRange()

        textView.breakUndoCoalescing()
        editorUndoManager.registerUndo(withTarget: self) { editor in
            MainActor.assumeIsolated {
                editor.perform(reversed)
            }
        }
        editorUndoManager.setActionName(edit.actionName)

        storage.replaceCharacters(in: edit.range, with: edit.text)
        textView.didChangeText()
        textView.clearSelectionAnchor()
        setSelection(selection)
        if editorUndoManager.isUndoing || editorUndoManager.isRedoing {
            // Or the page would go on to the heading, away from what comes back.
            stopJump()
        }
        scrollIntoView(edit.selection?.after ?? edit.editedRange)
        restoredTyping = nil
    }

    /// Leaves the scroll position alone when part of a selection is already on screen.
    private func scrollIntoView(_ range: NSRange) {
        if range.length > 0 {
            let first = selectionFrames(for: NSRange(location: range.location, length: 1))
            let last = selectionFrames(for: NSRange(location: NSMaxRange(range) - 1, length: 1))
            let lines = (first + last).reduce(CGRect.null) { $0.union($1) }
            let visible = textView.visibleRect
            if lines.minY < visible.maxY, visible.minY < lines.maxY {
                return
            }
        }
        textView.scrollRangeToVisible(range)
        // A line that was just edited has its old height until it is laid out.
        layoutVisibleViewport()
        textView.scrollRangeToVisible(range)
    }

    /// The first line that starts on the page. This is the only way to remember where the reader is, and only this
    /// controller makes one or scrolls to one. A scroll offset would not find the same text again, because it counts
    /// lines above the page that change their height with the width and the view mode, and that TextKit often guesses.
    struct ReadingPosition: Equatable {
        /// The UTF-16 offset of the first character in the line.
        let character: Int
        /// How far below the top edge of the scroll view the line starts. A bar at the top covers that edge.
        let y: CGFloat
    }

    /// Stays the same until the reader scrolls or edits, so that a change and its reverse give back the same page.
    var readingPosition: ReadingPosition? {
        restored?.position ?? firstLineOnPage
    }

    private var firstLineOnPage: ReadingPosition? {
        let layoutManager = textView.galleyTextLayoutManager
        let page = scrollView.contentView.frame
        let top = CGPoint(x: 0, y: max(0, scrollView.contentView.bounds.minY - textView.textContainerOrigin.y))
        guard textView.galleyTextStorage.length > 0,
              let first = layoutManager.textLayoutFragment(for: top)
        else {
            return nil
        }
        var position: ReadingPosition?
        layoutManager.enumerateTextLayoutFragments(from: first.rangeInElement.location, options: .ensuresLayout) { fragment in
            for line in lines(of: fragment) where line.y < page.maxY {
                // Without a line that starts on the page, the one that fills it has to do.
                position = line
                if line.y >= page.minY - 0.5 {
                    return false
                }
            }
            return screenY(ofContainerY: fragment.layoutFragmentFrame.maxY) < page.maxY
        }
        return position
    }

    /// `nil` leaves the page where it is.
    func restore(_ position: ReadingPosition?) {
        guard let position else {
            return
        }
        stopJump()
        scroll {
            y(ofLineWith: position.character).map { scrollView.contentView.bounds.minY + $0 - position.y }
        }
        remember(position)
    }

    private func remember(_ position: ReadingPosition) {
        restored = y(ofLineWith: position.character).map { (position, $0) }
    }

    /// How far the line of `position` has moved on screen. Infinite when there is no such line.
    func drift(from position: ReadingPosition?) -> CGFloat {
        guard let position, let y = y(ofLineWith: position.character) else {
            return .infinity
        }
        return abs(y - position.y)
    }

    /// All that a v1.1 session file knows about the place.
    var verticalScrollOffset: CGFloat {
        max(0, scrollView.contentView.bounds.minY)
    }

    func restore(verticalScrollOffset: CGFloat) {
        stopJump()
        scroll { verticalScrollOffset }
    }

    /// Goes to `target` as far as the text allows. The target is looked up again after each step, because the layout of
    /// the page corrects the height of the text above it, and AppKit may scroll then too.
    ///
    /// A text whose heights still change after eight steps gets the step that came closest to its target. The page is
    /// then off by what was missing there.
    func scroll(to target: () -> CGFloat?) {
        let clipView = scrollView.contentView
        func reachable() -> CGFloat? {
            target().map(nearestReachable)
        }
        isLookingForTarget = true
        defer { isLookingForTarget = false }
        guard var next = reachable() else {
            return
        }
        var closest = (offset: next, miss: CGFloat.infinity)
        for _ in 0..<8 {
            restoreScrollY(next)
            layoutVisibleViewport()
            guard let now = reachable() else {
                return
            }
            let miss = abs(clipView.bounds.minY - now)
            // The display may round the offset, so the page never has to match the target exactly.
            if abs(now - next) < 0.01, miss < 1 {
                return
            }
            if miss < closest.miss {
                closest = (clipView.bounds.minY, miss)
            }
            next = now
        }
        restoreScrollY(closest.offset)
        layoutVisibleViewport()
    }

    private var scrollLimit: CGFloat {
        max(0, textView.frame.height - scrollView.contentView.bounds.height)
    }

    private func nearestReachable(_ scrollY: CGFloat) -> CGFloat {
        if scrollY > scrollLimit {
            textView.setRoomBelowText(roomForLastHeading(below: textView.heightWithoutRoom))
        }
        return min(max(0, scrollY), scrollLimit)
    }

    // MARK: - Room below the text

    func outlineDidChange(lastHeading heading: Int?) {
        if let heading, let formerHeading, heading >= formerHeading {
            self.formerHeading = nil
        }
        lastHeading = heading
    }

    private func forgetFormerHeadingOffPage() {
        let text = textView.galleyTextStorage.string as NSString
        guard let formerHeading, formerHeading <= text.length, !isKeepingTextInPlace, !isLookingForTarget,
              let line = makeTextRange(for: NSRange(location: formerHeading, length: 0))?.location
        else {
            return
        }
        let rest = NSRange(location: formerHeading, length: text.length - formerHeading)
        let hasText = text.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, range: rest).length > 0
        // A bar can cover the line. In a long document it has no layout then.
        let isBelowPage = laidOutY(ofLineAt: line, formerHeading).map { $0 >= scrollView.contentView.frame.maxY }
            ?? (textView.galleyTextLayoutManager.textViewportLayoutController.viewportRange?.location.compare(line) == .orderedAscending)
        if !hasText || isBelowPage {
            self.formerHeading = nil
        }
    }

    /// Further away the room stays as it is. Nobody can see it, and to measure it would lay out text for nothing.
    private func isNearEnd(ofHeight height: CGFloat) -> Bool {
        scrollView.contentView.bounds.maxY + scrollView.bounds.height >= height
    }

    /// Also takes room away. In the middle of a jump, the place of the last heading can be a guess that is far too low.
    private func updateRoomBelowText() {
        forgetFormerHeadingOffPage()
        let top = scrollView.contentView.bounds.minY
        textView.setRoomBelowText(room(below: textView.heightWithoutRoom))
        if scrollView.contentView.bounds.minY != top {
            // The page went up with the end of the room, and the lines there are not on it yet.
            textView.effectiveAppearance.performAsCurrentDrawingAppearance {
                textView.layOutPage()
            }
            syncViewportLineRangeFromLayout()
        }
    }

    private func room(below heightOfText: CGFloat) -> CGFloat {
        guard isNearEnd(ofHeight: heightOfText) else {
            // More than a page of it only stood in for height that AppKit had not counted yet.
            return min(textView.roomBelowText, scrollView.bounds.height)
        }
        return roomForLastHeading(below: heightOfText)
    }

    /// Lets the last heading reach the top of the page. None when the text fits the page. A bar covers a part of the page
    /// and changes nothing here, so that the text can stay where it is when the bar comes and goes.
    private func roomForLastHeading(below heightOfText: CGFloat) -> CGFloat {
        guard let line = [lastHeading, formerHeading].compactMap { $0 }.max(),
              let heading = makeTextRange(for: NSRange(location: line, length: 0))
        else {
            return 0
        }
        let page = scrollView.bounds.height
        let margins = 2 * textView.textContainerOrigin.y
        var top: CGFloat?
        var bottom: CGFloat = 0
        // Never more than one page, because this can run for every step of a scroll.
        textView.galleyTextLayoutManager.enumerateTextLayoutFragments(
            from: heading.location,
            options: [.ensuresLayout, .ensuresExtraLineFragment]
        ) { fragment in
            top = top ?? fragment.layoutFragmentFrame.minY
            bottom = fragment.layoutFragmentFrame.maxY
            return bottom + margins < (top ?? 0) + page
        }
        guard let top, bottom + margins > page else {
            return 0
        }
        return max(0, (top + page).rounded(.up) - heightOfText)
    }

    private var heightOfText: CGFloat {
        let layoutManager = textView.galleyTextLayoutManager
        var bottom: CGFloat = 0
        layoutManager.enumerateTextLayoutFragments(
            from: layoutManager.documentRange.endLocation,
            options: [.reverse, .ensuresLayout, .ensuresExtraLineFragment]
        ) { fragment in
            bottom = fragment.layoutFragmentFrame.maxY
            return false
        }
        return bottom + 2 * textView.textContainerOrigin.y
    }

    private var isAtEndOfText: Bool {
        scrollView.contentView.bounds.maxY > heightOfText - 1
    }

    /// The End key stops where the text ends, and goes on into the room below it the next time.
    private func scrollToEnd(withRoom: Bool) {
        stopJump()
        scroll { withRoom ? .infinity : heightOfText - scrollView.contentView.bounds.height }
        reportScroll()
    }

    private func y(ofLineWith character: Int) -> CGFloat? {
        let character = min(character, max(0, textView.galleyTextStorage.length - 1))
        guard let range = makeTextRange(for: NSRange(location: character, length: 0)) else {
            return nil
        }
        textView.galleyTextLayoutManager.ensureLayout(for: range)
        return laidOutY(ofLineAt: range.location, character)
    }

    /// Asks for no layout, so it is safe while TextKit lays out the page. `nil` for a line without layout.
    private func laidOutY(ofLineAt location: NSTextLocation, _ character: Int) -> CGFloat? {
        textView.galleyTextLayoutManager.textLayoutFragment(for: location).flatMap { fragment in
            lines(of: fragment).last { $0.character <= character }?.y
        }
    }

    private func lines(of fragment: NSTextLayoutFragment) -> [ReadingPosition] {
        let storage = textView.galleyContentStorage
        let start = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
        // A table row draws its text itself, with other lines than TextKit has.
        let isOneLine = (fragment as? GalleyLayoutFragment)?.isRenderedTableRow == true
        return fragment.textLineFragments.prefix(isOneLine ? 1 : .max).map { line in
            ReadingPosition(
                character: start + line.characterRange.location,
                y: screenY(ofContainerY: fragment.layoutFragmentFrame.minY + line.typographicBounds.minY)
            )
        }
    }

    private func screenY(ofContainerY y: CGFloat) -> CGFloat {
        let clipView = scrollView.contentView
        return y + textView.textContainerOrigin.y - clipView.bounds.minY + clipView.frame.minY
    }

    /// The first line of the page stays where it is while `change` gives the text another width, look or bar above it.
    /// Inside another change, the outer one decides.
    func keepingTextInPlace(_ change: () -> Void) {
        keepingText(at: isKeepingTextInPlace ? nil : placeToKeep, change)
    }

    /// A jump on its way looks its target up again by itself.
    var placeToKeep: ReadingPosition? {
        isJumping ? nil : readingPosition
    }

    func keepingText(at position: ReadingPosition?, _ change: () -> Void) {
        guard !isKeepingTextInPlace else {
            return change()
        }
        // In one frame, or the screen could show other text in between.
        CATransaction.begin()
        isKeepingTextInPlace = true
        change()
        scrollView.tile()
        isKeepingTextInPlace = false
        restore(position)
        if syncPhase == .idle {
            reportScroll()
        }
        CATransaction.commit()
    }

    // MARK: - Jumps

    /// Where a jump puts the first line of its target, below the top edge of the page or the bar that covers it.
    enum JumpPlacement {
        /// As high as the first line of a document stands, wherever the page was before.
        case top
        /// In the middle, unless the line is easy to see already.
        case center
        /// In the middle, unless a part of the target is on the page already.
        case onPage
    }

    private func stopJump() {
        jumpTask?.cancel()
        isJumping = false
    }

    /// The only way to show another place in the text. The last jump wins.
    func jump(to range: NSRange, placing placement: JumpPlacement) {
        let isOnTheWay = isJumping
        stopJump()
        lastMoved = .caret
        guard isOnTheWay || !isInPlace(range, for: placement), let target = scrollY(for: range, placing: placement) else {
            return
        }
        isJumping = true
        guard scrollView.window?.isVisible == true, !reducesMotion() else {
            land(on: range, placing: placement)
            return
        }
        let clipView = scrollView.contentView
        let page = clipView.bounds.height
        if abs(target - clipView.bounds.minY) > page / 2 {
            // Close enough to see the text move, and far enough to see from where.
            let start = (target > clipView.bounds.minY ? -1 : 1) * page / 3
            scroll { scrollY(for: range, placing: placement).map { $0 + start } }
        }
        let distance = clipView.bounds.minY - (scrollY(for: range, placing: placement) ?? target)
        let duration: Duration = .milliseconds(180)
        let start = ContinuousClock.now
        jumpTask = Task { [weak self] in
            while !Task.isCancelled, let self {
                let remaining = 1 - start.duration(to: .now) / duration
                guard remaining > 0, abs(distance) > 0.5 else {
                    land(on: range, placing: placement)
                    return
                }
                scroll { scrollY(for: range, placing: placement).map { $0 + distance * pow(remaining, 3) } }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }

    private func land(on range: NSRange, placing placement: JumpPlacement) {
        scroll { scrollY(for: range, placing: placement) }
        isJumping = false
        // The heading is what the reader looks at now, and not the end of the section above it.
        if placement == .top, let y = y(ofLineWith: range.location) {
            remember(ReadingPosition(character: range.location, y: y))
        }
    }

    private func isInPlace(_ range: NSRange, for placement: JumpPlacement) -> Bool {
        let page = scrollView.contentView.bounds
        switch placement {
        case .top:
            return false
        case .center:
            let comfortable = page.insetBy(dx: 0, dy: min(8, page.height / 4))
            guard let line = selectionFrames(for: range).first else {
                return true
            }
            return comfortable.minY <= line.minY && line.maxY <= comfortable.maxY
        case .onPage:
            let end = NSRange(location: max(range.location, NSMaxRange(range) - 1), length: 0)
            guard let first = selectionFrames(for: NSRange(location: range.location, length: 0)).first,
                  let last = selectionFrames(for: end).last
            else {
                return true
            }
            return min(last.maxY, page.maxY) - max(first.minY, page.minY) >= first.height / 2
        }
    }

    private func scrollY(for range: NSRange, placing placement: JumpPlacement) -> CGFloat? {
        selectionFrames(for: range).first.map { line in
            let y = switch placement {
            case .top: line.minY - textView.textContainerOrigin.y
            case .center, .onPage: line.midY - scrollView.contentView.bounds.height / 2
            }
            return nearestReachable(y)
        }
    }

    // MARK: - The section a person is in

    /// How far below the top edge of the page a heading may stand and still be the one that is read.
    private static let headingReach: CGFloat = 48

    /// The section that the outline marks starts on this line or above it. `nil` as long as the page has no layout.
    var markedLine: DocumentLineIndex? {
        let offset = lastMoved == .page ? lineStart(atPageY: Self.headingReach) : textView.selectedRange().location
        return offset.flatMap { UTF16CodeUnitOffset(exact: $0) }.flatMap { documentState.engine.bridge.lineIndex(for: $0) }
    }

    /// Only reads what is laid out. To ask TextKit for the text at a point would lay out more, and that can move the page.
    private func lineStart(atPageY y: CGFloat) -> Int? {
        let layoutManager = textView.galleyTextLayoutManager
        guard let page = layoutManager.textViewportLayoutController.viewportRange else {
            return nil
        }
        let containerY = scrollView.contentView.bounds.minY + y - textView.textContainerOrigin.y
        var found: NSTextLayoutFragment?
        layoutManager.enumerateTextLayoutFragments(from: page.location, options: []) { fragment in
            guard fragment.layoutFragmentFrame.minY <= containerY,
                  fragment.rangeInElement.location.compare(page.endLocation) != .orderedDescending
            else {
                return false
            }
            found = fragment
            return true
        }
        guard let found else {
            return nil
        }
        let isEndOfText = found.rangeInElement.endLocation.compare(layoutManager.documentRange.endLocation) != .orderedAscending
        guard containerY < found.layoutFragmentFrame.maxY || isEndOfText else {
            return nil
        }
        let storage = textView.galleyContentStorage
        return storage.offset(from: storage.documentRange.location, to: found.rangeInElement.location)
    }

    /// Lays nothing out, because that can move the text on the page.
    private var isCaretOnPage: Bool {
        // At the very end there is no paragraph. The one before it holds that line.
        let character = min(textView.selectedRange().location, max(0, textView.galleyTextStorage.length - 1))
        guard let caret = makeTextRange(for: NSRange(location: character, length: 0)),
              let paragraph = textView.galleyTextLayoutManager.textLayoutFragment(for: caret.location)
        else {
            return false
        }
        let page = scrollView.contentView.bounds.offsetBy(dx: 0, dy: -textView.textContainerOrigin.y)
        return paragraph.layoutFragmentFrame.minY < page.maxY && page.minY < paragraph.layoutFragmentFrame.maxY
    }

    /// For a page that went back to where the reader had it. The caret can be somewhere else.
    func markSectionOfPageUnlessCaretIsOnIt() {
        if !isCaretOnPage {
            lastMoved = .page
            reportScroll()
        }
    }

    private func handleScrollByHand(hasMoved: Bool) {
        stopJump()
        if hasMoved, scrollLimit > 0 {
            lastMoved = .page
            reportScroll()
        }
    }

    public func layoutVisibleViewport() {
        flushPendingPostEditDirtyRanges()
        let layoutManager = textView.galleyTextLayoutManager
        textView.effectiveAppearance.performAsCurrentDrawingAppearance {
            textView.layOutShortDocument()
            layoutManager.textViewportLayoutController.layoutViewport()
            layoutManager.rememberPage()

            let visibleRect = textView.visibleRect
            if visibleRect.height > 0 {
                let origin = textView.textContainerOrigin
                let containerRect = visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
                layoutManager.ensureLayout(for: containerRect)
            }
        }

        syncViewportLineRangeFromLayout()
        updateRoomBelowText()
    }

    public func diagnosticsSnapshot() -> TextKit2Diagnostics {
        TextKit2Diagnostics(
            willSwitchToNSLayoutManagerCount: textView.willSwitchToNSLayoutManagerCount,
            unsupportedAttributeAddedCount: textView.unsupportedAttributeAddedCount,
            activeLayoutFragmentCount: layoutManagerDelegate.activeLayoutFragmentCount,
            lastEditToFrameMilliseconds: lastEditToFrameMilliseconds
        )
    }

    public func concealedWidth(for utf16Range: NSRange) -> CGFloat {
        flushPendingPostEditDirtyRanges()
        guard let textRange = makeTextRange(for: utf16Range) else {
            return 0
        }
        let layoutManager = textView.galleyTextLayoutManager
        layoutManager.ensureLayout(for: textRange)

        var totalWidth: CGFloat = 0
        layoutManager.enumerateTextSegments(
            in: textRange,
            type: .selection,
            options: [.rangeNotRequired]
        ) { _, frame, _, _ in
            totalWidth += frame.width
            return true
        }
        return totalWidth
    }

    public func selectionFrames(for utf16Range: NSRange) -> [CGRect] {
        flushPendingPostEditDirtyRanges()
        guard let textRange = makeTextRange(for: utf16Range) else {
            return []
        }
        let layoutManager = textView.galleyTextLayoutManager
        layoutManager.ensureLayout(for: textRange)

        let origin = textView.textContainerOrigin
        var frames: [CGRect] = []
        layoutManager.enumerateTextSegments(
            in: textRange,
            type: .selection,
            options: [.rangeNotRequired]
        ) { _, frame, _, _ in
            frames.append(frame.offsetBy(dx: origin.x, dy: origin.y))
            return true
        }
        return frames
    }

    public func hitTestUTF16Offset(atViewPoint point: NSPoint) -> Int? {
        flushPendingPostEditDirtyRanges()
        let origin = textView.textContainerOrigin
        let containerPoint = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        let layoutManager = textView.galleyTextLayoutManager
        let contentStorage = textView.galleyContentStorage
        let containerWidth = max(textView.galleyTextContainer.size.width, 100)

        let probeRect = CGRect(
            x: 0,
            y: max(0, containerPoint.y - 40),
            width: containerWidth,
            height: 80
        )
        layoutManager.ensureLayout(for: probeRect)

        if let fragment = layoutManager.textLayoutFragment(for: containerPoint) as? GalleyLayoutFragment,
           let tableHit = fragment.hitTestRenderedTableUTF16Offset(atContainerPoint: containerPoint)
        {
            return tableHit
        }

        let docRange = contentStorage.documentRange
        let containerBounds = CGRect(origin: .zero, size: textView.galleyTextContainer.size)
        let selections = layoutManager.textSelectionNavigation.textSelections(
            interactingAt: containerPoint,
            inContainerAt: docRange.location,
            anchors: [],
            modifiers: [],
            selecting: false,
            bounds: containerBounds
        )

        if let hitLocation = selections.first?.textRanges.first?.location {
            let offset = contentStorage.offset(from: docRange.location, to: hitLocation)
            if offset != NSNotFound && offset >= 0 {
                return snapOutOfConcealedDelimiter(offset)
            }
        }

        if let fragment = layoutManager.textLayoutFragment(for: containerPoint),
           let elementRange = fragment.textElement?.elementRange
        {
            let fragmentOrigin = fragment.layoutFragmentFrame.origin
            let localPoint = CGPoint(
                x: containerPoint.x - fragmentOrigin.x,
                y: containerPoint.y - fragmentOrigin.y
            )
            let elementStart = contentStorage.offset(from: docRange.location, to: elementRange.location)
            guard elementStart != NSNotFound && elementStart >= 0 else {
                return nil
            }
            for lineFragment in fragment.textLineFragments {
                if lineFragment.typographicBounds.minY <= localPoint.y,
                   localPoint.y <= lineFragment.typographicBounds.maxY
                {
                    let linePoint = CGPoint(
                        x: localPoint.x - lineFragment.typographicBounds.origin.x,
                        y: localPoint.y - lineFragment.typographicBounds.origin.y
                    )
                    let charIndex = lineFragment.characterIndex(for: linePoint)
                    if charIndex != NSNotFound {
                        return snapOutOfConcealedDelimiter(elementStart + charIndex)
                    }
                }
            }
        }

        return nil
    }

    private func snapOutOfConcealedDelimiter(_ offset: Int) -> Int {
        guard let typed = UTF16CodeUnitOffset(exact: offset) else {
            return offset
        }
        let plan = documentState.plan(covering: UTF16Range(emptyAt: typed))
        if let skip = plan.atomicSkipRange(containing: typed) {
            let distToLower = offset - skip.range.lowerBound.rawValue
            let distToUpper = skip.range.upperBound.rawValue - offset
            return distToLower <= distToUpper
                ? skip.range.lowerBound.rawValue
                : skip.range.upperBound.rawValue
        }
        for marker in plan.hangingMarkers {
            if marker.prefixRange.lowerBound >= typed {
                break
            }
            if typed < marker.prefixRange.upperBound {
                return marker.prefixRange.upperBound.rawValue
            }
        }
        return offset
    }

    public func completeEditToFrameInterval() {
        guard let active = activeEditInterval else {
            return
        }
        activeEditInterval = nil
        GalleySignposts.shared.endInterval(.editToFrame, active.state)
        let elapsed = active.start.duration(to: ContinuousClock.now)
        lastEditToFrameMilliseconds =
            Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1e15
    }

    public nonisolated func textStorage(
        _ textStorage: NSTextStorage,
        willProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        nonisolated(unsafe) let storage = textStorage
        MainActor.assumeIsolated {
            handleWillProcessEditing(
                textStorage: storage,
                editedMask: editedMask,
                editedRange: editedRange,
                changeInLength: delta
            )
        }
    }

    public nonisolated func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        MainActor.assumeIsolated {
            textView.galleyTextLayoutManager.hasChanged = true
            if editedMask.contains(.editedCharacters) {
                textView.galleyTextLayoutManager.lastEdit = editedRange.location
            }
            handleDidProcessEditing(
                editedMask: editedMask,
                editedRange: editedRange
            )
        }
    }

    public func textViewDidChangeSelection(_ notification: Notification) {
        if !isKeepingTextInPlace {
            lastMoved = .caret
        }
        guard !isUpdatingSelectionProgrammatically else {
            return
        }
        guard syncPhase == .idle else {
            return
        }
        applySelectionConcealmentUpdate(textView.selectedRange())
    }

    private func handleWillProcessEditing(
        textStorage: NSTextStorage,
        editedMask: NSTextStorageEditActions,
        editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else {
            return
        }
        let isPrediction = textView.isChangeOfPrediction(in: editedRange, changeInLength: delta)
        textView.endTypingStep()
        guard syncPhase != .replacingDocument,
              syncPhase != .refreshingAttributes
        else {
            return
        }

        editRevision &+= 1
        restored = nil
        if editorUndoManager.isUndoing || editorUndoManager.isRedoing {
            restoredTyping = editedRange
        }
        if let fileURL = currentFileURL,
           case .clean = bufferSyncState,
           !isPrediction,
           !editorUndoManager.isUndoing,
           !editorUndoManager.isRedoing
        {
            markCurrentBufferDirtyIfClean(url: fileURL)
        }

        completeEditToFrameInterval()
        activeEditInterval = (
            state: GalleySignposts.shared.beginInterval(.editToFrame),
            start: ContinuousClock.now
        )

        syncPhase = .syncingCharacterEdit
        defer { syncPhase = .idle }

        let oldLength = max(0, editedRange.length - delta)
        let oldNSRange = NSRange(location: editedRange.location, length: oldLength)
        guard let oldUTF16Range = UTF16Range(nsRange: oldNSRange) else {
            return
        }

        find.textDidChange(in: oldNSRange, delta: delta)
        shiftPendingDirtyRanges(past: oldNSRange, delta: delta, newTotalLength: textStorage.length)
        func shifted(_ heading: Int?) -> Int? {
            heading.map { $0 >= NSMaxRange(oldNSRange) ? $0 + delta : min($0, oldNSRange.location) }
        }
        formerHeading = shifted(formerHeading ?? lastHeading)
        lastHeading = shifted(lastHeading)

        let backing = textStorage.string as NSString
        let safeLoc = min(max(0, editedRange.location), backing.length)
        let safeLen = min(max(0, editedRange.length), backing.length - safeLoc)
        let replacement = backing.substring(with: NSRange(location: safeLoc, length: safeLen))

        let postEditCaret = UTF16CodeUnitOffset(exact: safeLoc + safeLen) ?? .zero
        let extraDirtyRanges = documentState.applyCharacterEdit(
            oldUTF16Range: oldUTF16Range,
            replacement: replacement,
            newSelection: UTF16Range(emptyAt: postEditCaret)
        )

        if documentState.engine.bridge.utf16CodeUnitCount != textStorage.length {
            documentState.replaceDocument(
                text: textStorage.string,
                metadata: documentState.metadata,
                stabilize: true
            )
            _ = documentState.updateSelection(UTF16Range(emptyAt: postEditCaret))
            let viewportUTF16 = documentState.currentPlan.viewportUTF16Range
            let loc = min(viewportUTF16.lowerBound.rawValue, textStorage.length)
            let len = min(viewportUTF16.length, textStorage.length - loc)
            if len > 0 {
                enqueuePostEditDirtyRanges([NSRange(location: loc, length: len)])
            }
            return
        }

        let directlyEditedParagraphRange: NSRange?
        if safeLen > 0,
           let startOffset = UTF16CodeUnitOffset(exact: safeLoc),
           let endOffset = UTF16CodeUnitOffset(exact: safeLoc + safeLen - 1),
           let startLine = documentState.engine.bridge.lineIndex(for: startOffset),
           let endLine = documentState.engine.bridge.lineIndex(for: endOffset),
           let firstLineRange = documentState.engine.bridge.lineUTF16Range(for: startLine),
           let lastLineRange = documentState.engine.bridge.lineUTF16Range(for: endLine)
        {
            let loc = min(firstLineRange.lowerBound.rawValue, textStorage.length)
            let end = min(lastLineRange.upperBound.rawValue, textStorage.length)
            directlyEditedParagraphRange = end > loc ? NSRange(location: loc, length: end - loc) : nil
        } else {
            directlyEditedParagraphRange = nil
        }

        var deferred: [NSRange] = []
        deferred.reserveCapacity(extraDirtyRanges.count)
        for dirty in extraDirtyRanges {
            let loc = min(max(0, dirty.location), textStorage.length)
            let len = min(max(0, dirty.length), textStorage.length - loc)
            guard len > 0 else {
                continue
            }
            let clamped = NSRange(location: loc, length: len)
            if let covered = directlyEditedParagraphRange,
               clamped.location >= covered.location,
               NSMaxRange(clamped) <= NSMaxRange(covered)
            {
                continue
            }
            deferred.append(clamped)
        }
        if !deferred.isEmpty {
            enqueuePostEditDirtyRanges(deferred)
        }
    }

    private func handleDidProcessEditing(
        editedMask: NSTextStorageEditActions,
        editedRange: NSRange
    ) {
        guard editedMask.contains(.editedCharacters),
              syncPhase != .replacingDocument
        else {
            return
        }
        if textView.window == nil {
            completeEditToFrameInterval()
        } else {
            CATransaction.setCompletionBlock { [weak self] in
                Task { @MainActor in
                    self?.completeEditToFrameInterval()
                }
            }
        }
    }

    internal func flushPendingPostEditDirtyRanges() {
        guard syncPhase == .idle, !pendingPostEditDirtyRanges.isEmpty else {
            return
        }

        let storage = textView.galleyTextStorage
        let rawDirty = pendingPostEditDirtyRanges
        pendingPostEditDirtyRanges.removeAll()

        let coalesced = Self.coalescedNSRanges(rawDirty, maxLength: storage.length)
        guard !coalesced.isEmpty else {
            return
        }

        let savedSelection = textView.selectedRange()
        let savedScrollY = scrollView.contentView.bounds.origin.y
        let page = scrollView.contentView.frame
        let typedRowTop = typedRow.flatMap { page.minY <= $0.text.y && $0.text.y < page.maxY ? $0.top : nil }

        textView.keepingPage {
            let previousPhase = syncPhase
            syncPhase = .refreshingAttributes
            // The other way round, macOS 15 sometimes raises an exception, and no edit is styled after that.
            for dirty in coalesced {
                if let textRange = makeTextRange(for: dirty) {
                    textView.galleyTextLayoutManager.invalidateLayout(for: textRange)
                }
            }
            for dirty in coalesced {
                storage.beginEditing()
                storage.edited(.editedAttributes, range: dirty, changeInLength: 0)
                storage.endEditing()
            }
            syncPhase = previousPhase

            let layoutManager = textView.galleyTextLayoutManager
            // AppKit scrolls to the caret next. Where the text above it has no layout, AppKit would go by a guess and could
            // leave a page that shows the caret already. In a long document only the text near the page counts, because
            // Replace All can change every line.
            let nearby = documentState.currentPlan.viewportUTF16Range.nsRange
            for dirty in coalesced where NSIntersectionRange(dirty, nearby).length > 0 {
                let changed = textView.staysLaidOut ? dirty : NSIntersectionRange(dirty, nearby)
                let end = min(NSMaxRange(changed), savedSelection.location)
                if end > changed.location,
                   let aboveCaret = makeTextRange(for: NSRange(location: changed.location, length: end - changed.location))
                {
                    layoutManager.ensureLayout(for: aboveCaret)
                }
            }

            let clampedLoc = min(max(0, savedSelection.location), storage.length)
            let clampedLen = min(max(0, savedSelection.length), storage.length - clampedLoc)
            let clampedSelection = NSRange(location: clampedLoc, length: clampedLen)
            if textView.selectedRange() != clampedSelection {
                isUpdatingSelectionProgrammatically = true
                textView.setSelectedRange(clampedSelection)
                isUpdatingSelectionProgrammatically = false
            }

            restoreScrollY(savedScrollY)
        }
        // New column widths can wrap the rows above the caret in another way. The typed row can wrap too, and then its
        // text stands a little higher in it. So its top edge stays where it was, not its text.
        if let typedRowTop, let row = typedRow, abs(row.top - typedRowTop) > 0.01 {
            keepingText(at: ReadingPosition(character: row.text.character, y: row.text.y + typedRowTop - row.top)) {}
        }
        textView.setNeedsDisplay(textView.visibleRect)
    }

    /// The line of the caret and the top edge of its table row. `nil` outside a table.
    private var typedRow: (text: ReadingPosition, top: CGFloat)? {
        let caret = textView.selectedRange().location
        let layoutManager = textView.galleyTextLayoutManager
        guard let location = makeTextRange(for: NSRange(location: caret, length: 0))?.location,
              let row = layoutManager.textLayoutFragment(for: location) as? GalleyLayoutFragment,
              case .pipeTable = row.decoration.blockSurface,
              // Lays out the row, which can give it another fragment.
              let y = y(ofLineWith: caret),
              let top = layoutManager.textLayoutFragment(for: location)?.layoutFragmentFrame.minY
        else {
            return nil
        }
        return (ReadingPosition(character: caret, y: y), screenY(ofContainerY: top))
    }

    private func enqueuePostEditDirtyRanges(_ ranges: [NSRange]) {
        pendingPostEditDirtyRanges.append(contentsOf: ranges)
        guard !isAsyncPostEditFlushScheduled else {
            return
        }
        isAsyncPostEditFlushScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else {
                    return
                }
                self.isAsyncPostEditFlushScheduled = false
                self.flushPendingPostEditDirtyRanges()
            }
        }
    }

    private func shiftPendingDirtyRanges(
        past oldRange: NSRange,
        delta: Int,
        newTotalLength: Int
    ) {
        guard !pendingPostEditDirtyRanges.isEmpty else {
            return
        }
        let oldStart = oldRange.location
        let oldEnd = NSMaxRange(oldRange)
        let newEnd = max(oldStart, oldEnd + delta)
        pendingPostEditDirtyRanges = pendingPostEditDirtyRanges.compactMap { existing in
            let start = existing.location
            let end = NSMaxRange(existing)
            let mappedStart: Int
            if start <= oldStart {
                mappedStart = start
            } else if start >= oldEnd {
                mappedStart = start + delta
            } else {
                mappedStart = oldStart
            }
            let mappedEnd: Int
            if end <= oldStart {
                mappedEnd = end
            } else if end >= oldEnd {
                mappedEnd = end + delta
            } else {
                mappedEnd = newEnd
            }
            let clampedStart = min(max(0, mappedStart), newTotalLength)
            let clampedEnd = min(max(clampedStart, mappedEnd), newTotalLength)
            let length = clampedEnd - clampedStart
            return length > 0 ? NSRange(location: clampedStart, length: length) : nil
        }
    }

    private static func coalescedNSRanges(_ ranges: [NSRange], maxLength: Int) -> [NSRange] {
        guard maxLength > 0, !ranges.isEmpty else {
            return []
        }
        var clamped: [NSRange] = []
        clamped.reserveCapacity(ranges.count)
        for range in ranges {
            guard range.location != NSNotFound else {
                continue
            }
            let loc = min(max(0, range.location), maxLength)
            let end = min(max(loc, range.location + max(0, range.length)), maxLength)
            if end > loc {
                clamped.append(NSRange(location: loc, length: end - loc))
            }
        }
        guard !clamped.isEmpty else {
            return []
        }
        clamped.sort { lhs, rhs in
            if lhs.location != rhs.location {
                return lhs.location < rhs.location
            }
            return lhs.length < rhs.length
        }
        var merged: [NSRange] = [clamped[0]]
        for range in clamped.dropFirst() {
            let last = merged[merged.count - 1]
            let lastEnd = NSMaxRange(last)
            if range.location <= lastEnd {
                let newEnd = max(lastEnd, NSMaxRange(range))
                merged[merged.count - 1] = NSRange(location: last.location, length: newEnd - last.location)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    private func applySelectionConcealmentUpdate(_ clampedRange: NSRange, openingTableRow: Bool = false) {
        find.selectionDidChange()
        let savedScrollY = scrollView.contentView.bounds.origin.y
        let utf16Selection = UTF16Range(nsRange: clampedRange)
        let dirtyRanges = documentState.updateSelection(utf16Selection, openingTableRow: openingTableRow)
        guard !dirtyRanges.isEmpty else {
            return
        }
        // Select All changes every line. In a long document only the text near the page is laid out again.
        let nearby = documentState.currentPlan.viewportUTF16Range.nsRange
        let rangesToLayOut = dirtyRanges.compactMap { dirty in
            let near = textView.staysLaidOut || dirty.length <= nearby.length ? dirty : NSIntersectionRange(dirty, nearby)
            return near.length > 0 ? near : nil
        }

        let preWrapCounts: [Int?] = rangesToLayOut.map { dirty in
            totalLineFragmentCountIfLaidOut(in: dirty)
        }

        textView.keepingPage {
            let storage = textView.galleyTextStorage
            let previousPhase = syncPhase
            syncPhase = .refreshingAttributes
            storage.beginEditing()
            for dirty in dirtyRanges {
                let loc = min(max(0, dirty.location), storage.length)
                let len = min(max(0, dirty.length), storage.length - loc)
                if len > 0 {
                    storage.edited(.editedAttributes, range: NSRange(location: loc, length: len), changeInLength: 0)
                }
            }
            storage.endEditing()
            syncPhase = previousPhase

            var wrapCountUnchanged = true
            for (index, dirty) in rangesToLayOut.enumerated() {
                if let textRange = makeTextRange(for: dirty) {
                    textView.galleyTextLayoutManager.ensureLayout(for: textRange)
                }
                if let before = preWrapCounts[index],
                   let after = totalLineFragmentCountIfLaidOut(in: dirty),
                   before != after
                {
                    wrapCountUnchanged = false
                }
            }

            if wrapCountUnchanged {
                restoreScrollY(savedScrollY)
            }
        }

        textView.setNeedsDisplay(textView.visibleRect)
    }

    private func handleContainerWidthDidChange(_ newWidth: CGFloat) {
        documentState.tableContainerWidth = newWidth
        let staleRanges = layoutManagerDelegate.blockSurfaceRanges(
            notDecoratedFor: newWidth,
            in: textView.galleyContentStorage
        )
        guard !staleRanges.isEmpty else {
            return
        }
        enqueuePostEditDirtyRanges(staleRanges)
        flushPendingPostEditDirtyRanges()
    }

    private func handleViewportBoundsDidChange() {
        textView.pageDidScroll()
        forgetPlaceIfTheReaderScrolled()
        syncViewportLineRangeFromLayout()
        guard syncPhase == .idle, !isJumping, !isKeepingTextInPlace else {
            return
        }
        if lastMoved == .caretWhileOnPage, !isCaretOnPage {
            lastMoved = .page
        }
        reportScroll()
    }

    private func reportScroll() {
        onDidScroll?()
        // After a long way, the new page has no layout yet. Only AppKit's own pass may make it. An extra one here moves the
        // text when the lines above the page turn out taller than TextKit guessed.
        reportsAfterLayout = markedLine == nil
    }

    private func handleDidLayOut() {
        updateRoomBelowText()
        if reportsAfterLayout {
            reportScroll()
        }
    }

    /// Runs at each scroll, and not when somebody asks for the place: at the top and at the end of the text, a reader
    /// who scrolled away and back stands at the same offset again. `restore(_:)` sets the place after its own scroll.
    private func forgetPlaceIfTheReaderScrolled() {
        guard let restored, !editorScrollView.isTiling else {
            return
        }
        // TextKit corrects its guess of the text above by moving the offset and the text together, and AppKit moves the
        // offset by up to a pixel when the view leaves the window and comes back. A reader moves the line further.
        let character = restored.position.character
        // Without a window AppKit rounds to whole points when the last screen was not Retina.
        let pixel = 1 / (textView.window?.backingScaleFactor ?? 1)
        if let start = makeTextRange(for: NSRange(location: character, length: 0))?.location,
           let y = laidOutY(ofLineAt: start, character),
           abs(y - restored.y) < pixel * 1.25
        {
            return
        }
        self.restored = nil
    }

    private func syncViewportLineRangeFromLayout() {
        let contentStorage = textView.galleyContentStorage
        let layoutManager = textView.galleyTextLayoutManager
        let docRange = contentStorage.documentRange

        if let viewportRange = layoutManager.textViewportLayoutController.viewportRange {
            let start = contentStorage.offset(from: docRange.location, to: viewportRange.location)
            let end = contentStorage.offset(from: docRange.location, to: viewportRange.endLocation)
            if start != NSNotFound, end != NSNotFound, start >= 0, end >= start {
                updateVisibleLines(startUTF16: start, endUTF16: end)
                return
            }
        }

        let visibleRect = textView.visibleRect
        guard visibleRect.height > 0 else {
            return
        }
        let origin = textView.textContainerOrigin
        let topPoint = CGPoint(x: 0, y: max(0, visibleRect.minY - origin.y))
        let bottomPoint = CGPoint(x: 0, y: max(0, visibleRect.maxY - origin.y))

        guard let topFragment = layoutManager.textLayoutFragment(for: topPoint),
              let topElementRange = topFragment.textElement?.elementRange
        else {
            return
        }
        let bottomFragment = layoutManager.textLayoutFragment(for: bottomPoint) ?? topFragment
        let bottomElementRange = bottomFragment.textElement?.elementRange ?? topElementRange

        let start = contentStorage.offset(from: docRange.location, to: topElementRange.location)
        let end = contentStorage.offset(from: docRange.location, to: bottomElementRange.endLocation)
        if start != NSNotFound, end != NSNotFound, start >= 0, end >= start {
            updateVisibleLines(startUTF16: start, endUTF16: end)
        }
    }

    private func updateVisibleLines(startUTF16: Int, endUTF16: Int) {
        let maxUTF16 = documentState.engine.bridge.utf16CodeUnitCount
        let clampedStart = min(max(0, startUTF16), maxUTF16)
        let clampedEnd = min(max(clampedStart, endUTF16), maxUTF16)
        guard let startOffset = UTF16CodeUnitOffset(exact: clampedStart),
              let endOffset = UTF16CodeUnitOffset(exact: clampedEnd),
              let startLine = documentState.engine.bridge.lineIndex(for: startOffset),
              let endLine = documentState.engine.bridge.lineIndex(for: endOffset)
        else {
            return
        }
        documentState.updateViewportLines(startLine...max(startLine, endLine))
    }

    private func totalLineFragmentCountIfLaidOut(in range: NSRange) -> Int? {
        let contentStorage = textView.galleyContentStorage
        let docRange = contentStorage.documentRange
        let total = contentStorage.offset(from: docRange.location, to: docRange.endLocation)
        guard total != NSNotFound, total > 0 else {
            return nil
        }

        let startOffset = min(max(0, range.location), max(0, total - 1))
        let endOffset = min(max(startOffset, NSMaxRange(range) - 1), max(0, total - 1))
        guard let startUTF16 = UTF16CodeUnitOffset(exact: startOffset),
              let endUTF16 = UTF16CodeUnitOffset(exact: endOffset),
              let startLine = documentState.engine.bridge.lineIndex(for: startUTF16),
              let endLine = documentState.engine.bridge.lineIndex(for: endUTF16)
        else {
            return nil
        }

        var sum = 0
        for lineRaw in startLine.rawValue...max(startLine.rawValue, endLine.rawValue) {
            guard let lineIndex = DocumentLineIndex(exact: lineRaw),
                  let lineRange = documentState.engine.bridge.lineUTF16Range(for: lineIndex)
            else {
                return nil
            }
            let probeOffset = min(lineRange.lowerBound.rawValue, max(0, total - 1))
            guard let loc = contentStorage.location(docRange.location, offsetBy: probeOffset),
                  let fragment = textView.galleyTextLayoutManager.textLayoutFragment(for: loc),
                  fragment.state == .layoutAvailable
            else {
                return nil
            }
            sum += fragment.textLineFragments.count
        }
        return sum
    }

    private func makeTextRange(for nsRange: NSRange) -> NSTextRange? {
        let contentStorage = textView.galleyContentStorage
        let docRange = contentStorage.documentRange
        let total = contentStorage.offset(from: docRange.location, to: docRange.endLocation)
        guard total != NSNotFound, total >= 0 else {
            return nil
        }
        let loc = min(max(0, nsRange.location), total)
        let end = min(max(loc, nsRange.location + max(0, nsRange.length)), total)
        guard let startLoc = contentStorage.location(docRange.location, offsetBy: loc),
              let endLoc = contentStorage.location(docRange.location, offsetBy: end)
        else {
            return nil
        }
        return NSTextRange(location: startLoc, end: endLoc)
    }

    private func restoreScrollY(_ targetY: CGFloat) {
        let clipView = scrollView.contentView
        let currentOrigin = clipView.bounds.origin
        if abs(currentOrigin.y - targetY) > 0.0001 {
            clipView.scroll(to: NSPoint(x: currentOrigin.x, y: targetY))
            scrollView.reflectScrolledClipView(clipView)
        }
    }
}
