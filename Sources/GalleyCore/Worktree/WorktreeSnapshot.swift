import Darwin
import Foundation

struct WorktreeFolderLinks: Sendable, Equatable {
    /// The links whose folder is listed under them, with the real path of that folder.
    var walked: [String: String] = [:]
    /// The other links to folders.
    var others: Set<String> = []
    /// Links that lead nowhere now. Something can still appear there.
    var broken: Set<String> = []

    var isEmpty: Bool {
        walked.isEmpty && others.isEmpty && broken.isEmpty
    }
}

public struct WorktreeSnapshot: Sendable, Equatable {
    public let rootPath: String
    public let root: WorktreeNode
    public let relativePaths: [String]
    public let skippedCyclicSymlinks: [String]
    public let ignoreMatcher: GitIgnoreMatcher
    let folderLinks: WorktreeFolderLinks

    init(
        rootPath: String,
        root: WorktreeNode,
        relativePaths: [String],
        skippedCyclicSymlinks: [String],
        ignoreMatcher: GitIgnoreMatcher,
        folderLinks: WorktreeFolderLinks
    ) {
        self.rootPath = rootPath
        self.root = root
        self.relativePaths = relativePaths
        self.skippedCyclicSymlinks = skippedCyclicSymlinks
        self.ignoreMatcher = ignoreMatcher
        self.folderLinks = folderLinks
    }

    /// Incrementally updates this snapshot for a batch of absolute or repo-relative changed paths. Walks everything
    /// again when a link to a folder may lead elsewhere now.
    public func applying(
        changedPaths: [String],
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WorktreeSnapshot {
        func walkAgain() throws -> WorktreeSnapshot {
            try WorktreeWalker.walk(rootPath: rootPath, isCancelled: isCancelled)
        }
        guard !changedPaths.isEmpty else {
            return self
        }

        let resolvedInfoExclude = WorktreePath.resolveInfoExcludePath(rootPath: rootPath)
        var candidates: [String] = []
        candidates.reserveCapacity(changedPaths.count)

        for rawPath in changedPaths {
            if let excludePath = resolvedInfoExclude,
               matchesAbsolutePath(rawPath, canonicalTarget: excludePath) {
                return try walkAgain()
            }

            switch WorktreePath.resolveChangedPath(rawPath, rootPath: rootPath) {
            case .ignore:
                continue
            case .root:
                return try walkAgain()
            case .relative(let relPath):
                if relPath == ".gitignore" || relPath == ".git/info/exclude" {
                    return try walkAgain()
                }
                if relPath == ".git" || relPath.hasPrefix(".git/") {
                    continue
                }
                for path in [relPath] + pathsThroughLinks(to: relPath) {
                    if path.hasSuffix("/.gitignore") {
                        candidates.append(String(path.dropLast("/.gitignore".count)))
                    } else {
                        candidates.append(path)
                    }
                }
            }
        }

        candidates += folderLinks.broken.filter { access(WorktreePath.joinPath(rootPath, $0), F_OK) == 0 }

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
        var hasFolderLinks = !folderLinks.isEmpty
        var haveFoldersChanged = false

        /// Before a folder or a link at `path` is taken out.
        func noteChange(at path: String) {
            let isFolder = currentRoot.node(at: path).map { $0.kind != .file } ?? false
            haveFoldersChanged = haveFoldersChanged || isFolder
                || folderLinks.others.contains(path) || folderLinks.broken.contains(path)
        }

        func removeSubtreeData(at path: String) {
            let prefix = path + "/"
            noteChange(at: path)
            currentRoot = Self.removingNode(in: currentRoot, at: path)
            filePaths.remove(path)
            filePaths = filePaths.filter { !$0.hasPrefix(prefix) }
            currentMatcher = currentMatcher.removingSubtreeRules(under: path)
        }

        func upsertFile(at path: String) {
            let prefix = path + "/"
            noteChange(at: path)
            filePaths = filePaths.filter { !$0.hasPrefix(prefix) }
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

            haveFoldersChanged = haveFoldersChanged
                || currentRoot.node(at: path)?.folderPaths != result.node.folderPaths
            currentRoot = Self.upsertingNode(in: currentRoot, at: path, newNode: result.node)
            filePaths.formUnion(result.relativePaths)
            currentMatcher = currentMatcher.replacingSubtreeRules(under: path, with: result.directoryRules)
        }

        for target in targets {
            let ancestorRuleStack = ruleStack(above: target, matcher: currentMatcher)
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

            guard let ancestorRuleStack else {
                removeSubtreeData(at: target)
                continue
            }

            let mode = entryStat.st_mode & S_IFMT
            switch mode {
            case S_IFREG:
                if GitIgnoreMatcher.isDirectEntryIgnored(
                    relativePathBytes: targetBytes[...],
                    isDirectory: false,
                    ruleStack: ancestorRuleStack
                ) {
                    removeSubtreeData(at: target)
                } else {
                    upsertFile(at: target)
                }

            case S_IFDIR:
                if GitIgnoreMatcher.isDirectEntryIgnored(
                    relativePathBytes: targetBytes[...],
                    isDirectory: true,
                    ruleStack: ancestorRuleStack
                ) {
                    removeSubtreeData(at: target)
                    continue
                }
                let subtree = try WorktreeWalker.walkSubtree(
                    rootPath: rootPath,
                    relativePath: target,
                    ancestorRuleStack: ancestorRuleStack,
                    isCancelled: isCancelled
                )
                hasFolderLinks = hasFolderLinks || subtree.hasFolderLinks
                spliceDirectory(at: target, result: subtree)

            case S_IFLNK:
                if GitIgnoreMatcher.isDirectEntryIgnored(
                    relativePathBytes: targetBytes[...],
                    isDirectory: false,
                    ruleStack: ancestorRuleStack
                ) {
                    removeSubtreeData(at: target)
                    continue
                }
                var targetStat = stat()
                guard stat(absolutePath, &targetStat) == 0, (targetStat.st_mode & S_IFMT) == S_IFREG else {
                    return try walkAgain()
                }
                upsertFile(at: target)

            default:
                removeSubtreeData(at: target)
            }
        }

        if haveFoldersChanged, hasFolderLinks {
            return try walkAgain()
        }

        let sortedFiles = filePaths.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }

        return WorktreeSnapshot(
            rootPath: rootPath,
            root: currentRoot,
            relativePaths: sortedFiles,
            skippedCyclicSymlinks: skippedCyclicSymlinks,
            ignoreMatcher: currentMatcher,
            folderLinks: folderLinks
        )
    }

    /// The file system reports a change under the real path. For an ignored folder that is listed through a link, that
    /// isn't the path in the tree.
    private func pathsThroughLinks(to relativePath: String) -> [String] {
        guard !folderLinks.walked.isEmpty else {
            return []
        }
        let changed = WorktreePath.joinPath(rootPath, relativePath)
        return folderLinks.walked.compactMap { link, folder in
            if changed.hasPrefix(folder + "/") {
                return link + changed.dropFirst(folder.count)
            }
            return folder == changed || folder.hasPrefix(changed + "/") ? link : nil
        }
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

    /// `nil` for a path in a folder that isn't there or is ignored.
    private func ruleStack(above relativePath: String, matcher: GitIgnoreMatcher) -> [[GitIgnoreRule]]? {
        var ruleStack: [[GitIgnoreRule]] = []
        if !matcher.infoExcludeRules.isEmpty {
            ruleStack.append(matcher.infoExcludeRules)
        }
        if let rootRules = matcher.directoryRules[""], !rootRules.isEmpty {
            ruleStack.append(rootRules)
        }

        var relPrefix = ""
        for component in relativePath.split(separator: "/").dropLast() {
            relPrefix = relPrefix.isEmpty ? String(component) : "\(relPrefix)/\(component)"
            let absPrefix = WorktreePath.joinPath(rootPath, relPrefix)

            var linkStat = stat()
            var targetStat = stat()
            guard lstat(absPrefix, &linkStat) == 0,
                  stat(absPrefix, &targetStat) == 0,
                  (targetStat.st_mode & S_IFMT) == S_IFDIR,
                  !GitIgnoreMatcher.isDirectEntryIgnored(
                      relativePathBytes: Array(relPrefix.utf8)[...],
                      isDirectory: (linkStat.st_mode & S_IFMT) != S_IFLNK,
                      ruleStack: ruleStack
                  )
            else {
                return nil
            }

            if let nestedRules = matcher.directoryRules[relPrefix], !nestedRules.isEmpty {
                ruleStack.append(nestedRules)
            }
        }
        return ruleStack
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

private extension WorktreeNode {
    func node(at path: String) -> WorktreeNode? {
        var node = self
        for name in path.split(separator: "/") {
            guard let child = node.children.first(where: { $0.name == name }) else {
                return nil
            }
            node = child
        }
        return node
    }

    /// This folder and every folder in it.
    var folderPaths: [String] {
        [relativePath] + children.filter { $0.kind != .file }.flatMap(\.folderPaths)
    }
}
