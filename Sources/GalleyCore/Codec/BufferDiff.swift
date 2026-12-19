public enum DiffLineKind: Sendable, Equatable, Hashable {
    case context
    case removed
    case added
}

public struct DiffLine: Sendable, Equatable, Hashable {
    public let kind: DiffLineKind
    public let text: String
    public let diskLineNumber: Int?
    public let memoryLineNumber: Int?
    public let hasTrailingNewline: Bool

    public init(
        kind: DiffLineKind,
        text: String,
        diskLineNumber: Int?,
        memoryLineNumber: Int?,
        hasTrailingNewline: Bool
    ) {
        self.kind = kind
        self.text = text
        self.diskLineNumber = diskLineNumber
        self.memoryLineNumber = memoryLineNumber
        self.hasTrailingNewline = hasTrailingNewline
    }
}

public struct DiffHunk: Sendable, Equatable, Hashable {
    public let diskStartLine: Int
    public let diskLineCount: Int
    public let memoryStartLine: Int
    public let memoryLineCount: Int
    public let lines: [DiffLine]

    public init(
        diskStartLine: Int,
        diskLineCount: Int,
        memoryStartLine: Int,
        memoryLineCount: Int,
        lines: [DiffLine]
    ) {
        self.diskStartLine = diskStartLine
        self.diskLineCount = diskLineCount
        self.memoryStartLine = memoryStartLine
        self.memoryLineCount = memoryLineCount
        self.lines = lines
    }

    public var header: String {
        "@@ -\(diskStartLine),\(diskLineCount) +\(memoryStartLine),\(memoryLineCount) @@"
    }
}

public struct BufferDiffResult: Sendable, Equatable, Hashable {
    public let hunks: [DiffHunk]

    public init(hunks: [DiffHunk]) {
        self.hunks = hunks
    }

    public var isEmpty: Bool {
        hunks.isEmpty
    }

    public func formattedUnifiedDiff(
        diskLabel: String = "disk",
        memoryLabel: String = "buffer"
    ) -> String {
        guard !hunks.isEmpty else {
            return ""
        }
        var output = "--- \(diskLabel)\n+++ \(memoryLabel)\n"
        for hunk in hunks {
            output.append(hunk.header)
            output.append("\n")
            for line in hunk.lines {
                switch line.kind {
                case .context:
                    output.append(" ")
                case .removed:
                    output.append("-")
                case .added:
                    output.append("+")
                }
                output.append(line.text)
                output.append("\n")
                if !line.hasTrailingNewline {
                    output.append("\\ No newline at end of file\n")
                }
            }
        }
        return output
    }
}

public enum BufferDiff: Sendable {
    private static let maxEditDistance = 4096

    private struct RawLine: Hashable {
        let text: Substring
        let hasTrailingNewline: Bool
    }

    private enum EditOp {
        case equal(diskIndex: Int, memoryIndex: Int)
        case removed(diskIndex: Int)
        case added(memoryIndex: Int)

        var isChange: Bool {
            switch self {
            case .equal:
                return false
            case .removed, .added:
                return true
            }
        }
    }

    public static func diff(
        diskText: String,
        memoryText: String,
        contextLines: Int = 3
    ) -> BufferDiffResult {
        if diskText == memoryText {
            return BufferDiffResult(hunks: [])
        }

        let context = max(0, contextLines)
        let diskLines = splitLines(diskText)
        let memoryLines = splitLines(memoryText)
        let diskCount = diskLines.count
        let memoryCount = memoryLines.count

        var prefixCount = 0
        let minCount = min(diskCount, memoryCount)
        while prefixCount < minCount && diskLines[prefixCount] == memoryLines[prefixCount] {
            prefixCount &+= 1
        }

        var suffixCount = 0
        let maxSuffix = min(diskCount - prefixCount, memoryCount - prefixCount)
        while suffixCount < maxSuffix
            && diskLines[diskCount - 1 - suffixCount] == memoryLines[memoryCount - 1 - suffixCount] {
            suffixCount &+= 1
        }

        let midDiskStart = prefixCount
        let midDiskEnd = diskCount - suffixCount
        let midMemStart = prefixCount
        let midMemEnd = memoryCount - suffixCount

        let midOps = computeMiddleOps(
            diskLines: diskLines[midDiskStart..<midDiskEnd],
            memoryLines: memoryLines[midMemStart..<midMemEnd],
            diskOffset: midDiskStart,
            memoryOffset: midMemStart
        )

        let normalizedMidOps = reorderChangeRuns(midOps)
        let leadContext = min(prefixCount, context)
        let trailContext = min(suffixCount, context)

        var windowOps: [EditOp] = []
        windowOps.reserveCapacity(leadContext + normalizedMidOps.count + trailContext)

        if leadContext > 0 {
            let start = prefixCount - leadContext
            for i in start..<prefixCount {
                windowOps.append(.equal(diskIndex: i, memoryIndex: i))
            }
        }
        windowOps.append(contentsOf: normalizedMidOps)
        if trailContext > 0 {
            for offset in 0..<trailContext {
                windowOps.append(
                    .equal(
                        diskIndex: midDiskEnd + offset,
                        memoryIndex: midMemEnd + offset
                    )
                )
            }
        }

        let hunks = buildHunks(
            from: windowOps,
            initialDiskCursor: prefixCount - leadContext,
            initialMemoryCursor: prefixCount - leadContext,
            context: context,
            diskLines: diskLines,
            memoryLines: memoryLines
        )

        return BufferDiffResult(hunks: hunks)
    }

    private static func splitLines(_ text: String) -> [RawLine] {
        guard !text.isEmpty else {
            return []
        }

        var result: [RawLine] = []
        let utf8 = text.utf8
        var lineStart = utf8.startIndex
        var index = lineStart
        let end = utf8.endIndex

        while index < end {
            if utf8[index] == 0x0A {
                let slice = text[lineStart..<index]
                result.append(RawLine(text: slice, hasTrailingNewline: true))
                index = utf8.index(after: index)
                lineStart = index
            } else {
                index = utf8.index(after: index)
            }
        }

        if lineStart < end {
            let slice = text[lineStart..<end]
            result.append(RawLine(text: slice, hasTrailingNewline: false))
        }

        return result
    }

    private static func computeMiddleOps(
        diskLines: ArraySlice<RawLine>,
        memoryLines: ArraySlice<RawLine>,
        diskOffset: Int,
        memoryOffset: Int
    ) -> [EditOp] {
        let n = diskLines.count
        let m = memoryLines.count

        if n == 0 {
            return (0..<m).map { .added(memoryIndex: memoryOffset + $0) }
        }
        if m == 0 {
            return (0..<n).map { .removed(diskIndex: diskOffset + $0) }
        }

        var internTable: [RawLine: Int] = [:]
        internTable.reserveCapacity(n + m)
        var nextID = 0

        @inline(__always)
        func intern(_ line: RawLine) -> Int {
            if let existing = internTable[line] {
                return existing
            }
            let assigned = nextID
            nextID &+= 1
            internTable[line] = assigned
            return assigned
        }

        var a: [Int] = []
        a.reserveCapacity(n)
        for line in diskLines {
            a.append(intern(line))
        }

        var b: [Int] = []
        b.reserveCapacity(m)
        for line in memoryLines {
            b.append(intern(line))
        }

        let maxD = min(n + m, maxEditDistance)
        let offset = maxD
        var v = [Int](repeating: 0, count: 2 * maxD + 1)
        var trace: [[Int32]] = []
        trace.reserveCapacity(min(maxD + 1, 256))

        var x0 = 0
        var y0 = 0
        while x0 < n && y0 < m && a[x0] == b[y0] {
            x0 &+= 1
            y0 &+= 1
        }
        v[offset] = x0
        trace.append([Int32(x0)])

        var solvedD: Int? = (x0 == n && y0 == m) ? 0 : nil

        if solvedD == nil && maxD > 0 {
            outer: for d in 1...maxD {
                var snapshot = [Int32](repeating: 0, count: d + 1)
                var k = -d
                while k <= d {
                    var x: Int
                    if k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) {
                        x = v[offset + k + 1]
                    } else {
                        x = v[offset + k - 1] + 1
                    }
                    var y = x - k
                    while x < n && y < m && a[x] == b[y] {
                        x &+= 1
                        y &+= 1
                    }
                    v[offset + k] = x
                    snapshot[(k + d) >> 1] = Int32(x)
                    if x == n && y == m {
                        trace.append(snapshot)
                        solvedD = d
                        break outer
                    }
                    k += 2
                }
                trace.append(snapshot)
            }
        }

        guard let finalD = solvedD else {
            var fallback: [EditOp] = []
            fallback.reserveCapacity(n + m)
            for i in 0..<n {
                fallback.append(.removed(diskIndex: diskOffset + i))
            }
            for j in 0..<m {
                fallback.append(.added(memoryIndex: memoryOffset + j))
            }
            return fallback
        }

        var reversedOps: [EditOp] = []
        reversedOps.reserveCapacity(n + m)
        var x = n
        var y = m

        if finalD > 0 {
            for d in stride(from: finalD, through: 1, by: -1) {
                let k = x - y
                let prevSlice = trace[d - 1]
                let prevOffset = d - 1

                @inline(__always)
                func prevV(_ diag: Int) -> Int {
                    Int(prevSlice[(diag + prevOffset) >> 1])
                }

                let prevK: Int
                if k == -d || (k != d && prevV(k - 1) < prevV(k + 1)) {
                    prevK = k + 1
                } else {
                    prevK = k - 1
                }

                let prevX = prevV(prevK)
                let prevY = prevX - prevK

                while x > prevX && y > prevY {
                    x -= 1
                    y -= 1
                    reversedOps.append(.equal(diskIndex: diskOffset + x, memoryIndex: memoryOffset + y))
                }

                if x == prevX {
                    reversedOps.append(.added(memoryIndex: memoryOffset + prevY))
                } else {
                    reversedOps.append(.removed(diskIndex: diskOffset + prevX))
                }

                x = prevX
                y = prevY
            }
        }

        while x > 0 && y > 0 {
            x -= 1
            y -= 1
            reversedOps.append(.equal(diskIndex: diskOffset + x, memoryIndex: memoryOffset + y))
        }

        reversedOps.reverse()
        return reversedOps
    }

    private static func reorderChangeRuns(_ ops: [EditOp]) -> [EditOp] {
        var result: [EditOp] = []
        result.reserveCapacity(ops.count)
        var removedRun: [EditOp] = []
        var addedRun: [EditOp] = []

        func flushRuns() {
            if !removedRun.isEmpty {
                result.append(contentsOf: removedRun)
                removedRun.removeAll(keepingCapacity: true)
            }
            if !addedRun.isEmpty {
                result.append(contentsOf: addedRun)
                addedRun.removeAll(keepingCapacity: true)
            }
        }

        for op in ops {
            switch op {
            case .equal:
                flushRuns()
                result.append(op)
            case .removed:
                removedRun.append(op)
            case .added:
                addedRun.append(op)
            }
        }
        flushRuns()
        return result
    }

    private static func buildHunks(
        from windowOps: [EditOp],
        initialDiskCursor: Int,
        initialMemoryCursor: Int,
        context: Int,
        diskLines: [RawLine],
        memoryLines: [RawLine]
    ) -> [DiffHunk] {
        var intervals: [(start: Int, end: Int)] = []
        for (idx, op) in windowOps.enumerated() where op.isChange {
            let start = max(0, idx - context)
            let end = min(windowOps.count - 1, idx + context)
            if let last = intervals.last, start <= last.end + 1 {
                intervals[intervals.count - 1].end = max(last.end, end)
            } else {
                intervals.append((start: start, end: end))
            }
        }

        guard !intervals.isEmpty else {
            return []
        }

        var diskCursors = [Int](repeating: 0, count: windowOps.count + 1)
        var memoryCursors = [Int](repeating: 0, count: windowOps.count + 1)
        diskCursors[0] = initialDiskCursor
        memoryCursors[0] = initialMemoryCursor

        for idx in 0..<windowOps.count {
            switch windowOps[idx] {
            case .equal:
                diskCursors[idx + 1] = diskCursors[idx] + 1
                memoryCursors[idx + 1] = memoryCursors[idx] + 1
            case .removed:
                diskCursors[idx + 1] = diskCursors[idx] + 1
                memoryCursors[idx + 1] = memoryCursors[idx]
            case .added:
                diskCursors[idx + 1] = diskCursors[idx]
                memoryCursors[idx + 1] = memoryCursors[idx] + 1
            }
        }

        var hunks: [DiffHunk] = []
        hunks.reserveCapacity(intervals.count)

        for interval in intervals {
            let diskBefore = diskCursors[interval.start]
            let memoryBefore = memoryCursors[interval.start]
            let diskCount = diskCursors[interval.end + 1] - diskBefore
            let memoryCount = memoryCursors[interval.end + 1] - memoryBefore

            let diskStartLine = diskCount == 0 ? diskBefore : diskBefore + 1
            let memoryStartLine = memoryCount == 0 ? memoryBefore : memoryBefore + 1

            var lines: [DiffLine] = []
            lines.reserveCapacity(interval.end - interval.start + 1)

            for idx in interval.start...interval.end {
                switch windowOps[idx] {
                case .equal(let diskIndex, let memoryIndex):
                    let raw = diskLines[diskIndex]
                    lines.append(
                        DiffLine(
                            kind: .context,
                            text: String(raw.text),
                            diskLineNumber: diskIndex + 1,
                            memoryLineNumber: memoryIndex + 1,
                            hasTrailingNewline: raw.hasTrailingNewline
                        )
                    )
                case .removed(let diskIndex):
                    let raw = diskLines[diskIndex]
                    lines.append(
                        DiffLine(
                            kind: .removed,
                            text: String(raw.text),
                            diskLineNumber: diskIndex + 1,
                            memoryLineNumber: nil,
                            hasTrailingNewline: raw.hasTrailingNewline
                        )
                    )
                case .added(let memoryIndex):
                    let raw = memoryLines[memoryIndex]
                    lines.append(
                        DiffLine(
                            kind: .added,
                            text: String(raw.text),
                            diskLineNumber: nil,
                            memoryLineNumber: memoryIndex + 1,
                            hasTrailingNewline: raw.hasTrailingNewline
                        )
                    )
                }
            }

            hunks.append(
                DiffHunk(
                    diskStartLine: diskStartLine,
                    diskLineCount: diskCount,
                    memoryStartLine: memoryStartLine,
                    memoryLineCount: memoryCount,
                    lines: lines
                )
            )
        }

        return hunks
    }
}
