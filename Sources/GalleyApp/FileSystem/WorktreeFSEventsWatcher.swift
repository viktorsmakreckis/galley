import CoreServices
import Dispatch
import Foundation
import GalleyCore
import os

private final class FSEventsCallbackBox: Sendable {
    private let handler: OSAllocatedUnfairLock<(@Sendable ([String], [String], Bool) -> Void)?>

    init(handler: @escaping @Sendable ([String], [String], Bool) -> Void) {
        self.handler = OSAllocatedUnfairLock(initialState: handler)
    }

    func invalidate() {
        handler.withLock { $0 = nil }
    }

    func deliver(paths: [String], directorySubtreePaths: [String], requiresFullRescan: Bool) {
        let callback = handler.withLock { $0 }
        callback?(paths, directorySubtreePaths, requiresFullRescan)
    }
}

private func fsEventsStreamCallback(
    _ streamRef: ConstFSEventStreamRef,
    _ clientCallBackInfo: UnsafeMutableRawPointer?,
    _ numEvents: Int,
    _ eventPaths: UnsafeMutableRawPointer,
    _ eventFlags: UnsafePointer<FSEventStreamEventFlags>,
    _ eventIds: UnsafePointer<FSEventStreamEventId>
) {
    guard let clientCallBackInfo, numEvents > 0 else {
        return
    }

    let box = Unmanaged<FSEventsCallbackBox>.fromOpaque(clientCallBackInfo).takeUnretainedValue()
    let rawPaths = eventPaths.assumingMemoryBound(to: UnsafePointer<CChar>?.self)
    let rescanMask = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs
            | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped
            | kFSEventStreamEventFlagRootChanged
    )
    let isDirFlag = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)
    let directorySubtreeChangeMask = FSEventStreamEventFlags(
        kFSEventStreamEventFlagItemRenamed
            | kFSEventStreamEventFlagItemRemoved
    )

    var paths: [String] = []
    paths.reserveCapacity(numEvents)
    var directorySubtreePaths: [String] = []
    var requiresFullRescan = false

    for index in 0..<numEvents {
        let flags = eventFlags[index]
        if (flags & rescanMask) != 0 {
            requiresFullRescan = true
        }
        if let cPath = rawPaths[index] {
            let path = String(cString: cPath)
            paths.append(path)
            if (flags & isDirFlag) != 0 && (flags & directorySubtreeChangeMask) != 0 {
                directorySubtreePaths.append(path)
            }
        }
    }

    box.deliver(
        paths: paths,
        directorySubtreePaths: directorySubtreePaths,
        requiresFullRescan: requiresFullRescan
    )
}

public final class WorktreeFSEventsWatcher: Sendable {
    private struct StreamHandle: @unchecked Sendable {
        let ref: FSEventStreamRef
    }

    private enum LifecycleState: Sendable {
        case stopped
        /// Without a stream, nothing but the tree is read.
        case running(stream: StreamHandle?, callbackBox: FSEventsCallbackBox)
    }

    private struct GenerationState: Sendable {
        var nextGeneration: UInt64 = 0
        var activeGeneration: UInt64?
        /// The one whose whole tree is being read, and will be reported.
        var readingGeneration: UInt64?
    }

    private static let streamQueueKey = DispatchSpecificKey<UInt8>()
    private static let workerQueueKey = DispatchSpecificKey<UInt8>()

    public let rootPath: CanonicalFilePath

    private let readsTree: Bool
    private let documentIO: CoordinatedDocumentIO
    private let latency: CFTimeInterval
    private let signposts: GalleySignposts
    private let deliveryQueue: DispatchQueue?
    private let onEvent: @Sendable (WorktreeWatcherEvent) -> Void

    private let streamQueue: DispatchQueue
    private let workerQueue: DispatchQueue
    private let coalescer = FSEventBatchCoalescer()
    /// Reading a large folder takes long, and the open documents don't wait for that.
    private let documentQueue: DispatchQueue
    private let documentCoalescer = FSEventBatchCoalescer()

    private let streamControlLock = NSLock()
    private let lifecycleLock = OSAllocatedUnfairLock(initialState: LifecycleState.stopped)
    private let generationLock = OSAllocatedUnfairLock(initialState: GenerationState())
    private let snapshotLock = OSAllocatedUnfairLock<WorktreeSnapshot?>(initialState: nil)

    /// Without `readsTree`, only the open documents at or below `rootURL` are watched, and no folder is read. Then it
    /// can be a document itself, which doesn't have to exist yet.
    public init(
        rootURL: URL,
        readsTree: Bool = true,
        documentIO: CoordinatedDocumentIO,
        latency: CFTimeInterval = 0.15,
        signposts: GalleySignposts = .shared,
        deliveryQueue: DispatchQueue? = nil,
        onEvent: @escaping @Sendable (WorktreeWatcherEvent) -> Void
    ) throws {
        guard rootURL.isFileURL else {
            throw WorktreeWatcherError.invalidRootURL(rootURL)
        }

        self.readsTree = readsTree
        self.rootPath = CanonicalFilePath(url: rootURL)
        self.documentIO = documentIO
        self.latency = latency
        self.signposts = signposts
        self.deliveryQueue = deliveryQueue
        self.onEvent = onEvent

        let streamQueue = DispatchQueue(label: "com.galley.filesystem.fsevents", qos: .userInitiated)
        let workerQueue = DispatchQueue(label: "com.galley.filesystem.worktree", qos: .userInitiated)
        let documentQueue = DispatchQueue(label: "com.galley.filesystem.documents", qos: .userInitiated)
        streamQueue.setSpecific(key: Self.streamQueueKey, value: 1)
        workerQueue.setSpecific(key: Self.workerQueueKey, value: 1)
        documentQueue.setSpecific(key: Self.workerQueueKey, value: 1)
        self.streamQueue = streamQueue
        self.workerQueue = workerQueue
        self.documentQueue = documentQueue
    }

    deinit {
        stop()
    }

    /// `nil` until the tree was read for the first time.
    public var currentSnapshot: WorktreeSnapshot? {
        snapshotLock.withLock { $0 }
    }

    public var isRunning: Bool {
        generationLock.withLock { $0.activeGeneration != nil }
    }

    /// Reads the tree in the background, and watches the root for changes. A second call does nothing.
    ///
    /// Without `watchesChanges`, it only reads the tree.
    public func start(watchesChanges: Bool = true) throws {
        streamControlLock.lock()
        defer { streamControlLock.unlock() }

        let alreadyRunning = lifecycleLock.withLock { state -> Bool in
            if case .running = state {
                return true
            }
            return false
        }
        guard !alreadyRunning else {
            return
        }

        let generation = generationLock.withLock { state -> UInt64 in
            state.nextGeneration &+= 1
            return state.nextGeneration
        }

        let callbackBox = FSEventsCallbackBox { [weak self] paths, directorySubtreePaths, requiresFullRescan in
            self?.handleFSEvents(
                paths: paths,
                directorySubtreePaths: directorySubtreePaths,
                requiresFullRescan: requiresFullRescan,
                generation: generation
            )
        }

        guard watchesChanges else {
            generationLock.withLock { $0.activeGeneration = generation }
            lifecycleLock.withLock { $0 = .running(stream: nil, callbackBox: callbackBox) }
            readWholeTree(generation: generation)
            return
        }

        let retainedBoxPtr = Unmanaged.passRetained(callbackBox).toOpaque()
        defer {
            Unmanaged<FSEventsCallbackBox>.fromOpaque(retainedBoxPtr).release()
        }

        var context = FSEventStreamContext(
            version: 0,
            info: retainedBoxPtr,
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<FSEventsCallbackBox>.fromOpaque(info).retain()
                return UnsafeRawPointer(info)
            },
            release: { info in
                guard let info else { return }
                Unmanaged<FSEventsCallbackBox>.fromOpaque(info).release()
            },
            copyDescription: nil
        )

        let pathsToWatch = [rootPath.path] as CFArray
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagFileEvents
                // Nothing else tells when a folder above is renamed.
                | kFSEventStreamCreateFlagWatchRoot
        )

        guard let streamRef = FSEventStreamCreate(
            kCFAllocatorDefault,
            fsEventsStreamCallback,
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            callbackBox.invalidate()
            throw WorktreeWatcherError.streamCreationFailed(path: rootPath.path)
        }

        FSEventStreamSetDispatchQueue(streamRef, streamQueue)

        let streamHandle = StreamHandle(ref: streamRef)
        generationLock.withLock { $0.activeGeneration = generation }
        lifecycleLock.withLock {
            $0 = .running(stream: streamHandle, callbackBox: callbackBox)
        }

        // The first change waits for the tree, which is read after the stream has started. So no change is lost.
        let hasStarted = streamQueue.sync {
            let hasStarted = FSEventStreamStart(streamRef)
            if hasStarted {
                readWholeTree(generation: generation)
            }
            return hasStarted
        }
        guard hasStarted else {
            lifecycleLock.withLock { $0 = .stopped }
            generationLock.withLock { $0.activeGeneration = nil }
            callbackBox.invalidate()
            // FSEvents.h requires keeping the dispatch queue attached until FSEventStreamInvalidate.
            FSEventStreamInvalidate(streamRef)
            FSEventStreamRelease(streamRef)
            throw WorktreeWatcherError.streamStartFailed(path: rootPath.path)
        }
    }

    /// Reads the whole tree once more, unless such a read is still on its way. Reports what it finds in any case.
    func readTreeAgain() {
        if let generation = generationLock.withLock({ $0.activeGeneration }) {
            readWholeTree(generation: generation)
        }
    }

    /// Returns the tree when the read that is running has ended.
    func waitForTree() -> WorktreeSnapshot? {
        workerQueue.sync {}
        return currentSnapshot
    }

    private func readWholeTree(generation: UInt64) {
        let isNew = generationLock.withLock { state -> Bool in
            guard readsTree, state.readingGeneration != generation else {
                return false
            }
            state.readingGeneration = generation
            return true
        }
        guard isNew else {
            return
        }
        workerQueue.async { [weak self] in
            self?.updateTree(changedPaths: nil, isRequested: true, generation: generation)
        }
    }

    /// Comes before the answer is sent. Whoever gets that can ask for the next read.
    private func endReading(generation: UInt64) {
        generationLock.withLock { state in
            if state.readingGeneration == generation {
                state.readingGeneration = nil
            }
        }
    }

    /// Stops and releases the active `FSEventStream` idempotently. A walk that is running ends early.
    public func stop() {
        streamControlLock.lock()
        let running = lifecycleLock.withLock { state -> (StreamHandle?, FSEventsCallbackBox)? in
            guard case .running(let stream, let callbackBox) = state else {
                return nil
            }
            state = .stopped
            return (stream, callbackBox)
        }
        guard let (stream, callbackBox) = running else {
            streamControlLock.unlock()
            return
        }

        generationLock.withLock { $0.activeGeneration = nil }
        callbackBox.invalidate()
        coalescer.reset()
        documentCoalescer.reset()

        if let stream {
            FSEventStreamStop(stream.ref)
            FSEventStreamInvalidate(stream.ref)
            FSEventStreamRelease(stream.ref)
        }
        streamControlLock.unlock()
    }

    /// Flushes buffered `fseventsd` events and waits for in-flight coalesced background work to drain.
    public func flushSync() {
        if DispatchQueue.getSpecific(key: Self.streamQueueKey) == nil {
            streamControlLock.lock()
            let activeStream = lifecycleLock.withLock { state -> StreamHandle? in
                guard case .running(let stream, _) = state else {
                    return nil
                }
                return stream
            }
            if let activeStream {
                FSEventStreamFlushSync(activeStream.ref)
            }
            streamControlLock.unlock()
            streamQueue.sync {}
        }

        if DispatchQueue.getSpecific(key: Self.workerQueueKey) == nil {
            workerQueue.sync {}
            documentQueue.sync {}
        }
    }

    private func isActive(generation: UInt64) -> Bool {
        generationLock.withLock { $0.activeGeneration == generation }
    }

    private func handleFSEvents(
        paths: [String],
        directorySubtreePaths: [String],
        requiresFullRescan: Bool,
        generation: UInt64
    ) {
        guard isActive(generation: generation) else {
            return
        }
        func process(
            on queue: DispatchQueue,
            _ coalescer: FSEventBatchCoalescer,
            _ work: @escaping @Sendable (WorktreeFSEventsWatcher, CoalescedFSEventBatch) -> Void
        ) {
            guard let initialBatch = coalescer.enqueue(
                paths: paths,
                directorySubtreePaths: directorySubtreePaths,
                requiresFullRescan: requiresFullRescan
            ) else {
                return
            }
            queue.async { [weak self] in
                var nextBatch: CoalescedFSEventBatch? = initialBatch
                while let batch = nextBatch, let self, self.isActive(generation: generation) {
                    work(self, batch)
                    guard self.isActive(generation: generation) else {
                        return
                    }
                    nextBatch = coalescer.finishDrain()
                }
            }
        }

        if readsTree {
            process(on: workerQueue, coalescer) { watcher, batch in
                let signpostState = watcher.signposts.beginInterval(.worktreeReload)
                defer { watcher.signposts.endInterval(.worktreeReload, signpostState) }
                watcher.updateTree(changedPaths: batch.requiresFullRescan ? nil : batch.paths, generation: generation)
            }
        }
        process(on: documentQueue, documentCoalescer) { watcher, batch in
            watcher.reportDocuments(in: batch, generation: generation)
        }
    }

    private func reportDocuments(in batch: CoalescedFSEventBatch, generation: UInt64) {
        for buffer in resolveAffectedBuffers(for: batch) {
            guard isActive(generation: generation) else {
                return
            }
            reportChange(of: buffer, generation: generation)
        }
        reportLinks(in: batch, generation: generation)
    }

    /// Reads everything when `changedPaths` is `nil`. Someone waits for the answer when it `isRequested`.
    private func updateTree(changedPaths: [String]?, isRequested: Bool = false, generation: UInt64) {
        let isCancelled = { [weak self] in
            self?.isActive(generation: generation) != true
        }
        let previousSnapshot = currentSnapshot
        do {
            let updatedSnapshot: WorktreeSnapshot
            if let changedPaths, let previousSnapshot {
                updatedSnapshot = try previousSnapshot.applying(changedPaths: changedPaths, isCancelled: isCancelled)
            } else {
                updatedSnapshot = try WorktreeWalker.walk(rootPath: rootPath.path, isCancelled: isCancelled)
            }

            if isRequested {
                endReading(generation: generation)
            }
            if !isCancelled(), isRequested || updatedSnapshot != previousSnapshot {
                snapshotLock.withLock { $0 = updatedSnapshot }
                emit(
                    .worktreeUpdated(snapshot: updatedSnapshot, changedPaths: changedPaths ?? []),
                    generation: generation
                )
            }
        } catch WorktreeError.rootNotFound where previousSnapshot != nil && !isRequested {
            // The documents in it are reported missing.
        } catch let error as WorktreeError {
            if isRequested {
                endReading(generation: generation)
            }
            emit(.treeUnreadable(error), generation: generation)
        } catch {
            // The walk was cancelled.
        }
    }

    /// A buffer is known by its real file. Nothing happens there when a link to it goes away, comes back or changes.
    private func reportLinks(in batch: CoalescedFSEventBatch, generation: UInt64) {
        let links = documentIO.trackedBuffers().compactMap { buffer in
            WorkspaceCoordinator.writtenPath(for: buffer.url, under: rootPath.url)
                .map { (path: rootPath.path + "/" + $0, buffer: buffer) }
        }.filter { $0.path != $0.buffer.canonicalPath.path }
        guard !links.isEmpty else {
            return
        }
        // A folder on the way can be a link too, and that is not reported as a folder.
        let changedPaths = normalizeWorkspacePaths(batch.paths + batch.directorySubtreePaths)
        for (path, buffer) in links
            where batch.requiresFullRescan
            || isBufferPathAffected(path, changedPaths: changedPaths, directorySubtreePaths: changedPaths)
        {
            if access(buffer.url.path, F_OK) == 0 {
                reportChange(of: documentIO.followLink(of: buffer), generation: generation)
            } else {
                emit(.documentMissing(url: buffer.url), generation: generation)
            }
        }
    }

    private func reportChange(
        of buffer: (canonicalPath: CanonicalFilePath, url: URL),
        accepting unfinished: Data? = nil,
        generation: UInt64
    ) {
        do {
            switch try documentIO.evaluateExternalChangeSync(for: buffer.canonicalPath, accepting: unfinished) {
            case nil:
                break
            case .settled(let url, let outcome, let state):
                emit(.documentReloaded(url: url, outcome: outcome, state: state), generation: generation)
                if documentIO.isRespelled(buffer.canonicalPath) {
                    emit(.documentMissing(url: url), generation: generation)
                }
            case .unfinished(let sha256):
                // Other files and other changes don't wait for this one. `asyncAfter` can come a tenth later than asked.
                let timer = DispatchSource.makeTimerSource(flags: .strict, queue: documentQueue)
                timer.schedule(deadline: .now() + CoordinatedDocumentIO.timeToFinishWriting, leeway: .nanoseconds(0))
                timer.setEventHandler { [weak self] in
                    timer.cancel()
                    guard let self, isActive(generation: generation) else {
                        return
                    }
                    reportChange(of: buffer, accepting: sha256, generation: generation)
                }
                timer.resume()
            }
        } catch CoordinatedDocumentIOError.fileNotFound {
            emit(.documentMissing(url: buffer.url), generation: generation)
        } catch {
            emit(
                .watcherError(
                    "Document reload failed for \(buffer.url.path(percentEncoded: false)): \(error)"
                ),
                generation: generation
            )
        }
    }

    private func resolveAffectedBuffers(
        for batch: CoalescedFSEventBatch
    ) -> [(canonicalPath: CanonicalFilePath, url: URL)] {
        let workspaceBuffers = documentIO.trackedBuffers().filter {
            $0.canonicalPath.isEqualOrDescendant(of: rootPath)
        }
        guard !workspaceBuffers.isEmpty else {
            return []
        }
        if batch.requiresFullRescan {
            return workspaceBuffers
        }

        let changedPaths = normalizeWorkspacePaths(batch.paths)
        let directorySubtreePaths = normalizeWorkspacePaths(batch.directorySubtreePaths)

        guard !changedPaths.isEmpty || !directorySubtreePaths.isEmpty else {
            return []
        }

        return workspaceBuffers.filter { buffer in
            isBufferPathAffected(
                buffer.canonicalPath.path,
                changedPaths: changedPaths,
                directorySubtreePaths: directorySubtreePaths
            )
        }
    }

    private func normalizeWorkspacePaths(_ rawPaths: [String]) -> Set<String> {
        let rootPrefix = rootPath.path == "/" ? "/" : rootPath.path + "/"
        var normalizedPaths = Set<String>()
        normalizedPaths.reserveCapacity(rawPaths.count)

        for rawPath in rawPaths {
            if rawPath == rootPath.path || rawPath.hasPrefix(rootPrefix) {
                normalizedPaths.insert(rawPath)
            } else {
                let normalized = CanonicalFilePath(path: rawPath).path
                if normalized == rootPath.path || normalized.hasPrefix(rootPrefix) {
                    normalizedPaths.insert(normalized)
                }
            }
        }

        return normalizedPaths
    }

    private func isBufferPathAffected(
        _ bufferPath: String,
        changedPaths: Set<String>,
        directorySubtreePaths: Set<String>
    ) -> Bool {
        if changedPaths.contains(bufferPath) {
            return true
        }
        guard !directorySubtreePaths.isEmpty else {
            return false
        }

        var current = bufferPath
        while current.utf8.count > rootPath.path.utf8.count,
              let slash = current.lastIndex(of: "/") {
            let parent = slash == current.startIndex ? "/" : String(current[..<slash])
            if directorySubtreePaths.contains(parent) {
                return true
            }
            if parent == rootPath.path {
                break
            }
            current = parent
        }
        return false
    }

    private func emit(_ event: WorktreeWatcherEvent, generation: UInt64) {
        guard isActive(generation: generation) else {
            return
        }
        if let deliveryQueue {
            deliveryQueue.async { [weak self] in
                guard let self, self.isActive(generation: generation) else {
                    return
                }
                self.onEvent(event)
            }
        } else {
            onEvent(event)
        }
    }
}
