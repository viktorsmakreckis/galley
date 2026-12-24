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

    private final class PendingSaveCapture {
        var identity: FileIdentity?
        var createdRecord = false
        var epoch: UInt64 = 0
    }

    private let queueLabel: String
    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    public init(queueLabel: String = "com.galley.filesystem.io") {
        self.queueLabel = queueLabel
    }

    public var mainThreadIOBlockCount: Int {
        stateLock.withLock { $0.mainThreadIOBlocks }
    }

    public func load(url: URL, track: Bool = true) async throws -> DocumentSnapshot {
        try await runOnIOQueue(for: url) {
            try self.loadSync(url: url, track: track)
        }
    }

    public func save(
        text: String,
        metadata: DocumentMetadata,
        to url: URL,
        replacing replaceable: ReplaceableFile? = nil
    ) async throws -> AtomicWriteResult {
        try await runOnIOQueue(for: url) {
            try self.saveSync(text: text, metadata: metadata, to: url, replacing: replaceable)
        }
    }

    public func reloadFromDisk(url: URL) async throws -> DocumentSnapshot {
        try await runOnIOQueue(for: url) {
            try self.reloadFromDiskSync(url: url)
        }
    }

    public func evaluateExternalChange(
        at url: URL
    ) async throws -> (outcome: DocumentReloadOutcome, state: BufferSyncState)? {
        let canonicalPath = CanonicalFilePath(url: url)
        return try await runOnIOQueue(for: url) {
            guard let evaluated = try self.evaluateExternalChangeOnIOQueue(for: canonicalPath) else {
                return nil
            }
            return (outcome: evaluated.outcome, state: evaluated.state)
        }
    }

    public func registerBuffer(url: URL, state bufferState: BufferSyncState) {
        let canonicalPath = CanonicalFilePath(url: url)
        stateLock.withLock { state in
            let epoch = state.nextEpoch()
            state.buffers[canonicalPath] = TrackedBufferRecord(
                url: url,
                state: bufferState,
                saveEpoch: epoch,
                pendingSelfSaves: []
            )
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
        for canonicalPath: CanonicalFilePath
    ) throws -> (url: URL, outcome: DocumentReloadOutcome, state: BufferSyncState)? {
        dispatchPrecondition(condition: .notOnQueue(.main))
        let isTracked = stateLock.withLock { $0.buffers[canonicalPath] != nil }
        guard isTracked else {
            return nil
        }
        return try ioQueue(for: canonicalPath).sync {
            try self.evaluateExternalChangeOnIOQueue(for: canonicalPath)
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

            let outcome: DocumentReloadOutcome
            switch transition.effect {
            case .echoIgnored, .none, .conflictDismissed, .reloadFromDisk:
                outcome = .echoIgnored
            case .autoReload:
                record.pendingSelfSaves.removeAll(keepingCapacity: true)
                outcome = .autoReloaded(snapshot)
            case .conflictDetected:
                record.pendingSelfSaves.removeAll(keepingCapacity: true)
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

    private func loadSync(url: URL, track: Bool) throws -> DocumentSnapshot {
        let snapshot = try coordinatedReadSync(url: url)
        if track {
            stateLock.withLock { state in
                let epoch = state.nextEpoch()
                state.buffers[snapshot.canonicalPath] = TrackedBufferRecord(
                    url: url,
                    state: .clean(inode: snapshot.identity.inode, sha256: snapshot.identity.sha256),
                    saveEpoch: epoch,
                    pendingSelfSaves: []
                )
            }
        }
        return snapshot
    }

    private func reloadFromDiskSync(url: URL) throws -> DocumentSnapshot {
        let snapshot = try coordinatedReadSync(url: url)
        stateLock.withLock { state in
            let epoch = state.nextEpoch()
            if var existing = state.buffers[snapshot.canonicalPath] {
                existing.url = url
                existing.state = .clean(inode: snapshot.identity.inode, sha256: snapshot.identity.sha256)
                existing.saveEpoch = epoch
                existing.pendingSelfSaves.removeAll(keepingCapacity: true)
                state.buffers[snapshot.canonicalPath] = existing
            } else {
                state.buffers[snapshot.canonicalPath] = TrackedBufferRecord(
                    url: url,
                    state: .clean(inode: snapshot.identity.inode, sha256: snapshot.identity.sha256),
                    saveEpoch: epoch,
                    pendingSelfSaves: []
                )
            }
        }
        return snapshot
    }

    private func saveSync(
        text: String,
        metadata: DocumentMetadata,
        to url: URL,
        replacing replaceable: ReplaceableFile?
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
            options: [.forReplacing],
            error: &coordinationError
        ) { coordinatedURL in
            self.assertNotOnMainThread()
            let capture = PendingSaveCapture()

            do {
                let result = try AtomicFileWriter.write(
                    encoded,
                    to: coordinatedURL,
                    permissions: metadata.posixPermissions,
                    replacing: replaceable,
                    beforeRename: { pendingIdentity in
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
                )

                self.stateLock.withLock { state in
                    if var existing = state.buffers[canonicalPath] {
                        let transition = BufferSyncReducer.reduce(
                            state: existing.state,
                            event: .didSave(result.identity)
                        )
                        existing.state = transition.state
                        state.buffers[canonicalPath] = existing
                    }
                }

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
        for canonicalPath: CanonicalFilePath
    ) throws -> (url: URL, outcome: DocumentReloadOutcome, state: BufferSyncState)? {
        assertNotOnMainThread()
        guard let captured = stateLock.withLock({ state -> (url: URL, saveEpoch: UInt64)? in
            guard let record = state.buffers[canonicalPath] else {
                return nil
            }
            return (url: record.url, saveEpoch: record.saveEpoch)
        }) else {
            return nil
        }

        let snapshot = try coordinatedReadSync(url: captured.url)
        return commitExternalSnapshot(
            snapshot,
            for: canonicalPath,
            expectedSaveEpoch: captured.saveEpoch
        )
    }

    private func coordinatedReadSync(url: URL) throws -> DocumentSnapshot {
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
        var readOutcome: Result<DocumentSnapshot, Error>?

        coordinator.coordinate(
            readingItemAt: url,
            options: [.withoutChanges],
            error: &coordinationError
        ) { coordinatedURL in
            self.assertNotOnMainThread()
            let readPath = coordinatedURL.path(percentEncoded: false)
            readOutcome = Result {
                try Self.readSingleFD(url: url, readPath: readPath)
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

    private static func readSingleFD(url: URL, readPath: String) throws -> DocumentSnapshot {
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

        return DocumentSnapshot(
            url: url,
            canonicalPath: CanonicalFilePath(path: readPath),
            text: decoded.text,
            metadata: decoded.metadata,
            identity: identity
        )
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
