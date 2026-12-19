public struct ProseSegment: Sendable, Equatable, Hashable {
    public let sourceRange: UTF16Range
    public let proseRange: UTF16Range

    public init(sourceRange: UTF16Range, proseRange: UTF16Range) {
        self.sourceRange = sourceRange
        self.proseRange = proseRange
    }
}

/// Maps UTF-16 source coordinates inside a viewport to rendered prose text with concealed
/// delimiters omitted.
public struct StrippedProseProjection: Sendable, Equatable {
    public let sourceRange: UTF16Range
    public let proseText: String
    public let proseUTF16Length: Int
    public let hiddenRanges: [UTF16Range]
    public let segments: [ProseSegment]

    public init(
        sourceRange: UTF16Range,
        proseText: String,
        proseUTF16Length: Int,
        hiddenRanges: [UTF16Range],
        segments: [ProseSegment]
    ) {
        self.sourceRange = sourceRange
        self.proseText = proseText
        self.proseUTF16Length = proseUTF16Length
        self.hiddenRanges = hiddenRanges
        self.segments = segments
    }

    internal static func build(
        viewportBytes: [UInt8],
        baseUTF8: Int,
        sourceRange: UTF16Range,
        hiddenByteRanges: [Range<Int>],
        hiddenUTF16Ranges: [UTF16Range]
    ) -> StrippedProseProjection {
        if hiddenByteRanges.isEmpty {
            let text = viewportBytes.isEmpty ? "" : String(decoding: viewportBytes, as: UTF8.self)
            let length = sourceRange.length
            let segments: [ProseSegment]
            if length > 0, let proseRange = UTF16Range(location: .zero, length: length) {
                segments = [ProseSegment(sourceRange: sourceRange, proseRange: proseRange)]
            } else {
                segments = []
            }
            return StrippedProseProjection(
                sourceRange: sourceRange,
                proseText: text,
                proseUTF16Length: length,
                hiddenRanges: [],
                segments: segments
            )
        }

        var totalHiddenBytes = 0
        for byteRange in hiddenByteRanges {
            totalHiddenBytes += byteRange.count
        }
        let proseByteCount = max(0, viewportBytes.count - totalHiddenBytes)

        var segments: [ProseSegment] = []
        segments.reserveCapacity(hiddenByteRanges.count + 1)

        var proseUTF16Cursor = 0
        let proseBytes = Array<UInt8>(unsafeUninitializedCapacity: proseByteCount) { destination, initializedCount in
            guard proseByteCount > 0, let destBase = destination.baseAddress else {
                initializedCount = 0
                return
            }
            let destRaw = UnsafeMutableRawPointer(destBase)
            var writeOffset = 0

            viewportBytes.withUnsafeBufferPointer { source in
                guard let srcBase = source.baseAddress else {
                    return
                }
                let endUTF8 = baseUTF8 + viewportBytes.count
                var byteCursor = baseUTF8
                var sourceUTF16Cursor = sourceRange.lowerBound.rawValue

                for index in 0..<hiddenByteRanges.count {
                    let hiddenBytes = hiddenByteRanges[index]
                    let hiddenUTF16 = hiddenUTF16Ranges[index]

                    if hiddenBytes.lowerBound > byteCursor {
                        let copyCount = hiddenBytes.lowerBound - byteCursor
                        let srcOffset = byteCursor - baseUTF8
                        destRaw.advanced(by: writeOffset)
                            .copyMemory(from: srcBase.advanced(by: srcOffset), byteCount: copyCount)
                        writeOffset += copyCount

                        let segUTF16Length = hiddenUTF16.lowerBound.rawValue - sourceUTF16Cursor
                        if segUTF16Length > 0,
                           let srcStart = UTF16CodeUnitOffset(exact: sourceUTF16Cursor),
                           let srcSeg = UTF16Range(location: srcStart, length: segUTF16Length),
                           let proseStart = UTF16CodeUnitOffset(exact: proseUTF16Cursor),
                           let proseSeg = UTF16Range(location: proseStart, length: segUTF16Length)
                        {
                            segments.append(ProseSegment(sourceRange: srcSeg, proseRange: proseSeg))
                            proseUTF16Cursor += segUTF16Length
                        }
                    }

                    byteCursor = hiddenBytes.upperBound
                    sourceUTF16Cursor = hiddenUTF16.upperBound.rawValue
                }

                if byteCursor < endUTF8 {
                    let copyCount = endUTF8 - byteCursor
                    let srcOffset = byteCursor - baseUTF8
                    destRaw.advanced(by: writeOffset)
                        .copyMemory(from: srcBase.advanced(by: srcOffset), byteCount: copyCount)
                    writeOffset += copyCount

                    let segUTF16Length = sourceRange.upperBound.rawValue - sourceUTF16Cursor
                    if segUTF16Length > 0,
                       let srcStart = UTF16CodeUnitOffset(exact: sourceUTF16Cursor),
                       let srcSeg = UTF16Range(location: srcStart, length: segUTF16Length),
                       let proseStart = UTF16CodeUnitOffset(exact: proseUTF16Cursor),
                       let proseSeg = UTF16Range(location: proseStart, length: segUTF16Length)
                    {
                        segments.append(ProseSegment(sourceRange: srcSeg, proseRange: proseSeg))
                        proseUTF16Cursor += segUTF16Length
                    }
                }
            }

            initializedCount = writeOffset
        }

        let proseText = proseBytes.isEmpty ? "" : String(decoding: proseBytes, as: UTF8.self)
        return StrippedProseProjection(
            sourceRange: sourceRange,
            proseText: proseText,
            proseUTF16Length: proseUTF16Cursor,
            hiddenRanges: hiddenUTF16Ranges,
            segments: segments
        )
    }

    public func proseOffset(for sourceOffset: UTF16CodeUnitOffset) -> UTF16CodeUnitOffset {
        if sourceOffset <= sourceRange.lowerBound {
            return .zero
        }
        if sourceOffset >= sourceRange.upperBound {
            return UTF16CodeUnitOffset(exact: proseUTF16Length) ?? .zero
        }
        guard !segments.isEmpty else {
            return .zero
        }

        var low = 0
        var high = segments.count
        while low < high {
            let mid = low + (high - low) / 2
            if segments[mid].sourceRange.upperBound <= sourceOffset {
                low = mid + 1
            } else {
                high = mid
            }
        }

        if low == segments.count {
            return UTF16CodeUnitOffset(exact: proseUTF16Length) ?? .zero
        }

        let segment = segments[low]
        if sourceOffset < segment.sourceRange.lowerBound {
            return segment.proseRange.lowerBound
        }
        let delta = sourceOffset.rawValue - segment.sourceRange.lowerBound.rawValue
        return segment.proseRange.lowerBound.advanced(by: delta) ?? segment.proseRange.upperBound
    }

    public func proseRange(for sourceSubrange: UTF16Range) -> UTF16Range {
        let start = proseOffset(for: sourceSubrange.lowerBound)
        let end = proseOffset(for: sourceSubrange.upperBound)
        return UTF16Range(lowerBound: start, upperBound: end) ?? UTF16Range(emptyAt: start)
    }

    public func proseText(for sourceSubrange: UTF16Range) -> String {
        let mapped = proseRange(for: sourceSubrange)
        if mapped.isEmpty {
            return ""
        }
        if mapped.lowerBound.rawValue == 0 && mapped.upperBound.rawValue == proseUTF16Length {
            return proseText
        }
        let utf16 = proseText.utf16
        let startIndex = utf16.index(utf16.startIndex, offsetBy: mapped.lowerBound.rawValue)
        let endIndex = utf16.index(startIndex, offsetBy: mapped.length)
        if startIndex.samePosition(in: proseText.unicodeScalars) != nil,
           endIndex.samePosition(in: proseText.unicodeScalars) != nil
        {
            return String(proseText[startIndex..<endIndex])
        }
        return String(decoding: utf16[startIndex..<endIndex], as: UTF16.self)
    }

    public func sourceOffset(
        forProseOffset proseOffset: UTF16CodeUnitOffset,
        preferAfterHidden: Bool = false
    ) -> UTF16CodeUnitOffset {
        guard !segments.isEmpty else {
            return preferAfterHidden ? sourceRange.upperBound : sourceRange.lowerBound
        }

        let target = proseOffset.rawValue
        if target <= 0 {
            return preferAfterHidden ? segments[0].sourceRange.lowerBound : sourceRange.lowerBound
        }
        if target >= proseUTF16Length {
            return preferAfterHidden ? sourceRange.upperBound : segments[segments.count - 1].sourceRange.upperBound
        }

        var low = 0
        var high = segments.count - 1
        while low < high {
            let mid = low + (high - low) / 2
            let upper = segments[mid].proseRange.upperBound.rawValue
            let advance = preferAfterHidden ? (upper <= target) : (upper < target)
            if advance {
                low = mid + 1
            } else {
                high = mid
            }
        }

        let segment = segments[low]
        let delta = target - segment.proseRange.lowerBound.rawValue
        return segment.sourceRange.lowerBound.advanced(by: delta) ?? segment.sourceRange.upperBound
    }

    public func sourceRange(forProseRange proseSubrange: UTF16Range) -> UTF16Range {
        let clampedLower = min(proseSubrange.lowerBound.rawValue, proseUTF16Length)
        let clampedUpper = min(proseSubrange.upperBound.rawValue, proseUTF16Length)
        if clampedLower == clampedUpper {
            let offset = UTF16CodeUnitOffset(exact: clampedLower) ?? .zero
            return UTF16Range(emptyAt: sourceOffset(forProseOffset: offset, preferAfterHidden: false))
        }
        let lowerOffset = UTF16CodeUnitOffset(exact: clampedLower) ?? .zero
        let upperOffset = UTF16CodeUnitOffset(exact: clampedUpper) ?? lowerOffset
        let start = sourceOffset(forProseOffset: lowerOffset, preferAfterHidden: true)
        let end = sourceOffset(forProseOffset: upperOffset, preferAfterHidden: false)
        return UTF16Range(lowerBound: start, upperBound: end) ?? UTF16Range(emptyAt: start)
    }
}
