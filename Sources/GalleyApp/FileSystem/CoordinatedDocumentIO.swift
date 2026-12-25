import Darwin
import Dispatch
import Foundation
import GalleyCore
import os

public final class CoordinatedDocumentIO: Sendable {
    private struct TrackedBufferRecord: Sendable {
        static let maxPendingSelfSaves = 256

        var url: URL
        var state: BufferSyncState
        var saveEpoch: UInt64
        var pendingSelfSaves: [FileIdentity]
        /// What the file held in the version that `state` knows, if that was read or written here.
        var contents: DecodedDocument?
        var trace: FileTrace?

        /// Whether another app can be in the middle of writing the file. It is empty then, or it ends too early.
        func looksUnfinished(_ read: FileRead) -> Bool {
            let identity = read.snapshot.identity
            guard identity.sha256 != state.knownDiskSHA256, !pendingSelfSaves.contains(identity) else {
                return false
            }
            if read.bytes.isEmpty {
                return true
            }
            // Bytes, because a cut through a letter changes how the whole text is decoded.
            guard let contents, let known = try? FileCodec.encode(contents.text, metadata: contents.metadata) else {
                return false
            }
            return read.bytes.count < known.count && known.prefix(read.bytes.count) == read.bytes
        }

        mutating func appendPendingSelfSave(_ identity: FileIdentity) {
            guard !pendingSelfSaves.contains(identity) else {
                return
            }
            if pendingSelfSaves.count >= Self.maxPendingSelfSaves {
                pendingSelfSaves.removeFirst(pendingSelfSaves.count - Self.maxPendingSelfSaves + 1)
            }
            pendingSelfSaves.append(identity)
        }

        mutating func removePendingSelfSave(_ identity: FileIdentity) {
            if let index = pendingSelfSaves.lastIndex(of: identity) {
                pendingSelfSaves.remove(at: index)
            }
        }
    }

    private struct State: Sendable {
        var buffers: [CanonicalFilePath: TrackedBufferRecord] = [:]
        var queues: [CanonicalFilePath: DispatchQueue] = [:]
        var epochCounter: UInt64 = 0
        var mainThreadIOBlocks: Int = 0

        mutating func nextEpoch() -> UInt64 {
            epochCounter &+= 1
            return epochCounter
        }
    }

    struct FileRead {
        let snapshot: DocumentSnapshot
        let bytes: Data

        var contents: DecodedDocument {
            DecodedDocument(text: snapshot.text, metadata: snapshot.metadata)
        }
    }

    enum ExternalChange: Sendable {
        case settled(url: URL, outcome: DocumentReloadOutcome, state: BufferSyncState)
        /// Look again after `timeToFinishWriting`, and pass the hash to accept this version if it is still there.
        case unfinished(sha256: Data)
    }

    static let timeToFinishWriting: TimeInterval = 0.25

    private final class PendingSaveCapture {
        var identity: FileIdentity?
        var createdRecord = false
        var epoch: UInt64 = 0
    }

    /// Brings the text of a save to safety before the file itself is written.
    typealias KeepText = @MainActor @Sendable () async throws -> Void

    private let queueLabel: String
    private let disk: DiskCalls
    private let flush: @Sendable (URL) throws -> Void
    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    public init(
        queueLabel: String = "com.galley.filesystem.io",
        disk: DiskCalls = DiskCalls(),
        flush: (@Sendable (URL) throws -> Void)? = nil
    ) {
        self.queueLabel = queueLabel
        self.disk = disk
        self.flush = flush ?? { try AtomicFileWriter.flush($0, disk: disk) }
    }

    public var mainThreadIOBlockCount: Int {
        stateLock.withLock { $0.mainThreadIOBlocks }
    }

    public func load(url: URL, track: Bool = true, allowsLargeFile: Bool = false) async throws -> DocumentSnapshot {
        try await runOnIOQueue(for: url) {
            try self.loadSync(url: url, track: track, allowsLargeFile: allowsLargeFile)
        }
    }

    public func save(
        text: String,
        metadata: DocumentMetadata,
        to url: URL,
        replacing replaceable: ReplaceableFile? = nil
    ) async throws -> AtomicWriteResult {
        try await saveDocument(text: text, metadata: metadata, to: url, replacing: replaceable).result
    }

    /// Also returns the metadata that belongs to `text` now that it is in the file. A file that has to be written in
    /// place stays as it is without `keepText`, or when that fails.
    func saveDocument(
        text: String,
        metadata: DocumentMetadata,
        to url: URL,
        replacing replaceable: ReplaceableFile?,
        keepingText keepText: KeepText? = nil
    ) async throws -> (result: AtomicWriteResult, metadata: DocumentMetadata) {
        func save(inPlace: Bool) async throws -> (result: AtomicWriteResult, metadata: DocumentMetadata) {
            try await runOnIOQueue(for: url) {
                // The bytes of a string from AppKit are slow to walk through.
                var text = text
                text.makeContiguousUTF8()
                var metadata = metadata.withLineEndings(for: text)
                let result = try self.saveSync(
                    text: text, metadata: metadata, to: url, replacing: replaceable, inPlace: inPlace
                )
                metadata.posixPermissions = result.posixPermissions
                return (result, metadata)
            }
        }

        do {
            let saved = try await save(inPlace: false)
            // The text is written. That a disk can't promise more is no reason to say that the save failed.
            try? await flushFile(at: url)
            return saved
        } catch CoordinatedDocumentIOError.atomicWriteError(.needsWriteInPlace(let path)) {
            guard let keepText else {
                throw CoordinatedDocumentIOError.atomicWriteError(.needsWriteInPlace(path: path))
            }
            try await keepText()
            let saved = try await save(inPlace: true)
            do {
                try await flushFile(at: url)
            } catch let error as AtomicFileWriterError {
                if case .posixError(_, let code, _) = error, error.isRefusal {
                    throw CoordinatedDocumentIOError.atomicWriteError(.leftDamaged(path: path, code: code))
                }
            }
            return saved
        }
    }

    /// Not on the queue of the file. The watcher waits for that one, and a slow disk would hold up the news about all
    /// other files in the folder.
    private func flushFile(at url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            DispatchQueue.global(qos: .userInitiated).async { [flush] in
                continuation.resume(with: Result { try flush(url) })
            }
        }
    }

    /// For a reload nobody asked for: gives another app time to finish writing. Leaves what is known about the file alone.
    func loadFinishedFile(url: URL) async throws -> DocumentSnapshot {
        let canonicalPath = CanonicalFilePath(url: url)
        var unfinished: Data?
        while true {
            let (snapshot, looksUnfinished) = try await runOnIOQueue(for: url) {
                let read = try self.coordinatedReadSync(url: url)
                let record = self.stateLock.withLock { $0.buffers[canonicalPath] }
                return (read.snapshot, record?.looksUnfinished(read) == true)
            }
            guard looksUnfinished, snapshot.identity.sha256 != unfinished else {
                return snapshot
            }
            unfinished = snapshot.identity.sha256
            try await Task.sleep(for: .seconds(Self.timeToFinishWriting))
        }
    }

    /// Why the version on the disk isn't shown by itself. `nil` when it would be, or when it is the one with `sha256`.
    func reasonNotToShow(_ url: URL, unlessItIs sha256: Data) async -> CoordinatedDocumentIOError? {
        let canonicalPath = CanonicalFilePath(url: url)
        return try? await runOnIOQueue(for: url) {
            do {
                try TextFileCheck.check(url, allowsLargeFile: false)
                return nil
            } catch let reason as CoordinatedDocumentIOError where reason.isAboutContent {
                let record = self.stateLock.withLock { $0.buffers[canonicalPath] }
                let contents = record?.state.knownDiskSHA256 == sha256 ? record?.contents : nil
                let byteCount = contents.flatMap { try? FileCodec.encode($0.text, metadata: $0.metadata).count }
                return TextFileCheck.holds(sha256, byteCount: byteCount, at: url) ? nil : reason
            }
        }
    }

    /// `.echoIgnored` also stands for a version that isn't shown by itself. `reasonNotToShow` tells them apart.
    public func evaluateExternalChange(
        at url: URL
    ) async throws -> (outcome: DocumentReloadOutcome, state: BufferSyncState)? {
        let canonicalPath = CanonicalFilePath(url: url)
        var unfinished: Data?
        while true {
            let accepted = unfinished
            let change = try await runOnIOQueue(for: url) {
                try self.evaluateExternalChangeOnIOQueue(for: canonicalPath, accepting: accepted)
            }
            switch change {
            case nil:
                return nil
            case .settled(_, let outcome, let state):
                return (outcome, state)
            case .unfinished(let sha256):
                unfinished = sha256
                try await Task.sleep(for: .seconds(Self.timeToFinishWriting))
            }
        }
    }

    /// Without `contents`, those from before stay if `bufferState` knows the same version of the file.
    public func registerBuffer(url: URL, state bufferState: BufferSyncState, contents: DecodedDocument? = nil) {
        let canonicalPath = CanonicalFilePath(url: url)
        stateLock.withLock { state in
            let epoch = state.nextEpoch()
            let before = state.buffers[canonicalPath]
            let isSameVersion = before?.state.knownDiskSHA256 == bufferState.knownDiskSHA256
            state.buffers[canonicalPath] = TrackedBufferRecord(
                url: url,
                state: bufferState,
                saveEpoch: epoch,
                pendingSelfSaves: [],
                contents: contents ?? (isSameVersion ? before?.contents : nil),
                trace: before?.trace
            )
        }
        keepTrace(of: url, for: canonicalPath)
    }

    /// The document that was read from `oldURL` goes on at `newURL`.
    func moveBuffer(from oldURL: URL, to newURL: URL, state bufferState: BufferSyncState) {
        let oldPath = trackedPath(of: oldURL)
        let record = stateLock.withLock { $0.buffers.removeValue(forKey: oldPath) }
        let isSameVersion = record?.state.knownDiskSHA256 == bufferState.knownDiskSHA256
        registerBuffer(url: newURL, state: bufferState, contents: isSameVersion ? record?.contents : nil)
    }

    /// A link that was changed leads to another file. From now on, the buffer is known by that one.
    func followLink(
        of buffer: (canonicalPath: CanonicalFilePath, url: URL)
    ) -> (canonicalPath: CanonicalFilePath, url: URL) {
        let newPath = CanonicalFilePath(url: buffer.url)
        if newPath != buffer.canonicalPath {
            stateLock.withLock { state in
                let record = state.buffers.removeValue(forKey: buffer.canonicalPath)
                state.buffers[newPath] = state.buffers[newPath] ?? record
            }
        }
        return (newPath, buffer.url)
    }

    /// Looks for the file of a tracked buffer, after the work on it that was asked for earlier.
    func whereabouts(of url: URL) async -> FileWhereabouts {
        let path = trackedPath(of: url)
        return await withCheckedContinuation { continuation in
            ioQueue(for: path).async {
                let trace = self.stateLock.withLock { $0.buffers[path]?.trace }
                if FileManager.default.fileExists(atPath: url.path) {
                    continuation.resume(returning: trace?.respelled(url).map(FileWhereabouts.moved) ?? .inPlace)
                } else {
                    let newURL = trace?.find().flatMap { FileTrace.isOldVersion($0, of: url) ? nil : $0 }
                    continuation.resume(returning: newURL.map(FileWhereabouts.moved) ?? .gone)
                }
            }
        }
    }

    /// Whether only upper and lower case in the path of the file have changed.
    func isRespelled(_ canonicalPath: CanonicalFilePath) -> Bool {
        let record = stateLock.withLock { $0.buffers[canonicalPath] }
        return record.flatMap { $0.trace?.respelled($0.url) } != nil
    }

    /// A buffer that was opened through a link is known by the path of the real file, also when the link is gone.
    private func trackedPath(of url: URL) -> CanonicalFilePath {
        let path = CanonicalFilePath(url: url)
        let buffers = trackedBuffers()
        guard !buffers.contains(where: { $0.canonicalPath == path }) else {
            return path
        }
        return buffers.first { $0.url.standardizedFileURL == url.standardizedFileURL }?.canonicalPath ?? path
    }

    /// A read or a save can find or leave another file at the path. The old trace would lead to a backup of it then.
    private func keepTrace(of url: URL, for canonicalPath: CanonicalFilePath) {
        ioQueue(for: canonicalPath).async {
            guard let record = self.stateLock.withLock({ $0.buffers[canonicalPath] }),
                  record.trace?.leads(to: url) != true,
                  let trace = FileTrace(of: url)
            else {
                return
            }
            self.stateLock.withLock { $0.buffers[canonicalPath]?.trace = trace }
        }
    }

    public func unregisterBuffer(url: URL) {
        let canonicalPath = CanonicalFilePath(url: url)
        stateLock.withLock { state in
            _ = state.buffers.removeValue(forKey: canonicalPath)
        }
    }

    public func trackedBuffers() -> [(canonicalPath: CanonicalFilePath, url: URL)] {
        stateLock.withLock { state in
            state.buffers
                .map { (canonicalPath: $0.key, url: $0.value.url) }
                .sorted { $0.canonicalPath.path.utf8.lexicographicallyPrecedes($1.canonicalPath.path.utf8) }
        }
    }

    public func syncState(for url: URL) -> BufferSyncState? {
        let canonicalPath = CanonicalFilePath(url: url)
        return stateLock.withLock { $0.buffers[canonicalPath]?.state }
    }

    @discardableResult
    public func markBufferEdited(url: URL) -> BufferSyncState? {
        let canonicalPath = CanonicalFilePath(url: url)
        return stateLock.withLock { state in
            guard var record = state.buffers[canonicalPath] else {
                return nil
            }
            let transition = BufferSyncReducer.reduce(state: record.state, event: .bufferEdited)
            record.state = transition.state
            state.buffers[canonicalPath] = record
            return record.state
        }
    }

    @discardableResult
    public func markBufferRevertedToBase(url: URL) -> BufferSyncState? {
        let canonicalPath = CanonicalFilePath(url: url)
        return stateLock.withLock { state in
            guard var record = state.buffers[canonicalPath] else {
                return nil
            }
            let transition = BufferSyncReducer.reduce(state: record.state, event: .bufferRevertedToBase)
            record.state = transition.state
            state.buffers[canonicalPath] = record
            return record.state
        }
    }

    @discardableResult
    public func keepMyEdits(url: URL) -> BufferSyncTransition? {
        let canonicalPath = CanonicalFilePath(url: url)
        return stateLock.withLock { state in
            guard var record = state.buffers[canonicalPath] else {
                return nil
            }
            let transition = BufferSyncReducer.reduce(state: record.state, event: .keepMyEdits)
            record.state = transition.state
            state.buffers[canonicalPath] = record
            return transition
        }
    }

    func evaluateExternalChangeSync(
        for canonicalPath: CanonicalFilePath,
        accepting unfinished: Data? = nil
    ) throws -> ExternalChange? {
        dispatchPrecondition(condition: .notOnQueue(.main))
        let isTracked = stateLock.withLock { $0.buffers[canonicalPath] != nil }
        guard isTracked else {
            return nil
        }
        return try ioQueue(for: canonicalPath).sync {
            try self.evaluateExternalChangeOnIOQueue(for: canonicalPath, accepting: unfinished)
        }
    }

    func saveEpoch(for url: URL) -> UInt64? {
        let canonicalPath = CanonicalFilePath(url: url)
        return stateLock.withLock { $0.buffers[canonicalPath]?.saveEpoch }
    }

    func commitExternalSnapshot(
        _ snapshot: DocumentSnapshot,
        for canonicalPath: CanonicalFilePath,
        expectedSaveEpoch: UInt64
    ) -> (url: URL, outcome: DocumentReloadOutcome, state: BufferSyncState)? {
        stateLock.withLock { state in
            guard var record = state.buffers[canonicalPath] else {
                return nil
            }
            if record.saveEpoch != expectedSaveEpoch {
                return (url: record.url, outcome: .echoIgnored, state: record.state)
            }

            let transition = BufferSyncReducer.reduce(
                state: record.state,
                event: .externalDiskChange(snapshot.identity),
                pendingSelfSaves: Set(record.pendingSelfSaves)
            )
            record.state = transition.state

            let contents = DecodedDocument(text: snapshot.text, metadata: snapshot.metadata)
            let outcome: DocumentReloadOutcome
            switch transition.effect {
            case .echoIgnored, .none, .conflictDismissed, .reloadFromDisk:
                outcome = .echoIgnored
            case .autoReload:
                record.pendingSelfSaves.removeAll(keepingCapacity: true)
                record.contents = contents
                outcome = .autoReloaded(snapshot)
            case .conflictDetected:
                record.pendingSelfSaves.removeAll(keepingCapacity: true)
                record.contents = contents
                outcome = .conflictDetected(
                    diskInode: snapshot.identity.inode,
                    diskSHA256: snapshot.identity.sha256,
                    diskText: snapshot.text
                )
            }

            state.buffers[canonicalPath] = record
            return (url: record.url, outcome: outcome, state: record.state)
        }
    }

    /// Work on one file runs in order. A file on a disk that doesn't answer holds up no other file.
    private func ioQueue(for canonicalPath: CanonicalFilePath) -> DispatchQueue {
        stateLock.withLock { state in
            if let queue = state.queues[canonicalPath] {
                return queue
            }
            let queue = DispatchQueue(label: queueLabel, qos: .userInitiated)
            state.queues[canonicalPath] = queue
            return queue
        }
    }

    private func runOnIOQueue<T: Sendable>(
        for url: URL,
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let ioQueue = ioQueue(for: CanonicalFilePath(url: url))
        return try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func assertNotOnMainThread() {
        if Thread.isMainThread {
            stateLock.withLock { $0.mainThreadIOBlocks += 1 }
        }
        dispatchPrecondition(condition: .notOnQueue(.main))
    }

    private func loadSync(url: URL, track: Bool, allowsLargeFile: Bool) throws -> DocumentSnapshot {
        let read = try coordinatedReadSync(url: url, allowsLargeFile: allowsLargeFile)
        let snapshot = read.snapshot
        if track {
            stateLock.withLock { state in
                let epoch = state.nextEpoch()
                state.buffers[snapshot.canonicalPath] = TrackedBufferRecord(
                    url: url,
                    state: .clean(inode: snapshot.identity.inode, sha256: snapshot.identity.sha256),
                    saveEpoch: epoch,
                    pendingSelfSaves: [],
                    contents: read.contents
                )
            }
            keepTrace(of: url, for: snapshot.canonicalPath)
        }
        return snapshot
    }

    private func saveSync(
        text: String,
        metadata: DocumentMetadata,
        to url: URL,
        replacing replaceable: ReplaceableFile?,
        inPlace: Bool
    ) throws -> AtomicWriteResult {
        assertNotOnMainThread()
        guard url.isFileURL, !url.hasDirectoryPath else {
            throw CoordinatedDocumentIOError.invalidFileURL(url)
        }

        let encoded: Data
        do {
            encoded = try FileCodec.encode(text, metadata: metadata)
        } catch let error as FileCodecError {
            throw CoordinatedDocumentIOError.codecError(error)
        }

        let fileURL: URL
        do {
            // A link may have changed since the user asked for the save.
            fileURL = try replaceable?.fileURL ?? AtomicFileWriter.followingLinks(url)
        } catch let error as AtomicFileWriterError {
            throw CoordinatedDocumentIOError.atomicWriteError(error)
        }

        let canonicalPath = CanonicalFilePath(url: fileURL)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var writeOutcome: Result<AtomicWriteResult, Error>?

        // An app that has the file open knows the file, not the link.
        coordinator.coordinate(
            writingItemAt: fileURL,
            options: inPlace ? [] : [.forReplacing],
            error: &coordinationError
        ) { coordinatedURL in
            self.assertNotOnMainThread()
            let capture = PendingSaveCapture()
            let expectOwnChange = { (pendingIdentity: FileIdentity) in
                let (nextEpoch, created) = self.stateLock.withLock { state -> (UInt64, Bool) in
                    let nextEpoch = state.nextEpoch()
                    if var existing = state.buffers[canonicalPath] {
                        existing.url = url
                        existing.saveEpoch = nextEpoch
                        existing.appendPendingSelfSave(pendingIdentity)
                        state.buffers[canonicalPath] = existing
                        return (nextEpoch, false)
                    }
                    state.buffers[canonicalPath] = TrackedBufferRecord(
                        url: url,
                        state: .clean(
                            inode: pendingIdentity.inode,
                            sha256: pendingIdentity.sha256
                        ),
                        saveEpoch: nextEpoch,
                        pendingSelfSaves: [pendingIdentity]
                    )
                    return (nextEpoch, true)
                }
                capture.identity = pendingIdentity
                capture.epoch = nextEpoch
                capture.createdRecord = created
            }

            do {
                let result = inPlace
                    ? try AtomicFileWriter.writeInPlace(
                        encoded, to: coordinatedURL, replacing: replaceable, disk: disk, beforeWriting: expectOwnChange
                    )
                    : try AtomicFileWriter.write(
                        encoded,
                        to: coordinatedURL,
                        // Someone who saves a read-only file under a new name wants to go on writing there.
                        permissionsOfNewFile: metadata.posixPermissions.map { $0 | 0o600 } ?? 0o644,
                        replacing: replaceable,
                        disk: disk,
                        beforeRename: expectOwnChange
                    )

                self.stateLock.withLock { state in
                    if var existing = state.buffers[canonicalPath] {
                        let transition = BufferSyncReducer.reduce(
                            state: existing.state,
                            event: .didSave(result.identity)
                        )
                        existing.state = transition.state
                        existing.contents = DecodedDocument(text: text, metadata: metadata)
                        state.buffers[canonicalPath] = existing
                    }
                }
                self.keepTrace(of: url, for: canonicalPath)

                writeOutcome = .success(result)
            } catch {
                if let pendingIdentity = capture.identity {
                    let wasCreated = capture.createdRecord
                    let capturedEpoch = capture.epoch
                    self.stateLock.withLock { state in
                        if wasCreated {
                            if let existing = state.buffers[canonicalPath],
                               existing.saveEpoch == capturedEpoch {
                                state.buffers.removeValue(forKey: canonicalPath)
                            }
                        } else if var existing = state.buffers[canonicalPath] {
                            existing.removePendingSelfSave(pendingIdentity)
                            state.buffers[canonicalPath] = existing
                        }
                    }
                }

                if case AtomicFileWriterError.leftDamaged = error {
                    // What is there now is no version of anybody. Known here, it doesn't show as a change of another app,
                    // and the next save may replace it.
                    let left = try? Self.readFile(
                        url: url,
                        readPath: fileURL.path(percentEncoded: false),
                        allowsLargeFile: true
                    )
                    self.stateLock.withLock { state in
                        state.buffers[canonicalPath]?.contents = nil
                        state.buffers[canonicalPath]?.state = .dirty(
                            baseInode: left?.snapshot.identity.inode ?? 0,
                            baseSHA256: left?.snapshot.identity.sha256 ?? Data()
                        )
                    }
                }

                if let atomicError = error as? AtomicFileWriterError {
                    writeOutcome = .failure(CoordinatedDocumentIOError.atomicWriteError(atomicError))
                } else {
                    writeOutcome = .failure(error)
                }
            }
        }

        if let coordinationError {
            throw mapCoordinationError(coordinationError, path: url.path(percentEncoded: false))
        }
        guard let writeOutcome else {
            throw CoordinatedDocumentIOError.coordinationFailed(
                path: url.path(percentEncoded: false),
                message: "File coordination write accessor did not execute."
            )
        }
        return try writeOutcome.get()
    }

    private func evaluateExternalChangeOnIOQueue(
        for canonicalPath: CanonicalFilePath,
        accepting unfinished: Data?
    ) throws -> ExternalChange? {
        assertNotOnMainThread()
        guard let record = stateLock.withLock({ $0.buffers[canonicalPath] }) else {
            return nil
        }

        let read: FileRead
        do {
            read = try coordinatedReadSync(url: record.url)
        } catch let error as CoordinatedDocumentIOError where error.isAboutContent {
            keepTrace(of: record.url, for: canonicalPath)
            return .settled(url: record.url, outcome: .echoIgnored, state: record.state)
        }
        keepTrace(of: record.url, for: canonicalPath)
        let sha256 = read.snapshot.identity.sha256
        if sha256 != unfinished, record.looksUnfinished(read) {
            return .unfinished(sha256: sha256)
        }
        return commitExternalSnapshot(
            read.snapshot,
            for: canonicalPath,
            expectedSaveEpoch: record.saveEpoch
        ).map { .settled(url: $0.url, outcome: $0.outcome, state: $0.state) }
    }

    private func coordinatedReadSync(url: URL, allowsLargeFile: Bool = false) throws -> FileRead {
        assertNotOnMainThread()
        guard url.isFileURL, !url.hasDirectoryPath else {
            throw CoordinatedDocumentIOError.invalidFileURL(url)
        }
        // The coordinator opens the item itself before it calls back, and a named pipe would make it wait too.
        let path = url.path(percentEncoded: false)
        var info = stat()
        if stat(path, &info) == 0, info.st_mode & S_IFMT != S_IFREG {
            throw CoordinatedDocumentIOError.notRegularFile(path: path)
        }

        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var readOutcome: Result<FileRead, Error>?

        coordinator.coordinate(
            readingItemAt: url,
            options: [.withoutChanges],
            error: &coordinationError
        ) { coordinatedURL in
            self.assertNotOnMainThread()
            let readPath = coordinatedURL.path(percentEncoded: false)
            // While another app has the file open, the coordinator goes along with a rename without a word.
            guard readPath == path || access(path, F_OK) == 0 else {
                readOutcome = .failure(CoordinatedDocumentIOError.fileNotFound(path: path))
                return
            }
            readOutcome = Result {
                try Self.readFile(url: url, readPath: readPath, allowsLargeFile: allowsLargeFile)
            }
        }

        if let coordinationError {
            throw mapCoordinationError(coordinationError, path: url.path(percentEncoded: false))
        }
        guard let readOutcome else {
            throw CoordinatedDocumentIOError.coordinationFailed(
                path: url.path(percentEncoded: false),
                message: "File coordination read accessor did not execute."
            )
        }
        return try readOutcome.get()
    }

    /// The only way a document is read, without coordination.
    static func readFile(url: URL, readPath: String, allowsLargeFile: Bool) throws -> FileRead {
        // Without O_NONBLOCK, opening a named pipe waits until something writes to it.
        let fd = Darwin.open(readPath, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                throw CoordinatedDocumentIOError.fileNotFound(path: readPath)
            }
            throw CoordinatedDocumentIOError.posixError(operation: "open", code: code, path: readPath)
        }
        defer {
            _ = Darwin.close(fd)
        }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            throw CoordinatedDocumentIOError.posixError(operation: "fstat", code: errno, path: readPath)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw CoordinatedDocumentIOError.notRegularFile(path: readPath)
        }
        try TextFileCheck.check(fd, path: readPath, byteCount: Int64(st.st_size), allowsLargeFile: allowsLargeFile)

        var bytes: [UInt8] = []
        if st.st_size > 0 && st.st_size <= 256 * 1024 * 1024 {
            bytes.reserveCapacity(Int(st.st_size))
        }

        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let bytesRead = chunk.withUnsafeMutableBytes { rawBuffer in
                Darwin.read(fd, rawBuffer.baseAddress, rawBuffer.count)
            }
            if bytesRead > 0 {
                bytes.append(contentsOf: chunk[0..<bytesRead])
                // Another app can still be writing, so the answer from above may be out of date by now.
                var now = stat()
                let size = Darwin.fstat(fd, &now) == 0 ? Int(now.st_size) : 0
                try TextFileCheck.check(
                    head: bytes.prefix(TextFileCheck.headLength),
                    path: readPath,
                    byteCount: Int64(max(size, bytes.count)),
                    allowsLargeFile: allowsLargeFile
                )
            } else if bytesRead == 0 {
                break
            } else {
                let code = errno
                if code == EINTR {
                    continue
                }
                throw CoordinatedDocumentIOError.posixError(operation: "read", code: code, path: readPath)
            }
        }

        let data = Data(bytes)
        let permissions = UInt16(st.st_mode & 0o7777)
        let identity = FileIdentity(
            inode: UInt64(st.st_ino),
            sha256: FileIdentity.sha256(of: data)
        )
        let decoded = FileCodec.decode(data, posixPermissions: permissions)

        let snapshot = DocumentSnapshot(
            url: url,
            canonicalPath: CanonicalFilePath(path: readPath),
            text: decoded.text,
            metadata: decoded.metadata,
            identity: identity
        )
        return FileRead(snapshot: snapshot, bytes: data)
    }

    private func mapCoordinationError(_ error: NSError, path: String) -> CoordinatedDocumentIOError {
        if error.domain == NSCocoaErrorDomain,
           error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError {
            return .fileNotFound(path: path)
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain,
           underlying.code == Int(ENOENT) {
            return .fileNotFound(path: path)
        }
        return .coordinationFailed(path: path, message: error.localizedDescription)
    }
}

extension CoordinatedDocumentIOError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notRegularFile(let path):
            return "“\((path as NSString).lastPathComponent)” isn’t a file Galley can open."
        default:
            return nil
        }
    }
}
