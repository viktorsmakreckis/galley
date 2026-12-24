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
        var generation: UInt64 = 0
        var isShutDown = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func isWatching(rootPath: CanonicalFilePath) -> Bool {
        lock.withLock { !$0.isShutDown && $0.watchedRootPath == rootPath && $0.watcher != nil }
    }

    func beginGeneration(for rootPath: CanonicalFilePath) -> UInt64? {
        let (oldWatcher, generation) = lock.withLock { state -> (WorktreeFSEventsWatcher?, UInt64?) in
            guard !state.isShutDown else {
                return (nil, nil)
            }
            if state.watchedRootPath == rootPath, state.watcher != nil {
                return (nil, nil)
            }
            state.generation &+= 1
            state.watchedRootPath = rootPath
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
            return (true, previous)
        }
        outcome.displaced?.stop()
        if !outcome.installed {
            watcher.stop()
        }
        return outcome.installed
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
    public internal(set) var worktreeSnapshot: WorktreeSnapshot?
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
    public internal(set) var scrollSelectionState: WorkspaceScrollSelectionState
    public internal(set) var untitledOriginFolder: URL?

    /// Files the user agreed to save to. Galley asks once when a link leads to one outside the folder.
    var agreedSavePlaces: Set<CanonicalFilePath> = []

    internal let watcherBox = WorkspaceWatcherBox()
    /// For an open file that a link takes out of the folder `watcherBox` watches.
    internal let linkedFileWatcherBox = WorkspaceWatcherBox()

    public init(
        id: WorkspaceID = WorkspaceID(),
        kind: WorkspaceKind,
        residency: WorkspaceResidency,
        worktreeSnapshot: WorktreeSnapshot? = nil,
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
        scratchDirty: Bool = false,
        scrollSelectionState: WorkspaceScrollSelectionState = WorkspaceScrollSelectionState()
    ) {
        self.id = id
        self.kind = kind
        self.residency = residency
        self.worktreeSnapshot = worktreeSnapshot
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
        self.scrollSelectionState = scrollSelectionState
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

    /// Text that has a file is clean only when it is known to match that file.
    public var isDirty: Bool {
        switch residency {
        case .warm(let stack):
            if activeFileURL != nil {
                return stack.editorController.bufferSyncState?.isDirty ?? true
            }
            return scratchDirty
        case .dehydrated(let state):
            if activeFileURL != nil {
                return state.bufferSyncState?.isDirty ?? true
            }
            return state.scratchDirty
        case .pendingRestore:
            return false
        }
    }

    var isBeingSaved: Bool {
        (warmStack?.unfinishedSaves ?? 0) > 0
    }

    /// Whether closing the document or replacing it now could lose something.
    var hasUnfinishedWork: Bool {
        isDirty || isBeingSaved
    }

    /// `nil` for a workspace that wasn't opened yet since the launch.
    var text: String? {
        switch residency {
        case .warm(let stack):
            return stack.editorController.textView.galleyTextStorage.string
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
    public let skippedMissingPaths: [String]
    public let diagnostics: [SessionDiagnostic]

    public init(
        source: SessionLoadSource,
        restoredWorkspaceIDs: [WorkspaceID],
        activeWorkspaceId: WorkspaceID?,
        skippedMissingPaths: [String],
        diagnostics: [SessionDiagnostic]
    ) {
        self.source = source
        self.restoredWorkspaceIDs = restoredWorkspaceIDs
        self.activeWorkspaceId = activeWorkspaceId
        self.skippedMissingPaths = skippedMissingPaths
        self.diagnostics = diagnostics
    }
}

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

    public internal(set) var workspaces: [WorkspaceSession] = []
    public internal(set) var activeWorkspaceId: WorkspaceID?
    public private(set) var lastSwitchMetrics: WorkspaceSwitchMetrics?
    internal private(set) var lastRehydrationTimings = RehydrationPhaseTimings()

    public let warmCache: WarmWorkspaceCache
    public let sessionStore: SessionStore
    public let documentIO: CoordinatedDocumentIO
    public let signposts: GalleySignposts
    public let autoWatchFiles: Bool

    public var onWorkspaceWatcherEvent: ((WorkspaceID, WorktreeWatcherEvent) -> Void)?
    public var onError: ((Error) -> Void)?

    private let watcherStartupQueue = DispatchQueue(
        label: "com.galley.workspace.watcher-startup",
        qos: .userInitiated
    )

    public init(
        warmCapacity: Int = WarmWorkspaceCache.defaultWarmCapacity,
        sessionStore: SessionStore = SessionStore(),
        documentIO: CoordinatedDocumentIO = CoordinatedDocumentIO(),
        signposts: GalleySignposts = .shared,
        autoWatchFiles: Bool = true
    ) {
        self.warmCache = WarmWorkspaceCache(capacity: warmCapacity)
        self.sessionStore = sessionStore
        self.documentIO = documentIO
        self.signposts = signposts
        self.autoWatchFiles = autoWatchFiles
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

    public func findWorkspace(matchingCanonicalRootPath canonicalRootPath: String) -> WorkspaceSession? {
        workspaces.first { $0.kind.canonicalRootPath == canonicalRootPath }
    }

    public func captureActiveScrollAndSelection() {
        guard let current = activeWorkspace,
              case .warm(let stack) = current.residency
        else {
            return
        }
        current.scrollSelectionState = WorkspaceScrollSelectionState(
            scrollY: stack.editorController.scrollView.contentView.bounds.origin.y,
            selectionUTF16Range: stack.editorController.textView.selectedRange()
        )
    }

    /// A folder that is already open keeps the file it shows, whatever `initialFileURL` says. The
    /// caller has to ask about unsaved edits before it replaces that file.
    @discardableResult
    public func openDirectoryWorkspace(
        at directoryURL: URL,
        initialFileURL: URL? = nil,
        chromeMode: EditorChromeMode? = .technicalIDE,
        stageFrame: NSRect,
        window: NSWindow?,
        reusableEmptyStack: WarmWorkspaceStack? = nil,
        mountAndLayout: (WorkspaceSession, WarmWorkspaceStack) -> Void
    ) throws -> (session: WorkspaceSession, metrics: WorkspaceSwitchMetrics, wasExisting: Bool) {
        let snapshot = try WorktreeWalker.walk(rootURL: directoryURL)
        let canonicalRootURL = URL(fileURLWithPath: snapshot.rootPath, isDirectory: true)
        let canonicalPath = CanonicalFilePath(url: canonicalRootURL).path

        if let existing = findWorkspace(matchingCanonicalRootPath: canonicalPath) {
            let metrics = try selectWorkspace(
                id: existing.id,
                stageFrame: stageFrame,
                window: window,
                mountAndLayout: mountAndLayout
            )
            existing.worktreeSnapshot = snapshot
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

        captureActiveScrollAndSelection()

        let resolvedMode = chromeMode ?? .technicalIDE
        let (stack, evictedId, reusedShell) = acquireStackForNewWorkspace(
            chromeMode: resolvedMode,
            stageFrame: stageFrame,
            reusableEmptyStack: reusableEmptyStack
        )

        let session = WorkspaceSession(
            kind: .directory(rootURL: canonicalRootURL),
            residency: .warm(stack),
            worktreeSnapshot: snapshot,
            gitBranch: StatusStripModel.readGitBranch(workspaceRootURL: canonicalRootURL),
            fallbackDocumentTitle: "Untitled",
            chromeMode: resolvedMode
        )

        let selectedFileURL = initialFileURL ?? StartupTarget.selectInitialFile(in: snapshot)
        do {
            if let selectedFileURL {
                try loadFile(selectedFileURL, into: session, stack: stack)
            } else {
                stack.editorController.loadDocument(text: "", stabilize: true)
                stack.undoController.bind(to: stack.editorController, resetHistory: true)
                refreshSessionMetadata(for: session, stack: stack)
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

        if autoWatchFiles {
            startWatchingIfNeeded(session: session, rootURL: canonicalRootURL)
        }

        mountAndLayout(session, stack)

        let metrics = WorkspaceSwitchMetrics(
            workspaceId: session.id,
            wasWarmHit: false,
            evictedWorkspaceId: evictedId,
            reusedPooledShell: reusedShell,
            durationMilliseconds: Self.milliseconds(since: startInstant),
            scrollDeltaPoints: 0
        )
        lastSwitchMetrics = metrics
        return (session, metrics, false)
    }

    @discardableResult
    public func openStandaloneFileWorkspace(
        at fileURL: URL,
        chromeMode: EditorChromeMode? = .monospaceWriter,
        stageFrame: NSRect,
        window: NSWindow?,
        reusableEmptyStack: WarmWorkspaceStack? = nil,
        mountAndLayout: (WorkspaceSession, WarmWorkspaceStack) -> Void
    ) throws -> (session: WorkspaceSession, metrics: WorkspaceSwitchMetrics, wasExisting: Bool) {
        let standardizedURL = fileURL.standardizedFileURL
        let canonicalPath = CanonicalFilePath(url: standardizedURL).path

        if let existing = findWorkspace(matchingCanonicalRootPath: canonicalPath) {
            let metrics = try selectWorkspace(
                id: existing.id,
                stageFrame: stageFrame,
                window: window,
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

        captureActiveScrollAndSelection()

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
            try loadFile(standardizedURL, into: session, stack: stack)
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

        if autoWatchFiles {
            startWatchingIfNeeded(
                session: session,
                rootURL: standardizedURL.deletingLastPathComponent()
            )
        }

        mountAndLayout(session, stack)

        let metrics = WorkspaceSwitchMetrics(
            workspaceId: session.id,
            wasWarmHit: false,
            evictedWorkspaceId: evictedId,
            reusedPooledShell: reusedShell,
            durationMilliseconds: Self.milliseconds(since: startInstant),
            scrollDeltaPoints: 0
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
        mountAndLayout: (WorkspaceSession, WarmWorkspaceStack) -> Void
    ) -> (session: WorkspaceSession, metrics: WorkspaceSwitchMetrics) {
        let signpostState = signposts.beginInterval(.workspaceSwitch)
        let startInstant = ContinuousClock.now
        defer { signposts.endInterval(.workspaceSwitch, signpostState) }

        captureActiveScrollAndSelection()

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
            durationMilliseconds: Self.milliseconds(since: startInstant),
            scrollDeltaPoints: 0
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

    @discardableResult
    public func selectWorkspace(
        id: WorkspaceID,
        stageFrame: NSRect,
        window: NSWindow?,
        mountAndLayout: (WorkspaceSession, WarmWorkspaceStack) -> Void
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
                durationMilliseconds: Self.milliseconds(since: startInstant),
                scrollDeltaPoints: 0
            )
            lastSwitchMetrics = metrics
            return metrics
        }

        captureActiveScrollAndSelection()

        switch target.residency {
        case .warm(let stack):
            _ = warmCache.touch(id)
            let expectedScrollY = target.scrollSelectionState.scrollY
            activeWorkspaceId = id
            mountAndLayout(target, stack)

            let clipView = stack.editorController.scrollView.contentView
            if abs(clipView.bounds.origin.y - expectedScrollY) > 0.01 {
                _ = WorkspaceScrollRestorer.restore(
                    editorController: stack.editorController,
                    window: window,
                    targetScrollY: expectedScrollY,
                    selectionUTF16Range: nil
                )
            }
            let scrollDelta = abs(clipView.bounds.origin.y - expectedScrollY)
            stack.lineNumberGutterView.needsDisplay = true

            let metrics = WorkspaceSwitchMetrics(
                workspaceId: id,
                wasWarmHit: true,
                evictedWorkspaceId: nil,
                reusedPooledShell: false,
                durationMilliseconds: Self.milliseconds(since: startInstant),
                scrollDeltaPoints: scrollDelta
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
            activeWorkspaceId = id

            mountAndLayout(target, stack)
            let p5 = ContinuousClock.now

            let restoredY = WorkspaceScrollRestorer.restore(
                editorController: stack.editorController,
                window: window,
                targetScrollY: dehydratedState.scrollY,
                selectionUTF16Range: dehydratedState.selectionUTF16Range
            )
            let p6 = ContinuousClock.now
            let scrollDelta = abs(restoredY - dehydratedState.scrollY)
            target.scrollSelectionState = WorkspaceScrollSelectionState(
                scrollY: restoredY,
                selectionUTF16Range: stack.editorController.textView.selectedRange()
            )
            updateCursorMetadata(for: target, stack: stack)
            stack.lineNumberGutterView.needsDisplay = true

            if dehydratedState.needsExternalReloadEvaluation, let fileURL = target.activeFileURL {
                let io = documentIO
                if let inMemoryState = editorController.bufferSyncState {
                    io.registerBuffer(url: fileURL, state: inMemoryState)
                }
                Task { @MainActor [weak self] in
                    guard let self,
                          let evaluated = try? await io.evaluateExternalChange(at: fileURL),
                          evaluated.outcome != .echoIgnored
                    else {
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
                durationMilliseconds: Self.milliseconds(since: startInstant),
                scrollDeltaPoints: scrollDelta
            )
            lastSwitchMetrics = metrics
            return metrics

        case .pendingRestore(let pendingState):
            let evictedId = evictLRUWorkspaceIfFull(excluding: id)
            let (editorController, gutterView, reusedShell) = warmCache.shellPool.acquire(
                frame: stageFrame,
                chromeMode: target.chromeMode,
                documentIO: documentIO
            )
            let stack = WarmWorkspaceStack(
                editorController: editorController,
                lineNumberGutterView: gutterView,
                undoController: WorkspaceUndoController()
            )

            let resolvedTargetScrollY: CGFloat
            do {
                resolvedTargetScrollY = try hydrateFromPendingRestore(
                    pendingState,
                    into: target,
                    stack: stack
                )
            } catch {
                warmCache.shellPool.recycle(
                    editorController: stack.editorController,
                    lineNumberGutterView: stack.lineNumberGutterView,
                    undoController: stack.undoController,
                    preserveSharedDocumentIO: makeSharedDocumentIOGuard(
                        for: target.activeFileURL,
                        excluding: target.id
                    )
                )
                throw error
            }

            target.residency = .warm(stack)
            warmCache.insert(stack, for: id, isRehydration: true)
            activeWorkspaceId = id

            if autoWatchFiles, let watchRoot = target.kind.watchRootURL {
                startWatchingIfNeeded(session: target, rootURL: watchRoot)
            }

            mountAndLayout(target, stack)

            let restoredY = WorkspaceScrollRestorer.restore(
                editorController: stack.editorController,
                window: window,
                targetScrollY: resolvedTargetScrollY,
                selectionUTF16Range: nil
            )
            let scrollDelta = abs(restoredY - resolvedTargetScrollY)
            target.scrollSelectionState = WorkspaceScrollSelectionState(
                scrollY: restoredY,
                selectionUTF16Range: stack.editorController.textView.selectedRange()
            )
            updateCursorMetadata(for: target, stack: stack)
            stack.lineNumberGutterView.needsDisplay = true

            let metrics = WorkspaceSwitchMetrics(
                workspaceId: id,
                wasWarmHit: false,
                evictedWorkspaceId: evictedId,
                reusedPooledShell: reusedShell,
                durationMilliseconds: Self.milliseconds(since: startInstant),
                scrollDeltaPoints: scrollDelta
            )
            lastSwitchMetrics = metrics
            return metrics
        }
    }

    @discardableResult
    public func selectWorkspace(
        atZeroBasedIndex index: Int,
        stageFrame: NSRect,
        window: NSWindow?,
        mountAndLayout: (WorkspaceSession, WarmWorkspaceStack) -> Void
    ) throws -> WorkspaceSwitchMetrics {
        guard let target = workspace(atZeroBasedIndex: index) else {
            throw WorkspaceCoordinatorError.workspaceIndexOutOfBounds(index)
        }
        return try selectWorkspace(
            id: target.id,
            stageFrame: stageFrame,
            window: window,
            mountAndLayout: mountAndLayout
        )
    }

    @discardableResult
    public func selectPreviousWorkspace(
        stageFrame: NSRect,
        window: NSWindow?,
        mountAndLayout: (WorkspaceSession, WarmWorkspaceStack) -> Void
    ) throws -> WorkspaceSwitchMetrics? {
        guard workspaces.count >= 2 else {
            return nil
        }
        let currentIndex = activeWorkspaceIndex ?? 0
        let previousIndex = (currentIndex - 1 + workspaces.count) % workspaces.count
        return try selectWorkspace(
            atZeroBasedIndex: previousIndex,
            stageFrame: stageFrame,
            window: window,
            mountAndLayout: mountAndLayout
        )
    }

    @discardableResult
    public func selectNextWorkspace(
        stageFrame: NSRect,
        window: NSWindow?,
        mountAndLayout: (WorkspaceSession, WarmWorkspaceStack) -> Void
    ) throws -> WorkspaceSwitchMetrics? {
        guard workspaces.count >= 2 else {
            return nil
        }
        let currentIndex = activeWorkspaceIndex ?? 0
        let nextIndex = (currentIndex + 1) % workspaces.count
        return try selectWorkspace(
            atZeroBasedIndex: nextIndex,
            stageFrame: stageFrame,
            window: window,
            mountAndLayout: mountAndLayout
        )
    }

    @discardableResult
    public func closeWorkspace(
        id: WorkspaceID,
        stageFrame: NSRect,
        window: NSWindow?,
        mountAndLayout: (WorkspaceSession, WarmWorkspaceStack) -> Void,
        onEmptyWorkspaces: () -> Void
    ) throws -> WorkspaceSession? {
        guard let index = workspaces.firstIndex(where: { $0.id == id }) else {
            return nil
        }

        let closing = workspaces.remove(at: index)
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

        let nextIndex = min(index, workspaces.count - 1)
        let nextWorkspace = workspaces[nextIndex]
        activeWorkspaceId = nil
        _ = try selectWorkspace(
            id: nextWorkspace.id,
            stageFrame: stageFrame,
            window: window,
            mountAndLayout: mountAndLayout
        )
        return closing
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
        window: NSWindow?,
        mountAndLayout: (WorkspaceSession, WarmWorkspaceStack) -> Void,
        onEmptyWorkspaces: () -> Void
    ) throws -> WorkspaceSession? {
        guard let activeWorkspaceId else {
            return nil
        }
        return try closeWorkspace(
            id: activeWorkspaceId,
            stageFrame: stageFrame,
            window: window,
            mountAndLayout: mountAndLayout,
            onEmptyWorkspaces: onEmptyWorkspaces
        )
    }

    public func buildSessionSnapshot() -> SessionSnapshot {
        var persistedWorkspaces: [PersistedWorkspace] = []
        persistedWorkspaces.reserveCapacity(workspaces.count)

        for workspace in workspaces {
            guard workspace.kind.isPersistable,
                  let rootPath = workspace.kind.canonicalRootPath
            else {
                continue
            }

            let persistedActiveFile: PersistedActiveFile?
            switch workspace.residency {
            case .warm(let stack):
                if let fileURL = workspace.activeFileURL {
                    let rawY: CGFloat
                    if stack.editorController.scrollView.superview != nil {
                        rawY = stack.editorController.scrollView.contentView.bounds.origin.y
                    } else {
                        rawY = workspace.scrollSelectionState.scrollY
                    }
                    let scrollY = max(0.0, Double(rawY.isFinite ? rawY : 0))
                    persistedActiveFile = PersistedActiveFile(
                        path: CanonicalFilePath(url: fileURL).path,
                        verticalScrollOffset: scrollY
                    )
                } else {
                    persistedActiveFile = nil
                }

            case .dehydrated(let state):
                if let fileURL = workspace.activeFileURL {
                    let scrollY = max(0.0, Double(state.scrollY.isFinite ? state.scrollY : 0))
                    persistedActiveFile = PersistedActiveFile(
                        path: CanonicalFilePath(url: fileURL).path,
                        verticalScrollOffset: scrollY
                    )
                } else {
                    persistedActiveFile = nil
                }

            case .pendingRestore(let pending):
                persistedActiveFile = pending.persisted.activeFile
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

    @discardableResult
    public func saveSession() throws -> SessionSnapshot {
        let snapshot = buildSessionSnapshot()
        try sessionStore.save(snapshot)
        return snapshot
    }

    @discardableResult
    public func restoreSession(
        stageFrame: NSRect,
        window: NSWindow?,
        mountAndLayout: (WorkspaceSession, WarmWorkspaceStack) -> Void
    ) throws -> SessionRestoreOutcome {
        let loadResult = sessionStore.load()
        let snapshot = loadResult.snapshot

        guard !snapshot.workspaces.isEmpty else {
            return SessionRestoreOutcome(
                source: loadResult.source,
                restoredWorkspaceIDs: [],
                activeWorkspaceId: nil,
                skippedMissingPaths: [],
                diagnostics: loadResult.diagnostics
            )
        }

        shutdownWorkspacesOnly()

        var skippedMissingPaths: [String] = []
        var seenCanonicalPaths = Set<String>()

        for persisted in snapshot.workspaces {
            guard let kind = Self.resolveExistingWorkspaceKind(atPath: persisted.rootPath) else {
                skippedMissingPaths.append(persisted.rootPath)
                continue
            }
            if let canonicalRoot = kind.canonicalRootPath,
               !seenCanonicalPaths.insert(canonicalRoot).inserted
            {
                continue
            }

            let targetScrollY = CGFloat(persisted.activeFile?.verticalScrollOffset ?? 0.0)
            let pendingState = PendingSessionRestoreState(
                persisted: persisted,
                targetScrollY: targetScrollY
            )
            let activeFileURL = persisted.activeFile.map { URL(fileURLWithPath: $0.path).standardizedFileURL }
            let fallbackTitle = activeFileURL?.lastPathComponent
                ?? URL(fileURLWithPath: persisted.rootPath).lastPathComponent

            let session = WorkspaceSession(
                id: persisted.id,
                kind: kind,
                residency: .pendingRestore(pendingState),
                activeFileURL: activeFileURL,
                fallbackDocumentTitle: fallbackTitle,
                chromeMode: kind.defaultChromeMode,
                isSidebarOutlineVisible: true,
                isFloatingOutlineVisible: false,
                scrollSelectionState: WorkspaceScrollSelectionState(
                    scrollY: targetScrollY,
                    selectionUTF16Range: NSRange(location: 0, length: 0)
                )
            )
            workspaces.append(session)
        }

        guard !workspaces.isEmpty else {
            return SessionRestoreOutcome(
                source: loadResult.source,
                restoredWorkspaceIDs: [],
                activeWorkspaceId: nil,
                skippedMissingPaths: skippedMissingPaths,
                diagnostics: loadResult.diagnostics
            )
        }

        let desiredActiveId: WorkspaceID
        if let savedActiveId = snapshot.activeWorkspaceId,
           workspaces.contains(where: { $0.id == savedActiveId })
        {
            desiredActiveId = savedActiveId
        } else {
            desiredActiveId = workspaces[0].id
        }

        _ = try selectWorkspace(
            id: desiredActiveId,
            stageFrame: stageFrame,
            window: window,
            mountAndLayout: mountAndLayout
        )

        return SessionRestoreOutcome(
            source: loadResult.source,
            restoredWorkspaceIDs: workspaces.map(\.id),
            activeWorkspaceId: activeWorkspaceId,
            skippedMissingPaths: skippedMissingPaths,
            diagnostics: loadResult.diagnostics
        )
    }

    public func waitForPendingWatcherStartups() {
        watcherStartupQueue.sync {}
    }

    public func stopAllWatchers() {
        for workspace in workspaces {
            workspace.watcherBox.stop()
            workspace.linkedFileWatcherBox.stop()
        }
    }

    public func shutdown() {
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

    private func acquireStackForNewWorkspace(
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
        let engine = editor.documentState.engine
        let scrollY: CGFloat
        if editor.scrollView.superview != nil {
            scrollY = editor.scrollView.contentView.bounds.origin.y
        } else {
            scrollY = session.scrollSelectionState.scrollY
        }
        let selection = editor.textView.selectedRange()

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
            scrollY: scrollY,
            selectionUTF16Range: selection,
            chromeMode: session.chromeMode,
            scratchDirty: session.scratchDirty,
            undoController: stack.undoController,
            needsExternalReloadEvaluation: false
        )

        session.scrollSelectionState = WorkspaceScrollSelectionState(
            scrollY: scrollY,
            selectionUTF16Range: selection
        )
        session.residency = .dehydrated(dehydrated)
    }

    private func hydrateFromPendingRestore(
        _ pending: PendingSessionRestoreState,
        into session: WorkspaceSession,
        stack: WarmWorkspaceStack
    ) throws -> CGFloat {
        switch session.kind {
        case .directory(let rootURL):
            let snapshot = try WorktreeWalker.walk(rootURL: rootURL)
            let canonicalRootURL = URL(fileURLWithPath: snapshot.rootPath, isDirectory: true)
            session.worktreeSnapshot = snapshot
            session.gitBranch = StatusStripModel.readGitBranch(workspaceRootURL: canonicalRootURL)

            var resolvedScrollY: CGFloat = 0
            if let persistedFile = pending.persisted.activeFile,
               FileManager.default.fileExists(atPath: persistedFile.path)
            {
                let fileURL = URL(fileURLWithPath: persistedFile.path).standardizedFileURL
                try loadFile(fileURL, into: session, stack: stack)
                resolvedScrollY = pending.targetScrollY
            } else if let fallbackURL = StartupTarget.selectInitialFile(in: snapshot) {
                try loadFile(fallbackURL, into: session, stack: stack)
                resolvedScrollY = 0
            } else {
                session.activeFileURL = nil
                session.activeRelativePath = nil
                session.fallbackDocumentTitle = "Untitled"
                session.scratchDirty = false
                stack.editorController.loadDocument(text: "", stabilize: true)
                stack.undoController.bind(to: stack.editorController, resetHistory: true)
                refreshSessionMetadata(for: session, stack: stack)
                resolvedScrollY = 0
            }
            return resolvedScrollY

        case .standaloneFile(let fileURL):
            try loadFile(fileURL, into: session, stack: stack)
            return pending.targetScrollY

        case .scratch:
            stack.editorController.loadDocument(text: "", stabilize: true)
            stack.undoController.bind(to: stack.editorController, resetHistory: true)
            refreshSessionMetadata(for: session, stack: stack)
            return 0
        }
    }

    internal func loadFile(
        _ fileURL: URL,
        into session: WorkspaceSession,
        stack: WarmWorkspaceStack
    ) throws {
        let previousURL = session.activeFileURL
        let sharedGuard = makeSharedDocumentIOGuard(for: previousURL, excluding: session.id)
        try stack.editorController.loadFile(at: fileURL)
        sharedGuard?()

        let standardized = fileURL.standardizedFileURL
        session.activeFileURL = standardized
        session.fallbackDocumentTitle = standardized.lastPathComponent
        session.scratchDirty = false
        if let rootURL = session.workspaceRootURL {
            session.activeRelativePath = Self.relativePath(for: standardized, under: rootURL)
        } else {
            session.activeRelativePath = nil
        }
        session.scrollSelectionState = WorkspaceScrollSelectionState()

        stack.undoController.bind(to: stack.editorController, resetHistory: true)
        refreshSessionMetadata(for: session, stack: stack)
        watchLinkedFile(of: session)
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

    func startWatchingIfNeeded(session: WorkspaceSession, rootURL: URL) {
        startWatching(rootURL, onlyThatFile: false, in: session.watcherBox, for: session.id)
    }

    /// Watches the open file itself when a link takes it out of the folder that is watched already.
    func watchLinkedFile(of session: WorkspaceSession) {
        guard autoWatchFiles,
              let folder = session.kind.watchRootURL,
              let file = session.activeFileURL.map(CanonicalFilePath.init(url:)),
              !file.isEqualOrDescendant(of: CanonicalFilePath(url: folder))
        else {
            session.linkedFileWatcherBox.stop()
            return
        }
        startWatching(file.url, onlyThatFile: true, in: session.linkedFileWatcherBox, for: session.id)
    }

    private func startWatching(
        _ rootURL: URL,
        onlyThatFile: Bool,
        in watcherBox: WorkspaceWatcherBox,
        for workspaceId: WorkspaceID
    ) {
        guard let generation = watcherBox.beginGeneration(for: CanonicalFilePath(url: rootURL)) else {
            return
        }
        let io = documentIO

        watcherStartupQueue.async { [weak self] in
            guard watcherBox.isCurrent(generation: generation) else {
                return
            }
            do {
                let watcher = try WorktreeFSEventsWatcher(
                    rootURL: rootURL,
                    watchesOneFile: onlyThatFile,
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
                try watcher.start()
                _ = watcherBox.installIfCurrent(watcher, generation: generation)
            } catch {
                Task { @MainActor [weak self] in
                    guard let self, watcherBox.isCurrent(generation: generation) else {
                        return
                    }
                    self.onError?(error)
                }
            }
        }
    }

    private func handleWatcherEvent(
        _ event: WorktreeWatcherEvent,
        forWorkspaceId workspaceId: WorkspaceID
    ) {
        guard let session = workspace(for: workspaceId) else {
            return
        }

        switch event {
        case .worktreeUpdated(let snapshot, _):
            if let rootURL = session.workspaceRootURL,
               CanonicalFilePath(url: rootURL).path == snapshot.rootPath
            {
                session.worktreeSnapshot = snapshot
                session.gitBranch = StatusStripModel.readGitBranch(workspaceRootURL: rootURL)
            }

        case .documentReloaded(_, .conflictDetected, _) where !session.isDirty:
            // The unsaved edits are those of another workspace that shows the same file.
            break

        case .documentReloaded, .documentMissing, .watcherError:
            session.warmStack?.editorController.handleWatcherEvent(event)
        }

        switch event {
        case .documentReloaded(let url, _, _), .documentMissing(let url):
            catchUp(on: url)
        case .worktreeUpdated, .watcherError:
            break
        }
        onWorkspaceWatcherEvent?(workspaceId, event)
    }

    /// Brings every workspace that shows `fileURL` to the version `documentIO` knows. They all share
    /// that knowledge, and only the first watcher to look at a changed file is told what is new.
    func catchUp(on fileURL: URL) {
        let path = CanonicalFilePath(url: fileURL)
        for session in workspaces where session.activeFileURL.map(CanonicalFilePath.init(url:)) == path {
            catchUp(session)
        }
    }

    private func catchUp(_ session: WorkspaceSession) {
        switch session.residency {
        case .warm(let stack):
            guard let fileURL = session.activeFileURL,
                  let newest = documentIO.syncState(for: fileURL)?.knownDiskSHA256,
                  newest != stack.editorController.bufferSyncState?.knownDiskSHA256
            else {
                return
            }
            Task { @MainActor in
                let snapshot = try? await documentIO.load(url: fileURL, track: false)
                guard let stack = session.warmStack else {
                    catchUp(session)
                    return
                }
                // A running save catches up when it ends.
                if let snapshot, stack.fileBeingSaved == nil {
                    stack.editorController.showVersionOnDisk(snapshot)
                }
            }
        case .dehydrated(var state):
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
        guard let fileURL else {
            return nil
        }
        let canonical = CanonicalFilePath(url: fileURL)
        for other in workspaces where other.id != excludedWorkspaceId {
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

    private static func resolveExistingWorkspaceKind(atPath path: String) -> WorkspaceKind? {
        var st = stat()
        guard stat(path, &st) == 0 else {
            return nil
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFDIR {
            return .directory(rootURL: URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL)
        }
        if fileType == S_IFREG {
            return .standaloneFile(fileURL: URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL)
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
    static func writtenPath(for fileURL: URL, under rootURL: URL) -> String? {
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
        return workspaces.compactMap(\.workspaceRootURL).contains { folder in
            !place.isEqualOrDescendant(of: CanonicalFilePath(url: folder))
                && Self.writtenPath(for: fileURL, under: folder) != nil
        }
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
