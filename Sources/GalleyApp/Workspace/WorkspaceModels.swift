import AppKit
import Darwin
import Foundation
import GalleyCore

public enum WorkspaceKind: Sendable, Equatable, Hashable {
    case directory(rootURL: URL)
    case standaloneFile(fileURL: URL)
    case scratch

    public var defaultChromeMode: EditorChromeMode {
        switch self {
        case .directory:
            return .technicalIDE
        case .standaloneFile, .scratch:
            return .monospaceWriter
        }
    }

    public var canonicalRootPath: String? {
        switch self {
        case .directory(let rootURL):
            return CanonicalFilePath(url: rootURL).path
        case .standaloneFile(let fileURL):
            return CanonicalFilePath(url: fileURL).path
        case .scratch:
            return nil
        }
    }

    /// The path as it was opened. `canonicalRootPath` follows links, and has to ask the disk for that.
    var rootPath: String? {
        switch self {
        case .directory(let url), .standaloneFile(let url):
            return url.path(percentEncoded: false)
        case .scratch:
            return nil
        }
    }

    public var isPersistable: Bool {
        switch self {
        case .directory, .standaloneFile:
            return true
        case .scratch:
            return false
        }
    }

    public var workspaceRootURL: URL? {
        switch self {
        case .directory(let rootURL):
            return rootURL
        case .standaloneFile, .scratch:
            return nil
        }
    }

    /// Asks the disk about a file that was opened alone.
    public var watchRootURL: URL? {
        switch self {
        case .directory(let rootURL):
            return rootURL
        case .standaloneFile(let fileURL):
            // Only the folder of a link tells when the link itself is moved or deleted.
            var info = stat()
            let isLink = lstat(fileURL.path(percentEncoded: false), &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
            return isLink ? fileURL.deletingLastPathComponent() : fileURL
        case .scratch:
            return nil
        }
    }
}

extension GalleyEditorController {
    /// The page and the selection in a form that outlives the text. `nil` for an empty document.
    var place: DocumentPlace? {
        readingPosition.map { position in
            DocumentPlace(
                top: position.character,
                distanceFromTop: position.y,
                selection: textView.selectedRange(),
                in: textView.galleyTextStorage.string as NSString
            )
        }
    }

    /// Without a place, `change` decides what the page shows.
    func goBack(to place: DocumentPlace?, _ change: () -> Void = {}) {
        guard let place else {
            return change()
        }
        let text = textView.galleyTextStorage.string as NSString
        keepingText(at: ReadingPosition(character: place.top(in: text), y: place.distanceFromTop)) {
            change()
            setSelection(Self.clampedSafeUTF16Selection(place.selection(in: text), in: text))
        }
    }
}

public struct WorkspaceSwitchMetrics: Sendable, Equatable {
    public let workspaceId: WorkspaceID
    public let wasWarmHit: Bool
    public let evictedWorkspaceId: WorkspaceID?
    public let reusedPooledShell: Bool
    public let durationMilliseconds: Double

    public init(
        workspaceId: WorkspaceID,
        wasWarmHit: Bool,
        evictedWorkspaceId: WorkspaceID?,
        reusedPooledShell: Bool,
        durationMilliseconds: Double
    ) {
        self.workspaceId = workspaceId
        self.wasWarmHit = wasWarmHit
        self.evictedWorkspaceId = evictedWorkspaceId
        self.reusedPooledShell = reusedPooledShell
        self.durationMilliseconds = durationMilliseconds
    }
}

public struct WarmWorkspaceCacheStats: Sendable, Equatable {
    public var warmCount: Int
    public var warmCapacity: Int
    public var pooledShellCount: Int
    public var warmHits: Int
    public var evictions: Int
    public var rehydrations: Int
    public var shellAllocations: Int
    public var shellRecycles: Int

    public init(
        warmCount: Int = 0,
        warmCapacity: Int = 6,
        pooledShellCount: Int = 0,
        warmHits: Int = 0,
        evictions: Int = 0,
        rehydrations: Int = 0,
        shellAllocations: Int = 0,
        shellRecycles: Int = 0
    ) {
        self.warmCount = warmCount
        self.warmCapacity = warmCapacity
        self.pooledShellCount = pooledShellCount
        self.warmHits = warmHits
        self.evictions = evictions
        self.rehydrations = rehydrations
        self.shellAllocations = shellAllocations
        self.shellRecycles = shellRecycles
    }
}

public struct ProcessResourceSnapshot: Sendable, Equatable {
    public let physFootprintBytes: UInt64
    public let openFileDescriptorCount: Int

    public var physFootprintMiB: Double {
        Double(physFootprintBytes) / (1024.0 * 1024.0)
    }

    public init(physFootprintBytes: UInt64, openFileDescriptorCount: Int) {
        self.physFootprintBytes = physFootprintBytes
        self.openFileDescriptorCount = openFileDescriptorCount
    }

    public static func capture() -> ProcessResourceSnapshot {
        ProcessResourceSnapshot(
            physFootprintBytes: currentPhysFootprintBytes(),
            openFileDescriptorCount: currentOpenFileDescriptorCount()
        )
    }

    private static func currentPhysFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let status = withUnsafeMutablePointer(to: &info) { infoPtr in
            infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { reboundPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), reboundPtr, &count)
            }
        }
        guard status == KERN_SUCCESS else {
            return 0
        }
        return info.phys_footprint
    }

    private static func currentOpenFileDescriptorCount() -> Int {
        guard let dir = Darwin.opendir("/dev/fd") else {
            return 0
        }
        defer {
            _ = Darwin.closedir(dir)
        }

        var count = 0
        while let entry = Darwin.readdir(dir) {
            let nameLen = Int(entry.pointee.d_namlen)
            if nameLen == 1 || nameLen == 2 {
                let isDotOrDotDot = withUnsafePointer(to: &entry.pointee.d_name) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: CChar.self, capacity: nameLen + 1) { chars in
                        if nameLen == 1 {
                            return chars[0] == CChar(UInt8(ascii: "."))
                        }
                        return chars[0] == CChar(UInt8(ascii: "."))
                            && chars[1] == CChar(UInt8(ascii: "."))
                    }
                }
                if isDotOrDotDot {
                    continue
                }
            }
            count += 1
        }

        return max(0, count - 1)
    }
}

/// A file or folder that Galley can't open, and why, in words for a person.
public struct UnavailableItem: LocalizedError, Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        case gone
        case diskNotConnected(name: String)
        case diskNotAnswering
        case noPermission
        case notAFile
        case notText
        /// Opens when the user agrees.
        case tooLarge(byteCount: Int64)
        case unknown
    }

    public let path: String
    public let reason: Reason

    public init(path: String, reason: Reason) {
        self.path = path
        self.reason = reason
    }

    /// `nil` for an error that isn't about reading a file or folder. Asks the disk once more when that says why.
    init?(_ error: any Error) {
        switch error {
        case CoordinatedDocumentIOError.fileNotFound(let path):
            self.init(path: path, code: ENOENT)
        case CoordinatedDocumentIOError.notRegularFile(let path):
            self.init(path: path, reason: .notAFile)
        case CoordinatedDocumentIOError.binaryFile(let path):
            self.init(path: path, reason: .notText)
        case CoordinatedDocumentIOError.largeNonMarkdownFile(let path, let byteCount):
            self.init(path: path, reason: .tooLarge(byteCount: byteCount))
        case CoordinatedDocumentIOError.invalidFileURL(let url):
            self.init(path: url.path, reason: .notAFile)
        case CoordinatedDocumentIOError.posixError(_, let code, let path),
             WorktreeError.unreadableDirectory(let path, let code):
            self.init(path: path, code: code)
        case WorktreeError.rootNotFound(let path):
            var info = stat()
            self.init(path: path, code: stat(path, &info) == 0 ? 0 : errno)
        case WorktreeError.rootNotDirectory(let path):
            self.init(path: path, reason: .notAFile)
        default:
            return nil
        }
    }

    private init(path: String, code: Int32) {
        let reason: Reason
        switch code {
        case ENOENT, ENOTDIR:
            reason = Self.unconnectedDisk(of: path).map(Reason.diskNotConnected) ?? .gone
        case EACCES, EPERM:
            reason = .noPermission
        case EIO, ENXIO, ENODEV, ESTALE, ETIMEDOUT, ENOTCONN, ECONNRESET, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH:
            reason = .diskNotAnswering
        default:
            reason = .unknown
        }
        self.init(path: path, reason: reason)
    }

    /// The disk in `/Volumes` that `path` is on, when nothing is mounted there. An empty folder can be left behind.
    private static func unconnectedDisk(of path: String) -> String? {
        let parts = path.split(separator: "/")
        guard parts.count >= 2, parts[0] == "Volumes" else {
            return nil
        }
        var disks = stat()
        var disk = stat()
        let isMounted = lstat("/Volumes/\(parts[1])", &disk) == 0 && stat("/Volumes", &disks) == 0
            && (disk.st_dev != disks.st_dev || disk.st_mode & S_IFMT == S_IFLNK)
        return isMounted ? nil : String(parts[1])
    }

    public var name: String {
        (path as NSString).lastPathComponent
    }

    /// A name can have 255 characters.
    var shortName: String {
        LinkAddress.shortened(name, limit: 80)
    }

    /// Nothing is at the path. A disk that doesn't answer is no reason to say so.
    var isNowhere: Bool {
        switch reason {
        case .gone, .diskNotConnected:
            return true
        case .diskNotAnswering, .noPermission, .notAFile, .notText, .tooLarge, .unknown:
            return false
        }
    }

    var isTooLarge: Bool {
        if case .tooLarge = reason {
            return true
        }
        return false
    }

    public var title: String {
        if isTooLarge {
            return "“\(shortName)” wasn’t opened"
        }
        return isNowhere ? "“\(shortName)” can’t be found" : "“\(shortName)” can’t be opened"
    }

    public var explanation: String {
        switch reason {
        case .gone:
            return "It was moved, renamed or deleted."
        case .diskNotConnected(let disk):
            return "It is on the disk “\(disk)”, which isn’t connected."
        case .diskNotAnswering:
            return "The disk it is on doesn’t answer."
        case .noPermission:
            return "Galley isn’t allowed to read it. You can change that with Get Info in the Finder, "
                + "or in System Settings under Privacy & Security."
        case .notAFile:
            return "It isn’t a file Galley can open."
        case .notText:
            return "It isn’t a text file."
        case .tooLarge(let byteCount):
            let size = ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
            return "It is \(size). Galley may not respond for a while when it opens a file this large."
        case .unknown:
            return "Galley couldn’t read it."
        }
    }

    public var errorDescription: String? {
        "\(title)."
    }

    public var recoverySuggestion: String? {
        "\(explanation)\n\n\(path)"
    }
}

/// What a Workspace can't show.
public enum MissingPart: Sendable, Equatable {
    /// The folder, or the file that was opened alone.
    case workspace(UnavailableItem)
    /// The folder is there, and the file that was open in it is not.
    case openFile(UnavailableItem)

    public var item: UnavailableItem {
        switch self {
        case .workspace(let item), .openFile(let item):
            return item
        }
    }
}

/// A Workspace without a text in memory. So nothing that is typed can ever be behind a page that says it is missing.
public struct PendingSessionRestoreState: Sendable, Equatable {
    public let persisted: PersistedWorkspace
    /// `nil` until Galley has tried to open it.
    public var missing: MissingPart?

    public init(persisted: PersistedWorkspace, missing: MissingPart? = nil) {
        self.persisted = persisted
        self.missing = missing
    }
}

/// What the disk has for a Workspace that isn't in memory, without the tree of a folder. A slow disk can take long to
/// answer, so any thread may read it.
struct WorkspaceContents: Sendable {
    var kind: WorkspaceKind
    var gitBranch: String?
    /// `nil` when it is missing, and for a folder whose tree has to tell which file comes first.
    var file: DocumentSnapshot?
    var missing: MissingPart?

    static func read(
        _ persisted: PersistedWorkspace,
        as kind: WorkspaceKind,
        allowsLargeFile: Bool = false
    ) -> WorkspaceContents {
        var contents = WorkspaceContents(kind: kindOnDisk(atPath: persisted.rootPath) ?? kind)
        switch contents.kind {
        case .directory(let rootURL):
            do {
                let root = try WorktreeWalker.readableRoot(rootURL)
                contents.gitBranch = StatusStripModel.readGitBranch(workspaceRootURL: root)
                if let openFile = persisted.activeFile, openFile.path != persisted.rootPath {
                    contents.readFile(at: openFile.url, allowsLargeFile: allowsLargeFile, orMissing: MissingPart.openFile)
                } else {
                    contents.file = StartupTarget.readReadme(in: root)
                }
            } catch {
                contents.missing = .workspace(
                    UnavailableItem(error) ?? UnavailableItem(path: persisted.rootPath, reason: .unknown)
                )
            }
        case .standaloneFile(let fileURL):
            contents.readFile(at: fileURL, allowsLargeFile: allowsLargeFile, orMissing: MissingPart.workspace)
        case .scratch:
            break
        }
        return contents
    }

    private mutating func readFile(
        at fileURL: URL,
        allowsLargeFile: Bool,
        orMissing missing: (UnavailableItem) -> MissingPart
    ) {
        do {
            file = try GalleyEditorController.read(fileURL, allowsLargeFile: allowsLargeFile)
        } catch {
            self.missing = missing(UnavailableItem(error) ?? UnavailableItem(path: fileURL.path, reason: .unknown))
        }
    }

    /// Someone can put a file where the folder was, and the other way round.
    private static func kindOnDisk(atPath path: String) -> WorkspaceKind? {
        var info = stat()
        guard stat(path, &info) == 0 else {
            return nil
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            return .directory(rootURL: URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL)
        case S_IFREG:
            return .standaloneFile(fileURL: URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL)
        default:
            return nil
        }
    }
}

extension PersistedActiveFile {
    var url: URL {
        URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL
    }
}

extension PersistedWorkspace {
    /// Doesn't ask the disk, because the folder can be away. A file that was opened alone is its own open file.
    var kind: WorkspaceKind {
        activeFile?.path == rootPath
            ? .standaloneFile(fileURL: URL(fileURLWithPath: rootPath, isDirectory: false).standardizedFileURL)
            : .directory(rootURL: URL(fileURLWithPath: rootPath, isDirectory: true).standardizedFileURL)
    }
}
