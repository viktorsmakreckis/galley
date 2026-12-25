import Darwin
import Foundation
import os

public enum SessionDiagnosticReason: Sendable, Equatable, Hashable {
    case ioFailure(message: String)
    case malformedJSON(message: String)
    case cleanedStaleTempFiles(count: Int)
    case normalizedActiveWorkspace(requested: WorkspaceID?, resolved: WorkspaceID?)
    case droppedDuplicateWorkspaces(count: Int)
}

public struct SessionDiagnostic: Sendable, Equatable, Hashable {
    public let reason: SessionDiagnosticReason

    public init(reason: SessionDiagnosticReason) {
        self.reason = reason
    }
}

public enum SessionLoadSource: Sendable, Equatable, Hashable {
    case missingFile
    case loadedFile
    case fallbackToEmpty
}

public struct SessionLoadResult: Sendable, Equatable {
    public let source: SessionLoadSource
    public let snapshot: SessionSnapshot
    public let diagnostics: [SessionDiagnostic]

    public init(
        source: SessionLoadSource,
        snapshot: SessionSnapshot,
        diagnostics: [SessionDiagnostic] = []
    ) {
        self.source = source
        self.snapshot = snapshot
        self.diagnostics = diagnostics
    }
}

public enum SessionStoreError: Error, Sendable, Equatable {
    case parentDirectoryCreationFailed(path: String, message: String)
    case encodingFailed(message: String)
    case temporaryFileCreationFailed(path: String, errno: Int32)
    case writeFailed(path: String, errno: Int32)
    case fsyncFailed(path: String, errno: Int32)
    case renameFailed(source: String, destination: String, errno: Int32)
}

private struct RawSessionPayload: Decodable {
    let workspaces: [PersistedWorkspace]
    let activeWorkspaceId: WorkspaceID?

    private enum CodingKeys: String, CodingKey {
        case workspaces
        case activeWorkspaceId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.workspaces = try container.decode([PersistedWorkspace].self, forKey: .workspaces)
        self.activeWorkspaceId = try container.decodeIfPresent(WorkspaceID.self, forKey: .activeWorkspaceId)
    }
}

public struct SessionStore: Sendable {
    public static var defaultFileURL: URL {
        let baseURL = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
        return baseURL
            .appendingPathComponent("Galley", isDirectory: true)
            .appendingPathComponent("session.json", isDirectory: false)
    }

    public let fileURL: URL

    /// Where `load` keeps a session file it can't make sense of, or can't read.
    var damagedFileURL: URL {
        fileURL.appendingPathExtension("damaged")
    }

    public init(fileURL: URL = SessionStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    public func load() -> SessionLoadResult {
        var diagnostics: [SessionDiagnostic] = []
        let cleaned = cleanStaleTemporaryFiles()
        if cleaned > 0 {
            diagnostics.append(SessionDiagnostic(reason: .cleanedStaleTempFiles(count: cleaned)))
        }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            if Self.isMissingFileError(error) {
                return SessionLoadResult(
                    source: .missingFile,
                    snapshot: .empty,
                    diagnostics: diagnostics
                )
            }
            diagnostics.append(
                SessionDiagnostic(reason: .ioFailure(message: error.localizedDescription))
            )
            moveUnreadableFileAside()
            return SessionLoadResult(
                source: .fallbackToEmpty,
                snapshot: .empty,
                diagnostics: diagnostics
            )
        }

        let parsed = load(data: data)
        if parsed.source == .fallbackToEmpty, !data.isEmpty {
            // The next save replaces the file, and the user's list may still be readable by hand.
            try? FileManager.default.removeItem(at: damagedFileURL)
            try? FileManager.default.copyItem(at: fileURL, to: damagedFileURL)
        }
        if diagnostics.isEmpty {
            return parsed
        }
        return SessionLoadResult(
            source: parsed.source,
            snapshot: parsed.snapshot,
            diagnostics: diagnostics + parsed.diagnostics
        )
    }

    /// The next save would replace the file. It can't be copied, but it can get another name. Nothing replaces a folder.
    private func moveUnreadableFileAside() {
        var info = stat()
        if lstat(fileURL.path, &info) == 0, info.st_mode & S_IFMT != S_IFDIR {
            _ = Darwin.rename(fileURL.path, damagedFileURL.path)
        }
    }

    public func load(data: Data) -> SessionLoadResult {
        let payload: RawSessionPayload
        do {
            payload = try JSONDecoder().decode(RawSessionPayload.self, from: data)
        } catch {
            return SessionLoadResult(
                source: .fallbackToEmpty,
                snapshot: .empty,
                diagnostics: [
                    SessionDiagnostic(
                        reason: .malformedJSON(message: Self.describeDecodingError(error))
                    )
                ]
            )
        }

        let normalized = SessionSnapshot.normalize(
            workspaces: payload.workspaces,
            activeWorkspaceId: payload.activeWorkspaceId
        )

        var diagnostics: [SessionDiagnostic] = []
        if normalized.droppedDuplicates > 0 {
            diagnostics.append(
                SessionDiagnostic(
                    reason: .droppedDuplicateWorkspaces(count: normalized.droppedDuplicates)
                )
            )
        }
        if normalized.activeWorkspaceNormalized {
            diagnostics.append(
                SessionDiagnostic(
                    reason: .normalizedActiveWorkspace(
                        requested: payload.activeWorkspaceId,
                        resolved: normalized.snapshot.activeWorkspaceId
                    )
                )
            )
        }

        return SessionLoadResult(
            source: .loadedFile,
            snapshot: normalized.snapshot,
            diagnostics: diagnostics
        )
    }

    public func save(_ snapshot: SessionSnapshot) throws {
        let parentURL = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
        } catch {
            throw SessionStoreError.parentDirectoryCreationFailed(
                path: parentURL.path,
                message: error.localizedDescription
            )
        }

        let encoded: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            encoded = try encoder.encode(snapshot)
        } catch {
            throw SessionStoreError.encodingFailed(message: error.localizedDescription)
        }

        let targetPath = fileURL.path
        var tempPath = ""
        var fd: Int32 = -1
        while true {
            // A new name each time: whoever removed the last file may be about to remove its name once more.
            let tempFileName = ".\(fileURL.lastPathComponent).tmp.\(UUID().uuidString)"
            tempPath = parentURL.appendingPathComponent(tempFileName, isDirectory: false).path
            fd = Darwin.open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
            if fd < 0 {
                let err = errno
                if err == EINTR {
                    continue
                }
                throw SessionStoreError.temporaryFileCreationFailed(path: tempPath, errno: err)
            }
            // Tells `cleanStaleTemporaryFiles` that this file is in use. After a crash the lock is gone.
            while flock(fd, LOCK_EX) != 0, errno == EINTR {}
            // Another Galley may have found the new file before it was locked, and removed it.
            if Darwin.access(tempPath, F_OK) == 0 || errno != ENOENT {
                break
            }
            _ = Darwin.close(fd)
        }

        var didRename = false
        defer {
            _ = Darwin.close(fd)
            if !didRename {
                _ = Darwin.unlink(tempPath)
            }
        }

        try encoded.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                return
            }
            var bytesWritten = 0
            let totalBytes = rawBuffer.count
            while bytesWritten < totalBytes {
                let written = Darwin.write(
                    fd,
                    baseAddress.advanced(by: bytesWritten),
                    totalBytes - bytesWritten
                )
                if written > 0 {
                    bytesWritten += written
                } else if written == -1 {
                    let err = errno
                    if err == EINTR {
                        continue
                    }
                    throw SessionStoreError.writeFailed(path: tempPath, errno: err)
                } else {
                    throw SessionStoreError.writeFailed(path: tempPath, errno: EIO)
                }
            }
        }

        while Darwin.fsync(fd) != 0 {
            let err = errno
            if err == EINTR {
                continue
            }
            throw SessionStoreError.fsyncFailed(path: tempPath, errno: err)
        }

        if Darwin.rename(tempPath, targetPath) != 0 {
            let err = errno
            throw SessionStoreError.renameFailed(
                source: tempPath,
                destination: targetPath,
                errno: err
            )
        }
        didRename = true

        _ = cleanStaleTemporaryFiles()
    }

    /// Removes what a crash during a write left behind. Another Galley can write at the same time, and its file stays.
    public func cleanStaleTemporaryFiles() -> Int {
        let fileName = fileURL.lastPathComponent
        guard !fileName.isEmpty, fileName != "/", fileName != ".", fileName != ".." else {
            return 0
        }

        let directoryPath = fileURL.deletingLastPathComponent().path
        guard let dir = Darwin.opendir(directoryPath) else {
            return 0
        }
        defer { _ = Darwin.closedir(dir) }

        var prefix = ".\(fileName).tmp."
        var matchingNames: [[CChar]] = []

        prefix.withUTF8 { prefixBuffer in
            guard let prefixBase = prefixBuffer.baseAddress else {
                return
            }
            let prefixCount = prefixBuffer.count
            while let entry = Darwin.readdir(dir) {
                if entry.pointee.d_type == DT_DIR {
                    continue
                }
                let nameLength = Int(entry.pointee.d_namlen)
                guard nameLength >= prefixCount else {
                    continue
                }
                withUnsafePointer(to: &entry.pointee.d_name) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: CChar.self, capacity: nameLength + 1) { nameChars in
                        guard Darwin.memcmp(nameChars, prefixBase, prefixCount) == 0 else {
                            return
                        }
                        var rawName = Array(UnsafeBufferPointer(start: nameChars, count: nameLength + 1))
                        rawName[nameLength] = 0
                        matchingNames.append(rawName)
                    }
                }
            }
        }

        guard !matchingNames.isEmpty else {
            return 0
        }

        let dirFD = Darwin.dirfd(dir)
        var removedCount = 0
        for rawName in matchingNames {
            let file = openat(dirFD, rawName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard file >= 0 else {
                continue
            }
            defer { _ = Darwin.close(file) }
            if flock(file, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK {
                continue
            }
            let result: Int32
            if dirFD >= 0 {
                result = Darwin.unlinkat(dirFD, rawName, 0)
            } else {
                let name = String(decoding: rawName.dropLast().map(UInt8.init(bitPattern:)), as: UTF8.self)
                let fullPath = directoryPath.hasSuffix("/") ? "\(directoryPath)\(name)" : "\(directoryPath)/\(name)"
                result = Darwin.unlink(fullPath)
            }
            if result == 0 {
                removedCount += 1
            }
        }
        return removedCount
    }

    private static func isMissingFileError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoSuchFileError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isMissingFileError(underlying)
        }
        return false
    }

    private static func describeDecodingError(_ error: Error) -> String {
        switch error {
        case DecodingError.dataCorrupted(let context):
            return context.debugDescription
        case DecodingError.keyNotFound(let key, let context):
            return "Missing key '\(key.stringValue)': \(context.debugDescription)"
        case DecodingError.typeMismatch(_, let context):
            return context.debugDescription
        case DecodingError.valueNotFound(_, let context):
            return context.debugDescription
        default:
            return error.localizedDescription
        }
    }
}

/// Writes the session without making the caller wait. Of the snapshots that wait for the disk, only the newest is written.
public final class SessionWriter: Sendable {
    public typealias Snapshot = @Sendable () -> SessionSnapshot

    private let store: SessionStore
    private let queue = DispatchQueue(label: "com.galley.session-writer", qos: .utility)
    private let waiting = OSAllocatedUnfairLock<Snapshot?>(initialState: nil)

    public init(store: SessionStore) {
        self.store = store
    }

    /// `snapshot` runs on the queue of the writer. A write that fails is tried again with the next change.
    public func save(_ snapshot: @escaping Snapshot) {
        waiting.withLock { $0 = snapshot }
        queue.async { [self] in
            let newest = waiting.withLock { waiting in
                defer { waiting = nil }
                return waiting
            }
            if let newest {
                try? store.save(newest())
            }
        }
    }

    /// Returns when `snapshot` is on the disk. No older one is written after it.
    @discardableResult
    public func saveAndWait(_ snapshot: Snapshot) throws -> SessionSnapshot {
        waiting.withLock { $0 = nil }
        return try queue.sync {
            let snapshot = snapshot()
            try store.save(snapshot)
            return snapshot
        }
    }
}
