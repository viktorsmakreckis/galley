import Darwin
import Foundation

public struct WorktreeFileIdentity: Sendable, Hashable, Equatable {
    public let device: UInt64
    public let inode: UInt64

    public init(device: UInt64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }

    public init(stat: stat) {
        self.device = UInt64(UInt32(bitPattern: stat.st_dev))
        self.inode = UInt64(stat.st_ino)
    }
}

public enum WorktreeNodeKind: Sendable, Equatable, Hashable {
    case file
    case directory(children: [WorktreeNode])
    /// A folder that is listed at another place in the tree, usually because this is a link to it.
    case directorySymlink(targetRelativePath: String)
}

public struct WorktreeNode: Sendable, Equatable, Hashable {
    public let name: String
    public let relativePath: String
    public let kind: WorktreeNodeKind

    public init(name: String, relativePath: String, kind: WorktreeNodeKind) {
        self.name = name
        self.relativePath = relativePath
        self.kind = kind
    }

    public var isDirectory: Bool {
        if case .directory = kind {
            return true
        }
        return false
    }

    public var children: [WorktreeNode] {
        if case .directory(let children) = kind {
            return children
        }
        return []
    }

    /// Sorts directories and links to them before files, then case-insensitively with a UTF-8 tie-breaker.
    public static func sidebarSortComparator(_ lhs: WorktreeNode, _ rhs: WorktreeNode) -> Bool {
        if (lhs.kind == .file) != (rhs.kind == .file) {
            return rhs.kind == .file
        }
        let nameOrder = compareCaseInsensitiveThenUTF8(lhs.name, rhs.name)
        if nameOrder != 0 {
            return nameOrder < 0
        }
        return lhs.relativePath.utf8.lexicographicallyPrecedes(rhs.relativePath.utf8)
    }

    private static func compareCaseInsensitiveThenUTF8(_ lhs: String, _ rhs: String) -> Int {
        let lhsUTF8 = lhs.utf8
        let rhsUTF8 = rhs.utf8
        let bothASCII = lhsUTF8.allSatisfy { $0 < 0x80 } && rhsUTF8.allSatisfy { $0 < 0x80 }

        if bothASCII {
            var li = lhsUTF8.startIndex
            var ri = rhsUTF8.startIndex
            while li < lhsUTF8.endIndex && ri < rhsUTF8.endIndex {
                let lb = asciiLowercase(lhsUTF8[li])
                let rb = asciiLowercase(rhsUTF8[ri])
                if lb != rb {
                    return lb < rb ? -1 : 1
                }
                lhsUTF8.formIndex(after: &li)
                rhsUTF8.formIndex(after: &ri)
            }
            if li != lhsUTF8.endIndex {
                return 1
            }
            if ri != rhsUTF8.endIndex {
                return -1
            }
        } else {
            let lhsLower = lhs.lowercased()
            let rhsLower = rhs.lowercased()
            if lhsLower != rhsLower {
                return lhsLower.utf8.lexicographicallyPrecedes(rhsLower.utf8) ? -1 : 1
            }
        }

        if lhs == rhs {
            return 0
        }
        return lhsUTF8.lexicographicallyPrecedes(rhsUTF8) ? -1 : 1
    }

    @inline(__always)
    private static func asciiLowercase(_ byte: UInt8) -> UInt8 {
        (byte >= 0x41 && byte <= 0x5A) ? (byte &+ 0x20) : byte
    }
}

public enum WorktreeError: Error, Sendable, Equatable {
    case rootNotFound(String)
    case rootNotDirectory(String)
    case unreadableDirectory(path: String, errno: Int32)
}

enum WorktreePath {
    struct NormalizedRelativePath: Sendable, Equatable {
        let path: String
        let hadTrailingSlash: Bool
    }

    enum ChangedPathTarget: Sendable, Equatable {
        case ignore
        case root
        case relative(String)
    }

    static func normalizeRelativePath(_ rawPath: String) -> NormalizedRelativePath {
        guard !rawPath.isEmpty else {
            return NormalizedRelativePath(path: "", hadTrailingSlash: false)
        }

        let utf8 = rawPath.utf8
        let hadTrailingSlash = utf8.last == 0x2F

        if !hadTrailingSlash,
           let first = utf8.first,
           first != 0x2F && first != 0x2E,
           !containsConsecutiveSlashOrDotSegment(utf8) {
            return NormalizedRelativePath(path: rawPath, hadTrailingSlash: false)
        }

        var segments: [Substring] = []
        for component in rawPath.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." {
                continue
            }
            segments.append(component)
        }

        return NormalizedRelativePath(
            path: segments.joined(separator: "/"),
            hadTrailingSlash: hadTrailingSlash
        )
    }

    static func resolveChangedPath(_ rawPath: String, rootPath: String) -> ChangedPathTarget {
        guard !rawPath.isEmpty else {
            return .ignore
        }

        if rawPath.utf8.first == 0x2F {
            return resolveAbsoluteChangedPath(rawPath, rootPath: rootPath)
        }

        if rawPath == "." || rawPath == "./" {
            return .root
        }

        var segments: [Substring] = []
        for component in rawPath.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." {
                continue
            }
            if component == ".." {
                if segments.isEmpty {
                    return .ignore
                }
                segments.removeLast()
                continue
            }
            segments.append(component)
        }

        if segments.isEmpty {
            return .root
        }
        return .relative(segments.joined(separator: "/"))
    }

    static func canonicalizeRootDirectory(_ rootPath: String) throws -> (canonicalPath: String, identity: WorktreeFileIdentity) {
        guard !rootPath.isEmpty else {
            throw WorktreeError.rootNotFound(rootPath)
        }

        var st = stat()
        guard stat(rootPath, &st) == 0 else {
            throw WorktreeError.rootNotFound(rootPath)
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            throw WorktreeError.rootNotDirectory(rootPath)
        }

        let canonicalPath: String
        if let resolved = realpath(rootPath, nil) {
            defer { free(resolved) }
            canonicalPath = stripTrailingSlash(String(cString: resolved))
        } else {
            canonicalPath = stripTrailingSlash(URL(fileURLWithPath: rootPath).standardizedFileURL.path)
        }

        var canonicalStat = stat()
        if stat(canonicalPath, &canonicalStat) == 0 {
            return (canonicalPath, WorktreeFileIdentity(stat: canonicalStat))
        }
        return (canonicalPath, WorktreeFileIdentity(stat: st))
    }

    static func resolveInfoExcludePath(rootPath: String) -> String? {
        let dotGitPath = joinPath(rootPath, ".git")
        var st = stat()
        guard lstat(dotGitPath, &st) == 0 else {
            return nil
        }

        let mode = st.st_mode & S_IFMT
        let gitDirPath: String
        if mode == S_IFDIR {
            gitDirPath = dotGitPath
        } else if mode == S_IFREG || mode == S_IFLNK {
            var resolvedStat = stat()
            if mode == S_IFLNK, stat(dotGitPath, &resolvedStat) == 0, (resolvedStat.st_mode & S_IFMT) == S_IFDIR {
                gitDirPath = dotGitPath
            } else if let bytes = readRegularFileBytes(atPath: dotGitPath),
                      let parsedGitDir = parseGitDirPointer(bytes: bytes, relativeTo: rootPath) {
                gitDirPath = parsedGitDir
            } else {
                return nil
            }
        } else {
            return nil
        }

        let commonDirFile = joinPath(gitDirPath, "commondir")
        let excludeDir: String
        if let commonBytes = readRegularFileBytes(atPath: commonDirFile),
           let commonDir = parseTrimmedPathLine(bytes: commonBytes, relativeTo: gitDirPath) {
            excludeDir = canonicalizePathIfPossible(commonDir)
        } else {
            excludeDir = canonicalizePathIfPossible(gitDirPath)
        }

        return joinPath(excludeDir, "info/exclude")
    }

    private static func canonicalizePathIfPossible(_ path: String) -> String {
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return stripTrailingSlash(String(cString: resolved))
        }
        return stripTrailingSlash(path)
    }

    static func readRegularFileBytes(atPath path: String) -> [UInt8]? {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            return nil
        }
        defer { close(fd) }
        return readRegularFileBytes(fromOpenFD: fd)
    }

    static func readRegularFileBytes(dirFD: Int32, name: String) -> [UInt8]? {
        let fd = openat(dirFD, name, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            return nil
        }
        defer { close(fd) }
        return readRegularFileBytes(fromOpenFD: fd)
    }

    static func joinPath(_ base: String, _ child: String) -> String {
        guard !child.isEmpty else { return base }
        guard !base.isEmpty else { return child }
        if base == "/" {
            return "/" + child
        }
        return base + "/" + child
    }

    static func rootDisplayName(for canonicalRootPath: String) -> String {
        if canonicalRootPath == "/" {
            return "/"
        }
        if let slash = canonicalRootPath.lastIndex(of: "/") {
            let next = canonicalRootPath.index(after: slash)
            if next < canonicalRootPath.endIndex {
                return String(canonicalRootPath[next...])
            }
        }
        return canonicalRootPath
    }

    static func parentDirectory(of relativePath: String) -> String {
        guard let slash = relativePath.lastIndex(of: "/") else {
            return ""
        }
        return String(relativePath[..<slash])
    }

    static func basename(of relativePath: String) -> String {
        guard let slash = relativePath.lastIndex(of: "/") else {
            return relativePath
        }
        return String(relativePath[relativePath.index(after: slash)...])
    }

    private static func readRegularFileBytes(fromOpenFD fd: Int32) -> [UInt8]? {
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }

        var result: [UInt8] = []
        if st.st_size > 0 && st.st_size < 64 * 1024 * 1024 {
            result.reserveCapacity(Int(st.st_size))
        }

        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer in
                Darwin.read(fd, rawBuffer.baseAddress, rawBuffer.count)
            }
            if bytesRead > 0 {
                result.append(contentsOf: buffer[0..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return result
    }

    private static func resolveAbsoluteChangedPath(_ rawPath: String, rootPath: String) -> ChangedPathTarget {
        let standardized = stripTrailingSlash(URL(fileURLWithPath: rawPath).standardizedFileURL.path)
        if let direct = extractRelative(fromNormalizedAbsolute: standardized, rootPath: rootPath) {
            return direct
        }

        let components = standardized.split(separator: "/", omittingEmptySubsequences: true)
        var prefix = ""
        for index in components.indices {
            prefix += "/" + components[index]
            if let resolved = realpath(prefix, nil) {
                defer { free(resolved) }
                if stripTrailingSlash(String(cString: resolved)) == rootPath {
                    let remaining = components[(index + 1)...]
                    if remaining.isEmpty {
                        return .root
                    }
                    let relative = remaining.joined(separator: "/")
                    let normalized = normalizeRelativePath(relative).path
                    return normalized.isEmpty ? .root : .relative(normalized)
                }
            }
        }

        return .ignore
    }

    private static func extractRelative(fromNormalizedAbsolute absolutePath: String, rootPath: String) -> ChangedPathTarget? {
        if absolutePath == rootPath {
            return .root
        }
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        guard absolutePath.hasPrefix(prefix) else {
            return nil
        }
        let suffix = String(absolutePath.dropFirst(prefix.count))
        let normalized = normalizeRelativePath(suffix).path
        return normalized.isEmpty ? .root : .relative(normalized)
    }

    private static func parseGitDirPointer(bytes: [UInt8], relativeTo rootPath: String) -> String? {
        let text = String(decoding: bytes, as: UTF8.self)
        guard let firstLine = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).first else {
            return nil
        }
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("gitdir:") else {
            return nil
        }
        let rawTarget = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        guard !rawTarget.isEmpty else {
            return nil
        }
        if rawTarget.hasPrefix("/") {
            return stripTrailingSlash(URL(fileURLWithPath: rawTarget).standardizedFileURL.path)
        }
        return stripTrailingSlash(URL(fileURLWithPath: joinPath(rootPath, rawTarget)).standardizedFileURL.path)
    }

    private static func parseTrimmedPathLine(bytes: [UInt8], relativeTo baseDir: String) -> String? {
        let text = String(decoding: bytes, as: UTF8.self)
        guard let firstLine = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).first else {
            return nil
        }
        let rawTarget = firstLine.trimmingCharacters(in: .whitespaces)
        guard !rawTarget.isEmpty else {
            return nil
        }
        if rawTarget.hasPrefix("/") {
            return stripTrailingSlash(URL(fileURLWithPath: rawTarget).standardizedFileURL.path)
        }
        return stripTrailingSlash(URL(fileURLWithPath: joinPath(baseDir, rawTarget)).standardizedFileURL.path)
    }

    private static func stripTrailingSlash(_ path: String) -> String {
        var result = path
        while result.count > 1 && result.utf8.last == 0x2F {
            result.removeLast()
        }
        return result
    }

    private static func containsConsecutiveSlashOrDotSegment(_ utf8: String.UTF8View) -> Bool {
        var prev: UInt8 = 0
        for byte in utf8 {
            if prev == 0x2F && (byte == 0x2F || byte == 0x2E) {
                return true
            }
            prev = byte
        }
        return false
    }
}
