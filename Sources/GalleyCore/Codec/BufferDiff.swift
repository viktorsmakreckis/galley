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

/// Which lines of a text are still there in another version of it, and where. Offsets count UTF-16 units.
public struct LineMap: Sendable {
    /// Lines that differ. One of the ranges is empty when lines were only added or only removed.
    public struct Change: Sendable, Equatable {
        public let old: Range<Int>
        public let new: Range<Int>
    }

    struct Text: Sendable {
        let lines: [Substring]
        /// Where each line starts, and where the text ends.
        let starts: [Int]

        init(lines: [Substring], hasTrailingNewline: Bool) {
            self.lines = lines
            var starts = [0]
            starts.reserveCapacity(lines.count + 1)
            for line in lines {
                starts.append(starts[starts.count - 1] + line.utf16.count + 1)
            }
            if !lines.isEmpty, !hasTrailingNewline {
                starts[lines.count] -= 1
            }
            self.starts = starts
        }

        /// Without the line break.
        func end(of line: Int) -> Int {
            starts[line] + lines[line].utf16.count
        }

        func offset(of column: Int, in line: Int) -> Int {
            min(starts[line] + column, starts[line + 1])
        }
    }

    /// In order. The lines between two changes are the same in both versions.
    public let changes: [Change]
    /// `false` when the versions differ too much to compare them. Then the one change holds everything between their
    /// common beginning and end, and lines in it can be the same.
    public let isComplete: Bool
    let old: Text
    let new: Text
    /// Which lines have the same text, for versions that differ too much to compare.
    private let newLines: [Substring: [Int]]

    init(changes: [Change], isComplete: Bool, old: Text, new: Text) {
        self.changes = changes
        self.isComplete = isComplete
        self.old = old
        self.new = new
        newLines = isComplete ? [:] : Dictionary(grouping: changes.flatMap(\.new), by: { new.lines[$0] })
    }

    /// A place that both versions have: `offset` itself if its line is still there, or else the next line that is,
    /// or else the last one before it. `nil` when the versions have no line in common.
    public func place(of offset: Int) -> (old: Int, new: Int)? {
        guard !old.lines.isEmpty, !new.lines.isEmpty else {
            return nil
        }
        let line = lineIndex(of: offset)
        let column = min(offset, old.starts[old.lines.count]) - old.starts[line]
        guard let change = changes.last(where: { $0.old.lowerBound <= line }) else {
            return (offset, new.offset(of: column, in: line))
        }
        guard change.old.contains(line) else {
            return (offset, new.offset(of: column, in: change.new.upperBound + line - change.old.upperBound))
        }
        if !isComplete {
            return placeOfSameText(near: line, column: column, in: change)
        }
        if let edited = editedLine(for: line, among: change.new) {
            return (offset, new.offset(of: edited.column(column), in: edited.line))
        }
        if change.old.upperBound < old.lines.count {
            return (old.starts[change.old.upperBound], new.starts[change.new.upperBound])
        }
        if change.old.lowerBound > 0 {
            return (old.end(of: change.old.lowerBound - 1), new.end(of: change.new.lowerBound - 1))
        }
        return nil
    }

    /// The start of the line that is as far down in the new version as `offset` is in the old one.
    public func placeByShare(of offset: Int) -> Int {
        guard !old.lines.isEmpty, !new.lines.isEmpty else {
            return 0
        }
        return new.starts[lineIndex(of: offset) * new.lines.count / old.lines.count]
    }

    private func lineIndex(of offset: Int) -> Int {
        let next = old.starts.partitioningIndex(where: { $0 > offset })
        return min(max(0, next - 1), old.lines.count - 1)
    }

    func forEachUnchangedLine(_ body: (_ old: Int, _ new: Int) -> Void) {
        var next = (old: 0, new: 0)
        for change in changes {
            zip(next.old..<change.old.lowerBound, next.new..<change.new.lowerBound).forEach(body)
            next = (change.old.upperBound, change.new.upperBound)
        }
        zip(next.old..<old.lines.count, next.new..<new.lines.count).forEach(body)
    }

    /// Which old line became which new one: an edited line by its text, the others by their order in between.
    func replacedLines(in change: Change) -> [(Int, Int)] {
        guard change.old.count * change.new.count <= Self.maxComparedPairs else {
            return Array(zip(change.old, change.new))
        }
        var pairs: [(Int, Int)] = []
        var next = (old: change.old.lowerBound, new: change.new.lowerBound)
        for line in change.old {
            guard let edited = editedLine(for: line, among: next.new..<change.new.upperBound)?.line else {
                continue
            }
            pairs += zip(next.old..<line, next.new..<edited)
            pairs.append((line, edited))
            next = (line + 1, edited + 1)
        }
        return pairs + zip(next.old..<change.old.upperBound, next.new..<change.new.upperBound)
    }

    private static let maxComparedPairs = 4096

    /// The line that `line` became, if at least half of it is still the same.
    private func editedLine(for line: Int, among candidates: Range<Int>) -> (line: Int, column: (Int) -> Int)? {
        let oldLine = Array(old.lines[line].utf16)
        var best: (line: Int, prefix: Int, suffix: Int, newCount: Int)?
        for candidate in candidates {
            let newLine = new.lines[candidate].utf16
            let newCount = newLine.count
            let shorter = min(oldLine.count, newCount)
            let prefix = zip(oldLine, newLine).prefix { $0 == $1 }.count
            let suffix = min(zip(oldLine.reversed(), newLine.reversed()).prefix { $0 == $1 }.count, shorter - prefix)
            let isHalfTheSame = shorter > 0 && 2 * (prefix + suffix) >= max(oldLine.count, newCount)
            if isHalfTheSame, prefix + suffix > best.map({ $0.prefix + $0.suffix }) ?? 0 {
                best = (candidate, prefix, suffix, newCount)
            }
        }
        guard let best else {
            return nil
        }
        return (best.line, { column in
            let fromEnd = oldLine.count - column
            return fromEnd <= best.suffix ? best.newCount - fromEnd : min(column, best.prefix)
        })
    }

    /// Goes by a line that the new version has only once, because an empty line or a code fence can be anywhere.
    private func placeOfSameText(near line: Int, column: Int, in change: Change) -> (old: Int, new: Int)? {
        let candidates = Array(line..<change.old.upperBound) + change.old.prefix { $0 < line }.reversed()
        if let sure = candidates.first(where: { newLines[old.lines[$0]]?.count == 1 }),
           let newLine = newLines[old.lines[sure]]?.first
        {
            let column = sure == line ? column : 0
            return (old.offset(of: column, in: sure), new.offset(of: column, in: newLine))
        }
        return newLines[old.lines[line]]?.min { abs($0 - line) < abs($1 - line) }.map { newLine in
            (old.offset(of: column, in: line), new.offset(of: column, in: newLine))
        }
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

        let (prefixCount, suffixCount) = commonEnds(diskLines, memoryLines)
        let midDiskStart = prefixCount
        let midDiskEnd = diskCount - suffixCount
        let midMemStart = prefixCount
        let midMemEnd = memoryCount - suffixCount

        let midOps = computeMiddleOps(
            diskLines: diskLines[midDiskStart..<midDiskEnd],
            memoryLines: memoryLines[midMemStart..<midMemEnd],
            diskOffset: midDiskStart,
            memoryOffset: midMemStart
        ) ?? (midDiskStart..<midDiskEnd).map { .removed(diskIndex: $0) }
            + (midMemStart..<midMemEnd).map { .added(memoryIndex: $0) }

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

    /// Where the lines of `old` are in `new`, another version of the same text.
    public static func lineMap(from old: String, to new: String) -> LineMap {
        let oldLines = splitLines(old)
        let newLines = splitLines(new)
        let (prefix, suffix) = commonEnds(oldLines, newLines)
        let middle = LineMap.Change(old: prefix..<(oldLines.count - suffix), new: prefix..<(newLines.count - suffix))

        var changes: [LineMap.Change] = []
        let ops = computeMiddleOps(
            diskLines: oldLines[middle.old],
            memoryLines: newLines[middle.new],
            diskOffset: prefix,
            memoryOffset: prefix
        )
        if let ops {
            var start = (old: prefix, new: prefix)
            var end = start
            for op in ops + [.equal(diskIndex: middle.old.upperBound, memoryIndex: middle.new.upperBound)] {
                switch op {
                case .removed: end.old += 1
                case .added: end.new += 1
                case .equal:
                    if start != end {
                        changes.append(LineMap.Change(old: start.old..<end.old, new: start.new..<end.new))
                    }
                    end = (end.old + 1, end.new + 1)
                    start = end
                }
            }
        } else {
            changes = [middle]
        }
        return LineMap(
            changes: changes,
            isComplete: ops != nil,
            old: LineMap.Text(lines: oldLines.map(\.text), hasTrailingNewline: oldLines.last?.hasTrailingNewline == true),
            new: LineMap.Text(lines: newLines.map(\.text), hasTrailingNewline: newLines.last?.hasTrailingNewline == true)
        )
    }

    private static func commonEnds(_ a: [RawLine], _ b: [RawLine]) -> (prefix: Int, suffix: Int) {
        let shorter = min(a.count, b.count)
        var prefix = 0
        while prefix < shorter && a[prefix] == b[prefix] {
            prefix &+= 1
        }
        var suffix = 0
        while suffix < shorter - prefix && a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix &+= 1
        }
        return (prefix, suffix)
    }

    private static func splitLines(_ text: String) -> [RawLine] {
        guard !text.isEmpty else {
            return []
        }

        // The bytes of a string from AppKit are slow to walk through.
        var text = text
        text.makeContiguousUTF8()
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

    /// `nil` when more than `maxEditDistance` lines differ.
    private static func computeMiddleOps(
        diskLines: ArraySlice<RawLine>,
        memoryLines: ArraySlice<RawLine>,
        diskOffset: Int,
        memoryOffset: Int
    ) -> [EditOp]? {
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
            return nil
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
