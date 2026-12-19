import Foundation

public struct UTF8ByteOffset: Sendable, Equatable, Hashable, Comparable, Codable, CustomStringConvertible {
    public let rawValue: Int

    public static let zero = UTF8ByteOffset(unchecked: 0)

    private init(unchecked rawValue: Int) {
        self.rawValue = rawValue
    }

    public init?(exact value: Int) {
        guard value >= 0 else {
            return nil
        }
        self.rawValue = value
    }

    public init(_ value: UInt32) {
        self.rawValue = Int(value)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(Int.self)
        guard value >= 0 else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "UTF8ByteOffset must be non-negative, got \(value)"
            )
        }
        self.rawValue = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var uint32Value: UInt32? {
        UInt32(exactly: rawValue)
    }

    public func advanced(by delta: Int) -> UTF8ByteOffset? {
        let (value, overflow) = rawValue.addingReportingOverflow(delta)
        guard !overflow, value >= 0 else {
            return nil
        }
        return UTF8ByteOffset(unchecked: value)
    }

    public func distance(to other: UTF8ByteOffset) -> Int {
        other.rawValue - rawValue
    }

    public func utf16Offset(in string: String) -> UTF16CodeUnitOffset? {
        let utf8 = string.utf8
        let utf8Count = utf8.count
        guard rawValue <= utf8Count else {
            return nil
        }
        if rawValue == utf8Count {
            return UTF16CodeUnitOffset(exact: string.utf16.count)
        }
        let utf8Index = utf8.index(utf8.startIndex, offsetBy: rawValue)
        guard let scalarIndex = utf8Index.samePosition(in: string.unicodeScalars),
              let utf16Index = scalarIndex.samePosition(in: string.utf16)
        else {
            return nil
        }
        let distance = string.utf16.distance(from: string.utf16.startIndex, to: utf16Index)
        return UTF16CodeUnitOffset(exact: distance)
    }

    public var description: String {
        "\(rawValue)"
    }

    public static func < (lhs: UTF8ByteOffset, rhs: UTF8ByteOffset) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct UTF8ByteRange: Sendable, Equatable, Hashable, Codable, CustomStringConvertible {
    public let lowerBound: UTF8ByteOffset
    public let upperBound: UTF8ByteOffset

    public static let zero = UTF8ByteRange(emptyAt: .zero)

    public init?(lowerBound: UTF8ByteOffset, upperBound: UTF8ByteOffset) {
        guard lowerBound <= upperBound else {
            return nil
        }
        self.lowerBound = lowerBound
        self.upperBound = upperBound
    }

    public init?(location: UTF8ByteOffset, length: Int) {
        guard length >= 0, let upperBound = location.advanced(by: length) else {
            return nil
        }
        self.lowerBound = location
        self.upperBound = upperBound
    }

    public init(emptyAt offset: UTF8ByteOffset) {
        self.lowerBound = offset
        self.upperBound = offset
    }

    private enum CodingKeys: String, CodingKey {
        case lowerBound
        case upperBound
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let lowerBound = try container.decode(UTF8ByteOffset.self, forKey: .lowerBound)
        let upperBound = try container.decode(UTF8ByteOffset.self, forKey: .upperBound)
        guard lowerBound <= upperBound else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "UTF8ByteRange lowerBound \(lowerBound) exceeds upperBound \(upperBound)"
                )
            )
        }
        self.lowerBound = lowerBound
        self.upperBound = upperBound
    }

    public var length: Int {
        upperBound.rawValue - lowerBound.rawValue
    }

    public var isEmpty: Bool {
        lowerBound == upperBound
    }

    public func utf16Range(in string: String) -> UTF16Range? {
        guard let start = lowerBound.utf16Offset(in: string),
              let end = upperBound.utf16Offset(in: string)
        else {
            return nil
        }
        return UTF16Range(lowerBound: start, upperBound: end)
    }

    public var description: String {
        "\(lowerBound.rawValue)..<\(upperBound.rawValue)"
    }
}

public struct UTF16CodeUnitOffset: Sendable, Equatable, Hashable, Comparable, Codable, CustomStringConvertible {
    public let rawValue: Int

    public static let zero = UTF16CodeUnitOffset(unchecked: 0)

    private init(unchecked rawValue: Int) {
        self.rawValue = rawValue
    }

    public init?(exact value: Int) {
        guard value >= 0 else {
            return nil
        }
        self.rawValue = value
    }

    public init(_ value: UInt32) {
        self.rawValue = Int(value)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(Int.self)
        guard value >= 0 else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "UTF16CodeUnitOffset must be non-negative, got \(value)"
            )
        }
        self.rawValue = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var uint32Value: UInt32? {
        UInt32(exactly: rawValue)
    }

    public func advanced(by delta: Int) -> UTF16CodeUnitOffset? {
        let (value, overflow) = rawValue.addingReportingOverflow(delta)
        guard !overflow, value >= 0 else {
            return nil
        }
        return UTF16CodeUnitOffset(unchecked: value)
    }

    public func distance(to other: UTF16CodeUnitOffset) -> Int {
        other.rawValue - rawValue
    }

    public func utf8Offset(in string: String) -> UTF8ByteOffset? {
        let utf16 = string.utf16
        let utf16Count = utf16.count
        guard rawValue <= utf16Count else {
            return nil
        }
        if rawValue == utf16Count {
            return UTF8ByteOffset(exact: string.utf8.count)
        }
        let utf16Index = utf16.index(utf16.startIndex, offsetBy: rawValue)
        guard let scalarIndex = utf16Index.samePosition(in: string.unicodeScalars),
              let utf8Index = scalarIndex.samePosition(in: string.utf8)
        else {
            return nil
        }
        let distance = string.utf8.distance(from: string.utf8.startIndex, to: utf8Index)
        return UTF8ByteOffset(exact: distance)
    }

    public var description: String {
        "\(rawValue)"
    }

    public static func < (lhs: UTF16CodeUnitOffset, rhs: UTF16CodeUnitOffset) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct UTF16Range: Sendable, Equatable, Hashable, Codable, CustomStringConvertible {
    public let lowerBound: UTF16CodeUnitOffset
    public let upperBound: UTF16CodeUnitOffset

    public static let zero = UTF16Range(emptyAt: .zero)

    public init?(lowerBound: UTF16CodeUnitOffset, upperBound: UTF16CodeUnitOffset) {
        guard lowerBound <= upperBound else {
            return nil
        }
        self.lowerBound = lowerBound
        self.upperBound = upperBound
    }

    public init?(location: UTF16CodeUnitOffset, length: Int) {
        guard length >= 0, let upperBound = location.advanced(by: length) else {
            return nil
        }
        self.lowerBound = location
        self.upperBound = upperBound
    }

    public init(emptyAt offset: UTF16CodeUnitOffset) {
        self.lowerBound = offset
        self.upperBound = offset
    }

    public init?(nsRange: NSRange) {
        guard nsRange.location != NSNotFound,
              let location = UTF16CodeUnitOffset(exact: nsRange.location),
              nsRange.length >= 0,
              let upperBound = location.advanced(by: nsRange.length)
        else {
            return nil
        }
        self.lowerBound = location
        self.upperBound = upperBound
    }

    private enum CodingKeys: String, CodingKey {
        case lowerBound
        case upperBound
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let lowerBound = try container.decode(UTF16CodeUnitOffset.self, forKey: .lowerBound)
        let upperBound = try container.decode(UTF16CodeUnitOffset.self, forKey: .upperBound)
        guard lowerBound <= upperBound else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "UTF16Range lowerBound \(lowerBound) exceeds upperBound \(upperBound)"
                )
            )
        }
        self.lowerBound = lowerBound
        self.upperBound = upperBound
    }

    public var length: Int {
        upperBound.rawValue - lowerBound.rawValue
    }

    public var isEmpty: Bool {
        lowerBound == upperBound
    }

    public var nsRange: NSRange {
        NSRange(location: lowerBound.rawValue, length: length)
    }

    public func utf8Range(in string: String) -> UTF8ByteRange? {
        guard let start = lowerBound.utf8Offset(in: string),
              let end = upperBound.utf8Offset(in: string)
        else {
            return nil
        }
        return UTF8ByteRange(lowerBound: start, upperBound: end)
    }

    public var description: String {
        "\(lowerBound.rawValue)..<\(upperBound.rawValue)"
    }
}

public struct DocumentLineIndex: Sendable, Equatable, Hashable, Comparable, Codable, CustomStringConvertible {
    public let rawValue: Int

    public static let zero = DocumentLineIndex(unchecked: 0)

    private init(unchecked rawValue: Int) {
        self.rawValue = rawValue
    }

    public init?(exact value: Int) {
        guard value >= 0 else {
            return nil
        }
        self.rawValue = value
    }

    public init?(zeroBased value: Int) {
        self.init(exact: value)
    }

    public init?(oneBased value: Int) {
        guard value >= 1 else {
            return nil
        }
        self.rawValue = value - 1
    }

    public init(_ value: UInt32) {
        self.rawValue = Int(value)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(Int.self)
        guard value >= 0 else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "DocumentLineIndex must be non-negative, got \(value)"
            )
        }
        self.rawValue = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var oneBased: Int {
        rawValue + 1
    }

    public var uint32Value: UInt32? {
        UInt32(exactly: rawValue)
    }

    public func advanced(by delta: Int) -> DocumentLineIndex? {
        let (value, overflow) = rawValue.addingReportingOverflow(delta)
        guard !overflow, value >= 0 else {
            return nil
        }
        return DocumentLineIndex(unchecked: value)
    }

    public func distance(to other: DocumentLineIndex) -> Int {
        other.rawValue - rawValue
    }

    public var description: String {
        "\(rawValue)"
    }

    public static func < (lhs: DocumentLineIndex, rhs: DocumentLineIndex) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
