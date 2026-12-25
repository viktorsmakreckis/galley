import AppKit
import Darwin
import Dispatch
import Foundation
import GalleyCore
import os

internal final class WorkspaceWatcherBox: Sendable {
    private struct State: Sendable {
        var watcher: WorktreeFSEventsWatcher?
        var watchedRootPath: CanonicalFilePath?
        /// The links on the way to it, when it is a file.
        var watchedLinks: [String] = []
        var generation: UInt64 = 0
        /// From `beginGeneration` until its watcher is installed or has failed.
        var isStarting = false
        var isShutDown = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func isWatching(rootPath: CanonicalFilePath) -> Bool {
        watcher(of: rootPath) != nil
    }

    /// The watcher of `rootPath`, once it runs. It finds files by their exact spelling, so a file whose name changed
    /// from `a.md` to `A.md` needs a new one.
    func watcher(of rootPath: CanonicalFilePath) -> WorktreeFSEventsWatcher? {
        lock.withLock { !$0.isShutDown && $0.watchedRootPath?.path == rootPath.path ? $0.watcher : nil }
    }

    /// `nil` when nothing was watched yet, or no longer.
    var rootPath: CanonicalFilePath? {
        lock.withLock { $0.watchedRootPath }
    }

    func beginGeneration(for rootPath: CanonicalFilePath, links: [String] = []) -> UInt64? {
        let (oldWatcher, generation) = lock.withLock { state -> (WorktreeFSEventsWatcher?, UInt64?) in
            guard !state.isShutDown else {
                return (nil, nil)
            }
            if state.watchedRootPath?.path == rootPath.path, state.watchedLinks == links,
               state.watcher != nil || state.isStarting
            {
                return (nil, nil)
            }
            state.generation &+= 1
            state.watchedRootPath = rootPath
            state.watchedLinks = links
            state.isStarting = true
            let old = state.watcher
            state.watcher = nil
            return (old, state.generation)
        }
        oldWatcher?.stop()
        return generation
    }

    func installIfCurrent(_ watcher: WorktreeFSEventsWatcher, generation: UInt64) -> Bool {
        let outcome = lock.withLock { state -> (installed: Bool, displaced: WorktreeFSEventsWatcher?) in
            guard !state.isShutDown, state.generation == generation else {
                return (false, nil)
            }
            let previous = state.watcher
            state.watcher = watcher
            state.isStarting = false
            return (true, previous)
        }
        outcome.displaced?.stop()
        if !outcome.installed {
            watcher.stop()
        }
        return outcome.installed
    }

    /// The next request starts another one.
    func couldNotStart(generation: UInt64) {
        lock.withLock { state in
            if state.generation == generation {
                state.isStarting = false
            }
        }
    }

    func isCurrent(generation: UInt64) -> Bool {
        lock.withLock { !$0.isShutDown && $0.generation == generation }
    }

    func stop() {
        let old = lock.withLock { state -> WorktreeFSEventsWatcher? in
            state.generation &+= 1
            state.watchedRootPath = nil
            let previous = state.watcher
            state.watcher = nil
            return previous
        }
        old?.stop()
    }

    func stopAndShutdown() {
        let old = lock.withLock { state -> WorktreeFSEventsWatcher? in
            state.isShutDown = true
            state.generation &+= 1
            state.watchedRootPath = nil
            let previous = state.watcher
            state.watcher = nil
            return previous
        }
        old?.stop()
    }
}

@MainActor
public enum WorkspaceResidency {
    case warm(WarmWorkspaceStack)
    case dehydrated(DehydratedWorkspaceState)
    case pendingRestore(PendingSessionRestoreState)
}

@MainActor
public final class WorkspaceSession {
    public let id: WorkspaceID
    public internal(set) var kind: WorkspaceKind

    public internal(set) var residency: WorkspaceResidency
    /// A folder is read in the background.
    var folderTree = FolderTree.unknown
    /// Whether the first file of the tree opens when it arrives, unless there is something else on the page by then.
    var awaitsFirstFile = false
    public internal(set) var activeFileURL: URL?
    public internal(set) var activeRelativePath: String?
    public internal(set) var gitBranch: String?
    public internal(set) var fallbackDocumentTitle: String
    public internal(set) var chromeMode: EditorChromeMode
    public internal(set) var isSidebarOutlineVisible: Bool
    public internal(set) var isFloatingOutlineVisible: Bool
    public internal(set) var symbols: [DocumentSymbol]
    public internal(set) var wordCount: Int
    public internal(set) var cursorCoordinates: CursorCoordinates
    public internal(set) var activeSymbolIndex: Int?
    public internal(set) var scratchDirty: Bool
    /// A note from before a crash. It is unsaved without any undo step that says so.
    var isRecoveredNote = false
    public internal(set) var untitledOriginFolder: URL?
    /// Where the reader was in the files that were open here before. A relaunch forgets all but the open one.
    fileprivate var placesByFile: [CanonicalFilePath: DocumentPlace] = [:]

    /// Whether `tryAgain` waits for the disk.
    fileprivate(set) var isBeingRead = false

    /// For the folder, or the file that was opened alone.
    internal let watcherBox = WorkspaceWatcherBox()
    /// For an open file of the folder that is reached through a link.
    internal let linkedFileWatcherBox = WorkspaceWatcherBox()

    public init(
        id: WorkspaceID = WorkspaceID(),
        kind: WorkspaceKind,
        residency: WorkspaceResidency,
        activeFileURL: URL? = nil,
        activeRelativePath: String? = nil,
        gitBranch: String? = nil,
        fallbackDocumentTitle: String = "Untitled",
        chromeMode: EditorChromeMode? = nil,
        isSidebarOutlineVisible: Bool = true,
        isFloatingOutlineVisible: Bool = false,
        symbols: [DocumentSymbol] = [],
        wordCount: Int = 0,
        cursorCoordinates: CursorCoordinates = CursorCoordinates(line: 1, column: 1),
        activeSymbolIndex: Int? = nil,
        scratchDirty: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.residency = residency
        self.activeFileURL = activeFileURL
        self.activeRelativePath = activeRelativePath
        self.gitBranch = gitBranch
        self.fallbackDocumentTitle = fallbackDocumentTitle.isEmpty ? "Untitled" : fallbackDocumentTitle
        self.chromeMode = chromeMode ?? kind.defaultChromeMode
        self.isSidebarOutlineVisible = isSidebarOutlineVisible
        self.isFloatingOutlineVisible = isFloatingOutlineVisible
        self.symbols = symbols
        self.wordCount = wordCount
        self.cursorCoordinates = cursorCoordinates
        self.activeSymbolIndex = activeSymbolIndex
        self.scratchDirty = scratchDirty
    }

    deinit {
        stopWatchingForGood()
    }

    nonisolated func stopWatchingForGood() {
        watcherBox.stopAndShutdown()
        linkedFileWatcherBox.stopAndShutdown()
    }

    public var workspaceRootURL: URL? {
        kind.workspaceRootURL
    }

    var name: String {
        switch kind {
        case .directory(let url), .standaloneFile(let url):
            return url.lastPathComponent
        case .scratch:
            return fallbackDocumentTitle
        }
    }

    public var isWarm: Bool {
        if case .warm = residency {
            return true
        }
        return false
    }

    public var isDehydrated: Bool {
        if case .dehydrated = residency {
            return true
        }
        return false
    }

    public var isPendingRestore: Bool {
        if case .pendingRestore = residency {
            return true
        }
        return false
    }

    public var warmStack: WarmWorkspaceStack? {
        if case .warm(let stack) = residency {
            return stack
        }
        return nil
    }

    public var dehydratedState: DehydratedWorkspaceState? {
        if case .dehydrated(let state) = residency {
            return state
        }
        return nil
    }

    public var pendingRestoreState: PendingSessionRestoreState? {
        if case .pendingRestore(let state) = residency {
            return state
        }
        return nil
    }

    public var missing: MissingPart? {
        pendingRestoreState?.missing
    }

    func setMissing(_ missing: MissingPart?) {
        if case .pendingRestore(var state) = residency {
            state.missing = missing
            residency = .pendingRestore(state)
            if case .workspace(let item) = missing {
                folderIsMissing(item)
            }
        }
    }

    /// Text that has a file is clean only when it is known to match that file.
    public var isDirty: Bool {
        switch residency {
        case .warm(let stack):
            if activeFileURL != nil {
                return stack.editorController.isDirty ?? true
            }
            return scratchDirty
        case .dehydrated(let state):
            if activeFileURL != nil {
                return state.detachedEditorController.isDirty ?? true
            }
            return state.scratchDirty
        case .pendingRestore:
            return false
        }
    }

    func rememberPlace() {
        if let activeFileURL, let editor = warmStack?.editorController {
            placesByFile[CanonicalFilePath(url: activeFileURL)] = editor.place
        }
    }

    var isBeingSaved: Bool {
        (warmStack?.unfinishedSaves ?? 0) > 0
    }

    /// Whether a new version of the file has to wait before it comes on the page. A running save to that file catches up
    /// when it ends. So does Save As, which is about the text on screen.
    fileprivate var isPageHeld: Bool {
        guard let warmStack, let activeFileURL else {
            return false
        }
        return warmStack.nextFile != nil || warmStack.filesBeingSaved.contains(activeFileURL)
    }

    /// Whether closing the document or replacing it now could lose something.
    var hasUnfinishedWork: Bool {
        isDirty || isBeingSaved
    }

    /// `nil` for a workspace that wasn't opened yet since the launch.
    var text: String? {
        switch residency {
        case .warm(let stack):
            return stack.editorController.textToKeep.fullString()
        case .dehydrated(let state):
            return state.gapBuffer.fullString()
        case .pendingRestore:
            return nil
        }
    }

    var holdsNoText: Bool {
        switch residency {
        case .warm(let stack):
            return stack.editorController.textView.galleyTextStorage.length == 0
        case .dehydrated(let state):
            return state.gapBuffer.byteCount == 0
        case .pendingRestore:
            return false
        }
    }

    public var hasConflict: Bool {
        switch residency {
        case .warm(let stack):
            return stack.editorController.bufferSyncState?.hasConflict ?? false
        case .dehydrated(let state):
            return state.bufferSyncState?.hasConflict ?? false
        case .pendingRestore:
            return false
        }
    }
}

public struct SessionRestoreOutcome: Sendable, Equatable {
    public let source: SessionLoadSource
    public let restoredWorkspaceIDs: [WorkspaceID]
    public let activeWorkspaceId: WorkspaceID?
    public let diagnostics: [SessionDiagnostic]

    public init(
        source: SessionLoadSource,
        restoredWorkspaceIDs: [WorkspaceID],
        activeWorkspaceId: WorkspaceID?,
        diagnostics: [SessionDiagnostic]
    ) {
        self.source = source
        self.restoredWorkspaceIDs = restoredWorkspaceIDs
        self.activeWorkspaceId = activeWorkspaceId
        self.diagnostics = diagnostics
    }
}

/// Puts a Workspace on screen. Without a stack there is no text to show, and `missing` says why.
public typealias WorkspaceMount = (WorkspaceSession, WarmWorkspaceStack?) -> Void

public enum WorkspaceCoordinatorError: Error, Sendable, Equatable {
    case workspaceNotFound(WorkspaceID)
    case workspaceIndexOutOfBounds(Int)
}

@MainActor
public final class WorkspaceCoordinator {
    public struct RehydrationPhaseTimings: Sendable {
        public var evictRecycleMs: Double = 0
        public var acquireShellMs: Double = 0
        public var gapBufferStringMs: Double = 0
        public var undoRehydrateMs: Double = 0
        public var mountAndLayoutMs: Double = 0
        public var scrollRestoreMs: Double = 0
    }

    public internal(set) var workspaces: [WorkspaceSession] = [] {
        didSet { sessionDidChange() }
    }
    public internal(set) var activeWorkspaceId: WorkspaceID? {
        didSet {
            if let activeWorkspaceId {
                recentlyUsed.removeAll { $0 == activeWorkspaceId }
                recentlyUsed.append(activeWorkspaceId)
            }
            sessionDidChange()
        }
    }
    /// The one used last comes last.
    private var recentlyUsed: [WorkspaceID] = []
    /// Off until the app says that this run may write the session file. Probes and tests never do.
    var keepsSession = false {
        didSet { sessionDidChange() }
    }
    private var isSessionWriteScheduled = false
    /// The one that was on screen when the session file was written.
    private var workspaceToOpen: WorkspaceID?
    public private(set) var lastSwitchMetrics: WorkspaceSwitchMetrics?
    internal private(set) var lastRehydrationTimings = RehydrationPhaseTimings()

    public let warmCache: WarmWorkspaceCache
    public let sessionStore: SessionStore
    private let sessionWriter: SessionWriter
    /// `nil` in a run that keeps no unsaved text, such as a probe.
    private(set) var recovery: RecoveryKeeper?
    public let documentIO: CoordinatedDocumentIO
    public let signposts: GalleySignposts
    public let autoWatchFiles: Bool

    public var onWorkspaceWatcherEvent: ((WorkspaceID, WorktreeWatcherEvent) -> Void)?
    public var onError: ((Error) -> Void)?
    /// `tryAgain` has an answer for the Workspace on screen.
    var onMissingWorkspaceRead: ((WorkspaceSession, WorkspaceContents) -> Void)?
    /// The folder of a recovered text isn't there.
    var onFolderMissing: ((WorkspaceSession) -> Void)?
    /// The open file has another name or folder now, and the same text.
    var onFileMoved: ((WorkspaceSession) -> Void)?
    var filesBeingLookedFor: Set<CanonicalFilePath> = []
    /// Where a save of this run has looked for what earlier ones left behind.
    private var foldersWithoutLeftovers: Set<CanonicalFilePath> = []
    var readContents: @Sendable (PersistedWorkspace, WorkspaceKind) -> WorkspaceContents = {
        WorkspaceContents.read($0, as: $1)
    }

    private let watcherStartupQueue = DispatchQueue(
        label: "com.galley.workspace.watcher-startup",
        qos: .userInitiated
    )

    public init(
        warmCapacity: Int = WarmWorkspaceCache.defaultWarmCapacity,
        sessionStore: SessionStore = SessionStore(),
        recoveryStore: RecoveryStore? = nil,
        documentIO: CoordinatedDocumentIO = CoordinatedDocumentIO(),
        signposts: GalleySignposts = .shared,
        autoWatchFiles: Bool = true
    ) {
        self.warmCache = WarmWorkspaceCache(capacity: warmCapacity)
        self.sessionStore = sessionStore
        self.sessionWriter = SessionWriter(store: sessionStore)
        self.documentIO = documentIO
        self.signposts = signposts
        self.autoWatchFiles = autoWatchFiles
        recovery = recoveryStore.map { RecoveryKeeper(store: $0, coordinator: self) }
        warmCache.shellPool.recovery = recovery
    }

    deinit {
        for workspace in workspaces {
            workspace.stopWatchingForGood()
        }
    }

    public var activeWorkspace: WorkspaceSession? {
        guard let activeWorkspaceId else {
            return nil
        }
        return workspaces.first(where: { $0.id == activeWorkspaceId })
    }

    public var activeWorkspaceIndex: Int? {
        guard let activeWorkspaceId else {
            return nil
        }
        return workspaces.firstIndex(where: { $0.id == activeWorkspaceId })
    }

    public func workspace(for id: WorkspaceID) -> WorkspaceSession? {
        workspaces.first(where: { $0.id == id })
    }

    public func workspace(atZeroBasedIndex index: Int) -> WorkspaceSession? {
        guard workspaces.indices.contains(index) else {
            return nil
        }
        return workspaces[index]
    }

    /// What the Workspace menu and the Command Palette call the Workspaces, in the order of the list. Two with the same
    /// name also say where they are.
    var titles: [String] {
        let names = workspaces.map(\.name)
        return zip(workspaces, names).map { workspace, name in
            var title = name
            if let path = workspace.kind.rootPath, names.filter({ $0 == name }).count > 1 {
                let folder = URL(fileURLWithPath: path).deletingLastPathComponent().path as NSString
                title += " — \(folder.abbreviatingWithTildeInPath)"
            }
            return workspace.isDirty ? "\(title) — Edited" : title
        }
    }

    public func findWorkspace(matchingCanonicalRootPath canonicalRootPath: String) -> WorkspaceSession? {
        workspaces.first {
            // The disk of a missing one may not answer. Its saved path has no links left to follow.
            if let pending = $0.pendingRestoreState, case .workspace = pending.missing {
                return pending.persisted.rootPath == canonicalRootPath
            }
            return $0.kind.canonicalRootPath == canonicalRootPath
        }
    }

    /// A folder that is already open keeps the file it shows, whatever `initialFileURL` says. The
    /// caller has to ask about unsaved edits before it replaces that file.
    @discardableResult
    public func openDirectoryWorkspace(
        at directoryURL: URL,
        initialFileURL: URL? = nil,
        allowsLargeFile: Bool = false,
        chromeMode: EditorChromeMode? = .technicalIDE,
        stageFrame: NSRect,
        reusableEmptyStack: WarmWorkspaceStack? = nil,
        mountAndLayout: WorkspaceMount
    ) throws -> (session: WorkspaceSession, metrics: WorkspaceSwitchMetrics, wasExisting: Bool) {
        let canonicalRootURL = try WorktreeWalker.readableRoot(directoryURL)
        let canonicalPath = CanonicalFilePath(url: canonicalRootURL).path

        if let existing = findWorkspace(matchingCanonicalRootPath: canonicalPath) {
            existing.setMissing(nil)
            let metrics = try selectWorkspace(
                id: existing.id,
                stageFrame: stageFrame,
                mountAndLayout: mountAndLayout
            )
            startWatching(existing)
            existing.gitBranch = StatusStripModel.readGitBranch(workspaceRootURL: canonicalRootURL)
            if let chromeMode, existing.chromeMode != chromeMode {
                existing.chromeMode = chromeMode
                if case .warm(let stack) = existing.residency {
                    stack.editorController.setChromeMode(chromeMode)
                    mountAndLayout(existing, stack)
                }
            }
            return (existing, metrics, true)
        }

        let signpostState = signposts.beginInterval(.workspaceSwitch)
        let startInstant = ContinuousClock.now
        defer { signposts.endInterval(.workspaceSwitch, signpostState) }

        let resolvedMode = chromeMode ?? .technicalIDE
        let (stack, evictedId, reusedShell) = acquireStackForNewWorkspace(
            chromeMode: resolvedMode,
            stageFrame: stageFrame,
            reusableEmptyStack: reusableEmptyStack
        )

        let session = WorkspaceSession(
            kind: .directory(rootURL: canonicalRootURL),
            residency: .warm(stack),
            gitBranch: StatusStripModel.readGitBranch(workspaceRootURL: canonicalRootURL),
            fallbackDocumentTitle: "Untitled",
            chromeMode: resolvedMode
        )

        do {
            if let initialFileURL {
                try loadFile(initialFileURL, allowsLargeFile: allowsLargeFile, into: session, stack: stack)
            } else if let readme = StartupTarget.readReadme(in: canonicalRootURL) {
                show(readme, in: session, stack: stack)
            } else {
                stack.editorController.loadDocument(text: "", stabilize: true)
                stack.undoController.bind(to: stack.editorController, resetHistory: true)
                refreshSessionMetadata(for: session, stack: stack)
                session.awaitsFirstFile = true
            }
        } catch {
            warmCache.shellPool.recycle(
                editorController: stack.editorController,
                lineNumberGutterView: stack.lineNumberGutterView,
                undoController: stack.undoController,
                preserveSharedDocumentIO: makeSharedDocumentIOGuard(
                    for: session.activeFileURL,
                    excluding: session.id
                )
            )
            throw error
        }

        workspaces.append(session)
        warmCache.insert(stack, for: session.id, isRehydration: false)
        activeWorkspaceId = session.id

        startWatching(session)

        mountAndLayout(session, stack)

        let metrics = WorkspaceSwitchMetrics(
            workspaceId: session.id,
            wasWarmHit: false,
            evictedWorkspaceId: evictedId,
            reusedPooledShell: reusedShell,
            durationMilliseconds: Self.milliseconds(since: startInstant)
        )
        lastSwitchMetrics = metrics
        return (session, metrics, false)
    }

    @discardableResult
    public func openStandaloneFileWorkspace(
        at fileURL: URL,
        allowsLargeFile: Bool = false,
        chromeMode: EditorChromeMode? = .monospaceWriter,
        stageFrame: NSRect,
        reusableEmptyStack: WarmWorkspaceStack? = nil,
        mountAndLayout: WorkspaceMount
    ) throws -> (session: WorkspaceSession, metrics: WorkspaceSwitchMetrics, wasExisting: Bool) {
        let standardizedURL = fileURL.standardizedFileURL
        let canonicalPath = CanonicalFilePath(url: standardizedURL).path

        if let existing = findWorkspace(matchingCanonicalRootPath: canonicalPath) {
            existing.setMissing(nil)
            let metrics = try selectWorkspace(
                id: existing.id,
                stageFrame: stageFrame,
                mountAndLayout: mountAndLayout
            )
            if let chromeMode, existing.chromeMode != chromeMode {
                existing.chromeMode = chromeMode
                if case .warm(let stack) = existing.residency {
                    stack.editorController.setChromeMode(chromeMode)
                    mountAndLayout(existing, stack)
                }
            }
            return (existing, metrics, true)
        }

        let signpostState = signposts.beginInterval(.workspaceSwitch)
        let startInstant = ContinuousClock.now
        defer { signposts.endInterval(.workspaceSwitch, signpostState) }

        let resolvedMode = chromeMode ?? .monospaceWriter
        let (stack, evictedId, reusedShell) = acquireStackForNewWorkspace(
            chromeMode: resolvedMode,
            stageFrame: stageFrame,
            reusableEmptyStack: reusableEmptyStack
        )

        let session = WorkspaceSession(
            kind: .standaloneFile(fileURL: standardizedURL),
            residency: .warm(stack),
            activeFileURL: standardizedURL,
            fallbackDocumentTitle: standardizedURL.lastPathComponent,
            chromeMode: resolvedMode
        )

        do {
            try loadFile(standardizedURL, allowsLargeFile: allowsLargeFile, into: session, stack: stack)
        } catch {
            warmCache.shellPool.recycle(
                editorController: stack.editorController,
                lineNumberGutterView: stack.lineNumberGutterView,
                undoController: stack.undoController,
                preserveSharedDocumentIO: makeSharedDocumentIOGuard(
                    for: standardizedURL,
                    excluding: session.id
                )
            )
            throw error
        }

        workspaces.append(session)
        warmCache.insert(stack, for: session.id, isRehydration: false)
        activeWorkspaceId = session.id

        startWatching(session)

        mountAndLayout(session, stack)

        let metrics = WorkspaceSwitchMetrics(
            workspaceId: session.id,
            wasWarmHit: false,
            evictedWorkspaceId: evictedId,
            reusedPooledShell: reusedShell,
            durationMilliseconds: Self.milliseconds(since: startInstant)
        )
        lastSwitchMetrics = metrics
        return (session, metrics, false)
    }

    @discardableResult
    public func openScratchWorkspace(
        text: String,
        metadata: DocumentMetadata = DocumentMetadata(),
        title: String = "Untitled",
        chromeMode: EditorChromeMode = .monospaceWriter,
        stageFrame: NSRect,
        reusableEmptyStack: WarmWorkspaceStack? = nil,
        mountAndLayout: WorkspaceMount
    ) -> (session: WorkspaceSession, metrics: WorkspaceSwitchMetrics) {
        let signpostState = signposts.beginInterval(.workspaceSwitch)
        let startInstant = ContinuousClock.now
        defer { signposts.endInterval(.workspaceSwitch, signpostState) }

        let (stack, evictedId, reusedShell) = acquireStackForNewWorkspace(
            chromeMode: chromeMode,
            stageFrame: stageFrame,
            reusableEmptyStack: reusableEmptyStack
        )

        stack.editorController.loadDocument(text: text, metadata: metadata, stabilize: true)
        stack.undoController.bind(to: stack.editorController, resetHistory: true)

        let session = WorkspaceSession(
            kind: .scratch,
            residency: .warm(stack),
            fallbackDocumentTitle: title.isEmpty ? "Untitled" : title,
            chromeMode: chromeMode,
            scratchDirty: false
        )
        refreshSessionMetadata(for: session, stack: stack)

        workspaces.append(session)
        warmCache.insert(stack, for: session.id, isRehydration: false)
        activeWorkspaceId = session.id

        mountAndLayout(session, stack)

        let metrics = WorkspaceSwitchMetrics(
            workspaceId: session.id,
            wasWarmHit: false,
            evictedWorkspaceId: evictedId,
            reusedPooledShell: reusedShell,
            durationMilliseconds: Self.milliseconds(since: startInstant)
        )
        lastSwitchMetrics = metrics
        return (session, metrics)
    }

    func adoptAsScratchWorkspace(_ stack: WarmWorkspaceStack, chromeMode: EditorChromeMode) -> WorkspaceSession {
        stack.undoController.bind(to: stack.editorController, resetHistory: false)
        let session = WorkspaceSession(kind: .scratch, residency: .warm(stack), chromeMode: chromeMode)
        workspaces.append(session)
        warmCache.insert(stack, for: session.id, isRehydration: false)
        activeWorkspaceId = session.id
        return session
    }

    /// A Workspace that can't be read becomes the active one all the same. One that was missing before is looked for again
    /// in the background.
    @discardableResult
    public func selectWorkspace(
        id: WorkspaceID,
        stageFrame: NSRect,
        mountAndLayout: WorkspaceMount
    ) throws -> WorkspaceSwitchMetrics {
        try selectWorkspace(id: id, contents: nil, stageFrame: stageFrame, mountAndLayout: mountAndLayout)
    }

    /// `contents` is what was read already for a Workspace that isn't in memory.
    private func selectWorkspace(
        id: WorkspaceID,
        contents: WorkspaceContents?,
        stageFrame: NSRect,
        mountAndLayout: WorkspaceMount
    ) throws -> WorkspaceSwitchMetrics {
        guard let target = workspace(for: id) else {
            throw WorkspaceCoordinatorError.workspaceNotFound(id)
        }

        let signpostState = signposts.beginInterval(.workspaceSwitch)
        let startInstant = ContinuousClock.now
        defer { signposts.endInterval(.workspaceSwitch, signpostState) }

        if activeWorkspaceId == id, case .warm = target.residency {
            _ = warmCache.touch(id)
            let metrics = WorkspaceSwitchMetrics(
                workspaceId: id,
                wasWarmHit: true,
                evictedWorkspaceId: nil,
                reusedPooledShell: false,
                durationMilliseconds: Self.milliseconds(since: startInstant)
            )
            lastSwitchMetrics = metrics
            return metrics
        }

        switch target.residency {
        case .warm(let stack):
            _ = warmCache.touch(id)
            activeWorkspaceId = id
            stack.editorController.keepingTextInPlace {
                mountAndLayout(target, stack)
            }
            stack.lineNumberGutterView.needsDisplay = true

            let metrics = WorkspaceSwitchMetrics(
                workspaceId: id,
                wasWarmHit: true,
                evictedWorkspaceId: nil,
                reusedPooledShell: false,
                durationMilliseconds: Self.milliseconds(since: startInstant)
            )
            lastSwitchMetrics = metrics
            return metrics

        case .dehydrated(let dehydratedState):
            let p0 = ContinuousClock.now
            let evictedId = evictLRUWorkspaceIfFull(excluding: id)
            let p1 = ContinuousClock.now
            let hotText = dehydratedState.gapBuffer.fullString()
            let p2 = ContinuousClock.now

            let editorController = dehydratedState.detachedEditorController
            let gutterView = dehydratedState.lineNumberGutterView
            warmCache.shellPool.reattachDehydratedShell(
                editorController: editorController,
                frame: stageFrame,
                chromeMode: dehydratedState.chromeMode,
                hotText: hotText
            )
            let p3 = ContinuousClock.now

            dehydratedState.undoController.bind(to: editorController, resetHistory: false)
            let p4 = ContinuousClock.now

            target.chromeMode = dehydratedState.chromeMode
            target.symbols = dehydratedState.symbols
            target.wordCount = dehydratedState.wordCount
            target.scratchDirty = dehydratedState.scratchDirty

            let stack = WarmWorkspaceStack(
                editorController: editorController,
                lineNumberGutterView: gutterView,
                undoController: dehydratedState.undoController
            )
            target.residency = .warm(stack)
            warmCache.insert(stack, for: id, isRehydration: true)
            openFirstFile(of: target)
            activeWorkspaceId = id

            var p5 = p4
            editorController.goBack(to: dehydratedState.place) {
                mountAndLayout(target, stack)
                p5 = .now
            }
            let p6 = ContinuousClock.now
            updateCursorMetadata(for: target, stack: stack)
            stack.lineNumberGutterView.needsDisplay = true

            if dehydratedState.needsExternalReloadEvaluation, let fileURL = target.activeFileURL {
                let io = documentIO
                if let inMemoryState = editorController.bufferSyncState {
                    io.registerBuffer(url: fileURL, state: inMemoryState)
                }
                Task { @MainActor [weak self] in
                    guard let self, let evaluated = try? await io.evaluateExternalChange(at: fileURL) else {
                        return
                    }
                    self.handleWatcherEvent(
                        .documentReloaded(
                            url: fileURL,
                            outcome: evaluated.outcome,
                            state: evaluated.state
                        ),
                        forWorkspaceId: id
                    )
                }
            }

            lastRehydrationTimings = RehydrationPhaseTimings(
                evictRecycleMs: Self.milliseconds(from: p0, to: p1),
                acquireShellMs: Self.milliseconds(from: p2, to: p3),
                gapBufferStringMs: Self.milliseconds(from: p1, to: p2),
                undoRehydrateMs: Self.milliseconds(from: p3, to: p4),
                mountAndLayoutMs: Self.milliseconds(from: p4, to: p5),
                scrollRestoreMs: Self.milliseconds(from: p5, to: p6)
            )

            let metrics = WorkspaceSwitchMetrics(
                workspaceId: id,
                wasWarmHit: false,
                evictedWorkspaceId: evictedId,
                reusedPooledShell: true,
                durationMilliseconds: Self.milliseconds(since: startInstant)
            )
            lastSwitchMetrics = metrics
            return metrics

        case .pendingRestore(let pending):
            activeWorkspaceId = id
            let opened: (evictedId: WorkspaceID?, reusedShell: Bool)
            if pending.missing == nil {
                opened = show(
                    contents ?? readContents(pending.persisted, target.kind),
                    in: target,
                    stageFrame: stageFrame,
                    mountAndLayout: mountAndLayout
                )
            } else {
                opened = (nil, false)
                mountAndLayout(target, nil)
                tryAgain(target)
            }

            let metrics = WorkspaceSwitchMetrics(
                workspaceId: id,
                wasWarmHit: false,
                evictedWorkspaceId: opened.evictedId,
                reusedPooledShell: opened.reusedShell,
                durationMilliseconds: Self.milliseconds(since: startInstant)
            )
            lastSwitchMetrics = metrics
            return metrics
        }
    }

    /// Looks for a missing Workspace once more, away from the main thread, because its disk may take long to answer.
    func tryAgain(_ session: WorkspaceSession, allowsLargeFile: Bool = false) {
        // The answer that is on its way doesn't have the permission.
        guard let pending = session.pendingRestoreState, pending.missing != nil, !session.isBeingRead || allowsLargeFile else {
            return
        }
        session.isBeingRead = true
        let kind = session.kind
        var readContents = readContents
        if allowsLargeFile {
            readContents = { WorkspaceContents.read($0, as: $1, allowsLargeFile: true) }
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self, readContents] in
            let contents = readContents(pending.persisted, kind)
            DispatchQueue.main.async { [weak self] in
                session.isBeingRead = false
                // Meanwhile the user can have closed it, or opened another file in it.
                guard let self, session.pendingRestoreState == pending, self.workspace(for: session.id) === session else {
                    return
                }
                if session.id == self.activeWorkspaceId {
                    self.onMissingWorkspaceRead?(session, contents)
                } else {
                    session.setMissing(contents.missing)
                }
            }
        }
    }

    /// Everything that was read for a Workspace but the text.
    private func takeOver(_ contents: WorkspaceContents, in session: WorkspaceSession) {
        if session.kind != contents.kind {
            session.kind = contents.kind
            session.chromeMode = contents.kind.defaultChromeMode
            session.watcherBox.stop()
            session.folderTree = .unknown
        }
        session.gitBranch = contents.gitBranch
        session.setMissing(contents.missing)

        if case .workspace = contents.missing {
            return
        }
        startWatching(session)
    }

    /// Reads a missing folder again after a save into it. Returns whether its tree can be shown.
    func bringBackFolder(_ session: WorkspaceSession) -> Bool {
        guard let pending = session.pendingRestoreState, case .workspace = pending.missing else {
            return true
        }
        let contents = readContents(pending.persisted, session.kind)
        if case .workspace = contents.missing {
            return false
        }
        takeOver(contents, in: session)
        return true
    }

    /// Mounts what was read for a Workspace that isn't in memory, or only the session when something is missing.
    @discardableResult
    func show(
        _ contents: WorkspaceContents,
        in session: WorkspaceSession,
        stageFrame: NSRect,
        mountAndLayout: WorkspaceMount
    ) -> (evictedId: WorkspaceID?, reusedShell: Bool) {
        guard case .pendingRestore(let pending) = session.residency else {
            return (nil, false)
        }
        takeOver(contents, in: session)
        guard contents.missing == nil else {
            mountAndLayout(session, nil)
            return (nil, false)
        }

        let evictedId = evictLRUWorkspaceIfFull(excluding: session.id)
        let (editorController, gutterView, reusedShell) = warmCache.shellPool.acquire(
            frame: stageFrame,
            chromeMode: session.chromeMode,
            documentIO: documentIO
        )
        let stack = WarmWorkspaceStack(
            editorController: editorController,
            lineNumberGutterView: gutterView,
            undoController: WorkspaceUndoController()
        )
        var savedFile: PersistedActiveFile?
        var place: DocumentPlace?
        if let file = contents.file {
            show(file, in: session, stack: stack)
            let path = CanonicalFilePath(url: file.url)
            savedFile = pending.persisted.activeFile.flatMap { CanonicalFilePath(url: $0.url) == path ? $0 : nil }
            place = savedFile?.place ?? session.placesByFile[path]
        } else {
            showNoFile(in: session, stack: stack)
            session.awaitsFirstFile = true
        }

        session.residency = .warm(stack)
        warmCache.insert(stack, for: session.id, isRehydration: true)
        openFirstFile(of: session)
        sessionDidChange()

        editorController.goBack(to: place) {
            mountAndLayout(session, stack)
        }
        if let savedFile, savedFile.place == nil {
            editorController.restore(verticalScrollOffset: savedFile.verticalScrollOffset)
        }
        updateCursorMetadata(for: session, stack: stack)
        stack.lineNumberGutterView.needsDisplay = true
        return (evictedId, reusedShell)
    }

    @discardableResult
    public func selectWorkspace(
        atZeroBasedIndex index: Int,
        stageFrame: NSRect,
        mountAndLayout: WorkspaceMount
    ) throws -> WorkspaceSwitchMetrics {
        guard let target = workspace(atZeroBasedIndex: index) else {
            throw WorkspaceCoordinatorError.workspaceIndexOutOfBounds(index)
        }
        return try selectWorkspace(
            id: target.id,
            stageFrame: stageFrame,
            mountAndLayout: mountAndLayout
        )
    }

    @discardableResult
    public func selectPreviousWorkspace(
        stageFrame: NSRect,
        mountAndLayout: WorkspaceMount
    ) throws -> WorkspaceSwitchMetrics? {
        guard workspaces.count >= 2 else {
            return nil
        }
        let currentIndex = activeWorkspaceIndex ?? 0
        let previousIndex = (currentIndex - 1 + workspaces.count) % workspaces.count
        return try selectWorkspace(
            atZeroBasedIndex: previousIndex,
            stageFrame: stageFrame,
            mountAndLayout: mountAndLayout
        )
    }

    @discardableResult
    public func selectNextWorkspace(
        stageFrame: NSRect,
        mountAndLayout: WorkspaceMount
    ) throws -> WorkspaceSwitchMetrics? {
        guard workspaces.count >= 2 else {
            return nil
        }
        let currentIndex = activeWorkspaceIndex ?? 0
        let nextIndex = (currentIndex + 1) % workspaces.count
        return try selectWorkspace(
            atZeroBasedIndex: nextIndex,
            stageFrame: stageFrame,
            mountAndLayout: mountAndLayout
        )
    }

    @discardableResult
    public func closeWorkspace(
        id: WorkspaceID,
        stageFrame: NSRect,
        mountAndLayout: WorkspaceMount,
        onEmptyWorkspaces: () -> Void
    ) throws -> WorkspaceSession? {
        guard let index = workspaces.firstIndex(where: { $0.id == id }) else {
            return nil
        }

        let closing = workspaces.remove(at: index)
        recentlyUsed.removeAll { $0 == id }
        closing.stopWatchingForGood()
        releaseEditor(of: closing)

        guard activeWorkspaceId == id else {
            return closing
        }

        if workspaces.isEmpty {
            activeWorkspaceId = nil
            onEmptyWorkspaces()
            return closing
        }

        activeWorkspaceId = nil
        let (next, contents) = workspaceToShow(afterClosingAt: index)
        _ = try selectWorkspace(
            id: next.id,
            contents: contents,
            stageFrame: stageFrame,
            mountAndLayout: mountAndLayout
        )
        return closing
    }

    /// The one used last that can be read. Then the first folder that only misses its open file, and then the first of the
    /// missing ones. Those that weren't used since the launch come after the others, the nearest in the list first.
    private func workspaceToShow(afterClosingAt index: Int) -> (WorkspaceSession, WorkspaceContents?) {
        let used = recentlyUsed.reversed().compactMap(workspace(for:))
        let unused = (workspaces[index...] + workspaces[..<index].reversed()).filter { !recentlyUsed.contains($0.id) }
        var folderWithoutItsFile: (WorkspaceSession, WorkspaceContents?)?
        for candidate in used + unused {
            guard let pending = candidate.pendingRestoreState else {
                return (candidate, nil)
            }
            // One that is known to miss something isn't read here. `selectWorkspace` looks for it again.
            let contents = pending.missing == nil ? readContents(pending.persisted, candidate.kind) : nil
            switch pending.missing ?? contents?.missing {
            case nil:
                return (candidate, contents)
            case .openFile:
                folderWithoutItsFile = folderWithoutItsFile ?? (candidate, contents)
            case .workspace:
                candidate.setMissing(contents?.missing ?? pending.missing)
            }
        }
        return folderWithoutItsFile ?? (workspaces[0], nil)
    }

    func releaseEditor(of session: WorkspaceSession) {
        let stack: WarmWorkspaceStack
        let wasDetached: Bool
        if let warmStack = warmCache.remove(session.id) {
            stack = warmStack
            wasDetached = false
        } else if case .dehydrated(let state) = session.residency {
            stack = WarmWorkspaceStack(
                editorController: state.detachedEditorController,
                lineNumberGutterView: state.lineNumberGutterView,
                undoController: state.undoController
            )
            wasDetached = true
        } else {
            return
        }
        let sharedGuard = makeSharedDocumentIOGuard(for: session.activeFileURL, excluding: session.id)
        warmCache.shellPool.recycle(
            editorController: stack.editorController,
            lineNumberGutterView: stack.lineNumberGutterView,
            undoController: stack.undoController,
            wasDetached: wasDetached,
            preserveSharedDocumentIO: sharedGuard
        )
        if sharedGuard == nil, let fileURL = session.activeFileURL {
            documentIO.unregisterBuffer(url: fileURL)
        }
    }

    @discardableResult
    public func closeActiveWorkspace(
        stageFrame: NSRect,
        mountAndLayout: WorkspaceMount,
        onEmptyWorkspaces: () -> Void
    ) throws -> WorkspaceSession? {
        guard let activeWorkspaceId else {
            return nil
        }
        return try closeWorkspace(
            id: activeWorkspaceId,
            stageFrame: stageFrame,
            mountAndLayout: mountAndLayout,
            onEmptyWorkspaces: onEmptyWorkspaces
        )
    }

    /// What isn't in memory was saved with canonical paths before, and its disk may not answer.
    private var savedBefore: Set<WorkspaceID> {
        Set(workspaces.filter(\.isPendingRestore).map(\.id))
    }

    /// Asks the disk about nothing. `withCanonicalPaths` does that, away from the main thread.
    private func sessionSnapshot() -> SessionSnapshot {
        var persistedWorkspaces: [PersistedWorkspace] = []
        persistedWorkspaces.reserveCapacity(workspaces.count)

        for workspace in workspaces {
            if case .pendingRestore(let pending) = workspace.residency {
                persistedWorkspaces.append(pending.persisted)
                continue
            }
            guard workspace.kind.isPersistable,
                  let rootPath = workspace.kind.rootPath
            else {
                continue
            }

            let persistedActiveFile: PersistedActiveFile?
            switch workspace.residency {
            case .warm(let stack):
                persistedActiveFile = workspace.activeFileURL.flatMap {
                    PersistedActiveFile(
                        path: $0.path(percentEncoded: false),
                        verticalScrollOffset: stack.editorController.verticalScrollOffset,
                        place: stack.editorController.place
                    )
                }

            case .dehydrated(let state):
                persistedActiveFile = workspace.activeFileURL.flatMap {
                    PersistedActiveFile(
                        path: $0.path(percentEncoded: false),
                        verticalScrollOffset: state.verticalScrollOffset,
                        place: state.place
                    )
                }

            case .pendingRestore:
                continue
            }

            if let entry = PersistedWorkspace(
                id: workspace.id,
                rootPath: rootPath,
                activeFile: persistedActiveFile
            ) {
                persistedWorkspaces.append(entry)
            }
        }

        let resolvedActiveId: WorkspaceID?
        if let activeWorkspaceId,
           persistedWorkspaces.contains(where: { $0.id == activeWorkspaceId })
        {
            resolvedActiveId = activeWorkspaceId
        } else {
            resolvedActiveId = persistedWorkspaces.first?.id
        }

        return SessionSnapshot(
            workspaces: persistedWorkspaces,
            activeWorkspaceId: resolvedActiveId
        )
    }

    /// Writes the session file soon, and once for all that changes in the same event.
    func sessionDidChange() {
        recovery?.updateSoon()
        guard keepsSession, !isSessionWriteScheduled else {
            return
        }
        isSessionWriteScheduled = true
        DispatchQueue.main.async { [self] in
            isSessionWriteScheduled = false
            if keepsSession {
                let snapshot = sessionSnapshot()
                let savedBefore = savedBefore
                sessionWriter.save { snapshot.withCanonicalPaths(except: savedBefore) }
            }
        }
    }

    /// Returns when the session is on the disk.
    @discardableResult
    public func saveSession() throws -> SessionSnapshot {
        let snapshot = sessionSnapshot()
        let savedBefore = savedBefore
        return try sessionWriter.saveAndWait { snapshot.withCanonicalPaths(except: savedBefore) }
    }

    @discardableResult
    public func restoreSession(
        stageFrame: NSRect,
        mountAndLayout: WorkspaceMount
    ) throws -> SessionRestoreOutcome {
        let loadResult = listSession()
        try openWhatWasOpen(stageFrame: stageFrame, mountAndLayout: mountAndLayout)
        return SessionRestoreOutcome(
            source: loadResult.source,
            restoredWorkspaceIDs: workspaces.map(\.id),
            activeWorkspaceId: activeWorkspaceId,
            diagnostics: loadResult.diagnostics
        )
    }

    /// Lists the Workspaces of the session file and opens none.
    @discardableResult
    func listSession() -> SessionLoadResult {
        let loadResult = sessionStore.load()
        let snapshot = loadResult.snapshot
        guard !snapshot.workspaces.isEmpty else {
            return loadResult
        }

        shutdownWorkspacesOnly()

        // The list is the user's, so whatever can't be read stays in it. Nobody asks the disk before a Workspace is shown.
        var seenPaths = Set<String>()

        for persisted in snapshot.workspaces where seenPaths.insert(persisted.rootPath).inserted {
            let kind = persisted.kind
            let activeFileURL = persisted.activeFile?.url
            let fallbackTitle = activeFileURL?.lastPathComponent ?? (persisted.rootPath as NSString).lastPathComponent

            let session = WorkspaceSession(
                id: persisted.id,
                kind: kind,
                residency: .pendingRestore(PendingSessionRestoreState(persisted: persisted)),
                activeFileURL: activeFileURL,
                fallbackDocumentTitle: fallbackTitle,
                chromeMode: kind.defaultChromeMode,
                isSidebarOutlineVisible: true,
                isFloatingOutlineVisible: false
            )
            workspaces.append(session)
        }

        workspaceToOpen = snapshot.activeWorkspaceId.flatMap(workspace(for:))?.id ?? workspaces[0].id
        return loadResult
    }

    /// Unsaved text from before a crash comes first, and is all loaded, so that a quit asks about it.
    func openWhatWasOpen(stageFrame: NSRect, mountAndLayout: WorkspaceMount) throws {
        let recovered = openRecoveredText(stageFrame: stageFrame)
        if let id = recovered?.id ?? workspaceToOpen, workspace(for: id) != nil {
            _ = try selectWorkspace(id: id, stageFrame: stageFrame, mountAndLayout: mountAndLayout)
        }
    }

    /// Also waits for the first tree of every folder, and puts it in the window.
    public func waitForPendingWatcherStartups() {
        watcherStartupQueue.sync {}
        for session in workspaces where session.worktreeSnapshot == nil {
            if let root = session.workspaceRootURL,
               let tree = session.watcherBox.watcher(of: CanonicalFilePath(url: root))?.waitForTree()
            {
                handleWatcherEvent(.worktreeUpdated(snapshot: tree, changedPaths: []), forWorkspaceId: session.id)
            }
        }
    }

    public func stopAllWatchers() {
        for workspace in workspaces {
            workspace.watcherBox.stop()
            workspace.linkedFileWatcherBox.stop()
            if workspace.isReadingTree {
                workspace.folderTree = .unknown
            }
        }
    }

    public func shutdown() {
        // The list that is empty from here on is not what the user left open.
        keepsSession = false
        shutdownWorkspacesOnly()
        warmCache.shellPool.drainForShutdown()
    }

    private func shutdownWorkspacesOnly() {
        let warmEntries = warmCache.removeAll()
        var recycledIds = Set<WorkspaceID>()
        recycledIds.reserveCapacity(warmEntries.count)
        for (id, stack) in warmEntries {
            recycledIds.insert(id)
            warmCache.shellPool.recycle(
                editorController: stack.editorController,
                lineNumberGutterView: stack.lineNumberGutterView,
                undoController: stack.undoController,
                wasDetached: false,
                preserveSharedDocumentIO: nil
            )
        }
        for workspace in workspaces {
            workspace.stopWatchingForGood()
            if !recycledIds.contains(workspace.id),
               case .dehydrated(let state) = workspace.residency
            {
                warmCache.shellPool.recycle(
                    editorController: state.detachedEditorController,
                    lineNumberGutterView: state.lineNumberGutterView,
                    undoController: state.undoController,
                    wasDetached: true,
                    preserveSharedDocumentIO: nil
                )
            }
            if let fileURL = workspace.activeFileURL {
                documentIO.unregisterBuffer(url: fileURL)
            }
        }
        workspaces.removeAll(keepingCapacity: false)
        activeWorkspaceId = nil
    }

    func acquireStackForNewWorkspace(
        chromeMode: EditorChromeMode,
        stageFrame: NSRect,
        reusableEmptyStack: WarmWorkspaceStack?
    ) -> (stack: WarmWorkspaceStack, evictedId: WorkspaceID?, reusedShell: Bool) {
        if let reusableEmptyStack {
            reusableEmptyStack.editorController.setChromeMode(chromeMode)
            reusableEmptyStack.editorController.textView.applyTheme(
                GalleyEditorTheme.theme(for: chromeMode)
            )
            reusableEmptyStack.editorController.scrollView.backgroundColor =
                GalleyEditorTheme.theme(for: chromeMode).canvasColor
            return (reusableEmptyStack, nil, false)
        }

        let evictedId = evictLRUWorkspaceIfFull(excluding: nil)
        let (editorController, gutterView, reusedShell) = warmCache.shellPool.acquire(
            frame: stageFrame,
            chromeMode: chromeMode,
            documentIO: documentIO
        )
        let stack = WarmWorkspaceStack(
            editorController: editorController,
            lineNumberGutterView: gutterView,
            undoController: WorkspaceUndoController()
        )
        return (stack, evictedId, reusedShell)
    }

    private func evictLRUWorkspaceIfFull(excluding protectedId: WorkspaceID?) -> WorkspaceID? {
        var lastEvictedId: WorkspaceID?
        // Documents that are being saved can take the cache over its limit for a while.
        while let (evictedId, evictedStack) = warmCache.popLRUIfFull(excluding: protectedId) {
            if let evictedSession = workspace(for: evictedId) {
                dehydrate(session: evictedSession, stack: evictedStack)
            } else {
                warmCache.shellPool.recycle(
                    editorController: evictedStack.editorController,
                    lineNumberGutterView: evictedStack.lineNumberGutterView,
                    undoController: evictedStack.undoController,
                    preserveSharedDocumentIO: nil
                )
            }
            lastEvictedId = evictedId
        }
        return lastEvictedId
    }

    private func dehydrate(session: WorkspaceSession, stack: WarmWorkspaceStack) {
        stack.undoController.flushOpenGroup()

        let editor = stack.editorController
        editor.textView.removePrediction()
        let engine = editor.documentState.engine
        let place = editor.place
        let verticalScrollOffset = editor.verticalScrollOffset

        warmCache.shellPool.detachForDehydration(
            editorController: editor,
            lineNumberGutterView: stack.lineNumberGutterView,
            undoController: stack.undoController
        )

        let dehydrated = DehydratedWorkspaceState(
            detachedEditorController: editor,
            lineNumberGutterView: stack.lineNumberGutterView,
            gapBuffer: engine.buffer,
            metadata: editor.documentState.metadata,
            symbols: session.symbols,
            wordCount: session.wordCount,
            bufferSyncState: editor.bufferSyncState,
            conflictBannerState: editor.conflictBannerState,
            place: place,
            verticalScrollOffset: verticalScrollOffset,
            chromeMode: session.chromeMode,
            scratchDirty: session.scratchDirty,
            undoController: stack.undoController,
            needsExternalReloadEvaluation: false
        )

        session.residency = .dehydrated(dehydrated)
    }

    /// Goes back to where the reader was when `fileURL` was last open in this workspace.
    func openFile(
        _ fileURL: URL,
        allowsLargeFile: Bool = false,
        in session: WorkspaceSession,
        stack: WarmWorkspaceStack
    ) throws {
        session.rememberPlace()
        try loadFile(fileURL, allowsLargeFile: allowsLargeFile, into: session, stack: stack)
        stack.editorController.goBack(to: session.placesByFile[CanonicalFilePath(url: fileURL)])
        updateCursorMetadata(for: session, stack: stack)
        sessionDidChange()
    }

    /// Opens a file of a folder that has another file missing.
    func openFile(
        _ fileURL: URL,
        allowsLargeFile: Bool = false,
        inPlaceOfMissingFileIn session: WorkspaceSession,
        stageFrame: NSRect,
        mountAndLayout: WorkspaceMount
    ) throws {
        let file = try GalleyEditorController.read(fileURL, allowsLargeFile: allowsLargeFile)
        if let missingFile = session.pendingRestoreState?.persisted.activeFile {
            session.placesByFile[CanonicalFilePath(path: missingFile.path)] = missingFile.place
        }
        let contents = WorkspaceContents(
            kind: session.kind,
            gitBranch: session.gitBranch,
            file: file
        )
        show(contents, in: session, stageFrame: stageFrame, mountAndLayout: mountAndLayout)
    }

    internal func loadFile(
        _ fileURL: URL,
        allowsLargeFile: Bool = false,
        into session: WorkspaceSession,
        stack: WarmWorkspaceStack
    ) throws {
        show(try GalleyEditorController.read(fileURL, allowsLargeFile: allowsLargeFile), in: session, stack: stack)
    }

    /// A folder can be open without a file.
    func showNoFile(in session: WorkspaceSession, stack: WarmWorkspaceStack) {
        let sharedGuard = makeSharedDocumentIOGuard(for: session.activeFileURL, excluding: session.id)
        stack.editorController.loadDocument(text: "", stabilize: true)
        sharedGuard?()
        session.activeFileURL = nil
        session.activeRelativePath = nil
        session.fallbackDocumentTitle = "Untitled"
        session.scratchDirty = false
        session.awaitsFirstFile = false
        stack.undoController.bind(to: stack.editorController, resetHistory: true)
        refreshSessionMetadata(for: session, stack: stack)
        watchOpenFile(of: session)
        sessionDidChange()
    }

    private func show(_ file: DocumentSnapshot, in session: WorkspaceSession, stack: WarmWorkspaceStack) {
        let previousURL = session.activeFileURL
        let sharedGuard = makeSharedDocumentIOGuard(for: previousURL, excluding: session.id)
        stack.editorController.load(file)
        sharedGuard?()

        let standardized = file.url.standardizedFileURL
        session.activeFileURL = standardized
        session.fallbackDocumentTitle = standardized.lastPathComponent
        session.scratchDirty = false
        session.awaitsFirstFile = false
        if let rootURL = session.workspaceRootURL {
            session.activeRelativePath = Self.relativePath(for: standardized, under: rootURL)
        } else {
            session.activeRelativePath = nil
        }

        stack.undoController.bind(to: stack.editorController, resetHistory: true)
        refreshSessionMetadata(for: session, stack: stack)
        watchOpenFile(of: session)
    }

    func refreshSessionMetadata(
        for session: WorkspaceSession,
        stack: WarmWorkspaceStack
    ) {
        let engine = stack.editorController.documentState.engine
        session.wordCount = WordCounter.countWords(in: engine.buffer)
        session.symbols = DocumentSymbolExtractor.extract(from: engine)
        updateCursorMetadata(for: session, stack: stack)
    }

    private func updateCursorMetadata(
        for session: WorkspaceSession,
        stack: WarmWorkspaceStack
    ) {
        let bridge = stack.editorController.documentState.engine.bridge
        let caret = stack.editorController.textView.selectedRange().location
        let cursor = CursorCoordinates.compute(utf16Offset: caret, bridge: bridge)
        session.cursorCoordinates = cursor
        session.activeSymbolIndex = OutlinePopoverModel.activeIndex(
            forLine: cursor.line - 1,
            in: session.symbols
        )
    }

    /// Decides again what to watch, because the file and the links on the way to it can be elsewhere now. The watcher of
    /// its folder is enough for a file without such links.
    func watchOpenFile(of session: WorkspaceSession) {
        guard autoWatchFiles, let fileURL = session.activeFileURL else {
            session.linkedFileWatcherBox.stop()
            return
        }
        let links = WorktreeFSEventsWatcher.links(on: fileURL)
        if session.workspaceRootURL == nil {
            startWatching(fileURL, readsTree: false, links: links, in: session.watcherBox, for: session.id)
        } else if links.isEmpty {
            session.linkedFileWatcherBox.stop()
        } else {
            startWatching(fileURL, readsTree: false, links: links, in: session.linkedFileWatcherBox, for: session.id)
        }
    }

    /// What is known about a file belongs to its real path. When a link leads to another file now, this Workspace needs
    /// that of the other one, and any other that shows the file from before keeps its own.
    private func followLink(of session: WorkspaceSession) {
        guard let fileURL = session.activeFileURL, let state = session.editorInMemory?.bufferSyncState else {
            return
        }
        let box = session.workspaceRootURL == nil ? session.watcherBox : session.linkedFileWatcherBox
        // Another Workspace can already show the file the link leads to now, so go by the URL this one was opened with.
        let opened = documentIO.trackedBuffers().first { $0.url.standardizedFileURL == fileURL.standardizedFileURL }
        let now = CanonicalFilePath(url: fileURL)
        let before: CanonicalFilePath = box.rootPath ?? opened?.canonicalPath ?? now
        guard before != now else {
            return
        }
        if let keepForOthers = makeSharedDocumentIOGuard(for: before, excluding: session.id) {
            keepForOthers()
        } else {
            documentIO.unregisterBuffer(at: before)
        }
        if documentIO.syncState(for: fileURL) == nil {
            documentIO.registerBuffer(url: fileURL, state: state)
        }
        watchOpenFile(of: session)
        readAgain(session)
    }

    func startWatching(
        _ rootURL: URL,
        readsTree: Bool,
        links: [String] = [],
        in watcherBox: WorkspaceWatcherBox,
        for workspaceId: WorkspaceID
    ) {
        guard let generation = watcherBox.beginGeneration(for: CanonicalFilePath(url: rootURL), links: links) else {
            return
        }
        let io = documentIO
        let watchesChanges = autoWatchFiles
        let report: @Sendable (any Error) -> Void = { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self, watcherBox.isCurrent(generation: generation) else {
                    return
                }
                self.onError?(error)
            }
        }

        watcherStartupQueue.async { [weak self] in
            guard watcherBox.isCurrent(generation: generation) else {
                return
            }
            do {
                let watcher = try WorktreeFSEventsWatcher(
                    rootURL: rootURL,
                    readsTree: readsTree,
                    documentIO: io,
                    deliveryQueue: .main
                ) { [weak self] event in
                    MainActor.assumeIsolated {
                        self?.handleWatcherEvent(event, forWorkspaceId: workspaceId)
                    }
                }
                guard watcherBox.isCurrent(generation: generation) else {
                    return
                }
                do {
                    try watcher.start(watchesChanges: watchesChanges)
                } catch where readsTree {
                    // The files are shown anyway, but their changes go unnoticed.
                    try watcher.start(watchesChanges: false)
                    report(error)
                }
                _ = watcherBox.installIfCurrent(watcher, generation: generation)
            } catch {
                watcherBox.couldNotStart(generation: generation)
                report(error)
            }
        }
    }

    func handleWatcherEvent(
        _ event: WorktreeWatcherEvent,
        forWorkspaceId workspaceId: WorkspaceID
    ) {
        guard let session = workspace(for: workspaceId) else {
            return
        }

        switch event {
        case .worktreeUpdated(let snapshot, _):
            take(snapshot, in: session)

        case .treeUnreadable(let error):
            if session.worktreeSnapshot == nil, let rootURL = session.workspaceRootURL {
                session.folderTree = .unreadable(
                    UnavailableItem(error) ?? UnavailableItem(path: rootURL.path, reason: .unknown)
                )
            }

        case .documentReloaded where session.editorInMemory?.isFileMissing == true || session.isPageHeld:
            // `catchUp` compares the whole text, and runs again when a save ends.
            break

        case .documentReloaded(_, .conflictDetected, _) where !session.isDirty:
            // The unsaved edits are those of another workspace that shows the same file.
            break

        case .documentReloaded, .documentMissing, .linkChanged, .watcherError:
            session.warmStack?.editorController.handleWatcherEvent(event)
        }

        switch event {
        case .documentReloaded(let url, _, _):
            catchUp(on: url)
            followLink(of: session)
            watchOpenFile(of: session)
        case .linkChanged:
            followLink(of: session)
        case .documentMissing(let url):
            lookForFile(at: url)
        case .worktreeUpdated, .treeUnreadable, .watcherError:
            break
        }
        onWorkspaceWatcherEvent?(workspaceId, event)
    }

    /// Brings every workspace that shows `fileURL` to the version `documentIO` knows. They all share
    /// that knowledge, and only the first watcher to look at a changed file is told what is new.
    func catchUp(on fileURL: URL) {
        let path = CanonicalFilePath(url: fileURL)
        for session in workspaces where !session.isPendingRestore
            && session.activeFileURL.map(CanonicalFilePath.init(url:)) == path
        {
            catchUp(session)
        }
    }

    func catchUp(_ session: WorkspaceSession) {
        switch session.residency {
        case .warm(let stack):
            guard let fileURL = session.activeFileURL else {
                return
            }
            let isMissing = stack.editorController.isFileMissing
            let newest = documentIO.syncState(for: fileURL)?.knownDiskSHA256
            guard isMissing || newest != nil && newest != stack.editorController.bufferSyncState?.knownDiskSHA256 else {
                return
            }
            Task { @MainActor in
                var snapshot: DocumentSnapshot?
                var isNotShown = false
                do {
                    snapshot = try await documentIO.loadFinishedFile(url: fileURL)
                } catch {
                    isNotShown = (error as? CoordinatedDocumentIOError)?.isAboutContent == true
                }
                guard let stack = session.warmStack else {
                    catchUp(session)
                    return
                }
                guard !session.isPageHeld else {
                    return
                }
                if let snapshot {
                    stack.editorController.showVersionOnDisk(snapshot)
                } else if isNotShown {
                    stack.editorController.fileCameBack()
                    stack.editorController.lookForNewerVersion()
                }
            }
        case .dehydrated(var state):
            state.detachedEditorController.fileCameBack()
            state.needsExternalReloadEvaluation = true
            session.residency = .dehydrated(state)
        case .pendingRestore:
            break
        }
    }

    func makeSharedDocumentIOGuard(
        for fileURL: URL?,
        excluding excludedWorkspaceId: WorkspaceID
    ) -> (() -> Void)? {
        fileURL.flatMap { makeSharedDocumentIOGuard(for: CanonicalFilePath(url: $0), excluding: excludedWorkspaceId) }
    }

    private func makeSharedDocumentIOGuard(
        for canonical: CanonicalFilePath,
        excluding excludedWorkspaceId: WorkspaceID
    ) -> (() -> Void)? {
        for other in workspaces where other.id != excludedWorkspaceId && !other.isPendingRestore {
            guard let otherURL = other.activeFileURL,
                  CanonicalFilePath(url: otherURL) == canonical
            else {
                continue
            }
            let preservedState: BufferSyncState?
            switch other.residency {
            case .warm(let otherStack):
                preservedState = otherStack.editorController.bufferSyncState
            case .dehydrated(let otherDehydrated):
                preservedState = otherDehydrated.bufferSyncState
            case .pendingRestore:
                preservedState = nil
            }
            guard let state = preservedState else {
                continue
            }
            let io = documentIO
            return {
                io.registerBuffer(url: otherURL, state: state)
            }
        }
        return nil
    }

    static func relativePath(for fileURL: URL, under rootURL: URL) -> String? {
        let rootPath = CanonicalFilePath(url: rootURL).path
        let filePath = CanonicalFilePath(url: fileURL).path
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        guard filePath.hasPrefix(prefix) else {
            return nil
        }
        return String(filePath.dropFirst(prefix.count))
    }

    /// The path from `rootURL` to `fileURL` as it is written, wherever links on the way lead.
    nonisolated static func writtenPath(for fileURL: URL, under rootURL: URL) -> String? {
        let root = CanonicalFilePath(url: rootURL)
        var folder = fileURL.standardizedFileURL
        var names: [String] = []
        while folder.pathComponents.count > 1 {
            names.insert(folder.lastPathComponent, at: 0)
            folder.deleteLastPathComponent()
            if CanonicalFilePath(url: folder) == root {
                return names.joined(separator: "/")
            }
        }
        return nil
    }

    /// Only inside the open folder, whose files Galley lists anyway. Elsewhere macOS can ask the user about that first.
    func removeLeftovers(nextTo fileURL: URL, in session: WorkspaceSession) {
        let folderURL = CanonicalFilePath(url: fileURL).url.deletingLastPathComponent()
        let folder = CanonicalFilePath(url: folderURL)
        guard let rootURL = session.workspaceRootURL,
              folder.isEqualOrDescendant(of: CanonicalFilePath(url: rootURL)),
              foldersWithoutLeftovers.insert(folder).inserted
        else {
            return
        }
        DispatchQueue.global(qos: .utility).async {
            AtomicFileWriter.removeLeftovers(in: folderURL)
        }
    }

    /// Whether a link takes a save out of an open folder, to `place`. Someone else may have put that link
    /// there, so the user has to know. `chosenURL` is what the user picked in the save panel, and `nil`
    /// for the document's own file.
    func linkLeadsOut(to place: CanonicalFilePath, chosenURL: URL?, in session: WorkspaceSession) -> Bool {
        if chosenURL == nil, let folder = session.workspaceRootURL {
            return !place.isEqualOrDescendant(of: CanonicalFilePath(url: folder))
        }
        guard let fileURL = chosenURL ?? session.activeFileURL else {
            return false
        }
        return workspaces.contains { workspace in
            // The disk of a missing folder may not answer, and the file isn't in it.
            if case .workspace = workspace.missing {
                return false
            }
            guard let folder = workspace.workspaceRootURL else {
                return false
            }
            return !place.isEqualOrDescendant(of: CanonicalFilePath(url: folder))
                && Self.writtenPath(for: fileURL, under: folder) != nil
        }
    }

    /// The real path of a file that was opened alone, when a link in another open folder leads out of that folder to it.
    func realPathToShow(for session: WorkspaceSession) -> String? {
        guard session.workspaceRootURL == nil, let fileURL = session.activeFileURL,
              !WorktreeFSEventsWatcher.links(on: fileURL).isEmpty
        else {
            return nil
        }
        let place = CanonicalFilePath(url: fileURL)
        return linkLeadsOut(to: place, chosenURL: nil, in: session) ? place.path : nil
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        milliseconds(from: start, to: ContinuousClock.now)
    }

    private static func milliseconds(
        from start: ContinuousClock.Instant,
        to end: ContinuousClock.Instant
    ) -> Double {
        let elapsed = start.duration(to: end)
        return Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1e15
    }
}

private extension SessionSnapshot {
    func withCanonicalPaths(except unchanged: Set<WorkspaceID>) -> SessionSnapshot {
        SessionSnapshot(
            workspaces: workspaces.compactMap { workspace in
                if unchanged.contains(workspace.id) {
                    return workspace
                }
                return PersistedWorkspace(
                    id: workspace.id,
                    rootPath: CanonicalFilePath(path: workspace.rootPath).path,
                    activeFile: workspace.activeFile.flatMap { file in
                        PersistedActiveFile(
                            path: CanonicalFilePath(path: file.path).path,
                            verticalScrollOffset: file.verticalScrollOffset,
                            place: file.place
                        )
                    }
                )
            },
            activeWorkspaceId: activeWorkspaceId
        )
    }
}
