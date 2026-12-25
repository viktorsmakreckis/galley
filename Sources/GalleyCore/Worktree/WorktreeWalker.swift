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
        try walkFolders(from: root, state: &state)
        try followLinks(rootPath: canonicalRoot, state: &state)

        state.relativePaths.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        state.skippedCyclicSymlinks.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }

        return WorktreeSnapshot(
            rootPath: canonicalRoot,
            root: makeTree(from: &state.folders),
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
        try walkFolders(from: folder, state: &state)

        return SubtreeWalkResult(
            node: makeTree(from: &state.folders),
            directoryRules: state.directoryRules,
            relativePaths: state.relativePaths,
            hasFolderLinks: !state.links.isEmpty || !state.folderLinks.isEmpty
        )
    }

    private final class Folder {
        let name: String
        let relativePath: String
        let path: String
        unowned let parent: Folder?
        /// Files and closed entries, and in the end also the folders.
        var entries: [WorktreeNode] = []

        init(name: String, relativePath: String, path: String, parent: Folder? = nil) {
            self.name = name
            self.relativePath = relativePath
            self.path = path
            self.parent = parent
        }
    }

    private struct Subfolder {
        let folder: Folder
        let identity: WorktreeFileIdentity
        let ruleStack: [[GitIgnoreRule]]
    }

    private struct Link {
        let name: String
        let relativePath: String
        let parent: Folder
        let targetIdentity: WorktreeFileIdentity
        let ruleStack: [[GitIgnoreRule]]
    }

    private struct WalkState {
        /// Every folder comes after the one it is in.
        var folders: [Folder] = []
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
        let folder = Folder(name: link.name, relativePath: link.relativePath, path: target, parent: link.parent)
        try walkFolders(from: folder, state: &state)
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

    /// Folders wait in a list and not on the stack, because a background thread has too little of it for a deep tree.
    private static func walkFolders(from top: Folder, state: inout WalkState) throws {
        var waiting = try readFolder(top, state: &state).reversed() as [Subfolder]
        while let next = waiting.popLast() {
            let folder = next.folder
            if state.isBehindLink, let listedPath = state.listedAt[next.identity] {
                folder.parent?.entries.append(closedEntry(folder.name, at: folder.relativePath, for: listedPath))
                continue
            }
            state.listedAt[next.identity] = folder.relativePath
            state.ruleStack = next.ruleStack
            waiting.append(contentsOf: try readFolder(folder, state: &state).reversed())
        }
    }

    private static func makeTree(from folders: inout [Folder]) -> WorktreeNode {
        while true {
            let folder = folders.removeLast()
            let children = folder.entries.sorted(by: WorktreeNode.sidebarSortComparator)
            let node = WorktreeNode(name: folder.name, relativePath: folder.relativePath, kind: .directory(children: children))
            guard let parent = folder.parent else {
                return node
            }
            parent.entries.append(node)
        }
    }

    /// Returns the folders in `folder`.
    private static func readFolder(_ folder: Folder, state: inout WalkState) throws -> [Subfolder] {
        guard !state.isCancelled() else {
            throw CancellationError()
        }
        state.folders.append(folder)
        let relativePath = folder.relativePath
        guard let dir = opendir(folder.path) else {
            guard !relativePath.isEmpty else {
                throw WorktreeError.unreadableDirectory(path: folder.path, errno: errno)
            }
            return []
        }
        defer { closedir(dir) }
        var subfolders: [Subfolder] = []

        let dirFD = dirfd(dir)
        if let gitIgnoreBytes = WorktreePath.readRegularFileBytes(dirFD: dirFD, name: ".gitignore") {
            let localRules = GitIgnoreRule.parseRules(
                fromUTF8Bytes: gitIgnoreBytes,
                baseDirectory: relativePath
            )
            if !localRules.isEmpty {
                state.directoryRules[relativePath] = localRules
                state.ruleStack.append(localRules)
            }
        }

        let relativePathBytes = Array(relativePath.utf8)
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
            // For every entry, because a long list of ignore rules can make each of them slow.
            guard !state.isCancelled() else {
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
                    // Links in deep folders can lead further than any path that can be opened, and a tree that deep
                    // doesn't fit on the stack when it is compared or freed.
                    return childRelBytes.count >= Int(PATH_MAX)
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
                subfolders.append(
                    Subfolder(
                        folder: Folder(
                            name: name,
                            relativePath: childRelPath,
                            path: WorktreePath.joinPath(folder.path, name),
                            parent: folder
                        ),
                        identity: WorktreeFileIdentity(stat: dirStat),
                        ruleStack: state.ruleStack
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
        return subfolders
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
            // The watcher doesn't report them, so one that is listed here would stay in the list.
            return bytes.first == 0x2E && AtomicFileWriter.isTemporaryFile(named: String(decoding: bytes, as: UTF8.self))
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
