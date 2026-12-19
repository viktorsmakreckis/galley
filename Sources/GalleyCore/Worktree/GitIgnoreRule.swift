import Foundation

public struct GitIgnoreRule: Sendable, Equatable, Hashable {
    public let baseDirectory: String
    /// Trimmed non-empty source line as parsed from the ignore file.
    public let rawPattern: String
    public let isNegated: Bool
    public let isDirectoryOnly: Bool
    public let isAnchored: Bool

    private let baseDirectoryBytes: [UInt8]
    private let compiled: CompiledMatcher

    private enum CompiledMatcher: Sendable, Equatable, Hashable {
        case basename(SegmentPattern)
        case anchored(segments: [AnchoredSegment], hasDoubleStar: Bool)
    }

    private enum SegmentPattern: Sendable, Equatable, Hashable {
        case any
        case exact([UInt8])
        case suffix([UInt8])
        case glob([UInt8])
    }

    private enum AnchoredSegment: Sendable, Equatable, Hashable {
        case zeroOrMoreSegments
        case oneOrMoreSegments
        case pattern(SegmentPattern)
    }

    public static func parseRules(from contents: String, baseDirectory: String = "") -> [GitIgnoreRule] {
        parseRules(fromUTF8Bytes: Array(contents.utf8), baseDirectory: baseDirectory)
    }

    public static func parseRules(fromUTF8 data: Data, baseDirectory: String = "") -> [GitIgnoreRule] {
        parseRules(fromUTF8Bytes: Array(data), baseDirectory: baseDirectory)
    }

    /// Parses a single ignore file line, returning `nil` for comments, blanks, and empty patterns.
    public static func parseLine(_ line: String, baseDirectory: String = "") -> GitIgnoreRule? {
        let normalizedBase = WorktreePath.normalizeRelativePath(baseDirectory).path
        let baseBytes = Array(normalizedBase.utf8)
        let bytes = Array(line.utf8)
        var slice = bytes[...]
        if slice.count >= 3,
           slice[slice.startIndex] == 0xEF,
           slice[slice.startIndex + 1] == 0xBB,
           slice[slice.startIndex + 2] == 0xBF {
            slice = slice[(slice.startIndex + 3)...]
        }
        while let last = slice.last, last == 0x0A || last == 0x0D {
            slice = slice.dropLast()
        }
        return parseLineBytes(slice, baseDirectory: normalizedBase, baseDirectoryBytes: baseBytes)
    }

    static func parseRules(fromUTF8Bytes bytes: [UInt8], baseDirectory: String) -> [GitIgnoreRule] {
        let normalizedBase = WorktreePath.normalizeRelativePath(baseDirectory).path
        let baseBytes = Array(normalizedBase.utf8)

        var index = 0
        if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
            index = 3
        }

        var rules: [GitIgnoreRule] = []
        var lineStart = index

        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x0A || byte == 0x0D {
                if let rule = parseLineBytes(
                    bytes[lineStart..<index],
                    baseDirectory: normalizedBase,
                    baseDirectoryBytes: baseBytes
                ) {
                    rules.append(rule)
                }
                if byte == 0x0D && index + 1 < bytes.count && bytes[index + 1] == 0x0A {
                    index += 2
                } else {
                    index += 1
                }
                lineStart = index
            } else {
                index += 1
            }
        }

        if lineStart < bytes.count {
            if let rule = parseLineBytes(
                bytes[lineStart..<bytes.count],
                baseDirectory: normalizedBase,
                baseDirectoryBytes: baseBytes
            ) {
                rules.append(rule)
            }
        }

        return rules
    }

    /// Evaluates whether this rule matches a repo-relative path (ignoring negation polarity).
    public func matches(relativePath: String, isDirectory: Bool = false) -> Bool {
        let normalized = WorktreePath.normalizeRelativePath(relativePath)
        guard !normalized.path.isEmpty else {
            return false
        }
        let effectiveIsDirectory = isDirectory || normalized.hadTrailingSlash
        let pathBytes = Array(normalized.path.utf8)
        return matchesPreNormalized(relativePathBytes: pathBytes[...], isDirectory: effectiveIsDirectory)
    }

    func matchesPreNormalized(relativePathBytes: ArraySlice<UInt8>, isDirectory: Bool) -> Bool {
        if isDirectoryOnly && !isDirectory {
            return false
        }

        let subpath: ArraySlice<UInt8>
        if baseDirectoryBytes.isEmpty {
            subpath = relativePathBytes
        } else {
            let baseCount = baseDirectoryBytes.count
            guard relativePathBytes.count > baseCount + 1 else {
                return false
            }
            let slashPos = relativePathBytes.startIndex + baseCount
            guard relativePathBytes[slashPos] == 0x2F else {
                return false
            }
            for offset in 0..<baseCount {
                if relativePathBytes[relativePathBytes.startIndex + offset] != baseDirectoryBytes[offset] {
                    return false
                }
            }
            subpath = relativePathBytes[(slashPos + 1)...]
        }

        switch compiled {
        case .basename(let segmentPattern):
            let basenameSlice = Self.basenameSlice(of: subpath)
            return Self.matchSegment(segmentPattern, against: basenameSlice)
        case .anchored(let segments, let hasDoubleStar):
            if !hasDoubleStar {
                return Self.matchFixedAnchored(segments, against: subpath)
            }
            return Self.matchDoubleStarAnchored(segments, against: subpath)
        }
    }

    private static func parseLineBytes(
        _ line: ArraySlice<UInt8>,
        baseDirectory: String,
        baseDirectoryBytes: [UInt8]
    ) -> GitIgnoreRule? {
        var end = line.endIndex
        while end > line.startIndex && line[end - 1] == 0x20 {
            if trailingBackslashCount(in: line, before: end - 1) % 2 == 1 {
                break
            }
            end -= 1
        }

        let trimmed = line[line.startIndex..<end]
        guard !trimmed.isEmpty else {
            return nil
        }
        if trimmed[trimmed.startIndex] == 0x23 {
            return nil
        }

        let rawPattern = String(decoding: trimmed, as: UTF8.self)

        var patternStart = trimmed.startIndex
        var isNegated = false
        if trimmed[patternStart] == 0x21 {
            isNegated = true
            patternStart += 1
        }
        guard patternStart < end else {
            return nil
        }

        var patternEnd = end
        var isDirectoryOnly = false
        if trimmed[patternEnd - 1] == 0x2F {
            if trailingBackslashCount(in: trimmed[patternStart..<patternEnd], before: patternEnd - 1) % 2 == 0 {
                isDirectoryOnly = true
                patternEnd -= 1
            }
        }
        guard patternStart < patternEnd else {
            return nil
        }

        let body = trimmed[patternStart..<patternEnd]
        let isAnchored = body.contains(0x2F)

        let compiled: CompiledMatcher
        if !isAnchored {
            compiled = .basename(compileSegment(Array(body)))
        } else {
            let anchoredBody = body[body.startIndex] == 0x2F ? body[(body.startIndex + 1)...] : body
            guard !anchoredBody.isEmpty else {
                return nil
            }
            let rawSegments = splitAnchoredSegments(anchoredBody)
            var segments: [AnchoredSegment] = []
            segments.reserveCapacity(rawSegments.count)
            var hasDoubleStar = false

            for (index, segmentBytes) in rawSegments.enumerated() {
                if segmentBytes.count == 2 && segmentBytes[0] == 0x2A && segmentBytes[1] == 0x2A {
                    hasDoubleStar = true
                    if index == rawSegments.count - 1 {
                        segments.append(.oneOrMoreSegments)
                    } else if segments.last != .zeroOrMoreSegments {
                        segments.append(.zeroOrMoreSegments)
                    }
                } else {
                    segments.append(.pattern(compileSegment(segmentBytes)))
                }
            }

            compiled = .anchored(segments: segments, hasDoubleStar: hasDoubleStar)
        }

        return GitIgnoreRule(
            baseDirectory: baseDirectory,
            rawPattern: rawPattern,
            isNegated: isNegated,
            isDirectoryOnly: isDirectoryOnly,
            isAnchored: isAnchored,
            baseDirectoryBytes: baseDirectoryBytes,
            compiled: compiled
        )
    }

    private static func trailingBackslashCount(in slice: ArraySlice<UInt8>, before index: Int) -> Int {
        var count = 0
        var scan = index
        while scan > slice.startIndex && slice[scan - 1] == 0x5C {
            count += 1
            scan -= 1
        }
        return count
    }

    private static func splitAnchoredSegments(_ bytes: ArraySlice<UInt8>) -> [[UInt8]] {
        var segments: [[UInt8]] = []
        var current: [UInt8] = []
        var index = bytes.startIndex

        while index < bytes.endIndex {
            let byte = bytes[index]
            if byte == 0x2F {
                var backslashes = 0
                var scan = current.count
                while scan > 0 && current[scan - 1] == 0x5C {
                    backslashes += 1
                    scan -= 1
                }
                if backslashes % 2 == 1 {
                    if index + 1 == bytes.endIndex {
                        current.append(byte)
                    } else {
                        current.removeLast()
                        segments.append(current)
                        current = []
                    }
                } else {
                    segments.append(current)
                    current = []
                }
            } else {
                current.append(byte)
            }
            index += 1
        }
        segments.append(current)
        return segments
    }

    private static func compileSegment(_ bytes: [UInt8]) -> SegmentPattern {
        if !containsGlobMeta(bytes[...]) {
            return .exact(bytes)
        }
        if bytes.first == 0x2A {
            var afterStars = 0
            while afterStars < bytes.count && bytes[afterStars] == 0x2A {
                afterStars += 1
            }
            if afterStars == bytes.count {
                return .any
            }
            if !containsGlobMeta(bytes[afterStars...]) {
                return .suffix(Array(bytes[afterStars...]))
            }
        }
        return .glob(bytes)
    }

    private static func containsGlobMeta(_ slice: ArraySlice<UInt8>) -> Bool {
        for byte in slice {
            if byte == 0x2A || byte == 0x3F || byte == 0x5B || byte == 0x5C {
                return true
            }
        }
        return false
    }

    private static func basenameSlice(of path: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var scan = path.endIndex
        while scan > path.startIndex {
            scan -= 1
            if path[scan] == 0x2F {
                return path[(scan + 1)...]
            }
        }
        return path
    }

    private static func matchFixedAnchored(_ segments: [AnchoredSegment], against path: ArraySlice<UInt8>) -> Bool {
        var segmentIndex = 0
        var partStart = path.startIndex
        var scan = path.startIndex

        while scan <= path.endIndex {
            if scan == path.endIndex || path[scan] == 0x2F {
                guard segmentIndex < segments.count else {
                    return false
                }
                guard case .pattern(let pattern) = segments[segmentIndex] else {
                    return false
                }
                if !matchSegment(pattern, against: path[partStart..<scan]) {
                    return false
                }
                segmentIndex += 1
                partStart = scan + 1
            }
            scan += 1
        }

        return segmentIndex == segments.count
    }

    private static func matchDoubleStarAnchored(_ segments: [AnchoredSegment], against path: ArraySlice<UInt8>) -> Bool {
        var pathSegments: [ArraySlice<UInt8>] = []
        var partStart = path.startIndex
        var scan = path.startIndex

        while scan <= path.endIndex {
            if scan == path.endIndex || path[scan] == 0x2F {
                pathSegments.append(path[partStart..<scan])
                partStart = scan + 1
            }
            scan += 1
        }

        let pathCount = pathSegments.count
        var reachable = [Bool](repeating: false, count: pathCount + 1)
        reachable[0] = true

        for segment in segments {
            switch segment {
            case .zeroOrMoreSegments:
                var seen = false
                for idx in 0...pathCount {
                    if reachable[idx] {
                        seen = true
                    } else if seen {
                        reachable[idx] = true
                    }
                }
            case .oneOrMoreSegments:
                var next = [Bool](repeating: false, count: pathCount + 1)
                if let first = reachable.firstIndex(of: true), first < pathCount {
                    for idx in (first + 1)...pathCount {
                        next[idx] = true
                    }
                }
                reachable = next
            case .pattern(let pattern):
                var next = [Bool](repeating: false, count: pathCount + 1)
                for idx in 0..<pathCount where reachable[idx] {
                    if matchSegment(pattern, against: pathSegments[idx]) {
                        next[idx + 1] = true
                    }
                }
                reachable = next
            }
        }

        return reachable[pathCount]
    }

    private static func matchSegment(_ pattern: SegmentPattern, against text: ArraySlice<UInt8>) -> Bool {
        switch pattern {
        case .any:
            return true
        case .exact(let literal):
            guard literal.count == text.count else {
                return false
            }
            var ti = text.startIndex
            for byte in literal {
                if text[ti] != byte {
                    return false
                }
                ti += 1
            }
            return true
        case .suffix(let tail):
            guard text.count >= tail.count else {
                return false
            }
            var ti = text.endIndex - tail.count
            for byte in tail {
                if text[ti] != byte {
                    return false
                }
                ti += 1
            }
            return true
        case .glob(let globBytes):
            return matchGlobBytes(globBytes, against: text)
        }
    }

    private static func matchGlobBytes(_ pattern: [UInt8], against text: ArraySlice<UInt8>) -> Bool {
        let pEnd = pattern.count
        let tEnd = text.endIndex
        var p = 0
        var t = text.startIndex
        var starP: Int?
        var starT = text.startIndex

        while t < tEnd {
            if p < pEnd {
                let pByte = pattern[p]
                if pByte == 0x2A {
                    while p < pEnd && pattern[p] == 0x2A {
                        p += 1
                    }
                    starP = p
                    starT = t
                    continue
                }
                if pByte == 0x3F {
                    p += 1
                    t += 1
                    continue
                }
                if pByte == 0x5B {
                    guard let bracket = matchBracket(pattern: pattern, start: p, target: text[t]) else {
                        return false
                    }
                    if bracket.matched {
                        p = bracket.nextIndex
                        t += 1
                        continue
                    }
                } else if pByte == 0x5C {
                    guard p + 1 < pEnd else {
                        return false
                    }
                    if pattern[p + 1] == text[t] {
                        p += 2
                        t += 1
                        continue
                    }
                } else if pByte == text[t] {
                    p += 1
                    t += 1
                    continue
                }
            }

            if let savedStarP = starP {
                starT += 1
                t = starT
                p = savedStarP
                continue
            }
            return false
        }

        while p < pEnd && pattern[p] == 0x2A {
            p += 1
        }
        return p == pEnd
    }

    private static func matchBracket(
        pattern: [UInt8],
        start: Int,
        target: UInt8
    ) -> (matched: Bool, nextIndex: Int)? {
        let end = pattern.count
        var i = start + 1
        guard i < end else {
            return nil
        }

        var negated = false
        if pattern[i] == 0x21 || pattern[i] == 0x5E {
            negated = true
            i += 1
        }

        var matched = false
        var isFirst = true

        while i < end {
            if !isFirst && pattern[i] == 0x5D {
                return (negated ? !matched : matched, i + 1)
            }
            isFirst = false

            if pattern[i] == 0x5B && i + 1 < end && pattern[i + 1] == 0x3A {
                if let colonClose = findPOSIXClassClose(in: pattern, from: i + 2) {
                    guard let classHit = matchPOSIXClass(pattern[(i + 2)..<colonClose], target: target) else {
                        return nil
                    }
                    if classHit {
                        matched = true
                    }
                    i = colonClose + 2
                    continue
                }
            }

            let ch: UInt8
            if pattern[i] == 0x5C {
                guard i + 1 < end else {
                    return nil
                }
                ch = pattern[i + 1]
                i += 2
            } else {
                ch = pattern[i]
                i += 1
            }

            if i + 1 < end && pattern[i] == 0x2D && pattern[i + 1] != 0x5D {
                i += 1
                let rangeEnd: UInt8
                if pattern[i] == 0x5C {
                    guard i + 1 < end else {
                        return nil
                    }
                    rangeEnd = pattern[i + 1]
                    i += 2
                } else {
                    rangeEnd = pattern[i]
                    i += 1
                }
                if ch <= target && target <= rangeEnd {
                    matched = true
                }
            } else if target == ch {
                matched = true
            }
        }

        return nil
    }

    private static func findPOSIXClassClose(in pattern: [UInt8], from start: Int) -> Int? {
        var i = start
        while i + 1 < pattern.count {
            if pattern[i] == 0x3A && pattern[i + 1] == 0x5D {
                return i
            }
            i += 1
        }
        return nil
    }

    private static func matchPOSIXClass(_ name: ArraySlice<UInt8>, target: UInt8) -> Bool? {
        switch String(decoding: name, as: UTF8.self) {
        case "alnum":
            return isASCIIAlpha(target) || isASCIIDigit(target)
        case "alpha":
            return isASCIIAlpha(target)
        case "ascii":
            return target <= 0x7F
        case "blank":
            return target == 0x20 || target == 0x09
        case "cntrl":
            return target < 0x20 || target == 0x7F
        case "digit":
            return isASCIIDigit(target)
        case "graph":
            return target >= 0x21 && target <= 0x7E
        case "lower":
            return target >= 0x61 && target <= 0x7A
        case "print":
            return target >= 0x20 && target <= 0x7E
        case "punct":
            return (target >= 0x21 && target <= 0x7E) && !(isASCIIAlpha(target) || isASCIIDigit(target))
        case "space":
            return target == 0x20 || (target >= 0x09 && target <= 0x0D)
        case "upper":
            return target >= 0x41 && target <= 0x5A
        case "word":
            return isASCIIAlpha(target) || isASCIIDigit(target) || target == 0x5F
        case "xdigit":
            return isASCIIDigit(target)
                || (target >= 0x41 && target <= 0x46)
                || (target >= 0x61 && target <= 0x66)
        default:
            return nil
        }
    }

    @inline(__always)
    private static func isASCIIAlpha(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    @inline(__always)
    private static func isASCIIDigit(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x39
    }
}
