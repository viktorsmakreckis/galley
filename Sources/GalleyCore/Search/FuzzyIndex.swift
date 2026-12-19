import Foundation

public struct FuzzyIndex: Sendable {
    internal struct Entry: Sendable {
        let byteStart: UInt32
        let byteLength: UInt32
        let basenameRelativeOffset: UInt32
    }

    internal static let boundaryKindMask: UInt8 = 0x07
    internal static let basenameFlagBit: UInt8 = 0x08

    internal static let boundaryNone: UInt8 = 0
    internal static let boundaryPathSeparator: UInt8 = 1
    internal static let boundaryWordSeparator: UInt8 = 2
    internal static let boundaryCamelCase: UInt8 = 3
    internal static let boundaryAlphanumeric: UInt8 = 4
    internal static let boundaryDotSeparator: UInt8 = 5

    internal static let asciiMaskLUT: [UInt64] = {
        var table = [UInt64](repeating: UInt64(1) << 63, count: 256)
        for offset in 0..<26 {
            let bit = UInt64(1) << UInt64(offset)
            table[97 + offset] = bit
            table[65 + offset] = bit
        }
        for offset in 0..<10 {
            table[48 + offset] = UInt64(1) << UInt64(26 + offset)
        }
        let punctuation: [UInt8] = [
            47, 46, 45, 95, 32, 92, 58, 64, 43,
            35, 36, 37, 38, 40, 41, 91, 93, 123,
            125, 126, 33, 61, 44, 59, 39, 34, 42
        ]
        for (slot, byte) in punctuation.enumerated() {
            table[Int(byte)] = UInt64(1) << UInt64(36 + slot)
        }
        return table
    }()

    internal let rawBytes: [UInt8]
    internal let lowerBytes: [UInt8]
    internal let positionFlags: [UInt8]
    internal let asciiMasks: [UInt64]
    internal let entries: [Entry]
    internal let paths: [String]
    internal let maxPathByteLength: Int

    public init(paths: [String]) {
        self.paths = paths
        let pathCount = paths.count
        if pathCount == 0 {
            self.rawBytes = []
            self.lowerBytes = []
            self.positionFlags = []
            self.asciiMasks = []
            self.entries = []
            self.maxPathByteLength = 0
            return
        }

        var totalBytes = 0
        var maxLength = 0
        for path in paths {
            let length = path.utf8.count
            totalBytes += length
            if length > maxLength {
                maxLength = length
            }
        }
        precondition(totalBytes <= Int(UInt32.max), "FuzzyIndex exceeds UInt32 byte offset capacity")

        var lowerStorage: [UInt8] = []
        var flagsStorage: [UInt8] = []
        var masksStorage: [UInt64] = []
        var entriesStorage: [Entry] = []

        let rawStorage = [UInt8](unsafeUninitializedCapacity: totalBytes) { rawBuf, rawCount in
            lowerStorage = [UInt8](unsafeUninitializedCapacity: totalBytes) { lowerBuf, lowerCount in
                flagsStorage = [UInt8](unsafeUninitializedCapacity: totalBytes) { flagsBuf, flagsCount in
                    masksStorage = [UInt64](unsafeUninitializedCapacity: pathCount) { masksBuf, masksCount in
                        entriesStorage = [Entry](unsafeUninitializedCapacity: pathCount) { entriesBuf, entriesCount in
                            Self.asciiMaskLUT.withUnsafeBufferPointer { lutBuf in
                                let lut = lutBuf.baseAddress!
                                let rawBase = rawBuf.baseAddress
                                let lowerBase = lowerBuf.baseAddress
                                let flagsBase = flagsBuf.baseAddress
                                let masksBase = masksBuf.baseAddress!
                                let entriesBase = entriesBuf.baseAddress!

                                var cursor = 0
                                for index in 0..<pathCount {
                                    let path = paths[index]
                                    let utf8 = path.utf8
                                    let length = utf8.count
                                    let start = cursor

                                    var mask: UInt64 = 0
                                    var basenameRel = 0

                                    if length > 0, let rawDst = rawBase, let lowerDst = lowerBase, let flagsDst = flagsBase {
                                        let rawOut = rawDst + start
                                        let lowerOut = lowerDst + start
                                        let flagsOut = flagsDst + start

                                        let wroteContiguous: Bool = utf8.withContiguousStorageIfAvailable { srcBuf in
                                            let src = srcBuf.baseAddress!
                                            (mask, basenameRel) = Self.populateEntryBuffers(
                                                src: src,
                                                rawOut: rawOut,
                                                lowerOut: lowerOut,
                                                flagsOut: flagsOut,
                                                length: length,
                                                lut: lut
                                            )
                                            return true
                                        } ?? false

                                        if !wroteContiguous {
                                            var i = 0
                                            for b in utf8 {
                                                rawOut[i] = b
                                                i &+= 1
                                            }
                                            (mask, basenameRel) = Self.populateEntryBuffers(
                                                src: rawOut,
                                                rawOut: rawOut,
                                                lowerOut: lowerOut,
                                                flagsOut: flagsOut,
                                                length: length,
                                                lut: lut
                                            )
                                        }
                                    }

                                    masksBase.advanced(by: index).initialize(to: mask)
                                    entriesBase.advanced(by: index).initialize(
                                        to: Entry(
                                            byteStart: UInt32(start),
                                            byteLength: UInt32(length),
                                            basenameRelativeOffset: UInt32(basenameRel)
                                        )
                                    )
                                    cursor &+= length
                                }
                            }
                            entriesCount = pathCount
                        }
                        masksCount = pathCount
                    }
                    flagsCount = totalBytes
                }
                lowerCount = totalBytes
            }
            rawCount = totalBytes
        }

        self.rawBytes = rawStorage
        self.lowerBytes = lowerStorage
        self.positionFlags = flagsStorage
        self.asciiMasks = masksStorage
        self.entries = entriesStorage
        self.maxPathByteLength = maxLength
    }

    public var count: Int {
        entries.count
    }

    public var isEmpty: Bool {
        entries.isEmpty
    }

    public func path(at index: Int) -> String {
        paths[index]
    }

    public func basenameByteOffset(at index: Int) -> UTF8ByteOffset {
        UTF8ByteOffset(entries[index].basenameRelativeOffset)
    }

    public func asciiMask(at index: Int) -> UInt64 {
        asciiMasks[index]
    }

    public static func asciiMask(for bytes: some Sequence<UInt8>) -> UInt64 {
        asciiMaskLUT.withUnsafeBufferPointer { lutBuf in
            let lut = lutBuf.baseAddress!
            if let fastMask = bytes.withContiguousStorageIfAvailable({ buf -> UInt64 in
                guard let base = buf.baseAddress else { return 0 }
                var mask: UInt64 = 0
                for i in 0..<buf.count {
                    mask |= lut[Int(base[i])]
                }
                return mask
            }) {
                return fastMask
            }
            var mask: UInt64 = 0
            for byte in bytes {
                mask |= lut[Int(byte)]
            }
            return mask
        }
    }

    @inline(__always)
    private static func populateEntryBuffers(
        src: UnsafePointer<UInt8>,
        rawOut: UnsafeMutablePointer<UInt8>,
        lowerOut: UnsafeMutablePointer<UInt8>,
        flagsOut: UnsafeMutablePointer<UInt8>,
        length: Int,
        lut: UnsafePointer<UInt64>
    ) -> (mask: UInt64, basenameRel: Int) {
        var mask: UInt64 = 0
        var lastSlash = -1
        var prevByte: UInt8 = 0
        var currByte = src[0]
        for i in 0..<length {
            let hasNext = i &+ 1 < length
            let nextByte: UInt8 = hasNext ? src[i &+ 1] : 0
            rawOut[i] = currByte
            lowerOut[i] = asciiLower(currByte)
            mask |= lut[Int(currByte)]
            if currByte == 47 {
                lastSlash = i
            }
            flagsOut[i] = classifyBoundary(
                index: i,
                prev: prevByte,
                curr: currByte,
                next: nextByte,
                hasNext: hasNext
            )
            prevByte = currByte
            currByte = nextByte
        }
        let basenameRel = lastSlash >= 0 ? (lastSlash &+ 1) : 0
        var j = basenameRel
        while j < length {
            flagsOut[j] |= basenameFlagBit
            j &+= 1
        }
        return (mask, basenameRel)
    }

    @inline(__always)
    internal static func asciiLower(_ byte: UInt8) -> UInt8 {
        (byte >= 65 && byte <= 90) ? (byte | 0x20) : byte
    }

    @inline(__always)
    internal static func isASCIIUpper(_ byte: UInt8) -> Bool {
        byte >= 65 && byte <= 90
    }

    @inline(__always)
    internal static func isASCIILower(_ byte: UInt8) -> Bool {
        byte >= 97 && byte <= 122
    }

    @inline(__always)
    internal static func isASCIIDigit(_ byte: UInt8) -> Bool {
        byte >= 48 && byte <= 57
    }

    @inline(__always)
    internal static func classifyBoundary(
        index: Int,
        prev: UInt8,
        curr: UInt8,
        next: UInt8,
        hasNext: Bool
    ) -> UInt8 {
        if index == 0 {
            return boundaryPathSeparator
        }
        if prev == 47 || prev == 92 {
            return boundaryPathSeparator
        }
        if prev == 45 || prev == 95 || prev == 32 {
            return boundaryWordSeparator
        }
        if prev == 46 {
            return boundaryDotSeparator
        }
        if isASCIIUpper(curr) {
            if isASCIILower(prev) {
                return boundaryCamelCase
            }
            if isASCIIUpper(prev) && hasNext && isASCIILower(next) {
                return boundaryCamelCase
            }
            if isASCIIDigit(prev) {
                return boundaryAlphanumeric
            }
            return boundaryNone
        }
        if isASCIILower(curr) {
            if isASCIIDigit(prev) {
                return boundaryAlphanumeric
            }
            return boundaryNone
        }
        if isASCIIDigit(curr) {
            if isASCIILower(prev) || isASCIIUpper(prev) {
                return boundaryAlphanumeric
            }
            return boundaryNone
        }
        return boundaryNone
    }

    internal static func buildSinglePathBuffers(
        for path: String
    ) -> (raw: [UInt8], lower: [UInt8], flags: [UInt8], basenameOffset: Int) {
        let raw = Array(path.utf8)
        let length = raw.count
        if length == 0 {
            return ([], [], [], 0)
        }
        var lower = [UInt8](repeating: 0, count: length)
        var flags = [UInt8](repeating: 0, count: length)
        var lastSlash = -1
        var prev: UInt8 = 0
        for i in 0..<length {
            let b = raw[i]
            lower[i] = asciiLower(b)
            if b == 47 {
                lastSlash = i
            }
            let hasNext = i + 1 < length
            let next: UInt8 = hasNext ? raw[i + 1] : 0
            flags[i] = classifyBoundary(
                index: i,
                prev: prev,
                curr: b,
                next: next,
                hasNext: hasNext
            )
            prev = b
        }
        let basenameRel = lastSlash >= 0 ? (lastSlash + 1) : 0
        for j in basenameRel..<length {
            flags[j] |= basenameFlagBit
        }
        return (raw, lower, flags, basenameRel)
    }
}
