internal struct ViewportUTF16Mapper {
    let viewportUTF8Range: UTF8ByteRange
    let viewportUTF16Range: UTF16Range
    let viewportBytes: [UInt8]

    private let engine: DualGrammarEngine
    private let baseUTF8: Int
    private let endUTF8: Int
    private let baseUTF16: Int
    private let isASCII: Bool
    private let relativeUTF16Offsets: [UInt32]

    init(engine: DualGrammarEngine, requestedViewport: UTF8ByteRange?) {
        self.engine = engine
        let buffer = engine.buffer
        let alignedRange = Self.alignViewport(requestedViewport ?? buffer.fullRange, in: buffer)
        self.viewportUTF8Range = alignedRange
        self.baseUTF8 = alignedRange.lowerBound.rawValue
        self.endUTF8 = alignedRange.upperBound.rawValue

        let startUTF16 = engine.bridge.utf16Offset(for: alignedRange.lowerBound, in: buffer) ?? .zero
        let endUTF16 = engine.bridge.utf16Offset(for: alignedRange.upperBound, in: buffer) ?? startUTF16
        self.viewportUTF16Range = UTF16Range(lowerBound: startUTF16, upperBound: endUTF16)
            ?? UTF16Range(emptyAt: startUTF16)
        self.baseUTF16 = self.viewportUTF16Range.lowerBound.rawValue

        let bytes = buffer.bytes(in: alignedRange) ?? []
        self.viewportBytes = bytes

        let utf16Length = self.viewportUTF16Range.length
        if utf16Length == bytes.count {
            self.isASCII = true
            self.relativeUTF16Offsets = []
        } else {
            self.isASCII = false
            self.relativeUTF16Offsets = Self.buildRelativeUTF16Table(for: bytes)
        }
    }

    @inline(__always)
    func utf16Offset(forByte byteOffset: Int) -> UTF16CodeUnitOffset? {
        if byteOffset >= baseUTF8 && byteOffset <= endUTF8 {
            let relative = byteOffset - baseUTF8
            let rawUTF16 = isASCII
                ? (baseUTF16 + relative)
                : (baseUTF16 + Int(relativeUTF16Offsets[relative]))
            return UTF16CodeUnitOffset(exact: rawUTF16)
        }
        guard let typed = UTF8ByteOffset(exact: byteOffset) else {
            return nil
        }
        return engine.bridge.utf16Offset(for: typed, in: engine.buffer)
    }

    @inline(__always)
    func utf16Range(forByteStart startByte: Int, end endByte: Int) -> UTF16Range? {
        guard startByte <= endByte,
              let start = utf16Offset(forByte: startByte),
              let end = utf16Offset(forByte: endByte)
        else {
            return nil
        }
        return UTF16Range(lowerBound: start, upperBound: end)
    }

    @inline(__always)
    func byte(at absoluteByte: Int) -> UInt8? {
        if absoluteByte >= baseUTF8 && absoluteByte < endUTF8 {
            return viewportBytes[absoluteByte - baseUTF8]
        }
        guard let offset = UTF8ByteOffset(exact: absoluteByte) else {
            return nil
        }
        return engine.buffer.byte(at: offset)
    }

    func sliceBytes(startByte: Int, endByte: Int) -> ArraySlice<UInt8>? {
        guard startByte <= endByte else {
            return nil
        }
        if startByte >= baseUTF8 && endByte <= endUTF8 {
            return viewportBytes[(startByte - baseUTF8)..<(endByte - baseUTF8)]
        }
        guard let lower = UTF8ByteOffset(exact: startByte),
              let upper = UTF8ByteOffset(exact: endByte),
              let range = UTF8ByteRange(lowerBound: lower, upperBound: upper),
              let copied = engine.buffer.bytes(in: range)
        else {
            return nil
        }
        return copied[...]
    }

    func string(startByte: Int, endByte: Int) -> String {
        guard startByte < endByte, let slice = sliceBytes(startByte: startByte, endByte: endByte) else {
            return ""
        }
        return String(decoding: slice, as: UTF8.self)
    }

    func intersectsViewport(startByte: Int, endByte: Int) -> Bool {
        if viewportBytes.isEmpty {
            return false
        }
        return endByte > baseUTF8 && startByte < endUTF8
    }

    @inline(__always)
    func clipToViewport(startByte: Int, endByte: Int) -> Range<Int>? {
        let clampedStart = max(startByte, baseUTF8)
        let clampedEnd = min(endByte, endUTF8)
        guard clampedStart < clampedEnd else {
            return nil
        }
        return clampedStart..<clampedEnd
    }

    private static func alignViewport(_ requested: UTF8ByteRange, in buffer: UTF8GapBuffer) -> UTF8ByteRange {
        let totalBytes = buffer.byteCount
        var lower = min(requested.lowerBound.rawValue, totalBytes)
        var upper = min(max(lower, requested.upperBound.rawValue), totalBytes)

        while lower > 0,
              let offset = UTF8ByteOffset(exact: lower),
              let byte = buffer.byte(at: offset),
              (byte & 0xC0) == 0x80
        {
            lower -= 1
        }

        while upper < totalBytes,
              let offset = UTF8ByteOffset(exact: upper),
              let byte = buffer.byte(at: offset),
              (byte & 0xC0) == 0x80
        {
            upper += 1
        }

        let lowerOffset = UTF8ByteOffset(exact: lower) ?? .zero
        let upperOffset = UTF8ByteOffset(exact: upper) ?? lowerOffset
        return UTF8ByteRange(lowerBound: lowerOffset, upperBound: upperOffset)
            ?? UTF8ByteRange(emptyAt: lowerOffset)
    }

    private static func buildRelativeUTF16Table(for bytes: [UInt8]) -> [UInt32] {
        let count = bytes.count
        return Array<UInt32>(unsafeUninitializedCapacity: count + 1) { destination, initializedCount in
            guard let destBase = destination.baseAddress else {
                initializedCount = 0
                return
            }
            bytes.withUnsafeBufferPointer { source in
                guard let srcBase = source.baseAddress else {
                    destBase[0] = 0
                    initializedCount = 1
                    return
                }
                var utf16: UInt32 = 0
                var index = 0
                while index < count {
                    destBase[index] = utf16
                    let byte = srcBase[index]
                    if byte < 0x80 {
                        utf16 &+= 1
                    } else if (byte & 0xC0) != 0x80 {
                        utf16 &+= (byte >= 0xF0 ? 2 : 1)
                    }
                    index += 1
                }
                destBase[count] = utf16
                initializedCount = count + 1
            }
        }
    }
}
