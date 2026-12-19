import CTreeSitter

public struct SyntaxPoint: Sendable, Equatable, Hashable, Comparable, Codable, CustomStringConvertible {
    public let line: DocumentLineIndex
    public let columnUTF8Bytes: Int

    public static let zero = SyntaxPoint(uncheckedLine: .zero, columnUTF8Bytes: 0)

    private init(uncheckedLine line: DocumentLineIndex, columnUTF8Bytes: Int) {
        self.line = line
        self.columnUTF8Bytes = columnUTF8Bytes
    }

    public init?(line: DocumentLineIndex, columnUTF8Bytes: Int) {
        guard columnUTF8Bytes >= 0 else {
            return nil
        }
        self.line = line
        self.columnUTF8Bytes = columnUTF8Bytes
    }

    public init(_ tsPoint: TSPoint) {
        self.line = DocumentLineIndex(tsPoint.row)
        self.columnUTF8Bytes = Int(tsPoint.column)
    }

    public var tsPoint: TSPoint {
        TSPoint(
            row: UInt32(clamping: line.rawValue),
            column: UInt32(clamping: columnUTF8Bytes)
        )
    }

    public var description: String {
        "\(line.rawValue):\(columnUTF8Bytes)"
    }

    public static func < (lhs: SyntaxPoint, rhs: SyntaxPoint) -> Bool {
        if lhs.line != rhs.line {
            return lhs.line < rhs.line
        }
        return lhs.columnUTF8Bytes < rhs.columnUTF8Bytes
    }
}

public struct SyntaxRange: Sendable, Equatable, Hashable, Codable, CustomStringConvertible {
    public let byteRange: UTF8ByteRange
    public let startPoint: SyntaxPoint
    public let endPoint: SyntaxPoint

    public init?(byteRange: UTF8ByteRange, startPoint: SyntaxPoint, endPoint: SyntaxPoint) {
        guard startPoint <= endPoint else {
            return nil
        }
        self.byteRange = byteRange
        self.startPoint = startPoint
        self.endPoint = endPoint
    }

    public init?(_ tsRange: TSRange) {
        guard let byteRange = UTF8ByteRange(
            lowerBound: UTF8ByteOffset(tsRange.start_byte),
            upperBound: UTF8ByteOffset(tsRange.end_byte)
        ) else {
            return nil
        }
        let startPoint = SyntaxPoint(tsRange.start_point)
        let endPoint = SyntaxPoint(tsRange.end_point)
        self.init(byteRange: byteRange, startPoint: startPoint, endPoint: endPoint)
    }

    public var tsRange: TSRange {
        TSRange(
            start_point: startPoint.tsPoint,
            end_point: endPoint.tsPoint,
            start_byte: UInt32(clamping: byteRange.lowerBound.rawValue),
            end_byte: UInt32(clamping: byteRange.upperBound.rawValue)
        )
    }

    public var description: String {
        "\(byteRange) (\(startPoint)..\(endPoint))"
    }
}

public struct BridgeEditResult: Sendable, Equatable {
    public let oldByteRange: UTF8ByteRange
    public let newByteRange: UTF8ByteRange
    public let startPoint: SyntaxPoint
    public let oldEndPoint: SyntaxPoint
    public let newEndPoint: SyntaxPoint

    public init(
        oldByteRange: UTF8ByteRange,
        newByteRange: UTF8ByteRange,
        startPoint: SyntaxPoint,
        oldEndPoint: SyntaxPoint,
        newEndPoint: SyntaxPoint
    ) {
        self.oldByteRange = oldByteRange
        self.newByteRange = newByteRange
        self.startPoint = startPoint
        self.oldEndPoint = oldEndPoint
        self.newEndPoint = newEndPoint
    }

    public var tsInputEdit: TSInputEdit {
        TSInputEdit(
            start_byte: UInt32(clamping: oldByteRange.lowerBound.rawValue),
            old_end_byte: UInt32(clamping: oldByteRange.upperBound.rawValue),
            new_end_byte: UInt32(clamping: newByteRange.upperBound.rawValue),
            start_point: startPoint.tsPoint,
            old_end_point: oldEndPoint.tsPoint,
            new_end_point: newEndPoint.tsPoint
        )
    }
}

/// A two-level 256-line prefix-sum bridge between UTF-8 byte offsets, UTF-16 code-unit offsets,
/// and Tree-sitter `(row, column)` points.
///
/// Row increments strictly match `tree-sitter` `Sources/CTreeSitter/src/lexer.c:201`:
/// only `0x0A` (`\n`) starts a new row; `0x0D` (`\r`) remains on the current row.
public struct UTF8UTF16Bridge: Sendable, Equatable {
    private static let targetBlockLines = 256
    private static let maxBlockLines = 512
    private static let minBlockLines = 64

    private struct LineMetrics: Sendable, Equatable {
        var utf8Length: UInt32
        var utf16Length: UInt32

        @inline(__always)
        var isASCII: Bool {
            utf8Length == utf16Length
        }
    }

    private struct LineBlock: Sendable, Equatable {
        var lines: [LineMetrics]
        var totalUTF8: Int
        var totalUTF16: Int
    }

    private var blocks: [LineBlock]
    private var blockLinePrefix: [Int]
    private var blockUTF8Prefix: [Int]
    private var blockUTF16Prefix: [Int]

    public init() {
        self.blocks = [LineBlock(lines: [LineMetrics(utf8Length: 0, utf16Length: 0)], totalUTF8: 0, totalUTF16: 0)]
        self.blockLinePrefix = [0, 1]
        self.blockUTF8Prefix = [0, 0]
        self.blockUTF16Prefix = [0, 0]
    }

    public init(buffer: UTF8GapBuffer) {
        let lines = buffer.withSegments { prefix, suffix in
            Self.scanLineMetrics(first: prefix, second: suffix)
        }
        self.init(lineMetrics: lines)
    }

    public init(utf8Bytes: [UInt8]) {
        let lines = utf8Bytes.withUnsafeBufferPointer { buffer in
            Self.scanLineMetrics(first: buffer, second: UnsafeBufferPointer(start: nil, count: 0))
        }
        self.init(lineMetrics: lines)
    }

    public init(_ string: String) {
        var mutableCopy = string
        let lines = mutableCopy.withUTF8 { buffer in
            Self.scanLineMetrics(first: buffer, second: UnsafeBufferPointer(start: nil, count: 0))
        }
        self.init(lineMetrics: lines)
    }

    private init(lineMetrics: [LineMetrics]) {
        let nonEmpty = lineMetrics.isEmpty ? [LineMetrics(utf8Length: 0, utf16Length: 0)] : lineMetrics
        var builtBlocks: [LineBlock] = []
        builtBlocks.reserveCapacity((nonEmpty.count + Self.targetBlockLines - 1) / Self.targetBlockLines)

        var index = 0
        while index < nonEmpty.count {
            let end = min(index + Self.targetBlockLines, nonEmpty.count)
            let chunk = Array(nonEmpty[index..<end])
            var utf8Sum = 0
            var utf16Sum = 0
            for line in chunk {
                utf8Sum += Int(line.utf8Length)
                utf16Sum += Int(line.utf16Length)
            }
            builtBlocks.append(LineBlock(lines: chunk, totalUTF8: utf8Sum, totalUTF16: utf16Sum))
            index = end
        }

        self.blocks = builtBlocks
        self.blockLinePrefix = []
        self.blockUTF8Prefix = []
        self.blockUTF16Prefix = []
        rebuildPrefixes()
    }

    public var lineCount: Int {
        blockLinePrefix[blocks.count]
    }

    public var utf8ByteCount: Int {
        blockUTF8Prefix[blocks.count]
    }

    public var utf16CodeUnitCount: Int {
        blockUTF16Prefix[blocks.count]
    }

    public mutating func applyEdit(
        utf8Range: UTF8ByteRange,
        replacementUTF8: [UInt8],
        in updatedBuffer: UTF8GapBuffer
    ) -> BridgeEditResult? {
        replacementUTF8.withUnsafeBufferPointer { buffer in
            applyEdit(utf8Range: utf8Range, replacementUTF8: buffer, in: updatedBuffer)
        }
    }

    public mutating func applyEdit(
        utf8Range: UTF8ByteRange,
        replacementUTF8: UnsafeBufferPointer<UInt8>,
        in updatedBuffer: UTF8GapBuffer
    ) -> BridgeEditResult? {
        let startByte = utf8Range.lowerBound.rawValue
        let oldEndByte = utf8Range.upperBound.rawValue
        let oldTotalUTF8 = utf8ByteCount
        guard oldEndByte <= oldTotalUTF8 else {
            return nil
        }

        let newLength = replacementUTF8.count
        let newEndByte = startByte + newLength
        let expectedTotalUTF8 = oldTotalUTF8 - (oldEndByte - startByte) + newLength
        guard updatedBuffer.byteCount == expectedTotalUTF8 else {
            return nil
        }
        guard let newByteRange = UTF8ByteRange(location: utf8Range.lowerBound, length: newLength) else {
            return nil
        }

        let startLoc = locateUTF8(startByte)
        let endLoc = locateUTF8(oldEndByte)

        guard let startLineIndex = DocumentLineIndex(exact: startLoc.globalLine),
              let oldEndLineIndex = DocumentLineIndex(exact: endLoc.globalLine),
              let startPoint = SyntaxPoint(line: startLineIndex, columnUTF8Bytes: startByte - startLoc.lineStartUTF8),
              let oldEndPoint = SyntaxPoint(line: oldEndLineIndex, columnUTF8Bytes: oldEndByte - endLoc.lineStartUTF8)
        else {
            return nil
        }

        let replacementSegments = Self.scanLineMetrics(
            first: replacementUTF8,
            second: UnsafeBufferPointer(start: nil, count: 0)
        )
        let addedNewlines = replacementSegments.count - 1
        let newEndLineRaw = startLoc.globalLine + addedNewlines
        let newEndColumn: Int
        if addedNewlines == 0 {
            newEndColumn = startPoint.columnUTF8Bytes + newLength
        } else {
            newEndColumn = Int(replacementSegments[addedNewlines].utf8Length)
        }
        guard let newEndLineIndex = DocumentLineIndex(exact: newEndLineRaw),
              let newEndPoint = SyntaxPoint(line: newEndLineIndex, columnUTF8Bytes: newEndColumn)
        else {
            return nil
        }

        let startLineMetrics = blocks[startLoc.blockIndex].lines[startLoc.localLine]
        let endLineMetrics = blocks[endLoc.blockIndex].lines[endLoc.localLine]

        let prefixUTF8 = startByte - startLoc.lineStartUTF8
        let prefixUTF16: Int
        if prefixUTF8 == 0 {
            prefixUTF16 = 0
        } else if startLineMetrics.isASCII {
            prefixUTF16 = prefixUTF8
        } else {
            guard let prefixStart = UTF8ByteOffset(exact: startLoc.lineStartUTF8),
                  let prefixRange = UTF8ByteRange(location: prefixStart, length: prefixUTF8)
            else {
                return nil
            }
            prefixUTF16 = Self.countUTF16Units(in: prefixRange, buffer: updatedBuffer)
        }

        let endLineEndUTF8 = endLoc.lineStartUTF8 + Int(endLineMetrics.utf8Length)
        let suffixUTF8 = endLineEndUTF8 - oldEndByte
        let suffixUTF16: Int
        if suffixUTF8 == 0 {
            suffixUTF16 = 0
        } else if endLineMetrics.isASCII {
            suffixUTF16 = suffixUTF8
        } else {
            guard let suffixStart = UTF8ByteOffset(exact: newEndByte),
                  let suffixRange = UTF8ByteRange(location: suffixStart, length: suffixUTF8)
            else {
                return nil
            }
            suffixUTF16 = Self.countUTF16Units(in: suffixRange, buffer: updatedBuffer)
        }

        if startLoc.blockIndex == endLoc.blockIndex &&
            startLoc.localLine == endLoc.localLine &&
            addedNewlines == 0
        {
            let seg = replacementSegments[0]
            let newLineUTF8 = prefixUTF8 + Int(seg.utf8Length) + suffixUTF8
            let newLineUTF16 = prefixUTF16 + Int(seg.utf16Length) + suffixUTF16
            let deltaUTF8 = newLineUTF8 - Int(startLineMetrics.utf8Length)
            let deltaUTF16 = newLineUTF16 - Int(startLineMetrics.utf16Length)

            blocks[startLoc.blockIndex].lines[startLoc.localLine] = LineMetrics(
                utf8Length: UInt32(newLineUTF8),
                utf16Length: UInt32(newLineUTF16)
            )
            blocks[startLoc.blockIndex].totalUTF8 += deltaUTF8
            blocks[startLoc.blockIndex].totalUTF16 += deltaUTF16

            if deltaUTF8 != 0 || deltaUTF16 != 0 {
                for prefixIdx in (startLoc.blockIndex + 1)..<blockUTF8Prefix.count {
                    blockUTF8Prefix[prefixIdx] += deltaUTF8
                    blockUTF16Prefix[prefixIdx] += deltaUTF16
                }
            }
        } else {
            var mergedLines: [LineMetrics] = []
            mergedLines.reserveCapacity(replacementSegments.count)
            if replacementSegments.count == 1 {
                let seg = replacementSegments[0]
                mergedLines.append(
                    LineMetrics(
                        utf8Length: UInt32(prefixUTF8 + Int(seg.utf8Length) + suffixUTF8),
                        utf16Length: UInt32(prefixUTF16 + Int(seg.utf16Length) + suffixUTF16)
                    )
                )
            } else {
                let firstSeg = replacementSegments[0]
                mergedLines.append(
                    LineMetrics(
                        utf8Length: UInt32(prefixUTF8 + Int(firstSeg.utf8Length)),
                        utf16Length: UInt32(prefixUTF16 + Int(firstSeg.utf16Length))
                    )
                )
                if replacementSegments.count > 2 {
                    mergedLines.append(contentsOf: replacementSegments[1..<(replacementSegments.count - 1)])
                }
                let lastSeg = replacementSegments[replacementSegments.count - 1]
                mergedLines.append(
                    LineMetrics(
                        utf8Length: UInt32(Int(lastSeg.utf8Length) + suffixUTF8),
                        utf16Length: UInt32(Int(lastSeg.utf16Length) + suffixUTF16)
                    )
                )
            }

            spliceLines(
                startBlock: startLoc.blockIndex,
                startLocalLine: startLoc.localLine,
                endBlock: endLoc.blockIndex,
                endLocalLine: endLoc.localLine,
                replacement: mergedLines
            )
        }

        return BridgeEditResult(
            oldByteRange: utf8Range,
            newByteRange: newByteRange,
            startPoint: startPoint,
            oldEndPoint: oldEndPoint,
            newEndPoint: newEndPoint
        )
    }

    public func utf16Offset(for byteOffset: UTF8ByteOffset, in buffer: UTF8GapBuffer) -> UTF16CodeUnitOffset? {
        let targetUTF8 = byteOffset.rawValue
        let totalUTF8 = utf8ByteCount
        guard targetUTF8 <= totalUTF8, buffer.byteCount == totalUTF8 else {
            return nil
        }
        if targetUTF8 == totalUTF8 {
            return UTF16CodeUnitOffset(exact: utf16CodeUnitCount)
        }

        let loc = locateUTF8(targetUTF8)
        let metrics = blocks[loc.blockIndex].lines[loc.localLine]
        let relUTF8 = targetUTF8 - loc.lineStartUTF8
        if relUTF8 == 0 || metrics.isASCII {
            return UTF16CodeUnitOffset(exact: loc.lineStartUTF16 + relUTF8)
        }

        guard let lineStartOffset = UTF8ByteOffset(exact: loc.lineStartUTF8),
              let lineRange = UTF8ByteRange(location: lineStartOffset, length: Int(metrics.utf8Length))
        else {
            return nil
        }

        guard let relUTF16 = Self.utf16OffsetWithinLine(
            targetRelativeUTF8: relUTF8,
            lineRange: lineRange,
            buffer: buffer
        ) else {
            return nil
        }
        return UTF16CodeUnitOffset(exact: loc.lineStartUTF16 + relUTF16)
    }

    public func utf8Offset(for utf16Offset: UTF16CodeUnitOffset, in buffer: UTF8GapBuffer) -> UTF8ByteOffset? {
        let targetUTF16 = utf16Offset.rawValue
        let totalUTF16 = utf16CodeUnitCount
        guard targetUTF16 <= totalUTF16, buffer.byteCount == utf8ByteCount else {
            return nil
        }
        if targetUTF16 == totalUTF16 {
            return UTF8ByteOffset(exact: utf8ByteCount)
        }

        let loc = locateUTF16(targetUTF16)
        let metrics = blocks[loc.blockIndex].lines[loc.localLine]
        let relUTF16 = targetUTF16 - loc.lineStartUTF16
        if relUTF16 == 0 || metrics.isASCII {
            return UTF8ByteOffset(exact: loc.lineStartUTF8 + relUTF16)
        }

        guard let lineStartOffset = UTF8ByteOffset(exact: loc.lineStartUTF8),
              let lineRange = UTF8ByteRange(location: lineStartOffset, length: Int(metrics.utf8Length))
        else {
            return nil
        }

        guard let relUTF8 = Self.utf8OffsetWithinLine(
            targetRelativeUTF16: relUTF16,
            lineRange: lineRange,
            buffer: buffer
        ) else {
            return nil
        }
        return UTF8ByteOffset(exact: loc.lineStartUTF8 + relUTF8)
    }

    public func utf16Range(for byteRange: UTF8ByteRange, in buffer: UTF8GapBuffer) -> UTF16Range? {
        guard let start = utf16Offset(for: byteRange.lowerBound, in: buffer),
              let end = utf16Offset(for: byteRange.upperBound, in: buffer)
        else {
            return nil
        }
        return UTF16Range(lowerBound: start, upperBound: end)
    }

    public func utf8Range(for utf16Range: UTF16Range, in buffer: UTF8GapBuffer) -> UTF8ByteRange? {
        guard let start = utf8Offset(for: utf16Range.lowerBound, in: buffer),
              let end = utf8Offset(for: utf16Range.upperBound, in: buffer)
        else {
            return nil
        }
        return UTF8ByteRange(lowerBound: start, upperBound: end)
    }

    public func point(for byteOffset: UTF8ByteOffset) -> SyntaxPoint? {
        let target = byteOffset.rawValue
        guard target <= utf8ByteCount else {
            return nil
        }
        let loc = locateUTF8(target)
        guard let line = DocumentLineIndex(exact: loc.globalLine) else {
            return nil
        }
        return SyntaxPoint(line: line, columnUTF8Bytes: target - loc.lineStartUTF8)
    }

    public func utf8Offset(for point: SyntaxPoint) -> UTF8ByteOffset? {
        let lineRaw = point.line.rawValue
        let totalLines = lineCount
        guard lineRaw < totalLines else {
            return nil
        }
        let loc = locateLine(lineRaw)
        let metrics = blocks[loc.blockIndex].lines[loc.localLine]
        let length = Int(metrics.utf8Length)
        let isLastLine = lineRaw == totalLines - 1
        if isLastLine {
            guard point.columnUTF8Bytes <= length else {
                return nil
            }
        } else {
            guard point.columnUTF8Bytes < length else {
                return nil
            }
        }
        return UTF8ByteOffset(exact: loc.lineStartUTF8 + point.columnUTF8Bytes)
    }

    /// Returns the UTF-8 byte range of `line`, including its terminating `\n` when present,
    /// so all lines partition `0..<utf8ByteCount`.
    public func lineUTF8Range(for line: DocumentLineIndex) -> UTF8ByteRange? {
        guard line.rawValue < lineCount else {
            return nil
        }
        let loc = locateLine(line.rawValue)
        let metrics = blocks[loc.blockIndex].lines[loc.localLine]
        guard let start = UTF8ByteOffset(exact: loc.lineStartUTF8) else {
            return nil
        }
        return UTF8ByteRange(location: start, length: Int(metrics.utf8Length))
    }

    /// Returns the UTF-16 code-unit range of `line`, including its terminating `\n` when present,
    /// so all lines partition `0..<utf16CodeUnitCount`.
    public func lineUTF16Range(for line: DocumentLineIndex) -> UTF16Range? {
        guard line.rawValue < lineCount else {
            return nil
        }
        let loc = locateLine(line.rawValue)
        let metrics = blocks[loc.blockIndex].lines[loc.localLine]
        guard let start = UTF16CodeUnitOffset(exact: loc.lineStartUTF16) else {
            return nil
        }
        return UTF16Range(location: start, length: Int(metrics.utf16Length))
    }

    public func lineIndex(for byteOffset: UTF8ByteOffset) -> DocumentLineIndex? {
        guard byteOffset.rawValue <= utf8ByteCount else {
            return nil
        }
        return DocumentLineIndex(exact: locateUTF8(byteOffset.rawValue).globalLine)
    }

    public func lineIndex(for utf16Offset: UTF16CodeUnitOffset) -> DocumentLineIndex? {
        guard utf16Offset.rawValue <= utf16CodeUnitCount else {
            return nil
        }
        return DocumentLineIndex(exact: locateUTF16(utf16Offset.rawValue).globalLine)
    }

    public static func == (lhs: UTF8UTF16Bridge, rhs: UTF8UTF16Bridge) -> Bool {
        guard lhs.lineCount == rhs.lineCount,
              lhs.utf8ByteCount == rhs.utf8ByteCount,
              lhs.utf16CodeUnitCount == rhs.utf16CodeUnitCount
        else {
            return false
        }
        var lBlock = 0
        var lLine = 0
        var rBlock = 0
        var rLine = 0
        var remaining = lhs.lineCount
        while remaining > 0 {
            if lhs.blocks[lBlock].lines[lLine] != rhs.blocks[rBlock].lines[rLine] {
                return false
            }
            lLine += 1
            if lLine == lhs.blocks[lBlock].lines.count {
                lBlock += 1
                lLine = 0
            }
            rLine += 1
            if rLine == rhs.blocks[rBlock].lines.count {
                rBlock += 1
                rLine = 0
            }
            remaining -= 1
        }
        return true
    }

    private struct LineLocation {
        let blockIndex: Int
        let localLine: Int
        let globalLine: Int
        let lineStartUTF8: Int
        let lineStartUTF16: Int
    }

    private func locateLine(_ globalLine: Int) -> LineLocation {
        let blockIndex = Self.upperBoundBlockIndex(prefix: blockLinePrefix, target: globalLine)
        let block = blocks[blockIndex]
        let localLine = globalLine - blockLinePrefix[blockIndex]
        var utf8 = blockUTF8Prefix[blockIndex]
        var utf16 = blockUTF16Prefix[blockIndex]
        for index in 0..<localLine {
            utf8 += Int(block.lines[index].utf8Length)
            utf16 += Int(block.lines[index].utf16Length)
        }
        return LineLocation(
            blockIndex: blockIndex,
            localLine: localLine,
            globalLine: globalLine,
            lineStartUTF8: utf8,
            lineStartUTF16: utf16
        )
    }

    private func locateUTF8(_ targetUTF8: Int) -> LineLocation {
        let lastBlockIndex = blocks.count - 1
        if targetUTF8 == utf8ByteCount {
            let block = blocks[lastBlockIndex]
            let localLine = block.lines.count - 1
            let lastMetrics = block.lines[localLine]
            return LineLocation(
                blockIndex: lastBlockIndex,
                localLine: localLine,
                globalLine: lineCount - 1,
                lineStartUTF8: utf8ByteCount - Int(lastMetrics.utf8Length),
                lineStartUTF16: utf16CodeUnitCount - Int(lastMetrics.utf16Length)
            )
        }

        let blockIndex = Self.upperBoundBlockIndex(prefix: blockUTF8Prefix, target: targetUTF8)
        let block = blocks[blockIndex]
        var utf8 = blockUTF8Prefix[blockIndex]
        var utf16 = blockUTF16Prefix[blockIndex]
        let baseLine = blockLinePrefix[blockIndex]

        for localLine in 0..<block.lines.count {
            let metrics = block.lines[localLine]
            let nextUTF8 = utf8 + Int(metrics.utf8Length)
            if targetUTF8 < nextUTF8 {
                return LineLocation(
                    blockIndex: blockIndex,
                    localLine: localLine,
                    globalLine: baseLine + localLine,
                    lineStartUTF8: utf8,
                    lineStartUTF16: utf16
                )
            }
            utf8 = nextUTF8
            utf16 += Int(metrics.utf16Length)
        }

        let lastLocal = block.lines.count - 1
        let lastMetrics = block.lines[lastLocal]
        return LineLocation(
            blockIndex: blockIndex,
            localLine: lastLocal,
            globalLine: baseLine + lastLocal,
            lineStartUTF8: utf8 - Int(lastMetrics.utf8Length),
            lineStartUTF16: utf16 - Int(lastMetrics.utf16Length)
        )
    }

    private func locateUTF16(_ targetUTF16: Int) -> LineLocation {
        let lastBlockIndex = blocks.count - 1
        if targetUTF16 == utf16CodeUnitCount {
            let block = blocks[lastBlockIndex]
            let localLine = block.lines.count - 1
            let lastMetrics = block.lines[localLine]
            return LineLocation(
                blockIndex: lastBlockIndex,
                localLine: localLine,
                globalLine: lineCount - 1,
                lineStartUTF8: utf8ByteCount - Int(lastMetrics.utf8Length),
                lineStartUTF16: utf16CodeUnitCount - Int(lastMetrics.utf16Length)
            )
        }

        let blockIndex = Self.upperBoundBlockIndex(prefix: blockUTF16Prefix, target: targetUTF16)
        let block = blocks[blockIndex]
        var utf8 = blockUTF8Prefix[blockIndex]
        var utf16 = blockUTF16Prefix[blockIndex]
        let baseLine = blockLinePrefix[blockIndex]

        for localLine in 0..<block.lines.count {
            let metrics = block.lines[localLine]
            let nextUTF16 = utf16 + Int(metrics.utf16Length)
            if targetUTF16 < nextUTF16 {
                return LineLocation(
                    blockIndex: blockIndex,
                    localLine: localLine,
                    globalLine: baseLine + localLine,
                    lineStartUTF8: utf8,
                    lineStartUTF16: utf16
                )
            }
            utf8 += Int(metrics.utf8Length)
            utf16 = nextUTF16
        }

        let lastLocal = block.lines.count - 1
        let lastMetrics = block.lines[lastLocal]
        return LineLocation(
            blockIndex: blockIndex,
            localLine: lastLocal,
            globalLine: baseLine + lastLocal,
            lineStartUTF8: utf8 - Int(lastMetrics.utf8Length),
            lineStartUTF16: utf16 - Int(lastMetrics.utf16Length)
        )
    }

    private static func upperBoundBlockIndex(prefix: [Int], target: Int) -> Int {
        var low = 0
        var high = prefix.count - 2
        while low < high {
            let mid = low + (high - low) / 2
            if prefix[mid + 1] <= target {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    private mutating func spliceLines(
        startBlock: Int,
        startLocalLine: Int,
        endBlock: Int,
        endLocalLine: Int,
        replacement: [LineMetrics]
    ) {
        var combined: [LineMetrics] = []
        let keptBefore = blocks[startBlock].lines[0..<startLocalLine]
        let keptAfter = blocks[endBlock].lines[(endLocalLine + 1)...]
        combined.reserveCapacity(keptBefore.count + replacement.count + keptAfter.count)
        combined.append(contentsOf: keptBefore)
        combined.append(contentsOf: replacement)
        combined.append(contentsOf: keptAfter)

        var newBlocks: [LineBlock] = []
        if combined.isEmpty {
            newBlocks.append(LineBlock(lines: [LineMetrics(utf8Length: 0, utf16Length: 0)], totalUTF8: 0, totalUTF16: 0))
        } else {
            var offset = 0
            while offset < combined.count {
                let remaining = combined.count - offset
                let chunkSize: Int
                if remaining <= Self.maxBlockLines {
                    chunkSize = remaining
                } else {
                    chunkSize = Self.targetBlockLines
                }
                let slice = Array(combined[offset..<(offset + chunkSize)])
                newBlocks.append(Self.makeBlock(slice))
                offset += chunkSize
            }
        }

        blocks.replaceSubrange(startBlock...endBlock, with: newBlocks)

        var cursor = max(0, startBlock - 1)
        let upperBound = min(blocks.count, startBlock + newBlocks.count + 1)
        while cursor + 1 < min(upperBound, blocks.count) {
            let leftCount = blocks[cursor].lines.count
            let rightCount = blocks[cursor + 1].lines.count
            if (leftCount < Self.minBlockLines || rightCount < Self.minBlockLines) &&
                leftCount + rightCount <= Self.maxBlockLines
            {
                blocks[cursor].lines.append(contentsOf: blocks[cursor + 1].lines)
                blocks[cursor].totalUTF8 += blocks[cursor + 1].totalUTF8
                blocks[cursor].totalUTF16 += blocks[cursor + 1].totalUTF16
                blocks.remove(at: cursor + 1)
            } else {
                cursor += 1
            }
        }

        rebuildPrefixes()
    }

    private static func makeBlock(_ lines: [LineMetrics]) -> LineBlock {
        var utf8 = 0
        var utf16 = 0
        for line in lines {
            utf8 += Int(line.utf8Length)
            utf16 += Int(line.utf16Length)
        }
        return LineBlock(lines: lines, totalUTF8: utf8, totalUTF16: utf16)
    }

    private mutating func rebuildPrefixes() {
        let count = blocks.count
        blockLinePrefix.removeAll(keepingCapacity: true)
        blockUTF8Prefix.removeAll(keepingCapacity: true)
        blockUTF16Prefix.removeAll(keepingCapacity: true)
        blockLinePrefix.reserveCapacity(count + 1)
        blockUTF8Prefix.reserveCapacity(count + 1)
        blockUTF16Prefix.reserveCapacity(count + 1)

        var lines = 0
        var utf8 = 0
        var utf16 = 0
        blockLinePrefix.append(0)
        blockUTF8Prefix.append(0)
        blockUTF16Prefix.append(0)

        for block in blocks {
            lines += block.lines.count
            utf8 += block.totalUTF8
            utf16 += block.totalUTF16
            blockLinePrefix.append(lines)
            blockUTF8Prefix.append(utf8)
            blockUTF16Prefix.append(utf16)
        }
    }

    private static func scanLineMetrics(
        first: UnsafeBufferPointer<UInt8>,
        second: UnsafeBufferPointer<UInt8>
    ) -> [LineMetrics] {
        var result: [LineMetrics] = []
        var lineUTF8: UInt32 = 0
        var lineUTF16: UInt32 = 0

        @inline(__always)
        func scan(_ segment: UnsafeBufferPointer<UInt8>) {
            guard let base = segment.baseAddress else {
                return
            }
            let count = segment.count
            var index = 0
            while index < count {
                let byte = base[index]
                lineUTF8 &+= 1
                if byte < 0x80 {
                    lineUTF16 &+= 1
                    if byte == 0x0A {
                        result.append(LineMetrics(utf8Length: lineUTF8, utf16Length: lineUTF16))
                        lineUTF8 = 0
                        lineUTF16 = 0
                    }
                } else if (byte & 0xC0) != 0x80 {
                    lineUTF16 &+= 1
                    if byte >= 0xF0 {
                        lineUTF16 &+= 1
                    }
                }
                index += 1
            }
        }

        scan(first)
        scan(second)
        result.append(LineMetrics(utf8Length: lineUTF8, utf16Length: lineUTF16))
        return result
    }

    private static func countUTF16Units(in range: UTF8ByteRange, buffer: UTF8GapBuffer) -> Int {
        buffer.withRangeSegments(range) { first, second in
            var utf16 = 0

            @inline(__always)
            func scan(_ segment: UnsafeBufferPointer<UInt8>) {
                guard let base = segment.baseAddress else {
                    return
                }
                var index = 0
                let count = segment.count
                while index < count {
                    let byte = base[index]
                    if byte < 0x80 {
                        utf16 += 1
                    } else if (byte & 0xC0) != 0x80 {
                        utf16 += 1
                        if byte >= 0xF0 {
                            utf16 += 1
                        }
                    }
                    index += 1
                }
            }

            scan(first)
            scan(second)
            return utf16
        } ?? 0
    }

    private static func utf16OffsetWithinLine(
        targetRelativeUTF8: Int,
        lineRange: UTF8ByteRange,
        buffer: UTF8GapBuffer
    ) -> Int? {
        buffer.withRangeSegments(lineRange) { first, second in
            let totalLength = first.count + second.count
            @inline(__always)
            func byteAt(_ index: Int) -> UInt8 {
                if index < first.count {
                    return first[index]
                }
                return second[index - first.count]
            }

            var cursorUTF8 = 0
            var cursorUTF16 = 0
            while cursorUTF8 < targetRelativeUTF8 {
                let lead = byteAt(cursorUTF8)
                guard let (stepUTF8, stepUTF16) = Self.decodeScalarLengths(
                    leadByte: lead,
                    at: cursorUTF8,
                    limit: totalLength,
                    byteAt: byteAt
                ) else {
                    return nil
                }
                if cursorUTF8 + stepUTF8 > targetRelativeUTF8 {
                    return nil
                }
                cursorUTF8 += stepUTF8
                cursorUTF16 += stepUTF16
            }
            return cursorUTF16
        } ?? nil
    }

    private static func utf8OffsetWithinLine(
        targetRelativeUTF16: Int,
        lineRange: UTF8ByteRange,
        buffer: UTF8GapBuffer
    ) -> Int? {
        buffer.withRangeSegments(lineRange) { first, second in
            let totalLength = first.count + second.count
            @inline(__always)
            func byteAt(_ index: Int) -> UInt8 {
                if index < first.count {
                    return first[index]
                }
                return second[index - first.count]
            }

            var cursorUTF8 = 0
            var cursorUTF16 = 0
            while cursorUTF16 < targetRelativeUTF16 {
                guard cursorUTF8 < totalLength else {
                    return nil
                }
                let lead = byteAt(cursorUTF8)
                guard let (stepUTF8, stepUTF16) = Self.decodeScalarLengths(
                    leadByte: lead,
                    at: cursorUTF8,
                    limit: totalLength,
                    byteAt: byteAt
                ) else {
                    return nil
                }
                if cursorUTF16 + stepUTF16 > targetRelativeUTF16 {
                    return nil
                }
                cursorUTF8 += stepUTF8
                cursorUTF16 += stepUTF16
            }
            return cursorUTF8
        } ?? nil
    }

    @inline(__always)
    private static func decodeScalarLengths(
        leadByte: UInt8,
        at index: Int,
        limit: Int,
        byteAt: (Int) -> UInt8
    ) -> (utf8: Int, utf16: Int)? {
        if leadByte < 0x80 {
            return (1, 1)
        }
        if leadByte >= 0xC2 && leadByte <= 0xDF {
            guard index + 2 <= limit, (byteAt(index + 1) & 0xC0) == 0x80 else {
                return nil
            }
            return (2, 1)
        }
        if leadByte >= 0xE0 && leadByte <= 0xEF {
            guard index + 3 <= limit else {
                return nil
            }
            let b1 = byteAt(index + 1)
            let b2 = byteAt(index + 2)
            guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80 else {
                return nil
            }
            if leadByte == 0xE0 && b1 < 0xA0 { return nil }
            if leadByte == 0xED && b1 >= 0xA0 { return nil }
            return (3, 1)
        }
        if leadByte >= 0xF0 && leadByte <= 0xF4 {
            guard index + 4 <= limit else {
                return nil
            }
            let b1 = byteAt(index + 1)
            let b2 = byteAt(index + 2)
            let b3 = byteAt(index + 3)
            guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80, (b3 & 0xC0) == 0x80 else {
                return nil
            }
            if leadByte == 0xF0 && b1 < 0x90 { return nil }
            if leadByte == 0xF4 && b1 >= 0x90 { return nil }
            return (4, 2)
        }
        return nil
    }
}
