import Darwin
import Foundation
import GalleyCore

/// Canonicalized absolute filesystem path matching `FSEvents` resolved paths (e.g., `/private/var/...`).
public struct CanonicalFilePath: Sendable, Equatable, Hashable, CustomStringConvertible {
    public let path: String

    /// `path` the way its volume compares names. Where that ignores case, `New.md` and `new.md` are the
    /// same file, also before it exists. Swift compares é in one and in two code points as equal.
    private let comparedPath: String

    public var url: URL {
        URL(fileURLWithPath: path, isDirectory: false)
    }

    public var description: String {
        path
    }

    public init(url: URL) {
        self.init(path: url.path(percentEncoded: false))
    }

    public init(path: String) {
        self.path = Self.normalize(path: path)
        self.comparedPath = Self.compared(path: self.path)
    }

    public static func == (left: CanonicalFilePath, right: CanonicalFilePath) -> Bool {
        left.comparedPath == right.comparedPath
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(comparedPath)
    }

    public func isEqualOrDescendant(of directory: CanonicalFilePath) -> Bool {
        guard !path.isEmpty, !directory.path.isEmpty else {
            return false
        }
        if directory.path == "/" {
            return path.utf8.first == 0x2F
        }
        if path == directory.path {
            return true
        }
        let pathUTF8 = path.utf8
        let dirUTF8 = directory.path.utf8
        guard pathUTF8.count > dirUTF8.count,
              pathUTF8.starts(with: dirUTF8) else {
            return false
        }
        let slashIndex = pathUTF8.index(pathUTF8.startIndex, offsetBy: dirUTF8.count)
        return pathUTF8[slashIndex] == 0x2F
    }

    private static func compared(path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else {
            return path
        }
        let folder = path[...slash]
        var existing = String(folder)
        var isCaseSensitive = Darwin.pathconf(existing, _PC_CASE_SENSITIVE)
        // A path stays the same one while its folder is missing.
        while isCaseSensitive < 0, errno == ENOENT, existing.count > 1 {
            existing = (existing as NSString).deletingLastPathComponent
            isCaseSensitive = Darwin.pathconf(existing, _PC_CASE_SENSITIVE)
        }
        return isCaseSensitive == 0 ? folder + path[slash...].lowercased() : path
    }

    private static func normalize(path rawPath: String) -> String {
        guard !rawPath.isEmpty else {
            return ""
        }

        let cleaned = stripTrailingSlashes(rawPath)
        if let resolved = resolveRealpath(cleaned) {
            return resolved
        }
        // A link and its file stay the same file while that file is missing.
        if let missingFile = try? AtomicFileWriter.followingLinks(URL(fileURLWithPath: cleaned)) {
            return missingFile.path(percentEncoded: false)
        }

        let standardized = stripTrailingSlashes(URL(fileURLWithPath: cleaned).standardizedFileURL.path(percentEncoded: false))
        if let resolved = resolveRealpath(standardized) {
            return resolved
        }

        var missingComponents: [String] = []
        var ancestor = standardized
        while ancestor != "/" && !ancestor.isEmpty {
            let parent: String
            let leaf: String
            if let slash = ancestor.lastIndex(of: "/") {
                let afterSlash = ancestor.index(after: slash)
                leaf = String(ancestor[afterSlash...])
                parent = slash == ancestor.startIndex ? "/" : String(ancestor[..<slash])
            } else {
                break
            }

            if !leaf.isEmpty {
                missingComponents.append(leaf)
            }
            ancestor = parent

            if let resolvedAncestor = resolveRealpath(ancestor) {
                var result = resolvedAncestor
                for component in missingComponents.reversed() {
                    if result == "/" {
                        result += component
                    } else {
                        result += "/" + component
                    }
                }
                return result
            }
        }

        return standardized
    }

    private static func resolveRealpath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else {
            return nil
        }
        defer { Darwin.free(resolved) }
        return stripTrailingSlashes(String(cString: resolved))
    }

    private static func stripTrailingSlashes(_ path: String) -> String {
        var result = path
        while result.utf8.count > 1 && result.utf8.last == 0x2F {
            result.removeLast()
        }
        return result
    }
}

public struct DocumentSnapshot: Sendable, Equatable, Hashable {
    public let url: URL
    public let canonicalPath: CanonicalFilePath
    public let text: String
    public let metadata: DocumentMetadata
    public let identity: FileIdentity

    public init(
        url: URL,
        canonicalPath: CanonicalFilePath,
        text: String,
        metadata: DocumentMetadata,
        identity: FileIdentity
    ) {
        self.url = url
        self.canonicalPath = canonicalPath
        self.text = text
        self.metadata = metadata
        self.identity = identity
    }
}

public enum DocumentReloadOutcome: Sendable, Equatable {
    case echoIgnored
    case autoReloaded(DocumentSnapshot)
    case conflictDetected(diskInode: UInt64, diskSHA256: Data, diskText: String)
}

public enum WorktreeWatcherEvent: Sendable, Equatable {
    case worktreeUpdated(snapshot: WorktreeSnapshot, changedPaths: [String])
    case treeUnreadable(WorktreeError)
    case documentReloaded(url: URL, outcome: DocumentReloadOutcome, state: BufferSyncState)
    case documentMissing(url: URL)
    /// The document at `url` is another file now.
    case linkChanged(url: URL)
    case watcherError(String)
}

public enum CoordinatedDocumentIOError: Error, Sendable, Equatable {
    case invalidFileURL(URL)
    case coordinationFailed(path: String, message: String)
    case fileNotFound(path: String)
    case notRegularFile(path: String)
    case binaryFile(path: String)
    case largeNonMarkdownFile(path: String, byteCount: Int64)
    case posixError(operation: String, code: Int32, path: String)
    case codecError(FileCodecError)
    case atomicWriteError(AtomicFileWriterError)

    /// Galley can read the file, but doesn't show it by itself.
    var isAboutContent: Bool {
        switch self {
        case .binaryFile, .largeNonMarkdownFile:
            return true
        default:
            return false
        }
    }
}

public enum WorktreeWatcherError: Error, Sendable, Equatable {
    case invalidRootURL(URL)
    case streamCreationFailed(path: String)
    case streamStartFailed(path: String)
}
