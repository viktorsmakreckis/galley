import AppKit
import Foundation
import GalleyCore

@MainActor
public final class WarmWorkspaceStack {
    public let editorController: GalleyEditorController
    public let lineNumberGutterView: LineNumberGutterView
    public let undoController: WorkspaceUndoController

    /// Saves that were asked for and haven't ended. Each reads the text when its turn comes, so until
    /// this is zero the editor keeps its document: it isn't evicted, and closing it, opening another
    /// file in it and quitting wait.
    var unfinishedSaves = 0
    /// The last save to each file. One that is stuck holds up no save to another place.
    var lastSaves: [CanonicalFilePath: Task<Void, Never>] = [:]
    /// The oldest comes first.
    var filesBeingSaved: [URL] = []
    /// Those of them that are written in place. Until such a write has ended, its file may hold no whole text.
    var filesWrittenInPlace: [URL] = []
    /// Where each Save As that is on its way takes the document. The one that was asked for last stands at the end.
    private var newPlaces: [(saveAs: Int, path: CanonicalFilePath)] = [] {
        didSet { editorController.nextFile = nextFile }
    }
    private var saveAsCount = 0
    /// What the document gets from the last of them.
    var nextFile: CanonicalFilePath? { newPlaces.last?.path }
    /// The SHA-256 of what the saves so far have written, until none is left. A save that was asked for
    /// before one of these may replace it.
    var writtenVersions: [CanonicalFilePath: Data] = [:]
    /// Until no save is left, so pressing Cmd+S twice doesn't report the same thing twice.
    var lastSaveFailure: SaveFailure?

    public init(
        editorController: GalleyEditorController,
        lineNumberGutterView: LineNumberGutterView,
        undoController: WorkspaceUndoController = WorkspaceUndoController()
    ) {
        self.editorController = editorController
        self.lineNumberGutterView = lineNumberGutterView
        self.undoController = undoController
    }

    func beginSaveAs(to path: CanonicalFilePath) -> Int {
        saveAsCount += 1
        newPlaces.append((saveAsCount, path))
        return saveAsCount
    }

    func isOnItsWay(_ saveAs: Int) -> Bool {
        newPlaces.contains { $0.saveAs == saveAs }
    }

    /// One that failed takes the document nowhere. One that worked decides for all that were asked for before it.
    func endSaveAs(_ saveAs: Int, wentWell: Bool) {
        newPlaces.removeAll { $0.saveAs == saveAs || wentWell && $0.saveAs < saveAs }
    }

    /// The user chose the file that the document has already.
    func forgetSaveAs(before saveAs: Int) {
        newPlaces.removeAll { $0.saveAs < saveAs }
    }
}

@MainActor
public struct DehydratedWorkspaceState {
    public let detachedEditorController: GalleyEditorController
    public let lineNumberGutterView: LineNumberGutterView
    public let gapBuffer: UTF8GapBuffer
    public let metadata: DocumentMetadata
    public let symbols: [DocumentSymbol]
    public let wordCount: Int
    public let bufferSyncState: BufferSyncState?
    public let conflictBannerState: ConflictBannerState
    let place: DocumentPlace?
    let verticalScrollOffset: CGFloat
    public let chromeMode: EditorChromeMode
    public let scratchDirty: Bool
    public let undoController: WorkspaceUndoController
    public var needsExternalReloadEvaluation: Bool

    init(
        detachedEditorController: GalleyEditorController,
        lineNumberGutterView: LineNumberGutterView,
        gapBuffer: UTF8GapBuffer,
        metadata: DocumentMetadata,
        symbols: [DocumentSymbol],
        wordCount: Int,
        bufferSyncState: BufferSyncState?,
        conflictBannerState: ConflictBannerState,
        place: DocumentPlace?,
        verticalScrollOffset: CGFloat,
        chromeMode: EditorChromeMode,
        scratchDirty: Bool,
        undoController: WorkspaceUndoController,
        needsExternalReloadEvaluation: Bool = false
    ) {
        self.detachedEditorController = detachedEditorController
        self.lineNumberGutterView = lineNumberGutterView
        self.gapBuffer = gapBuffer
        self.metadata = metadata
        self.symbols = symbols
        self.wordCount = wordCount
        self.bufferSyncState = bufferSyncState
        self.conflictBannerState = conflictBannerState
        self.place = place
        self.verticalScrollOffset = verticalScrollOffset
        self.chromeMode = chromeMode
        self.scratchDirty = scratchDirty
        self.undoController = undoController
        self.needsExternalReloadEvaluation = needsExternalReloadEvaluation
    }
}

@MainActor
public final class EmptyEditorShellPool {
    private struct PooledShell {
        let editorController: GalleyEditorController
        let lineNumberGutterView: LineNumberGutterView
    }

    private var pooledShells: [PooledShell] = []
    /// Hears of every edit in every editor from here.
    weak var recovery: RecoveryKeeper?

    public private(set) var allocations: Int = 0
    public private(set) var recycles: Int = 0

    public var count: Int {
        pooledShells.count
    }

    public init() {}

    public func acquire(
        frame: NSRect,
        chromeMode: EditorChromeMode,
        documentIO: CoordinatedDocumentIO
    ) -> (editorController: GalleyEditorController, lineNumberGutterView: LineNumberGutterView, reusedPooledShell: Bool) {
        if let shell = pooledShells.popLast() {
            reattachTextKit2(
                editorController: shell.editorController,
                frame: frame,
                chromeMode: chromeMode,
                repopulateText: nil
            )
            shell.editorController.setChromeMode(chromeMode)
            recycles += 1
            return (shell.editorController, shell.lineNumberGutterView, true)
        }

        let safeFrame = NSRect(
            origin: .zero,
            size: NSSize(
                width: max(frame.width, 320),
                height: max(frame.height, 240)
            )
        )
        let editorController = GalleyEditorController(
            frame: safeFrame,
            chromeMode: chromeMode,
            documentIO: documentIO,
            autoWatchOpenedFiles: false
        )
        if let recovery {
            editorController.onUnsavedTextChange = { [weak recovery] isSaved in
                if isSaved {
                    recovery?.updateSoon()
                } else {
                    recovery?.textDidChange()
                }
            }
        }
        let gutterView = LineNumberGutterView(frame: .zero, editorController: editorController)
        allocations += 1
        return (editorController, gutterView, false)
    }

    /// Explicit macOS 27.2.1 TextKit 2 teardown hygiene on LRU eviction (dehydration).
    /// Clears `NSTextStorage` and detaches TextKit 2 layout/container/documentView while keeping
    /// `documentState.engine`, `bufferSyncState`, and `editorUndoManager` intact for fast rehydration.
    public func detachForDehydration(
        editorController: GalleyEditorController,
        lineNumberGutterView: LineNumberGutterView,
        undoController: WorkspaceUndoController?
    ) {
        autoreleasepool {
            undoController?.unbind()
            editorController.find.documentWillUnload()
            editorController.dismissConflictDiffSheet()
            editorController.onSyncStateChange = nil
            editorController.onSaveError = nil
            editorController.onReloadError = nil

            editorController.scrollView.removeFromSuperview()
            lineNumberGutterView.removeFromSuperview()

            let textView = editorController.textView
            let storage = textView.galleyTextStorage
            let contentStorage = textView.galleyContentStorage
            let layoutManager = textView.galleyTextLayoutManager

            storage.delegate = nil
            textView.delegate = nil

            editorController.layoutManagerDelegate.resetTrackedFragments()
            layoutManager.invalidateLayout(for: contentStorage.documentRange)
            contentStorage.removeTextLayoutManager(layoutManager)
            layoutManager.textContainer = nil
            editorController.scrollView.documentView = nil

            Self.releaseLayerBackingStores(in: textView)
            Self.releaseLayerBackingStores(in: editorController.scrollView)
            Self.releaseLayerBackingStores(in: lineNumberGutterView)

            if storage.length > 0 {
                storage.beginEditing()
                storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: "")
                storage.endEditing()
            }
        }
    }

    private static func releaseLayerBackingStores(in view: NSView) {
        if let layer = view.layer {
            releaseLayerContents(layer)
        }
        for subview in view.subviews {
            releaseLayerBackingStores(in: subview)
        }
    }

    private static func releaseLayerContents(_ layer: CALayer) {
        layer.contents = nil
        if let sublayers = layer.sublayers {
            for sublayer in sublayers {
                releaseLayerContents(sublayer)
            }
        }
    }

    /// Reattaches a dehydrated empty TextKit 2 shell and repopulates `NSTextStorage` from hot UTF-8 text
    /// without re-parsing `DualGrammarEngine`.
    public func reattachDehydratedShell(
        editorController: GalleyEditorController,
        frame: NSRect,
        chromeMode: EditorChromeMode,
        hotText: String
    ) {
        autoreleasepool {
            reattachTextKit2(
                editorController: editorController,
                frame: frame,
                chromeMode: chromeMode,
                repopulateText: hotText
            )
            editorController.find.documentWasReplaced()
        }
        recycles += 1
    }

    /// Permanent teardown on workspace close / app shutdown: wipes `DualGrammarEngine` C trees and
    /// `editorUndoManager`, runs full macOS 27.2.1 TextKit 2 detachment hygiene, and pools the clean shell.
    public func recycle(
        editorController: GalleyEditorController,
        lineNumberGutterView: LineNumberGutterView,
        undoController: WorkspaceUndoController?,
        wasDetached: Bool = false,
        preserveSharedDocumentIO: (() -> Void)? = nil
    ) {
        undoController?.unbind()
        editorController.stopWatching()
        editorController.dismissConflictDiffSheet()
        editorController.onSyncStateChange = nil
        editorController.onSaveError = nil
        editorController.onReloadError = nil

        editorController.scrollView.removeFromSuperview()
        lineNumberGutterView.removeFromSuperview()

        if wasDetached {
            reattachTextKit2(
                editorController: editorController,
                frame: NSRect(x: 0, y: 0, width: 640, height: 420),
                chromeMode: editorController.documentState.chromeMode,
                repopulateText: nil
            )
        }

        editorController.loadDocument(text: "", stabilize: false)
        preserveSharedDocumentIO?()

        let textView = editorController.textView
        let storage = textView.galleyTextStorage
        let contentStorage = textView.galleyContentStorage
        let layoutManager = textView.galleyTextLayoutManager

        storage.delegate = nil
        textView.delegate = nil

        editorController.layoutManagerDelegate.resetTrackedFragments()
        layoutManager.invalidateLayout(for: contentStorage.documentRange)
        contentStorage.removeTextLayoutManager(layoutManager)
        layoutManager.textContainer = nil
        editorController.scrollView.documentView = nil

        Self.releaseLayerBackingStores(in: textView)
        Self.releaseLayerBackingStores(in: editorController.scrollView)
        Self.releaseLayerBackingStores(in: lineNumberGutterView)

        if storage.length > 0 {
            storage.beginEditing()
            storage.deleteCharacters(in: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }

        pooledShells.append(
            PooledShell(
                editorController: editorController,
                lineNumberGutterView: lineNumberGutterView
            )
        )
    }

    public func drainForShutdown() {
        pooledShells.removeAll(keepingCapacity: false)
    }

    private func reattachTextKit2(
        editorController: GalleyEditorController,
        frame: NSRect,
        chromeMode: EditorChromeMode,
        repopulateText: String?
    ) {
        let textView = editorController.textView
        let storage = textView.galleyTextStorage
        let layoutManager = textView.galleyTextLayoutManager
        let contentStorage = textView.galleyContentStorage
        let textContainer = textView.galleyTextContainer

        storage.delegate = nil
        textView.delegate = nil

        if let repopulateText {
            storage.beginEditing()
            storage.replaceCharacters(
                in: NSRange(location: 0, length: storage.length),
                with: repopulateText
            )
            storage.endEditing()
        }

        let safeWidth = max(frame.width, 320)
        let safeHeight = max(frame.height, 240)
        let safeFrame = NSRect(origin: .zero, size: NSSize(width: safeWidth, height: safeHeight))
        let theme = GalleyEditorTheme.theme(for: chromeMode)
        let containerWidth = max(safeWidth - theme.leftGutterWidth * 2, 120)

        textContainer.size = NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = true

        layoutManager.textContainer = textContainer
        contentStorage.addTextLayoutManager(layoutManager)
        contentStorage.primaryTextLayoutManager = layoutManager

        editorController.scrollView.frame = safeFrame
        textView.frame = NSRect(origin: .zero, size: editorController.scrollView.contentSize)
        editorController.scrollView.documentView = textView

        storage.delegate = editorController
        textView.delegate = editorController

        if editorController.documentState.chromeMode != chromeMode {
            editorController.documentState.chromeMode = chromeMode
        }
        textView.applyTheme(theme)
        editorController.scrollView.backgroundColor = theme.canvasColor
        editorController.scrollView.contentView.scroll(to: .zero)
        editorController.scrollView.reflectScrolledClipView(editorController.scrollView.contentView)
    }
}

@MainActor
public final class WarmWorkspaceCache {
    public static let defaultWarmCapacity = 6

    public let capacity: Int
    public let shellPool: EmptyEditorShellPool

    private var lruOrder: [WorkspaceID] = []
    private var stacksById: [WorkspaceID: WarmWorkspaceStack] = [:]

    private var warmHits: Int = 0
    private var evictions: Int = 0
    private var rehydrations: Int = 0

    public init(
        capacity: Int = WarmWorkspaceCache.defaultWarmCapacity,
        shellPool: EmptyEditorShellPool = EmptyEditorShellPool()
    ) {
        self.capacity = max(1, capacity)
        self.shellPool = shellPool
    }

    public var count: Int {
        stacksById.count
    }

    public var lruWorkspaceIDs: [WorkspaceID] {
        lruOrder
    }

    public var stats: WarmWorkspaceCacheStats {
        WarmWorkspaceCacheStats(
            warmCount: stacksById.count,
            warmCapacity: capacity,
            pooledShellCount: shellPool.count,
            warmHits: warmHits,
            evictions: evictions,
            rehydrations: rehydrations,
            shellAllocations: shellPool.allocations,
            shellRecycles: shellPool.recycles
        )
    }

    public func contains(_ id: WorkspaceID) -> Bool {
        stacksById[id] != nil
    }

    public func stack(for id: WorkspaceID) -> WarmWorkspaceStack? {
        stacksById[id]
    }

    @discardableResult
    public func touch(_ id: WorkspaceID) -> WarmWorkspaceStack? {
        guard let stack = stacksById[id] else {
            return nil
        }
        promoteToMostRecentlyUsed(id)
        warmHits += 1
        return stack
    }

    public func popLRUIfFull(
        excluding protectedId: WorkspaceID? = nil
    ) -> (id: WorkspaceID, stack: WarmWorkspaceStack)? {
        guard stacksById.count >= capacity else {
            return nil
        }
        let candidateIndex = lruOrder.firstIndex { id in
            id != protectedId && stacksById[id]?.unfinishedSaves == 0
        }
        guard let index = candidateIndex else {
            return nil
        }
        let evictedId = lruOrder.remove(at: index)
        guard let evictedStack = stacksById.removeValue(forKey: evictedId) else {
            return nil
        }
        evictions += 1
        return (evictedId, evictedStack)
    }

    public func insert(
        _ stack: WarmWorkspaceStack,
        for id: WorkspaceID,
        isRehydration: Bool = false
    ) {
        stacksById[id] = stack
        promoteToMostRecentlyUsed(id)
        if isRehydration {
            rehydrations += 1
        }
    }

    @discardableResult
    public func remove(_ id: WorkspaceID) -> WarmWorkspaceStack? {
        guard let stack = stacksById.removeValue(forKey: id) else {
            return nil
        }
        if let index = lruOrder.firstIndex(of: id) {
            lruOrder.remove(at: index)
        }
        return stack
    }

    public func removeAll() -> [(id: WorkspaceID, stack: WarmWorkspaceStack)] {
        let ordered = lruOrder.compactMap { id -> (WorkspaceID, WarmWorkspaceStack)? in
            guard let stack = stacksById[id] else {
                return nil
            }
            return (id, stack)
        }
        lruOrder.removeAll(keepingCapacity: false)
        stacksById.removeAll(keepingCapacity: false)
        return ordered
    }

    private func promoteToMostRecentlyUsed(_ id: WorkspaceID) {
        if let existing = lruOrder.firstIndex(of: id) {
            lruOrder.remove(at: existing)
        }
        lruOrder.append(id)
    }
}
