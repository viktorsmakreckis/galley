import Darwin
import Foundation

public enum WorktreeWalker {
    struct SubtreeWalkResult {
        let node: WorktreeNode
        let directoryRules: [String: [GitIgnoreRule]]
        let relativePaths: [String]
        let skippedCyclicSymlinks: [String]
    }

    /// Walks `rootPath`, pruning ignored directories and terminating on `(st_dev, st_ino)` symlink cycles.
    public static func walk(rootPath: String) throws -> WorktreeSnapshot {
        let (canonicalRoot, rootIdentity) = try WorktreePath.canonicalizeRootDirectory(rootPath)
        let infoExcludeRules = loadInfoExcludeRules(rootPath: canonicalRoot)

        var state = WalkState(
            collectNodes: true,
            infoExcludeRules: infoExcludeRules,
            activeAncestors: [rootIdentity]
        )

        let rootChildren = try walkDirectory(
            absolutePath: canonicalRoot,
            relativePath: "",
            relativePathBytes: [],
            state: &state
        )

        let rootNode = WorktreeNode(
            name: WorktreePath.rootDisplayName(for: canonicalRoot),
            relativePath: "",
            kind: .directory(children: rootChildren)
        )

        state.relativePaths.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        state.skippedCyclicSymlinks.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }

        let matcher = GitIgnoreMatcher(
            infoExcludeRules: infoExcludeRules,
            directoryRules: state.directoryRules
        )

        return WorktreeSnapshot(
            rootPath: canonicalRoot,
            root: rootNode,
            relativePaths: state.relativePaths,
            skippedCyclicSymlinks: state.skippedCyclicSymlinks,
            ignoreMatcher: matcher
        )
    }

    /// Walks `rootURL`, pruning ignored directories and terminating on `(st_dev, st_ino)` symlink cycles.
    public static func walk(rootURL: URL) throws -> WorktreeSnapshot {
        try walk(rootPath: rootURL.path)
    }

    static func loadIgnoreMatcher(rootPath: String) throws -> GitIgnoreMatcher {
        let (canonicalRoot, rootIdentity) = try WorktreePath.canonicalizeRootDirectory(rootPath)
        let infoExcludeRules = loadInfoExcludeRules(rootPath: canonicalRoot)

        var state = WalkState(
            collectNodes: false,
            infoExcludeRules: infoExcludeRules,
            activeAncestors: [rootIdentity]
        )

        _ = try walkDirectory(
            absolutePath: canonicalRoot,
            relativePath: "",
            relativePathBytes: [],
            state: &state
        )

        return GitIgnoreMatcher(
            infoExcludeRules: infoExcludeRules,
            directoryRules: state.directoryRules
        )
    }

    static func walkSubtree(
        rootPath: String,
        relativePath: String,
        identity: WorktreeFileIdentity,
        activeAncestors: Set<WorktreeFileIdentity>,
        ancestorRuleStack: [[GitIgnoreRule]]
    ) throws -> SubtreeWalkResult {
        var ancestors = activeAncestors
        ancestors.insert(identity)

        var state = WalkState(
            collectNodes: true,
            initialRuleStack: ancestorRuleStack,
            activeAncestors: ancestors
        )

        let absolutePath = WorktreePath.joinPath(rootPath, relativePath)
        let children = try walkDirectory(
            absolutePath: absolutePath,
            relativePath: relativePath,
            relativePathBytes: Array(relativePath.utf8),
            state: &state
        )

        state.relativePaths.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        state.skippedCyclicSymlinks.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }

        let node = WorktreeNode(
            name: WorktreePath.basename(of: relativePath),
            relativePath: relativePath,
            kind: .directory(children: children)
        )

        return SubtreeWalkResult(
            node: node,
            directoryRules: state.directoryRules,
            relativePaths: state.relativePaths,
            skippedCyclicSymlinks: state.skippedCyclicSymlinks
        )
    }

    private struct PendingSubdirectory {
        let name: String
        let relativePath: String
        let relativePathBytes: [UInt8]
        let absolutePath: String
        let identity: WorktreeFileIdentity
        let isSymlink: Bool
    }

    private struct WalkState {
        let collectNodes: Bool
        var ruleStack: [[GitIgnoreRule]]
        var directoryRules: [String: [GitIgnoreRule]] = [:]
        var relativePaths: [String] = []
        var skippedCyclicSymlinks: [String] = []
        var activeAncestors: Set<WorktreeFileIdentity>

        init(
            collectNodes: Bool,
            infoExcludeRules: [GitIgnoreRule],
            activeAncestors: Set<WorktreeFileIdentity>
        ) {
            self.collectNodes = collectNodes
            self.ruleStack = infoExcludeRules.isEmpty ? [] : [infoExcludeRules]
            self.activeAncestors = activeAncestors
        }

        init(
            collectNodes: Bool,
            initialRuleStack: [[GitIgnoreRule]],
            activeAncestors: Set<WorktreeFileIdentity>
        ) {
            self.collectNodes = collectNodes
            self.ruleStack = initialRuleStack
            self.activeAncestors = activeAncestors
        }
    }

    private static func loadInfoExcludeRules(rootPath: String) -> [GitIgnoreRule] {
        guard let excludePath = WorktreePath.resolveInfoExcludePath(rootPath: rootPath),
              let bytes = WorktreePath.readRegularFileBytes(atPath: excludePath) else {
            return []
        }
        return GitIgnoreRule.parseRules(fromUTF8Bytes: bytes, baseDirectory: "")
    }

    private static func walkDirectory(
        absolutePath: String,
        relativePath: String,
        relativePathBytes: [UInt8],
        state: inout WalkState
    ) throws -> [WorktreeNode] {
        guard let dir = opendir(absolutePath) else {
            throw WorktreeError.unreadableDirectory(path: absolutePath, errno: errno)
        }

        var pushedLocalRules = false
        defer {
            if pushedLocalRules {
                state.ruleStack.removeLast()
            }
        }

        var nodes: [WorktreeNode] = []
        var pendingSubdirs: [PendingSubdirectory] = []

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

            var childRelBytes: [UInt8] = []
            childRelBytes.reserveCapacity(relativePathBytes.count + 64)

            while true {
                errno = 0
                guard let entry = readdir(dir) else {
                    let readErr = errno
                    if readErr != 0 {
                        throw WorktreeError.unreadableDirectory(path: absolutePath, errno: readErr)
                    }
                    break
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
                    if !state.collectNodes {
                        continue
                    }
                    if GitIgnoreMatcher.isDirectEntryIgnored(
                        relativePathBytes: childRelBytes[...],
                        isDirectory: false,
                        ruleStack: state.ruleStack
                    ) {
                        continue
                    }
                    let name = decodeEntryName(entry: entry, length: nameLength)
                    let childRelPath = String(decoding: childRelBytes, as: UTF8.self)
                    nodes.append(WorktreeNode(name: name, relativePath: childRelPath, kind: .file))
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
                        PendingSubdirectory(
                            name: name,
                            relativePath: childRelPath,
                            relativePathBytes: childRelBytes,
                            absolutePath: WorktreePath.joinPath(absolutePath, name),
                            identity: WorktreeFileIdentity(stat: dirStat),
                            isSymlink: false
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
                    var targetStat = stat()
                    if statEntry(dirFD: dirFD, entry: entry, length: nameLength, flags: 0, statOut: &targetStat) != 0 {
                        if errno == ELOOP {
                            let childRelPath = String(decoding: childRelBytes, as: UTF8.self)
                            state.skippedCyclicSymlinks.append(childRelPath)
                        }
                        continue
                    }
                    let targetMode = targetStat.st_mode & S_IFMT
                    if targetMode == S_IFREG {
                        if state.collectNodes {
                            let name = decodeEntryName(entry: entry, length: nameLength)
                            let childRelPath = String(decoding: childRelBytes, as: UTF8.self)
                            nodes.append(WorktreeNode(name: name, relativePath: childRelPath, kind: .file))
                            state.relativePaths.append(childRelPath)
                        }
                    } else if targetMode == S_IFDIR {
                        let name = decodeEntryName(entry: entry, length: nameLength)
                        let childRelPath = String(decoding: childRelBytes, as: UTF8.self)
                        pendingSubdirs.append(
                            PendingSubdirectory(
                                name: name,
                                relativePath: childRelPath,
                                relativePathBytes: childRelBytes,
                                absolutePath: WorktreePath.joinPath(absolutePath, name),
                                identity: WorktreeFileIdentity(stat: targetStat),
                                isSymlink: true
                            )
                        )
                    }

                default:
                    continue
                }
            }
        }

        pendingSubdirs.sort { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }

        for subdir in pendingSubdirs {
            if state.activeAncestors.contains(subdir.identity) {
                if subdir.isSymlink {
                    state.skippedCyclicSymlinks.append(subdir.relativePath)
                }
                continue
            }

            state.activeAncestors.insert(subdir.identity)
            let childNodes: [WorktreeNode]
            do {
                childNodes = try walkDirectory(
                    absolutePath: subdir.absolutePath,
                    relativePath: subdir.relativePath,
                    relativePathBytes: subdir.relativePathBytes,
                    state: &state
                )
            } catch {
                state.activeAncestors.remove(subdir.identity)
                throw error
            }
            state.activeAncestors.remove(subdir.identity)

            if state.collectNodes {
                nodes.append(
                    WorktreeNode(
                        name: subdir.name,
                        relativePath: subdir.relativePath,
                        kind: .directory(children: childNodes)
                    )
                )
            }
        }

        if state.collectNodes {
            nodes.sort(by: WorktreeNode.sidebarSortComparator)
        }
        return nodes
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
