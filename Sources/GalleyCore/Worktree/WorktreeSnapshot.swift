import Darwin
import Foundation

public struct WorktreeSnapshot: Sendable, Equatable {
    public let rootPath: String
    public let root: WorktreeNode
    public let relativePaths: [String]
    public let skippedCyclicSymlinks: [String]
    public let ignoreMatcher: GitIgnoreMatcher

    public init(
        rootPath: String,
        root: WorktreeNode,
        relativePaths: [String],
        skippedCyclicSymlinks: [String],
        ignoreMatcher: GitIgnoreMatcher
    ) {
        self.rootPath = rootPath
        self.root = root
        self.relativePaths = relativePaths
        self.skippedCyclicSymlinks = skippedCyclicSymlinks
        self.ignoreMatcher = ignoreMatcher
    }

    /// Incrementally updates this snapshot for a batch of absolute or repo-relative changed paths.
    public func applying(changedPaths: [String]) throws -> WorktreeSnapshot {
        guard !changedPaths.isEmpty else {
            return self
        }

        let resolvedInfoExclude = WorktreePath.resolveInfoExcludePath(rootPath: rootPath)
        var candidates: [String] = []
        candidates.reserveCapacity(changedPaths.count)

        for rawPath in changedPaths {
            if let excludePath = resolvedInfoExclude,
               matchesAbsolutePath(rawPath, canonicalTarget: excludePath) {
                return try WorktreeWalker.walk(rootPath: rootPath)
            }

            switch WorktreePath.resolveChangedPath(rawPath, rootPath: rootPath) {
            case .ignore:
                continue
            case .root:
                return try WorktreeWalker.walk(rootPath: rootPath)
            case .relative(let relPath):
                if relPath == ".gitignore" || relPath == ".git/info/exclude" {
                    return try WorktreeWalker.walk(rootPath: rootPath)
                }
                if relPath == ".git" || relPath.hasPrefix(".git/") {
                    continue
                }
                if relPath.hasSuffix("/.gitignore") {
                    let enclosingDir = String(relPath.dropLast("/.gitignore".count))
                    candidates.append(enclosingDir)
                } else {
                    candidates.append(relPath)
                }
            }
        }

        guard !candidates.isEmpty else {
            return self
        }

        var promotedCandidates: [String] = []
        promotedCandidates.reserveCapacity(candidates.count)
        for path in candidates {
            promotedCandidates.append(promoteMissingExistingAncestor(for: path))
        }

        let targets = deduplicateAndPruneDescendants(promotedCandidates)
        guard !targets.isEmpty else {
            return self
        }

        var currentRoot = root
        var currentMatcher = ignoreMatcher
        var filePaths = Set(relativePaths)
        var cyclicSymlinks = Set(skippedCyclicSymlinks)

        func removeSubtreeData(at path: String) {
            let prefix = path + "/"
            currentRoot = Self.removingNode(in: currentRoot, at: path)
            filePaths.remove(path)
            filePaths = filePaths.filter { !$0.hasPrefix(prefix) }
            cyclicSymlinks.remove(path)
            cyclicSymlinks = cyclicSymlinks.filter { !$0.hasPrefix(prefix) }
            currentMatcher = currentMatcher.removingSubtreeRules(under: path)
        }

        func upsertFile(at path: String) {
            let prefix = path + "/"
            filePaths = filePaths.filter { !$0.hasPrefix(prefix) }
            cyclicSymlinks.remove(path)
            cyclicSymlinks = cyclicSymlinks.filter { !$0.hasPrefix(prefix) }
            currentMatcher = currentMatcher.removingSubtreeRules(under: path)

            let node = WorktreeNode(
                name: WorktreePath.basename(of: path),
                relativePath: path,
                kind: .file
            )
            currentRoot = Self.upsertingNode(in: currentRoot, at: path, newNode: node)
            filePaths.insert(path)
        }

        func spliceDirectory(at path: String, result: WorktreeWalker.SubtreeWalkResult) {
            let prefix = path + "/"
            filePaths.remove(path)
            filePaths = filePaths.filter { !$0.hasPrefix(prefix) }
            cyclicSymlinks.remove(path)
            cyclicSymlinks = cyclicSymlinks.filter { !$0.hasPrefix(prefix) }

            currentRoot = Self.upsertingNode(in: currentRoot, at: path, newNode: result.node)
            filePaths.formUnion(result.relativePaths)
            cyclicSymlinks.formUnion(result.skippedCyclicSymlinks)
            currentMatcher = currentMatcher.replacingSubtreeRules(under: path, with: result.directoryRules)
        }

        for target in targets {
            let ancestorContext = inspectAncestors(forRelativePath: target, matcher: currentMatcher)
            let targetBytes = Array(target.utf8)

            let absolutePath = WorktreePath.joinPath(rootPath, target)
            var entryStat = stat()
            if lstat(absolutePath, &entryStat) != 0 {
                let err = errno
                if err == ENOENT || err == ENOTDIR {
                    removeSubtreeData(at: target)
                    var parent = WorktreePath.parentDirectory(of: target)
                    while !parent.isEmpty {
                        var parentStat = stat()
                        let parentAbs = WorktreePath.joinPath(rootPath, parent)
                        if lstat(parentAbs, &parentStat) != 0 && (errno == ENOENT || errno == ENOTDIR) {
                            removeSubtreeData(at: parent)
                            parent = WorktreePath.parentDirectory(of: parent)
                        } else {
                            break
                        }
                    }
                }
                continue
            }

            guard let ancestorContext else {
                removeSubtreeData(at: target)
                continue
            }

            let mode = entryStat.st_mode & S_IFMT
            switch mode {
            case S_IFREG:
                if GitIgnoreMatcher.isDirectEntryIgnored(
                    relativePathBytes: targetBytes[...],
                    isDirectory: false,
                    ruleStack: ancestorContext.ruleStack
                ) {
                    removeSubtreeData(at: target)
                } else {
                    upsertFile(at: target)
                }

            case S_IFDIR:
                if GitIgnoreMatcher.isDirectEntryIgnored(
                    relativePathBytes: targetBytes[...],
                    isDirectory: true,
                    ruleStack: ancestorContext.ruleStack
                ) {
                    removeSubtreeData(at: target)
                    continue
                }
                let dirIdentity = WorktreeFileIdentity(stat: entryStat)
                if ancestorContext.activeAncestors.contains(dirIdentity) {
                    removeSubtreeData(at: target)
                    continue
                }
                let subtree = try WorktreeWalker.walkSubtree(
                    rootPath: rootPath,
                    relativePath: target,
                    identity: dirIdentity,
                    activeAncestors: ancestorContext.activeAncestors,
                    ancestorRuleStack: ancestorContext.ruleStack
                )
                spliceDirectory(at: target, result: subtree)

            case S_IFLNK:
                if GitIgnoreMatcher.isDirectEntryIgnored(
                    relativePathBytes: targetBytes[...],
                    isDirectory: false,
                    ruleStack: ancestorContext.ruleStack
                ) {
                    removeSubtreeData(at: target)
                    continue
                }
                var targetStat = stat()
                if stat(absolutePath, &targetStat) != 0 {
                    let err = errno
                    removeSubtreeData(at: target)
                    if err == ELOOP {
                        cyclicSymlinks.insert(target)
                    }
                    continue
                }
                let targetMode = targetStat.st_mode & S_IFMT
                if targetMode == S_IFREG {
                    upsertFile(at: target)
                } else if targetMode == S_IFDIR {
                    let targetIdentity = WorktreeFileIdentity(stat: targetStat)
                    if ancestorContext.activeAncestors.contains(targetIdentity) {
                        removeSubtreeData(at: target)
                        cyclicSymlinks.insert(target)
                    } else {
                        let subtree = try WorktreeWalker.walkSubtree(
                            rootPath: rootPath,
                            relativePath: target,
                            identity: targetIdentity,
                            activeAncestors: ancestorContext.activeAncestors,
                            ancestorRuleStack: ancestorContext.ruleStack
                        )
                        spliceDirectory(at: target, result: subtree)
                    }
                } else {
                    removeSubtreeData(at: target)
                }

            default:
                removeSubtreeData(at: target)
            }
        }

        let sortedFiles = filePaths.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        let sortedCycles = cyclicSymlinks.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }

        return WorktreeSnapshot(
            rootPath: rootPath,
            root: currentRoot,
            relativePaths: sortedFiles,
            skippedCyclicSymlinks: sortedCycles,
            ignoreMatcher: currentMatcher
        )
    }

    private func matchesAbsolutePath(_ rawPath: String, canonicalTarget: String) -> Bool {
        guard rawPath.utf8.first == 0x2F else {
            return false
        }
        let standardized = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        if standardized == canonicalTarget {
            return true
        }
        if let resolved = realpath(standardized, nil) {
            defer { free(resolved) }
            if String(cString: resolved) == canonicalTarget {
                return true
            }
        }
        return false
    }

    private func promoteMissingExistingAncestor(for relativePath: String) -> String {
        let components = relativePath.split(separator: "/")
        guard components.count > 1 else {
            return relativePath
        }

        var currentNode = root
        var prefix = ""
        for index in 0..<(components.count - 1) {
            let component = String(components[index])
            prefix = prefix.isEmpty ? component : "\(prefix)/\(component)"

            if let matchingChild = currentNode.children.first(where: { $0.name == component }),
               matchingChild.isDirectory {
                currentNode = matchingChild
                continue
            }

            var st = stat()
            let absPrefix = WorktreePath.joinPath(rootPath, prefix)
            if lstat(absPrefix, &st) == 0 {
                return prefix
            }
            return relativePath
        }

        return relativePath
    }

    private func deduplicateAndPruneDescendants(_ paths: [String]) -> [String] {
        let unique = Set(paths)
        return unique.filter { path in
            var end = path.endIndex
            while let slash = path[..<end].lastIndex(of: "/") {
                if unique.contains(String(path[..<slash])) {
                    return false
                }
                end = slash
            }
            return true
        }.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    private struct AncestorContext {
        let activeAncestors: Set<WorktreeFileIdentity>
        let ruleStack: [[GitIgnoreRule]]
    }

    private func inspectAncestors(
        forRelativePath relativePath: String,
        matcher: GitIgnoreMatcher
    ) -> AncestorContext? {
        var rootStat = stat()
        guard stat(rootPath, &rootStat) == 0 else {
            return nil
        }

        var ancestors: Set<WorktreeFileIdentity> = [WorktreeFileIdentity(stat: rootStat)]
        var ruleStack: [[GitIgnoreRule]] = []
        if !matcher.infoExcludeRules.isEmpty {
            ruleStack.append(matcher.infoExcludeRules)
        }
        if let rootRules = matcher.directoryRules[""], !rootRules.isEmpty {
            ruleStack.append(rootRules)
        }

        let components = relativePath.split(separator: "/")
        guard components.count > 1 else {
            return AncestorContext(activeAncestors: ancestors, ruleStack: ruleStack)
        }

        var relPrefix = ""
        var absPrefix = rootPath
        for index in 0..<(components.count - 1) {
            let component = String(components[index])
            relPrefix = relPrefix.isEmpty ? component : "\(relPrefix)/\(component)"
            absPrefix = WorktreePath.joinPath(absPrefix, component)

            var linkStat = stat()
            guard lstat(absPrefix, &linkStat) == 0 else {
                return nil
            }

            let mode = linkStat.st_mode & S_IFMT
            let isSymlink = mode == S_IFLNK
            let relBytes = Array(relPrefix.utf8)
            if GitIgnoreMatcher.isDirectEntryIgnored(
                relativePathBytes: relBytes[...],
                isDirectory: !isSymlink,
                ruleStack: ruleStack
            ) {
                return nil
            }

            let dirIdentity: WorktreeFileIdentity
            if isSymlink {
                var targetStat = stat()
                guard stat(absPrefix, &targetStat) == 0,
                      (targetStat.st_mode & S_IFMT) == S_IFDIR else {
                    return nil
                }
                dirIdentity = WorktreeFileIdentity(stat: targetStat)
            } else if mode == S_IFDIR {
                dirIdentity = WorktreeFileIdentity(stat: linkStat)
            } else {
                return nil
            }

            if ancestors.contains(dirIdentity) {
                return nil
            }
            ancestors.insert(dirIdentity)

            if let nestedRules = matcher.directoryRules[relPrefix], !nestedRules.isEmpty {
                ruleStack.append(nestedRules)
            }
        }

        return AncestorContext(activeAncestors: ancestors, ruleStack: ruleStack)
    }

    private static func removingNode(in root: WorktreeNode, at relativePath: String) -> WorktreeNode {
        let components = relativePath.split(separator: "/")
        guard !components.isEmpty else {
            return root
        }
        return removingNode(in: root, components: components[...])
    }

    private static func removingNode(in node: WorktreeNode, components: ArraySlice<Substring>) -> WorktreeNode {
        guard case .directory(var children) = node.kind,
              let head = components.first else {
            return node
        }

        if components.count == 1 {
            children.removeAll { $0.name == head }
            return WorktreeNode(name: node.name, relativePath: node.relativePath, kind: .directory(children: children))
        }

        guard let childIndex = children.firstIndex(where: { $0.name == head && $0.isDirectory }) else {
            return node
        }
        children[childIndex] = removingNode(in: children[childIndex], components: components.dropFirst())
        return WorktreeNode(name: node.name, relativePath: node.relativePath, kind: .directory(children: children))
    }

    private static func upsertingNode(
        in root: WorktreeNode,
        at relativePath: String,
        newNode: WorktreeNode
    ) -> WorktreeNode {
        let components = relativePath.split(separator: "/")
        guard !components.isEmpty else {
            return newNode
        }
        return upsertingNode(in: root, components: components[...], currentPath: "", newNode: newNode)
    }

    private static func upsertingNode(
        in node: WorktreeNode,
        components: ArraySlice<Substring>,
        currentPath: String,
        newNode: WorktreeNode
    ) -> WorktreeNode {
        guard case .directory(var children) = node.kind,
              let head = components.first else {
            return node
        }

        let headName = String(head)
        if components.count == 1 {
            if let existingIndex = children.firstIndex(where: { $0.name == headName }) {
                children[existingIndex] = newNode
            } else {
                children.append(newNode)
            }
            children.sort(by: WorktreeNode.sidebarSortComparator)
            return WorktreeNode(name: node.name, relativePath: node.relativePath, kind: .directory(children: children))
        }

        let nextPath = currentPath.isEmpty ? headName : "\(currentPath)/\(headName)"
        if let childIndex = children.firstIndex(where: { $0.name == headName && $0.isDirectory }) {
            children[childIndex] = upsertingNode(
                in: children[childIndex],
                components: components.dropFirst(),
                currentPath: nextPath,
                newNode: newNode
            )
        } else {
            let createdDir = WorktreeNode(name: headName, relativePath: nextPath, kind: .directory(children: []))
            let updatedDir = upsertingNode(
                in: createdDir,
                components: components.dropFirst(),
                currentPath: nextPath,
                newNode: newNode
            )
            children.removeAll { $0.name == headName }
            children.append(updatedDir)
            children.sort(by: WorktreeNode.sidebarSortComparator)
        }

        return WorktreeNode(name: node.name, relativePath: node.relativePath, kind: .directory(children: children))
    }
}
