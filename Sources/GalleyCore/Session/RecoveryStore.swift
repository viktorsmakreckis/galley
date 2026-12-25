import Darwin
import Foundation
import os

/// Unsaved text of one document, with all that is needed to open it again.
public struct RecoveryCopy: Sendable, Equatable, Codable, Identifiable {
    public struct Workspace: Sendable, Equatable, Codable {
        public let id: WorkspaceID
        public let rootPath: String

        public init(id: WorkspaceID, rootPath: String) {
            self.id = id
            self.rootPath = rootPath
        }
    }

    public let id: UUID
    public let text: String
    /// `nil` for a note that has no file yet.
    public let filePath: String?
    /// The version on disk that `text` was typed into. `nil` when there is none, or when the user still had to
    /// choose between the two.
    public let baseSHA256: Data?
    public let metadata: DocumentMetadata
    /// `nil` for a note.
    public let workspace: Workspace?
    /// Where a note suggests to be saved.
    public let noteFolderPath: String?
    public let place: DocumentPlace?
    public let date: Date

    public init(
        id: UUID,
        text: String,
        filePath: String?,
        baseSHA256: Data?,
        metadata: DocumentMetadata,
        workspace: Workspace?,
        noteFolderPath: String? = nil,
        place: DocumentPlace? = nil,
        date: Date = Date()
    ) {
        self.id = id
        self.text = text
        self.filePath = filePath
        self.baseSHA256 = baseSHA256
        self.metadata = metadata
        self.workspace = workspace
        self.noteFolderPath = noteFolderPath
        self.place = place
        self.date = date
    }
}

/// A process number alone is given to another program sooner or later. Together with the start time it is not.
public struct ProcessIdentity: Sendable, Equatable, Hashable {
    let pid: pid_t
    let startMicroseconds: Int64

    public static let current = ProcessIdentity(runningAs: getpid())!

    init(pid: pid_t, startMicroseconds: Int64) {
        self.pid = pid
        self.startMicroseconds = startMicroseconds
    }

    /// `nil` when no process has this number, or when it has ended and only its parent doesn't know yet.
    public init?(runningAs pid: pid_t) {
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&query, u_int(query.count), &info, &size, nil, 0) == 0, size > 0,
              info.kp_proc.p_stat != SZOMB
        else {
            return nil
        }
        let start = info.kp_proc.p_starttime
        self.init(pid: pid, startMicroseconds: Int64(start.tv_sec) * 1_000_000 + Int64(start.tv_usec))
    }

    init?(_ text: Substring) {
        let parts = text.split(separator: "-", maxSplits: 1)
        guard parts.count == 2, let pid = pid_t(parts[0]), let start = Int64(parts[1]) else {
            return nil
        }
        self.init(pid: pid, startMicroseconds: start)
    }

    var text: String {
        "\(pid)-\(startMicroseconds)"
    }

    var isRunning: Bool {
        ProcessIdentity(runningAs: pid) == self
    }
}

/// Keeps unsaved text in a folder of its own, one file per document, and never touches the user's files.
///
/// The names hold the state, so every change of it is one rename or one removal, which a crash can't leave half done:
/// - `<id>.<process>.json` is a copy of a process. Others leave it alone while that process runs.
/// - `<id>.json` is a copy for the next start, no matter who runs.
/// - `<id>.<process>.tmp` is being written.
/// - `start-<n>.<process>` says that the process began not long ago, after `n` in a row that ended soon after their start.
public struct RecoveryStore: Sendable {
    public static var defaultFolderURL: URL {
        SessionStore.defaultFileURL.deletingLastPathComponent().appendingPathComponent("Recovery", isDirectory: true)
    }

    public let folderURL: URL
    private let process: ProcessIdentity
    private let disk: DiskCalls

    public init(folderURL: URL, process: ProcessIdentity = .current, disk: DiskCalls = DiskCalls()) {
        self.folderURL = folderURL
        self.process = process
        self.disk = disk
    }

    /// Hands over the copies of processes that have ended, the newest first. They belong to this process from here on.
    /// A copy that can't be read stays where it is.
    public func takeOver() -> [RecoveryCopy] {
        var copies: [RecoveryCopy] = []
        for entry in entries() where entry.owner?.isRunning != true {
            switch entry.kind {
            case .temporary:
                unlink(entry.path)
            case .copy(let id):
                guard let data = FileManager.default.contents(atPath: entry.path),
                      let copy = try? JSONDecoder().decode(RecoveryCopy.self, from: data),
                      copy.id == id
                else {
                    continue
                }
                // Of two processes that start at once, only one finds the file to rename. Any other failure leaves it
                // to both, because text that shows up twice is better than text that doesn't show up.
                if rename(entry.path, path(of: id)) == 0 || errno != ENOENT {
                    copies.append(copy)
                }
            case .start:
                break
            }
        }
        return copies.sorted { $0.date > $1.date }
    }

    /// Replaces the copy as a whole or not at all. `isDurable` is for text that is about to exist nowhere else.
    public func write(_ copy: RecoveryCopy, isDurable: Bool = false) throws {
        try makeFolder()
        let data = try JSONEncoder().encode(copy)
        let temporaryPath = folderURL.appendingPathComponent("\(copy.id).\(process.text).tmp").path
        unlink(temporaryPath)
        let descriptor = open(temporaryPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard descriptor >= 0 else {
            throw Self.currentError()
        }
        var isOpen = true
        do {
            try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).write(contentsOf: data)
            // A power cut must not leave the new name on a file whose text never got to the disk.
            try check(disk.sync(descriptor, F_BARRIERFSYNC))
            isOpen = false
            try check(disk.close(descriptor))
            guard rename(temporaryPath, path(of: copy.id)) == 0 else {
                throw Self.currentError()
            }
        } catch {
            if isOpen {
                close(descriptor)
            }
            unlink(temporaryPath)
            throw error
        }
        if isDurable {
            try check(disk.flush(path(of: copy.id)).code)
        }
    }

    /// A disk that can't tell counts as one that failed, because the user's file is written only once the copy is safe.
    private func check(_ code: Int32) throws {
        if code != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    public func remove(_ id: UUID) {
        unlink(path(of: id))
    }

    /// Leaves the copy to the next start, even if this process never quite ends.
    public func leaveForNextStart(_ id: UUID) throws {
        guard rename(path(of: id), folderURL.appendingPathComponent("\(id).json").path) == 0 else {
            throw Self.currentError()
        }
    }

    /// Call this before anything that could end the process. The answer is how many processes in a row have ended
    /// soon after their start, right before this one.
    public func noteStart() -> Int {
        var earlyEnds = 0
        var ended: [Entry] = []
        for entry in entries() {
            if case .start(let earlierEnds) = entry.kind, entry.owner?.isRunning != true {
                earlyEnds = max(earlyEnds, earlierEnds + 1)
                ended.append(entry)
            }
        }
        let isNoted = noteStart(afterEarlyEnds: earlyEnds)
        let removed = ended.filter { unlink($0.path) == 0 }
        // Markers that nobody can change would count again at every start.
        return isNoted || !removed.isEmpty ? earlyEnds : 0
    }

    /// The answer is whether that could be written down.
    @discardableResult
    public func noteStart(afterEarlyEnds earlyEnds: Int) -> Bool {
        try? makeFolder()
        return FileManager.default.createFile(
            atPath: folderURL.appendingPathComponent("start-\(earlyEnds).\(process.text)").path,
            contents: nil,
            attributes: [.posixPermissions: 0o600]
        )
    }

    /// The process has run for long enough, or it ends the way it should.
    public func noteGoodStart() {
        for entry in entries() where entry.owner == process {
            if case .start = entry.kind {
                unlink(entry.path)
            }
        }
    }

    private struct Entry {
        enum Kind {
            case copy(UUID)
            case temporary
            case start(earlierEnds: Int)
        }

        let path: String
        let kind: Kind
        let owner: ProcessIdentity?
    }

    private func entries() -> [Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folderURL.path)) ?? []
        return names.compactMap { name in
            let parts = name.split(separator: ".")
            let path = folderURL.appendingPathComponent(name).path
            if parts.count == 2, parts[1] == "json", let id = UUID(uuidString: String(parts[0])) {
                return Entry(path: path, kind: .copy(id), owner: nil)
            }
            guard parts.count >= 2, let owner = ProcessIdentity(parts[1]) else {
                return nil
            }
            if parts.count == 2, parts[0].hasPrefix("start-"), let earlierEnds = Int(parts[0].dropFirst("start-".count)) {
                return Entry(path: path, kind: .start(earlierEnds: earlierEnds), owner: owner)
            }
            guard parts.count == 3, let id = UUID(uuidString: String(parts[0])) else {
                return nil
            }
            switch parts[2] {
            case "json":
                return Entry(path: path, kind: .copy(id), owner: owner)
            case "tmp":
                return Entry(path: path, kind: .temporary, owner: owner)
            default:
                return nil
            }
        }
    }

    private func path(of id: UUID) -> String {
        folderURL.appendingPathComponent("\(id).\(process.text).json").path
    }

    private func makeFolder() throws {
        try FileManager.default.createDirectory(
            at: folderURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    private static func currentError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

/// Changes the copies in the order it is told to, without making the caller wait. Of the versions of one copy that
/// wait for the disk, only the newest is written.
public final class RecoveryWriter: Sendable {
    public typealias MakeCopy = @Sendable () -> RecoveryCopy

    private struct Request {
        let makeCopy: MakeCopy
        let isDurable: Bool
        let whenDone: [@Sendable (Result<Void, any Error>) -> Void]
    }

    public let store: RecoveryStore
    private let queue = DispatchQueue(label: "com.galley.recovery-writer", qos: .utility)
    private let waiting = OSAllocatedUnfairLock<[UUID: Request]>(initialState: [:])

    public init(store: RecoveryStore) {
        self.store = store
    }

    /// `makeCopy` and `onFailure` run on the queue of the writer.
    public func write(_ id: UUID, makeCopy: @escaping MakeCopy, onFailure: @escaping @Sendable () -> Void) {
        enqueue(id, makeCopy: makeCopy, isDurable: false) { result in
            if case .failure = result {
                onFailure()
            }
        }
    }

    /// Returns when this version, or a newer one, is on the disk for sure.
    public func writeDurably(_ id: UUID, makeCopy: @escaping MakeCopy) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            enqueue(id, makeCopy: makeCopy, isDurable: true) { continuation.resume(with: $0) }
        }
    }

    private func enqueue(
        _ id: UUID,
        makeCopy: @escaping MakeCopy,
        isDurable: Bool,
        whenDone: @escaping @Sendable (Result<Void, any Error>) -> Void
    ) {
        waiting.withLock { waiting in
            let earlier = waiting[id]
            waiting[id] = Request(
                makeCopy: makeCopy,
                isDurable: isDurable || earlier?.isDurable == true,
                whenDone: (earlier?.whenDone ?? []) + [whenDone]
            )
        }
        queue.async { [self] in
            guard let request = waiting.withLock({ $0.removeValue(forKey: id) }) else {
                return
            }
            let result = Result { try store.write(request.makeCopy(), isDurable: request.isDurable) }
            request.whenDone.forEach { $0(result) }
        }
    }

    public func remove(_ id: UUID) {
        let request = waiting.withLock { $0.removeValue(forKey: id) }
        queue.async { [self] in
            store.remove(id)
            request?.whenDone.forEach { $0(.failure(CancellationError())) }
        }
    }

    /// Returns when these copies are on the disk for sure and belong to the next start, together with the `written` ones.
    /// When one can't be written, all of them stay with this process.
    public func leaveForNextStart(_ copies: [RecoveryCopy], and written: [UUID] = []) throws {
        try queue.sync {
            for copy in copies {
                try store.write(copy, isDurable: true)
            }
            for id in Set(copies.map(\.id) + written) {
                // Without the new name, the next start still finds a copy of a process that has ended.
                try? store.leaveForNextStart(id)
            }
        }
    }

    /// Runs `work` once all that was asked for before is done.
    public func perform(_ work: @escaping @Sendable (RecoveryStore) -> Void) {
        queue.async { [self] in
            work(store)
        }
    }

    public func waitUntilDone() {
        queue.sync {}
    }
}
