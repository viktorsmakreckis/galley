public struct RangeHash128: Sendable, Equatable, Hashable {
    public let high: UInt64
    public let low: UInt64

    public init(high: UInt64, low: UInt64) {
        self.high = high
        self.low = low
    }
}

/// A mutable UTF-8 byte buffer using a movable gap for amortized O(1) localized edits
/// and zero-copy two-segment reads.
public struct UTF8GapBuffer: Sendable, Equatable {
    private static let minimumGrowthGap = 1024
    private static let maximumGrowthGap = 65_536

    private var storage: [UInt8]
    private var gapStart: Int
    private var gapEnd: Int

    public init() {
        self.storage = []
        self.gapStart = 0
        self.gapEnd = 0
    }

    public init(utf8Bytes: [UInt8]) {
        self.storage = utf8Bytes
        self.gapStart = utf8Bytes.count
        self.gapEnd = utf8Bytes.count
    }

    public init(_ string: String) {
        self.init(utf8Bytes: Array(string.utf8))
    }

    public var byteCount: Int {
        storage.count - (gapEnd - gapStart)
    }

    public var isEmpty: Bool {
        byteCount == 0
    }

    public var fullRange: UTF8ByteRange {
        guard let range = UTF8ByteRange(location: .zero, length: byteCount) else {
            return .zero
        }
        return range
    }

    public func byte(at offset: UTF8ByteOffset) -> UInt8? {
        let index = offset.rawValue
        guard index < byteCount else {
            return nil
        }
        if index < gapStart {
            return storage[index]
        }
        return storage[index + (gapEnd - gapStart)]
    }

    public func bytes(in range: UTF8ByteRange) -> [UInt8]? {
        guard range.upperBound.rawValue <= byteCount else {
            return nil
        }
        let length = range.length
        if length == 0 {
            return []
        }
        return Array<UInt8>(unsafeUninitializedCapacity: length) { destination, initializedCount in
            let written = copySlices(in: range, into: destination.baseAddress!)
            initializedCount = written
        }
    }

    @discardableResult
    public func copyBytes(in range: UTF8ByteRange, into destination: inout [UInt8]) -> Bool {
        guard range.upperBound.rawValue <= byteCount else {
            return false
        }
        destination.removeAll(keepingCapacity: true)
        if range.isEmpty {
            return true
        }
        destination.reserveCapacity(range.length)
        _ = withRangeSegments(range) { first, second in
            if !first.isEmpty {
                destination.append(contentsOf: first)
            }
            if !second.isEmpty {
                destination.append(contentsOf: second)
            }
        }
        return true
    }

    public func string(in range: UTF8ByteRange) -> String? {
        guard range.upperBound.rawValue <= byteCount else {
            return nil
        }
        let length = range.length
        if length == 0 {
            return ""
        }
        return withRangeSegments(range) { first, second in
            if second.isEmpty {
                return String(decoding: first, as: UTF8.self)
            }
            if first.isEmpty {
                return String(decoding: second, as: UTF8.self)
            }
            let combined = Array<UInt8>(unsafeUninitializedCapacity: length) { destination, initializedCount in
                let base = destination.baseAddress!
                if let firstBase = first.baseAddress {
                    UnsafeMutableRawPointer(base).copyMemory(from: firstBase, byteCount: first.count)
                }
                if let secondBase = second.baseAddress {
                    UnsafeMutableRawPointer(base.advanced(by: first.count))
                        .copyMemory(from: secondBase, byteCount: second.count)
                }
                initializedCount = length
            }
            return combined.withUnsafeBufferPointer { String(decoding: $0, as: UTF8.self) }
        }
    }

    public func fullString() -> String {
        string(in: fullRange) ?? ""
    }

    @discardableResult
    public mutating func replaceBytes(in range: UTF8ByteRange, with replacement: [UInt8]) -> Bool {
        replacement.withUnsafeBufferPointer { buffer in
            replaceBytes(in: range, with: buffer)
        }
    }

    @discardableResult
    public mutating func replaceBytes(in range: UTF8ByteRange, with replacement: UnsafeBufferPointer<UInt8>) -> Bool {
        let start = range.lowerBound.rawValue
        let end = range.upperBound.rawValue
        guard end <= byteCount else {
            return false
        }

        let oldLength = end - start
        let newLength = replacement.count

        moveGap(to: start)
        gapEnd += oldLength
        ensureGapCapacity(newLength)

        if newLength > 0, let sourceBase = replacement.baseAddress {
            storage.withUnsafeMutableBufferPointer { destination in
                if let destinationBase = destination.baseAddress {
                    UnsafeMutableRawPointer(destinationBase.advanced(by: gapStart))
                        .copyMemory(from: sourceBase, byteCount: newLength)
                }
            }
            gapStart += newLength
        }

        return true
    }

    @discardableResult
    public mutating func replaceBytes(in range: UTF8ByteRange, withUTF8Of string: String) -> Bool {
        var mutableCopy = string
        let handled = mutableCopy.withUTF8 { buffer in
            replaceBytes(in: range, with: buffer)
        }
        return handled
    }

    public func equalsBytes(in range: UTF8ByteRange, to expected: [UInt8]) -> Bool {
        expected.withUnsafeBufferPointer { buffer in
            equalsBytes(in: range, to: buffer)
        }
    }

    public func equalsBytes(in range: UTF8ByteRange, to expected: UnsafeBufferPointer<UInt8>) -> Bool {
        guard range.upperBound.rawValue <= byteCount, range.length == expected.count else {
            return false
        }
        if expected.isEmpty {
            return true
        }
        guard let expectedBase = expected.baseAddress else {
            return false
        }
        return withRangeSegments(range) { first, second in
            if !first.isEmpty {
                guard let firstBase = first.baseAddress,
                      Self.bytesEqual(firstBase, expectedBase, count: first.count)
                else {
                    return false
                }
            }
            if !second.isEmpty {
                guard let secondBase = second.baseAddress,
                      Self.bytesEqual(secondBase, expectedBase.advanced(by: first.count), count: second.count)
                else {
                    return false
                }
            }
            return true
        } ?? false
    }

    /// Computes a gap-position-independent 128-bit hash over `range` without copying bytes.
    public func hash128(in range: UTF8ByteRange) -> RangeHash128? {
        guard range.upperBound.rawValue <= byteCount else {
            return nil
        }
        let totalLength = UInt64(range.length)
        var h1: UInt64 = 0x9E37_79B9_7F4A_7C15 ^ totalLength
        var h2: UInt64 = 0xBF58_476D_1CE4_E5B9 ^ (totalLength &* 0x94D0_49BB_1331_11EB)

        withRangeSegments(range) { first, second in
            var pendingWord: UInt64 = 0
            var pendingBytes = 0

            @inline(__always)
            func mixWord(_ word: UInt64) {
                var k1 = word &* 0x87C3_7B91_1142_53D5
                k1 = (k1 << 31) | (k1 >> 33)
                k1 &*= 0x4CF5_AD43_2745_937F
                h1 ^= k1
                h1 = ((h1 << 27) | (h1 >> 37)) &* 5 &+ 0x52DC_E729

                var k2 = word &* 0x4CF5_AD43_2745_937F
                k2 = (k2 << 33) | (k2 >> 31)
                k2 &*= 0x87C3_7B91_1142_53D5
                h2 ^= k2
                h2 = ((h2 << 31) | (h2 >> 33)) &* 5 &+ 0x3849_5AB5
            }

            @inline(__always)
            func feed(_ segment: UnsafeBufferPointer<UInt8>) {
                guard let base = segment.baseAddress, !segment.isEmpty else {
                    return
                }
                var offset = 0
                let count = segment.count

                if pendingBytes > 0 {
                    while pendingBytes < 8 && offset < count {
                        pendingWord |= UInt64(base[offset]) << (pendingBytes * 8)
                        pendingBytes += 1
                        offset += 1
                    }
                    if pendingBytes == 8 {
                        mixWord(pendingWord)
                        pendingWord = 0
                        pendingBytes = 0
                    }
                }

                let rawBase = UnsafeRawPointer(base)
                while offset + 8 <= count {
                    let word = rawBase.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
                    mixWord(word)
                    offset += 8
                }

                while offset < count {
                    pendingWord |= UInt64(base[offset]) << (pendingBytes * 8)
                    pendingBytes += 1
                    offset += 1
                }
            }

            feed(first)
            feed(second)

            if pendingBytes > 0 {
                mixWord(pendingWord ^ (UInt64(pendingBytes) << 56))
            }
        }

        h1 ^= totalLength
        h2 ^= totalLength
        h1 &+= h2
        h2 &+= h1
        h1 = Self.fmix64(h1)
        h2 = Self.fmix64(h2)
        h1 &+= h2
        h2 &+= h1

        return RangeHash128(high: h1, low: h2)
    }

    /// Exposes the contiguous prefix and suffix byte slices around the internal gap without copying.
    public func withSegments<R>(
        _ body: (UnsafeBufferPointer<UInt8>, UnsafeBufferPointer<UInt8>) throws -> R
    ) rethrows -> R {
        try storage.withUnsafeBufferPointer { buffer in
            let prefix = UnsafeBufferPointer(start: buffer.baseAddress, count: gapStart)
            let suffixCount = buffer.count - gapEnd
            let suffix = UnsafeBufferPointer(
                start: suffixCount > 0 ? buffer.baseAddress?.advanced(by: gapEnd) : nil,
                count: suffixCount
            )
            return try body(prefix, suffix)
        }
    }

    internal func withRangeSegments<R>(
        _ range: UTF8ByteRange,
        _ body: (UnsafeBufferPointer<UInt8>, UnsafeBufferPointer<UInt8>) throws -> R
    ) rethrows -> R? {
        let start = range.lowerBound.rawValue
        let end = range.upperBound.rawValue
        guard end <= byteCount else {
            return nil
        }
        return try withSegments { prefix, suffix in
            let prefixStart = min(start, prefix.count)
            let prefixEnd = min(end, prefix.count)
            let firstCount = prefixEnd - prefixStart
            let first = UnsafeBufferPointer(
                start: firstCount > 0 ? prefix.baseAddress?.advanced(by: prefixStart) : nil,
                count: firstCount
            )

            let suffixStart = max(0, start - prefix.count)
            let suffixEnd = max(0, end - prefix.count)
            let secondCount = suffixEnd - suffixStart
            let second = UnsafeBufferPointer(
                start: secondCount > 0 ? suffix.baseAddress?.advanced(by: suffixStart) : nil,
                count: secondCount
            )

            return try body(first, second)
        }
    }

    public static func == (lhs: UTF8GapBuffer, rhs: UTF8GapBuffer) -> Bool {
        guard lhs.byteCount == rhs.byteCount else {
            return false
        }
        if lhs.isEmpty {
            return true
        }
        return lhs.withSegments { lhsPrefix, lhsSuffix in
            rhs.withSegments { rhsPrefix, rhsSuffix in
                var lSeg = 0
                var lOff = 0
                var rSeg = 0
                var rOff = 0
                var remaining = lhs.byteCount

                while remaining > 0 {
                    let lBuf = lSeg == 0 ? lhsPrefix : lhsSuffix
                    let rBuf = rSeg == 0 ? rhsPrefix : rhsSuffix
                    let lAvail = lBuf.count - lOff
                    if lAvail == 0 {
                        lSeg += 1
                        lOff = 0
                        continue
                    }
                    let rAvail = rBuf.count - rOff
                    if rAvail == 0 {
                        rSeg += 1
                        rOff = 0
                        continue
                    }
                    let step = min(lAvail, rAvail)
                    guard let lBase = lBuf.baseAddress,
                          let rBase = rBuf.baseAddress,
                          bytesEqual(lBase.advanced(by: lOff), rBase.advanced(by: rOff), count: step)
                    else {
                        return false
                    }
                    lOff += step
                    rOff += step
                    remaining -= step
                }
                return true
            }
        }
    }

    private func copySlices(in range: UTF8ByteRange, into destination: UnsafeMutablePointer<UInt8>) -> Int {
        var written = 0
        _ = withRangeSegments(range) { first, second in
            if let firstBase = first.baseAddress, !first.isEmpty {
                UnsafeMutableRawPointer(destination).copyMemory(from: firstBase, byteCount: first.count)
                written += first.count
            }
            if let secondBase = second.baseAddress, !second.isEmpty {
                UnsafeMutableRawPointer(destination.advanced(by: written))
                    .copyMemory(from: secondBase, byteCount: second.count)
                written += second.count
            }
        }
        return written
    }

    private mutating func moveGap(to destination: Int) {
        if destination == gapStart {
            return
        }
        let gapLength = gapEnd - gapStart
        if gapLength == 0 {
            gapStart = destination
            gapEnd = destination
            return
        }

        storage.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else {
                return
            }
            let rawBase = UnsafeMutableRawPointer(base)
            if destination < gapStart {
                let moveCount = gapStart - destination
                rawBase.advanced(by: destination + gapLength)
                    .copyMemory(from: rawBase.advanced(by: destination), byteCount: moveCount)
            } else {
                let moveCount = destination - gapStart
                rawBase.advanced(by: gapStart)
                    .copyMemory(from: rawBase.advanced(by: gapEnd), byteCount: moveCount)
            }
        }

        gapStart = destination
        gapEnd = destination + gapLength
    }

    private mutating func ensureGapCapacity(_ required: Int) {
        let currentGap = gapEnd - gapStart
        if currentGap >= required {
            return
        }

        let suffixCount = storage.count - gapEnd
        let proportionalGap = min(max(byteCount / 4, Self.minimumGrowthGap), Self.maximumGrowthGap)
        let newGap = max(required + Self.minimumGrowthGap, max(required * 2, proportionalGap))
        let newTotalCount = gapStart + newGap + suffixCount

        let newStorage = Array<UInt8>(unsafeUninitializedCapacity: newTotalCount) { destination, initializedCount in
            guard let destBase = destination.baseAddress else {
                initializedCount = 0
                return
            }
            let destRaw = UnsafeMutableRawPointer(destBase)
            storage.withUnsafeBufferPointer { source in
                if let sourceBase = source.baseAddress {
                    if gapStart > 0 {
                        destRaw.copyMemory(from: sourceBase, byteCount: gapStart)
                    }
                    if suffixCount > 0 {
                        destRaw.advanced(by: gapStart + newGap)
                            .copyMemory(from: sourceBase.advanced(by: gapEnd), byteCount: suffixCount)
                    }
                }
            }
            initializedCount = newTotalCount
        }

        storage = newStorage
        gapEnd = gapStart + newGap
    }

    @inline(__always)
    private static func fmix64(_ value: UInt64) -> UInt64 {
        var k = value
        k ^= k >> 33
        k &*= 0xFF51_AFD7_ED55_8CCD
        k ^= k >> 33
        k &*= 0xC4CE_B9FE_1A85_EC53
        k ^= k >> 33
        return k
    }

    @inline(__always)
    private static func bytesEqual(
        _ lhs: UnsafePointer<UInt8>,
        _ rhs: UnsafePointer<UInt8>,
        count: Int
    ) -> Bool {
        var offset = 0
        let lhsRaw = UnsafeRawPointer(lhs)
        let rhsRaw = UnsafeRawPointer(rhs)
        while offset + 8 <= count {
            if lhsRaw.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
                != rhsRaw.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
            {
                return false
            }
            offset += 8
        }
        while offset < count {
            if lhs[offset] != rhs[offset] {
                return false
            }
            offset += 1
        }
        return true
    }
}
