import Darwin
import Foundation

public struct DecodedDocument: Sendable, Equatable, Hashable {
    public let text: String
    public let metadata: DocumentMetadata

    public init(text: String, metadata: DocumentMetadata) {
        self.text = text
        self.metadata = metadata
    }
}

public enum FileCodecError: Error, Sendable, Equatable {
    case unrepresentableScalar(UInt32, encoding: TextEncoding)
}

public enum FileCodec: Sendable {
    private static let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]
    private static let utf16LEBOM: [UInt8] = [0xFF, 0xFE]
    private static let utf16BEBOM: [UInt8] = [0xFE, 0xFF]

    public static func decode(_ data: Data, posixPermissions: UInt16? = nil) -> DecodedDocument {
        let decoded = decodeBytes(data, posixPermissions: posixPermissions)
        var metadata = decoded.metadata
        metadata.lineEndingBase = LineEndingBase(text: decoded.text, profile: metadata.lineEndingProfile)
        return DecodedDocument(text: decoded.text, metadata: metadata)
    }

    private static func decodeBytes(_ data: Data, posixPermissions: UInt16?) -> DecodedDocument {
        data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)

            if bytes.count >= 3,
               bytes[0] == 0xEF,
               bytes[1] == 0xBB,
               bytes[2] == 0xBF {
                let remainder = UnsafeBufferPointer(rebasing: bytes[3...])
                if let scan = scanStrictUTF8(remainder) {
                    let text = scan.hasCR
                        ? normalizeUTF8LineEndings(remainder)
                        : String(decoding: remainder, as: UTF8.self)
                    return DecodedDocument(
                        text: text,
                        metadata: DocumentMetadata(
                            encoding: .utf8,
                            hasUTF8BOM: true,
                            lineEndingProfile: scan.profile,
                            hasTrailingNewline: scan.hasTrailingNewline,
                            posixPermissions: posixPermissions
                        )
                    )
                }
                return decodeISOLatin1Document(bytes, posixPermissions: posixPermissions)
            }

            if bytes.count >= 2,
               bytes[0] == 0xFF,
               bytes[1] == 0xFE {
                let remainder = UnsafeBufferPointer(rebasing: bytes[2...])
                if let decoded = decodeUTF16(remainder, littleEndian: true) {
                    return DecodedDocument(
                        text: decoded.text,
                        metadata: DocumentMetadata(
                            encoding: .utf16LittleEndian,
                            hasUTF8BOM: false,
                            lineEndingProfile: decoded.profile,
                            hasTrailingNewline: decoded.hasTrailingNewline,
                            posixPermissions: posixPermissions
                        )
                    )
                }
                return decodeISOLatin1Document(bytes, posixPermissions: posixPermissions)
            }

            if bytes.count >= 2,
               bytes[0] == 0xFE,
               bytes[1] == 0xFF {
                let remainder = UnsafeBufferPointer(rebasing: bytes[2...])
                if let decoded = decodeUTF16(remainder, littleEndian: false) {
                    return DecodedDocument(
                        text: decoded.text,
                        metadata: DocumentMetadata(
                            encoding: .utf16BigEndian,
                            hasUTF8BOM: false,
                            lineEndingProfile: decoded.profile,
                            hasTrailingNewline: decoded.hasTrailingNewline,
                            posixPermissions: posixPermissions
                        )
                    )
                }
                return decodeISOLatin1Document(bytes, posixPermissions: posixPermissions)
            }

            if let scan = scanStrictUTF8(bytes) {
                let text = scan.hasCR
                    ? normalizeUTF8LineEndings(bytes)
                    : String(decoding: bytes, as: UTF8.self)
                return DecodedDocument(
                    text: text,
                    metadata: DocumentMetadata(
                        encoding: .utf8,
                        hasUTF8BOM: false,
                        lineEndingProfile: scan.profile,
                        hasTrailingNewline: scan.hasTrailingNewline,
                        posixPermissions: posixPermissions
                    )
                )
            }

            return decodeISOLatin1Document(bytes, posixPermissions: posixPermissions)
        }
    }

    public static func encode(_ text: String, metadata: DocumentMetadata) throws -> Data {
        let metadata = metadata.withLineEndings(for: text)
        switch metadata.encoding {
        case .utf8:
            return encodeUTF8(text, metadata: metadata)
        case .utf16LittleEndian:
            return encodeUTF16(text, profile: metadata.lineEndingProfile, littleEndian: true)
        case .utf16BigEndian:
            return encodeUTF16(text, profile: metadata.lineEndingProfile, littleEndian: false)
        case .isoLatin1:
            return try encodeISOLatin1(text, profile: metadata.lineEndingProfile)
        }
    }

    private struct LineEndingProfileBuilder {
        private var uniformEnding: LineEnding?
        private var uniformCount: Int = 0
        private var isMixed: Bool = false
        private var mixedEndings: [LineEnding] = []

        mutating func append(_ ending: LineEnding) {
            if isMixed {
                mixedEndings.append(ending)
                return
            }
            if let current = uniformEnding {
                if current == ending {
                    uniformCount &+= 1
                } else {
                    isMixed = true
                    mixedEndings.reserveCapacity(uniformCount + 16)
                    mixedEndings.append(contentsOf: repeatElement(current, count: uniformCount))
                    mixedEndings.append(ending)
                }
            } else {
                uniformEnding = ending
                uniformCount = 1
            }
        }

        func build() -> LineEndingProfile {
            if isMixed {
                return .mixed(mixedEndings)
            }
            switch uniformEnding {
            case .none, .lf:
                return .lf
            case .crlf:
                return .crlf
            case .cr:
                return .cr
            }
        }
    }

    private struct UTF8ScanResult {
        let profile: LineEndingProfile
        let hasCR: Bool
        let hasTrailingNewline: Bool
    }

    private static func scanStrictUTF8(_ bytes: UnsafeBufferPointer<UInt8>) -> UTF8ScanResult? {
        let count = bytes.count
        if count == 0 {
            return UTF8ScanResult(profile: .lf, hasCR: false, hasTrailingNewline: false)
        }

        var profileBuilder = LineEndingProfileBuilder()
        var hasCR = false
        var i = 0

        while i < count {
            let b0 = bytes[i]
            if b0 >= 0x20 && b0 < 0x80 {
                i &+= 1
                continue
            }
            if b0 < 0x80 {
                if b0 == 0x0A {
                    profileBuilder.append(.lf)
                    i &+= 1
                } else if b0 == 0x0D {
                    hasCR = true
                    if i &+ 1 < count && bytes[i &+ 1] == 0x0A {
                        profileBuilder.append(.crlf)
                        i &+= 2
                    } else {
                        profileBuilder.append(.cr)
                        i &+= 1
                    }
                } else {
                    i &+= 1
                }
                continue
            }

            if b0 >= 0xC2 && b0 <= 0xDF {
                guard i &+ 1 < count, (bytes[i &+ 1] & 0xC0) == 0x80 else {
                    return nil
                }
                i &+= 2
            } else if b0 >= 0xE0 && b0 <= 0xEF {
                guard i &+ 2 < count else {
                    return nil
                }
                let b1 = bytes[i &+ 1]
                let b2 = bytes[i &+ 2]
                guard (b2 & 0xC0) == 0x80 else {
                    return nil
                }
                if b0 == 0xE0 {
                    guard b1 >= 0xA0 && b1 <= 0xBF else { return nil }
                } else if b0 == 0xED {
                    guard b1 >= 0x80 && b1 <= 0x9F else { return nil }
                } else {
                    guard (b1 & 0xC0) == 0x80 else { return nil }
                }
                i &+= 3
            } else if b0 >= 0xF0 && b0 <= 0xF4 {
                guard i &+ 3 < count else {
                    return nil
                }
                let b1 = bytes[i &+ 1]
                let b2 = bytes[i &+ 2]
                let b3 = bytes[i &+ 3]
                guard (b2 & 0xC0) == 0x80, (b3 & 0xC0) == 0x80 else {
                    return nil
                }
                if b0 == 0xF0 {
                    guard b1 >= 0x90 && b1 <= 0xBF else { return nil }
                } else if b0 == 0xF4 {
                    guard b1 >= 0x80 && b1 <= 0x8F else { return nil }
                } else {
                    guard (b1 & 0xC0) == 0x80 else { return nil }
                }
                i &+= 4
            } else {
                return nil
            }
        }

        let lastByte = bytes[count &- 1]
        let hasTrailingNewline = lastByte == 0x0A || lastByte == 0x0D
        return UTF8ScanResult(
            profile: profileBuilder.build(),
            hasCR: hasCR,
            hasTrailingNewline: hasTrailingNewline
        )
    }

    static func normalizingLineEndings(_ text: String) -> String {
        var text = text
        return text.withUTF8 { utf8 in
            guard let base = utf8.baseAddress, memchr(base, 0x0D, utf8.count) != nil else {
                return nil
            }
            return normalizeUTF8LineEndings(utf8)
        } ?? text
    }

    private static func normalizeUTF8LineEndings(_ bytes: UnsafeBufferPointer<UInt8>) -> String {
        let count = bytes.count
        guard let base = bytes.baseAddress, count > 0 else {
            return ""
        }
        var normalized: [UInt8] = []
        normalized.reserveCapacity(count)
        var cursor = 0

        while cursor < count {
            if let found = memchr(base.advanced(by: cursor), 0x0D, count &- cursor) {
                let crIndex = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
                if crIndex > cursor {
                    let slice = UnsafeBufferPointer(start: base.advanced(by: cursor), count: crIndex &- cursor)
                    normalized.append(contentsOf: slice)
                }
                normalized.append(0x0A)
                if crIndex &+ 1 < count && bytes[crIndex &+ 1] == 0x0A {
                    cursor = crIndex &+ 2
                } else {
                    cursor = crIndex &+ 1
                }
            } else {
                let tail = UnsafeBufferPointer(start: base.advanced(by: cursor), count: count &- cursor)
                normalized.append(contentsOf: tail)
                break
            }
        }

        return String(decoding: normalized, as: UTF8.self)
    }

    private struct DecodedPayload {
        let text: String
        let profile: LineEndingProfile
        let hasTrailingNewline: Bool
    }

    private static func decodeUTF16(
        _ payload: UnsafeBufferPointer<UInt8>,
        littleEndian: Bool
    ) -> DecodedPayload? {
        guard payload.count % 2 == 0 else {
            return nil
        }
        let unitCount = payload.count / 2
        if unitCount == 0 {
            return DecodedPayload(text: "", profile: .lf, hasTrailingNewline: false)
        }

        @inline(__always)
        func readUnit(_ index: Int) -> UInt16 {
            let offset = index &* 2
            let b0 = UInt16(payload[offset])
            let b1 = UInt16(payload[offset &+ 1])
            return littleEndian ? (b0 | (b1 << 8)) : ((b0 << 8) | b1)
        }

        var utf8Output: [UInt8] = []
        utf8Output.reserveCapacity(unitCount)
        var profileBuilder = LineEndingProfileBuilder()
        var lastWasLineBreak = false
        var u = 0

        while u < unitCount {
            let unit = readUnit(u)
            if unit == 0x000D {
                if u &+ 1 < unitCount && readUnit(u &+ 1) == 0x000A {
                    profileBuilder.append(.crlf)
                    u &+= 2
                } else {
                    profileBuilder.append(.cr)
                    u &+= 1
                }
                utf8Output.append(0x0A)
                lastWasLineBreak = true
            } else if unit == 0x000A {
                profileBuilder.append(.lf)
                utf8Output.append(0x0A)
                lastWasLineBreak = true
                u &+= 1
            } else if unit >= 0xD800 && unit <= 0xDBFF {
                guard u &+ 1 < unitCount else {
                    return nil
                }
                let low = readUnit(u &+ 1)
                guard low >= 0xDC00 && low <= 0xDFFF else {
                    return nil
                }
                let scalar = 0x10000 &+ ((UInt32(unit &- 0xD800) << 10) | UInt32(low &- 0xDC00))
                utf8Output.append(0xF0 | UInt8(scalar >> 18))
                utf8Output.append(0x80 | UInt8((scalar >> 12) & 0x3F))
                utf8Output.append(0x80 | UInt8((scalar >> 6) & 0x3F))
                utf8Output.append(0x80 | UInt8(scalar & 0x3F))
                lastWasLineBreak = false
                u &+= 2
            } else if unit >= 0xDC00 && unit <= 0xDFFF {
                return nil
            } else {
                if unit < 0x0080 {
                    utf8Output.append(UInt8(unit))
                } else if unit < 0x0800 {
                    utf8Output.append(0xC0 | UInt8(unit >> 6))
                    utf8Output.append(0x80 | UInt8(unit & 0x3F))
                } else {
                    utf8Output.append(0xE0 | UInt8(unit >> 12))
                    utf8Output.append(0x80 | UInt8((unit >> 6) & 0x3F))
                    utf8Output.append(0x80 | UInt8(unit & 0x3F))
                }
                lastWasLineBreak = false
                u &+= 1
            }
        }

        return DecodedPayload(
            text: String(decoding: utf8Output, as: UTF8.self),
            profile: profileBuilder.build(),
            hasTrailingNewline: lastWasLineBreak
        )
    }

    private static func decodeISOLatin1Document(
        _ bytes: UnsafeBufferPointer<UInt8>,
        posixPermissions: UInt16?
    ) -> DecodedDocument {
        let count = bytes.count
        if count == 0 {
            return DecodedDocument(
                text: "",
                metadata: DocumentMetadata(
                    encoding: .isoLatin1,
                    hasUTF8BOM: false,
                    lineEndingProfile: .lf,
                    hasTrailingNewline: false,
                    posixPermissions: posixPermissions
                )
            )
        }

        var utf8Output: [UInt8] = []
        utf8Output.reserveCapacity(count)
        var profileBuilder = LineEndingProfileBuilder()
        var i = 0

        while i < count {
            let b = bytes[i]
            if b == 0x0D {
                if i &+ 1 < count && bytes[i &+ 1] == 0x0A {
                    profileBuilder.append(.crlf)
                    i &+= 2
                } else {
                    profileBuilder.append(.cr)
                    i &+= 1
                }
                utf8Output.append(0x0A)
            } else if b == 0x0A {
                profileBuilder.append(.lf)
                utf8Output.append(0x0A)
                i &+= 1
            } else if b < 0x80 {
                utf8Output.append(b)
                i &+= 1
            } else {
                utf8Output.append(0xC0 | (b >> 6))
                utf8Output.append(0x80 | (b & 0x3F))
                i &+= 1
            }
        }

        let lastByte = bytes[count &- 1]
        let hasTrailingNewline = lastByte == 0x0A || lastByte == 0x0D
        return DecodedDocument(
            text: String(decoding: utf8Output, as: UTF8.self),
            metadata: DocumentMetadata(
                encoding: .isoLatin1,
                hasUTF8BOM: false,
                lineEndingProfile: profileBuilder.build(),
                hasTrailingNewline: hasTrailingNewline,
                posixPermissions: posixPermissions
            )
        )
    }

    private static func encodeUTF8(_ text: String, metadata: DocumentMetadata) -> Data {
        var mutableText = text
        return mutableText.withUTF8 { utf8 in
            let count = utf8.count
            let bomLength = metadata.hasUTF8BOM ? 3 : 0

            if metadata.lineEndingProfile == .lf {
                let containsCR: Bool
                if let base = utf8.baseAddress, count > 0 {
                    containsCR = memchr(base, 0x0D, count) != nil
                } else {
                    containsCR = false
                }
                if !containsCR {
                    var output = Data()
                    output.reserveCapacity(bomLength + count)
                    if metadata.hasUTF8BOM {
                        output.append(contentsOf: Self.utf8BOM)
                    }
                    if let base = utf8.baseAddress, count > 0 {
                        output.append(base, count: count)
                    }
                    return output
                }
            }

            var output = Data()
            let extraCapacity = metadata.lineEndingProfile == .crlf ? (count / 16) : 0
            output.reserveCapacity(bomLength + count + extraCapacity)
            if metadata.hasUTF8BOM {
                output.append(contentsOf: Self.utf8BOM)
            }
            guard let base = utf8.baseAddress, count > 0 else {
                return output
            }

            var lineIndex = 0
            var i = 0
            var segmentStart = 0

            while i < count {
                let b = utf8[i]
                if b == 0x0A || b == 0x0D {
                    if i > segmentStart {
                        output.append(base.advanced(by: segmentStart), count: i &- segmentStart)
                    }
                    let ending = metadata.lineEndingProfile.ending(forLineAt: lineIndex)
                    lineIndex &+= 1
                    appendASCIIEnding(ending, to: &output)
                    if b == 0x0D && i &+ 1 < count && utf8[i &+ 1] == 0x0A {
                        i &+= 2
                    } else {
                        i &+= 1
                    }
                    segmentStart = i
                } else {
                    i &+= 1
                }
            }

            if segmentStart < count {
                output.append(base.advanced(by: segmentStart), count: count &- segmentStart)
            }
            return output
        }
    }

    private static func encodeUTF16(
        _ text: String,
        profile: LineEndingProfile,
        littleEndian: Bool
    ) -> Data {
        var output = Data()
        output.reserveCapacity(2 + text.utf16.count * 2)
        output.append(contentsOf: littleEndian ? Self.utf16LEBOM : Self.utf16BEBOM)

        @inline(__always)
        func appendUnit(_ unit: UInt16) {
            if littleEndian {
                output.append(UInt8(unit & 0xFF))
                output.append(UInt8(unit >> 8))
            } else {
                output.append(UInt8(unit >> 8))
                output.append(UInt8(unit & 0xFF))
            }
        }

        let scalars = text.unicodeScalars
        var index = scalars.startIndex
        let end = scalars.endIndex
        var lineIndex = 0

        while index < end {
            let scalar = scalars[index]
            if scalar.value == 0x0D || scalar.value == 0x0A {
                let next = scalars.index(after: index)
                if scalar.value == 0x0D && next < end && scalars[next].value == 0x0A {
                    index = scalars.index(after: next)
                } else {
                    index = next
                }
                let ending = profile.ending(forLineAt: lineIndex)
                lineIndex &+= 1
                switch ending {
                case .lf:
                    appendUnit(0x000A)
                case .crlf:
                    appendUnit(0x000D)
                    appendUnit(0x000A)
                case .cr:
                    appendUnit(0x000D)
                }
            } else {
                for unit in scalar.utf16 {
                    appendUnit(unit)
                }
                index = scalars.index(after: index)
            }
        }

        return output
    }

    private static func encodeISOLatin1(_ text: String, profile: LineEndingProfile) throws -> Data {
        var output = Data()
        output.reserveCapacity(text.utf8.count)

        let scalars = text.unicodeScalars
        var index = scalars.startIndex
        let end = scalars.endIndex
        var lineIndex = 0

        while index < end {
            let scalar = scalars[index]
            if scalar.value == 0x0D || scalar.value == 0x0A {
                let next = scalars.index(after: index)
                if scalar.value == 0x0D && next < end && scalars[next].value == 0x0A {
                    index = scalars.index(after: next)
                } else {
                    index = next
                }
                let ending = profile.ending(forLineAt: lineIndex)
                lineIndex &+= 1
                appendASCIIEnding(ending, to: &output)
            } else if scalar.value <= 0xFF {
                output.append(UInt8(scalar.value))
                index = scalars.index(after: index)
            } else {
                throw FileCodecError.unrepresentableScalar(scalar.value, encoding: .isoLatin1)
            }
        }

        return output
    }

    @inline(__always)
    private static func appendASCIIEnding(_ ending: LineEnding, to output: inout Data) {
        switch ending {
        case .lf:
            output.append(0x0A)
        case .crlf:
            output.append(0x0D)
            output.append(0x0A)
        case .cr:
            output.append(0x0D)
        }
    }
}
