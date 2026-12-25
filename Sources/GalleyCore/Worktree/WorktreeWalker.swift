import Darwin
import Foundation

public enum WorktreeWalker {
    struct SubtreeWalkResult {
        let node: WorktreeNode
        let directoryRules: [String: [GitIgnoreRule]]
        let relativePaths: [String]
        /// Links to folders are found but not followed, because where they lead depends on the whole tree.
        let hasFolderLinks: Bool
    }

    /// Walks `rootPath` and leaves out ignored directories, and subdirectories that can't be read.
    ///
    /// Every folder is listed once: at its own place when that is in the tree, and through the first link to it
    /// when it is outside or ignored. Other links to it become closed entries. A link to a folder that holds the
    /// link itself, or the root, isn't followed.
    ///
    /// Throws `CancellationError` soon after `isCancelled` returns `true`.
    public static func walk(
        rootPath: String,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WorktreeSnapshot {
        let (canonicalRoot, rootIdentity) = try WorktreePath.canonicalizeRootDirectory(rootPath)
        let infoExcludeRules = loadInfoExcludeRules(rootPath: canonicalRoot)

        var state = WalkState(
            ruleStack: infoExcludeRules.isEmpty ? [] : [infoExcludeRules],
            isCancelled: isCancelled
        )
        state.listedAt[rootIdentity] = ""

        let root = Folder(name: WorktreePath.rootDisplayName(for: canonicalRoot), relativePath: "", path: canonicalRoot)
        try walkDirectory(root, state: &state)
        try followLinks(rootPath: canonicalRoot, state: &state)

        state.relativePaths.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        state.skippedCyclicSymlinks.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }

        return WorktreeSnapshot(
            rootPath: canonicalRoot,
            root: root.makeNode(),
            relativePaths: state.relativePaths,
            skippedCyclicSymlinks: state.skippedCyclicSymlinks,
            ignoreMatcher: GitIgnoreMatcher(
                infoExcludeRules: infoExcludeRules,
                directoryRules: state.directoryRules
            ),
            folderLinks: state.folderLinks
        )
    }

    /// Walks `rootURL` the same way.
    public static func walk(
        rootURL: URL,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WorktreeSnapshot {
        try walk(rootPath: rootURL.path, isCancelled: isCancelled)
    }

    /// The real place of `rootURL`. Throws what `walk` would throw for it, without a walk.
    public static func readableRoot(_ rootURL: URL) throws -> URL {
        let (path, _) = try WorktreePath.canonicalizeRootDirectory(rootURL.path)
        guard let dir = opendir(path) else {
            throw WorktreeError.unreadableDirectory(path: path, errno: errno)
        }
        closedir(dir)
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func walkSubtree(
        rootPath: String,
        relativePath: String,
        ancestorRuleStack: [[GitIgnoreRule]],
        isCancelled: @escaping () -> Bool
    ) throws -> SubtreeWalkResult {
        var state = WalkState(ruleStack: ancestorRuleStack, isCancelled: isCancelled)
        let folder = Folder(
            name: WorktreePath.basename(of: relativePath),
            relativePath: relativePath,
            path: WorktreePath.joinPath(rootPath, relativePath)
        )
        try walkDirectory(folder, state: &state)

        return SubtreeWalkResult(
            node: folder.makeNode(),
            directoryRules: state.directoryRules,
            relativePaths: state.relativePaths,
            hasFolderLinks: !state.links.isEmpty || !state.folderLinks.isEmpty
        )
    }

    private final class Folder {
        let name: String
        let relativePath: String
        let path: String
        /// Files and closed entries.
        var entries: [WorktreeNode] = []
        var subfolders: [Folder] = []

        init(name: String, relativePath: String, path: String) {
            self.name = name
            self.relativePath = relativePath
            self.path = path
        }

        func makeNode() -> WorktreeNode {
            var children = entries
            children.append(contentsOf: subfolders.map { $0.makeNode() })
            children.sort(by: WorktreeNode.sidebarSortComparator)
            return WorktreeNode(name: name, relativePath: relativePath, kind: .directory(children: children))
        }
    }

    private struct Link {
        let name: String
        let relativePath: String
        let parent: Folder
        let targetIdentity: WorktreeFileIdentity
        let ruleStack: [[GitIgnoreRule]]
    }

    private struct WalkState {
        var ruleStack: [[GitIgnoreRule]]
        let isCancelled: () -> Bool
        var directoryRules: [String: [GitIgnoreRule]] = [:]
        var relativePaths: [String] = []
        var skippedCyclicSymlinks: [String] = []
        var links: [Link] = []
        var folderLinks = WorktreeFolderLinks()
        var listedAt: [WorktreeFileIdentity: String] = [:]
        var isBehindLink = false
    }

    /// Runs after the real folders are listed, because only then it is known which ones are ignored.
    private static func followLinks(rootPath: String, state: inout WalkState) throws {
        var next = 0
        while next < state.links.count {
            state.links[next...].sort { $0.relativePath.utf8.lexicographicallyPrecedes($1.relativePath.utf8) }
            let end = state.links.count
            for index in next..<end {
                try follow(state.links[index], rootPath: rootPath, state: &state)
            }
            next = end
        }
    }

    private static func follow(_ link: Link, rootPath: String, state: inout WalkState) throws {
        let linkPath = WorktreePath.joinPath(link.parent.path, link.name)
        guard let resolved = realpath(linkPath, nil) else {
            state.folderLinks.broken.insert(link.relativePath)
            return
        }
        defer { free(resolved) }
        let target = String(cString: resolved)

        let holdsItself = [link.parent.path, rootPath].contains { path in
            path == target || path.hasPrefix(target == "/" ? "/" : target + "/")
        }
        if holdsItself {
            state.skippedCyclicSymlinks.append(link.relativePath)
        }
        let listedPath = state.listedAt[link.targetIdentity]
        guard !holdsItself, listedPath == nil else {
            state.folderLinks.others.insert(link.relativePath)
            if let listedPath, !listedPath.isEmpty {
                link.parent.entries.append(closedEntry(link.name, at: link.relativePath, for: listedPath))
            }
            return
        }

        state.listedAt[link.targetIdentity] = link.relativePath
        state.folderLinks.walked[link.relativePath] = target
        state.ruleStack = link.ruleStack
        state.isBehindLink = true
        let folder = Folder(name: link.name, relativePath: link.relativePath, path: target)
        link.parent.subfolders.append(folder)
        try walkDirectory(folder, state: &state)
    }

    private static func closedEntry(_ name: String, at relativePath: String, for target: String) -> WorktreeNode {
        WorktreeNode(name: name, relativePath: relativePath, kind: .directorySymlink(targetRelativePath: target))
    }

    private static func loadInfoExcludeRules(rootPath: String) -> [GitIgnoreRule] {
        guard let excludePath = WorktreePath.resolveInfoExcludePath(rootPath: rootPath),
              let bytes = WorktreePath.readRegularFileBytes(atPath: excludePath) else {
            return []
        }
        return GitIgnoreRule.parseRules(fromUTF8Bytes: bytes, baseDirectory: "")
    }

    private static func walkDirectory(_ folder: Folder, state: inout WalkState) throws {
        guard !state.isCancelled() else {
            throw CancellationError()
        }
        let relativePath = folder.relativePath
        guard let dir = opendir(folder.path) else {
            guard !relativePath.isEmpty else {
                throw WorktreeError.unreadableDirectory(path: folder.path, errno: errno)
            }
            return
        }

        var pushedLocalRules = false
        defer {
            if pushedLocalRules {
                state.ruleStack.removeLast()
            }
        }

        var pendingSubdirs: [(Folder, WorktreeFileIdentity)] = []

        do {
            defer { closedir(dir) }

            let dirFD = dirfd(dir)
            if let gitIgnoreBytes = WorktreePath.readRegularFileBytes(dirFD: dirFD, name: ".gitignore") {
                let localRules = GitIgnoreRule.parseRules(
                    fromUTF8Bytes: gitIgnoreBytes,
                    baseDirectory: relativePath
                )
                if !localRules.isEmpty {
                    state.directoryRules[relativePath] = localRules
                    state.ruleStack.append(localRules)
                    pushedLocalRules = true
                }
            }

            let relativePathBytes = Array(relativePath.utf8)
            var entryCount = 0
            var childRelBytes: [UInt8] = []
            childRelBytes.reserveCapacity(relativePathBytes.count + 64)

            while true {
                errno = 0
                guard let entry = readdir(dir) else {
                    let readErr = errno
                    if readErr != 0, relativePath.isEmpty {
                        throw WorktreeError.unreadableDirectory(path: folder.path, errno: readErr)
                    }
                    break
                }
                entryCount += 1
                if entryCount.isMultiple(of: 64), state.isCancelled() {
                    throw CancellationError()
                }

                let nameLength = Int(entry.pointee.d_namlen)
                guard nameLength > 0 else {
                    continue
                }

                let shouldSkip = withUnsafePointer(to: &entry.pointee.d_name) { namePtr -> Bool in
                    namePtr.withMemoryRebound(to: UInt8.self, capacity: nameLength) { rawBytes in
                        let nameBuffer = UnsafeBufferPointer(start: rawBytes, count: nameLength)
                        if isReservedEntryName(nameBuffer) {
                            return true
                        }

                        childRelBytes.removeAll(keepingCapacity: true)
                        if !relativePathBytes.isEmpty {
                            childRelBytes.append(contentsOf: relativePathBytes)
                            childRelBytes.append(0x2F)
                        }
                        childRelBytes.append(contentsOf: nameBuffer)
                        return false
                    }
                }
                if shouldSkip {
                    continue
                }

                var entryType = Int32(entry.pointee.d_type)
                var preloadedStat: stat?
                if entryType == DT_UNKNOWN {
                    var st = stat()
                    guard statEntry(dirFD: dirFD, entry: entry, length: nameLength, flags: AT_SYMLINK_NOFOLLOW, statOut: &st) == 0 else {
                        continue
                    }
                    preloadedStat = st
                    switch st.st_mode & S_IFMT {
                    case S_IFREG: entryType = DT_REG
                    case S_IFDIR: entryType = DT_DIR
                    case S_IFLNK: entryType = DT_LNK
                    default: continue
                    }
                }

                switch entryType {
                case DT_REG:
                    if GitIgnoreMatcher.isDirectEntryIgnored(
                        relativePathBytes: childRelBytes[...],
                        isDirectory: false,
                        ruleStack: state.ruleStack
                    ) {
                        continue
                    }
                    let name = decodeEntryName(entry: entry, length: nameLength)
                    let childRelPath = String(decoding: childRelBytes, as: UTF8.self)
                    folder.entries.append(WorktreeNode(name: name, relativePath: childRelPath, kind: .file))
                    state.relativePaths.append(childRelPath)

                case DT_DIR:
                    if GitIgnoreMatcher.isDirectEntryIgnored(
                        relativePathBytes: childRelBytes[...],
                        isDirectory: true,
                        ruleStack: state.ruleStack
                    ) {
                        continue
                    }
                    let dirStat: stat
                    if let existing = preloadedStat {
                        dirStat = existing
                    } else {
                        var st = stat()
                        guard statEntry(dirFD: dirFD, entry: entry, length: nameLength, flags: AT_SYMLINK_NOFOLLOW, statOut: &st) == 0 else {
                            continue
                        }
                        dirStat = st
                    }
                    let name = decodeEntryName(entry: entry, length: nameLength)
                    let childRelPath = String(decoding: childRelBytes, as: UTF8.self)
                    pendingSubdirs.append(
                        (
                            Folder(
                                name: name,
                                relativePath: childRelPath,
                                path: WorktreePath.joinPath(folder.path, name)
                            ),
                            WorktreeFileIdentity(stat: dirStat)
                        )
                    )

                case DT_LNK:
                    // Git checks symlinks with isDirectory = false even when targeting directories.
                    if GitIgnoreMatcher.isDirectEntryIgnored(
                        relativePathBytes: childRelBytes[...],
                        isDirectory: false,
                        ruleStack: state.ruleStack
                    ) {
                        continue
                    }
                    let childRelPath = String(decoding: childRelBytes, as: UTF8.self)
                    var targetStat = stat()
                    if statEntry(dirFD: dirFD, entry: entry, length: nameLength, flags: 0, statOut: &targetStat) != 0 {
                        if errno == ELOOP {
                            state.skippedCyclicSymlinks.append(childRelPath)
                        }
                        state.folderLinks.broken.insert(childRelPath)
                        continue
                    }
                    let targetMode = targetStat.st_mode & S_IFMT
                    let name = decodeEntryName(entry: entry, length: nameLength)
                    if targetMode == S_IFREG {
                        folder.entries.append(WorktreeNode(name: name, relativePath: childRelPath, kind: .file))
                        state.relativePaths.append(childRelPath)
                    } else if targetMode == S_IFDIR {
                        state.links.append(
                            Link(
                                name: name,
                                relativePath: childRelPath,
                                parent: folder,
                                targetIdentity: WorktreeFileIdentity(stat: targetStat),
                                ruleStack: state.ruleStack
                            )
                        )
                    }

                default:
                    continue
                }
            }
        }

        for (subfolder, identity) in pendingSubdirs {
            if state.isBehindLink, let listedPath = state.listedAt[identity] {
                folder.entries.append(closedEntry(subfolder.name, at: subfolder.relativePath, for: listedPath))
                continue
            }
            state.listedAt[identity] = subfolder.relativePath
            folder.subfolders.append(subfolder)
            try walkDirectory(subfolder, state: &state)
        }
    }

    @inline(__always)
    private static func isReservedEntryName(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        switch bytes.count {
        case 1:
            return bytes[0] == 0x2E
        case 2:
            return bytes[0] == 0x2E && bytes[1] == 0x2E
        case 4:
            return bytes[0] == 0x2E && bytes[1] == 0x67 && bytes[2] == 0x69 && bytes[3] == 0x74
        default:
            return false
        }
    }

    @inline(__always)
    private static func decodeEntryName(entry: UnsafeMutablePointer<dirent>, length: Int) -> String {
        withUnsafePointer(to: &entry.pointee.d_name) { namePtr in
            namePtr.withMemoryRebound(to: UInt8.self, capacity: length) { rawBytes in
                String(decoding: UnsafeBufferPointer(start: rawBytes, count: length), as: UTF8.self)
            }
        }
    }

    @inline(__always)
    private static func statEntry(
        dirFD: Int32,
        entry: UnsafeMutablePointer<dirent>,
        length: Int,
        flags: Int32,
        statOut: inout stat
    ) -> Int32 {
        withUnsafePointer(to: &entry.pointee.d_name) { namePtr in
            namePtr.withMemoryRebound(to: CChar.self, capacity: length + 1) { cName in
                fstatat(dirFD, cName, &statOut, flags)
            }
        }
    }
}
