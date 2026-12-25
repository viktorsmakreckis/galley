import Foundation

public struct GitIgnoreMatcher: Sendable, Equatable {
    public let infoExcludeRules: [GitIgnoreRule]
    public let directoryRules: [String: [GitIgnoreRule]]

    public init(
        infoExcludeRules: [GitIgnoreRule] = [],
        directoryRules: [String: [GitIgnoreRule]] = [:]
    ) {
        self.infoExcludeRules = infoExcludeRules
        var normalized: [String: [GitIgnoreRule]] = [:]
        normalized.reserveCapacity(directoryRules.count)
        for (directory, rules) in directoryRules where !rules.isEmpty {
            let key = WorktreePath.normalizeRelativePath(directory).path
            if var existing = normalized[key] {
                existing.append(contentsOf: rules)
                normalized[key] = existing
            } else {
                normalized[key] = rules
            }
        }
        self.directoryRules = normalized
    }

    public func addingInfoExclude(contents: String) -> GitIgnoreMatcher {
        let parsed = GitIgnoreRule.parseRules(from: contents, baseDirectory: "")
        guard !parsed.isEmpty else {
            return self
        }
        var updated = infoExcludeRules
        updated.append(contentsOf: parsed)
        return GitIgnoreMatcher(infoExcludeRules: updated, directoryRules: directoryRules)
    }

    public func addingGitIgnore(contents: String, inDirectory directoryRelativePath: String = "") -> GitIgnoreMatcher {
        let normalizedDir = WorktreePath.normalizeRelativePath(directoryRelativePath).path
        let parsed = GitIgnoreRule.parseRules(from: contents, baseDirectory: normalizedDir)
        guard !parsed.isEmpty else {
            return self
        }
        var updated = directoryRules
        if var existing = updated[normalizedDir] {
            existing.append(contentsOf: parsed)
            updated[normalizedDir] = existing
        } else {
            updated[normalizedDir] = parsed
        }
        return GitIgnoreMatcher(infoExcludeRules: infoExcludeRules, directoryRules: updated)
    }

    /// Returns a copy with `directoryRelativePath`'s `.gitignore` rules replaced or removed (`nil`).
    public func replacingGitIgnore(contents: String?, inDirectory directoryRelativePath: String = "") -> GitIgnoreMatcher {
        let normalizedDir = WorktreePath.normalizeRelativePath(directoryRelativePath).path
        var updated = directoryRules
        if let contents {
            let parsed = GitIgnoreRule.parseRules(from: contents, baseDirectory: normalizedDir)
            if parsed.isEmpty {
                updated.removeValue(forKey: normalizedDir)
            } else {
                updated[normalizedDir] = parsed
            }
        } else {
            updated.removeValue(forKey: normalizedDir)
        }
        return GitIgnoreMatcher(infoExcludeRules: infoExcludeRules, directoryRules: updated)
    }

    /// Loads `.git/info/exclude`, root `.gitignore`, and all non-ignored nested `.gitignore` files from disk.
    public static func load(rootPath: String) throws -> GitIgnoreMatcher {
        try WorktreeWalker.walk(rootPath: rootPath).ignoreMatcher
    }

    /// Loads `.git/info/exclude`, root `.gitignore`, and all non-ignored nested `.gitignore` files from disk.
    public static func load(rootURL: URL) throws -> GitIgnoreMatcher {
        try load(rootPath: rootURL.path)
    }

    /// Evaluates whether a repo-relative path is ignored, checking ancestor directories top-down first.
    public func isIgnored(relativePath: String, isDirectory: Bool = false) -> Bool {
        let normalized = WorktreePath.normalizeRelativePath(relativePath)
        guard !normalized.path.isEmpty else {
            return false
        }
        let effectiveIsDirectory = isDirectory || normalized.hadTrailingSlash
        let pathBytes = Array(normalized.path.utf8)

        var ruleStack: [[GitIgnoreRule]] = []
        ruleStack.reserveCapacity(4)
        if !infoExcludeRules.isEmpty {
            ruleStack.append(infoExcludeRules)
        }
        if let rootRules = directoryRules[""], !rootRules.isEmpty {
            ruleStack.append(rootRules)
        }

        var index = 0
        while index < pathBytes.count {
            if pathBytes[index] == 0x2F {
                let ancestorSlice = pathBytes[0..<index]
                if Self.isDirectEntryIgnored(
                    relativePathBytes: ancestorSlice,
                    isDirectory: true,
                    ruleStack: ruleStack
                ) {
                    return true
                }
                let ancestorPath = String(decoding: ancestorSlice, as: UTF8.self)
                if let nested = directoryRules[ancestorPath], !nested.isEmpty {
                    ruleStack.append(nested)
                }
            }
            index += 1
        }

        return Self.isDirectEntryIgnored(
            relativePathBytes: pathBytes[...],
            isDirectory: effectiveIsDirectory,
            ruleStack: ruleStack
        )
    }

    static func isDirectEntryIgnored(
        relativePathBytes: ArraySlice<UInt8>,
        isDirectory: Bool,
        ruleStack: [[GitIgnoreRule]]
    ) -> Bool {
        for layer in ruleStack.reversed() {
            for rule in layer.reversed() {
                if rule.matchesPreNormalized(relativePathBytes: relativePathBytes, isDirectory: isDirectory) {
                    return !rule.isNegated
                }
            }
        }
        return false
    }

    func replacingSubtreeRules(
        under directoryPath: String,
        with subtreeRules: [String: [GitIgnoreRule]]
    ) -> GitIgnoreMatcher {
        let prefix = directoryPath + "/"
        var updated = directoryRules.filter { key, _ in
            key != directoryPath && !key.hasPrefix(prefix)
        }
        for (dir, rules) in subtreeRules where !rules.isEmpty {
            updated[dir] = rules
        }
        return GitIgnoreMatcher(infoExcludeRules: infoExcludeRules, directoryRules: updated)
    }

    func removingSubtreeRules(under path: String) -> GitIgnoreMatcher {
        let prefix = path + "/"
        let updated = directoryRules.filter { key, _ in
            key != path && !key.hasPrefix(prefix)
        }
        return GitIgnoreMatcher(infoExcludeRules: infoExcludeRules, directoryRules: updated)
    }
}
