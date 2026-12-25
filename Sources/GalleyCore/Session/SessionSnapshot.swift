import Foundation

internal func isValidPersistedPath(_ path: String) -> Bool {
    !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !path.utf8.contains(0)
}

public struct WorkspaceID: RawRepresentable, Sendable, Equatable, Hashable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init?(rawValue: String) {
        guard rawValue.trimmingCharacters(in: .whitespacesAndNewlines) == rawValue, !rawValue.isEmpty else {
            return nil
        }
        self.rawValue = rawValue
    }

    public init(uuid: UUID = UUID()) {
        self.rawValue = uuid.uuidString
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard let validated = WorkspaceID(rawValue: value) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "WorkspaceID must be non-empty without leading or trailing whitespace"
            )
        }
        self = validated
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String {
        rawValue
    }
}

/// FNV-1a.
private struct TextHash {
    private(set) var value: UInt64 = 0xcbf2_9ce4_8422_2325

    mutating func add(_ unit: UInt16) {
        value = (value ^ UInt64(unit)) &* 0x100_0000_01b3
    }
}

/// A place in a text that can be found again after the text has changed. It holds a hash, and none of the text.
public struct TextAnchor: Sendable, Equatable, Hashable, Codable {
    /// Where the paragraph starts. Offsets count UTF-16 units.
    let paragraph: Int
    /// How far into the paragraph the place is.
    let column: Int
    let hash: UInt64

    var offset: Int {
        paragraph + column
    }

    public init(at offset: Int, in text: NSString) {
        let offset = min(max(0, offset), text.length)
        let lineBreak = text.range(of: "\n", options: [.backwards, .literal], range: NSRange(location: 0, length: offset))
        paragraph = lineBreak.location == NSNotFound ? 0 : NSMaxRange(lineBreak)
        column = offset - paragraph
        hash = Self.hash(paragraph..<text.length, text.character(at:))
    }

    /// In the paragraph with the same text that is nearest to the old place. `nil` when there is none.
    /// `shift` is how far the text around the place is known to have moved.
    public func find(in text: NSString, movedBy shift: Int = 0) -> Int? {
        let length = text.length
        let paragraph = min(max(0, paragraph + shift), length)
        if paragraph == 0 || text.character(at: paragraph - 1) == Self.lineBreak,
           Self.hash(paragraph..<length, text.character(at:)) == hash
        {
            return min(paragraph + column, length)
        }
        var units = [UInt16](repeating: 0, count: length)
        text.getCharacters(&units)
        return units.withUnsafeBufferPointer { units in
            var nearest: Int?
            var start = 0
            // Once one is found, those that are further down than it is away are no nearer.
            while nearest.map({ abs($0 - paragraph) > start - paragraph }) ?? true {
                if Self.hash(start..<length, { units[$0] }) == hash {
                    nearest = start
                }
                guard let lineBreak = units[start...].firstIndex(of: Self.lineBreak) else {
                    break
                }
                start = lineBreak + 1
            }
            return nearest.map { min($0 + column, length) }
        }
    }

    /// The old place, as far as the text goes.
    public func fallback(in text: NSString, movedBy shift: Int = 0) -> Int {
        min(max(0, offset + shift), text.length)
    }

    private static let lineBreak: UInt16 = 0x0a

    /// An empty line or a code fence can be anywhere, so the hash goes on to the end of the next paragraph with words.
    private static func hash(_ range: Range<Int>, _ unit: (Int) -> UInt16) -> UInt64 {
        var hash = TextHash()
        var paragraphs = 1
        var hasWords = false
        for index in range {
            let unit = unit(index)
            if unit == lineBreak {
                if hasWords || paragraphs == 8 {
                    break
                }
                paragraphs += 1
            }
            hasWords = hasWords || Unicode.Scalar(unit).map { $0.properties.isAlphabetic || $0.properties.numericType != nil } ?? true
            hash.add(unit)
        }
        return hash.value
    }

    private enum CodingKeys: String, CodingKey {
        case paragraph
        case column
        case hash
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        paragraph = try container.decode(Int.self, forKey: .paragraph)
        column = try container.decode(Int.self, forKey: .column)
        hash = try container.decode(UInt64.self, forKey: .hash)
        guard (0...Int(Int32.max)).contains(paragraph), (0...Int(Int32.max)).contains(column) else {
            throw DecodingError.dataCorruptedError(
                forKey: .paragraph,
                in: container,
                debugDescription: "TextAnchor offsets must be non-negative and fit a document"
            )
        }
    }
}

/// Where a person was in a file: the line at the top of the page, and the caret or the selection.
public struct DocumentPlace: Sendable, Equatable, Hashable, Codable {
    public let top: TextAnchor
    public let distanceFromTop: Double
    /// The start when text is selected.
    let caret: TextAnchor
    let selected: SelectedText?

    struct SelectedText: Sendable, Equatable, Hashable, Codable {
        let length: Int
        let hash: UInt64

        init(_ range: NSRange, in text: NSString) {
            var units = [UInt16](repeating: 0, count: range.length)
            text.getCharacters(&units, range: range)
            var hash = TextHash()
            units.forEach { hash.add($0) }
            length = range.length
            self.hash = hash.value
        }
    }

    public init(top: Int, distanceFromTop: Double, selection: NSRange, in text: NSString) {
        self.top = TextAnchor(at: top, in: text)
        self.distanceFromTop = distanceFromTop
        caret = TextAnchor(at: selection.location, in: text)
        selected = selection.length > 0 ? SelectedText(selection, in: text) : nil
    }

    public func top(in text: NSString) -> Int {
        top.find(in: text) ?? top.fallback(in: text)
    }

    /// Only a caret when the selected text has changed. What is typed next must not replace text nobody selected.
    public func selection(in text: NSString) -> NSRange {
        // Rows of a table and tasks can be equal. The right one moved as far as the top line did.
        let shift = top.find(in: text).map { $0 - top.offset } ?? 0
        guard let start = caret.find(in: text, movedBy: shift) else {
            return NSRange(location: caret.fallback(in: text, movedBy: shift), length: 0)
        }
        if let selected, selected.length > 0, selected.length <= text.length - start {
            let range = NSRange(location: start, length: selected.length)
            if SelectedText(range, in: text) == selected {
                return range
            }
        }
        return NSRange(location: start, length: 0)
    }
}

public struct PersistedActiveFile: Sendable, Equatable, Hashable, Codable {
    public let path: String
    /// All that Galley 1.1 knows about the place.
    public let verticalScrollOffset: Double
    /// Missing in files from Galley 1.1.
    public let place: DocumentPlace?

    public init?(path: String, verticalScrollOffset: Double, place: DocumentPlace? = nil) {
        guard isValidPersistedPath(path),
              verticalScrollOffset.isFinite,
              verticalScrollOffset >= 0.0
        else {
            return nil
        }
        self.path = path
        self.verticalScrollOffset = verticalScrollOffset == 0.0 ? 0.0 : verticalScrollOffset
        self.place = place
    }

    private enum CodingKeys: String, CodingKey {
        case path
        case verticalScrollOffset
        case place
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let path = try container.decode(String.self, forKey: .path)
        guard isValidPersistedPath(path) else {
            throw DecodingError.dataCorruptedError(
                forKey: .path,
                in: container,
                debugDescription: "PersistedActiveFile path must be non-empty and contain no null bytes"
            )
        }
        let verticalScrollOffset = try container.decode(Double.self, forKey: .verticalScrollOffset)
        guard verticalScrollOffset.isFinite, verticalScrollOffset >= 0.0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .verticalScrollOffset,
                in: container,
                debugDescription: "PersistedActiveFile verticalScrollOffset must be finite and non-negative"
            )
        }
        self.path = path
        self.verticalScrollOffset = verticalScrollOffset == 0.0 ? 0.0 : verticalScrollOffset
        // A place that makes no sense must not cost the whole list of Workspaces.
        place = try? container.decodeIfPresent(DocumentPlace.self, forKey: .place)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(path, forKey: .path)
        try container.encode(verticalScrollOffset, forKey: .verticalScrollOffset)
        try container.encodeIfPresent(place, forKey: .place)
    }
}

public struct PersistedWorkspace: Sendable, Equatable, Hashable, Codable {
    public let id: WorkspaceID
    public let rootPath: String
    public let activeFile: PersistedActiveFile?

    public init?(id: WorkspaceID, rootPath: String, activeFile: PersistedActiveFile? = nil) {
        guard isValidPersistedPath(rootPath) else {
            return nil
        }
        self.id = id
        self.rootPath = rootPath
        self.activeFile = activeFile
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case rootPath
        case activeFile
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(WorkspaceID.self, forKey: .id)
        let rootPath = try container.decode(String.self, forKey: .rootPath)
        guard isValidPersistedPath(rootPath) else {
            throw DecodingError.dataCorruptedError(
                forKey: .rootPath,
                in: container,
                debugDescription: "PersistedWorkspace rootPath must be non-empty and contain no null bytes"
            )
        }
        let activeFile = try container.decodeIfPresent(PersistedActiveFile.self, forKey: .activeFile)
        self.id = id
        self.rootPath = rootPath
        self.activeFile = activeFile
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(rootPath, forKey: .rootPath)
        try container.encodeIfPresent(activeFile, forKey: .activeFile)
    }
}

public struct SessionSnapshot: Sendable, Equatable, Hashable, Codable {
    public let workspaces: [PersistedWorkspace]
    public let activeWorkspaceId: WorkspaceID?

    public static let empty = SessionSnapshot()

    private init(normalizedWorkspaces: [PersistedWorkspace], activeWorkspaceId: WorkspaceID?) {
        self.workspaces = normalizedWorkspaces
        self.activeWorkspaceId = activeWorkspaceId
    }

    public init(workspaces: [PersistedWorkspace] = [], activeWorkspaceId: WorkspaceID? = nil) {
        let normalized = Self.normalize(workspaces: workspaces, activeWorkspaceId: activeWorkspaceId)
        self = normalized.snapshot
    }

    internal static func normalize(
        workspaces: [PersistedWorkspace],
        activeWorkspaceId: WorkspaceID?
    ) -> (snapshot: SessionSnapshot, droppedDuplicates: Int, activeWorkspaceNormalized: Bool) {
        var seen = Set<WorkspaceID>()
        seen.reserveCapacity(workspaces.count)
        var deduplicated: [PersistedWorkspace] = []
        deduplicated.reserveCapacity(workspaces.count)
        var droppedDuplicates = 0

        for workspace in workspaces {
            if seen.insert(workspace.id).inserted {
                deduplicated.append(workspace)
            } else {
                droppedDuplicates += 1
            }
        }

        let resolvedActiveWorkspaceId: WorkspaceID?
        if let first = deduplicated.first {
            if let requested = activeWorkspaceId, seen.contains(requested) {
                resolvedActiveWorkspaceId = requested
            } else {
                resolvedActiveWorkspaceId = first.id
            }
        } else {
            resolvedActiveWorkspaceId = nil
        }

        let snapshot = SessionSnapshot(
            normalizedWorkspaces: deduplicated,
            activeWorkspaceId: resolvedActiveWorkspaceId
        )
        return (
            snapshot: snapshot,
            droppedDuplicates: droppedDuplicates,
            activeWorkspaceNormalized: resolvedActiveWorkspaceId != activeWorkspaceId
        )
    }

    public var activeWorkspace: PersistedWorkspace? {
        guard let activeWorkspaceId else {
            return nil
        }
        return workspaces.first { $0.id == activeWorkspaceId }
    }

    private enum CodingKeys: String, CodingKey {
        case workspaces
        case activeWorkspaceId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let workspaces = try container.decode([PersistedWorkspace].self, forKey: .workspaces)
        let activeWorkspaceId = try container.decodeIfPresent(WorkspaceID.self, forKey: .activeWorkspaceId)
        self.init(workspaces: workspaces, activeWorkspaceId: activeWorkspaceId)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(workspaces, forKey: .workspaces)
        try container.encodeIfPresent(activeWorkspaceId, forKey: .activeWorkspaceId)
    }
}
