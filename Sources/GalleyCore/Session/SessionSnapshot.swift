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

public struct PersistedActiveFile: Sendable, Equatable, Hashable, Codable {
    public let path: String
    public let verticalScrollOffset: Double

    public init?(path: String, verticalScrollOffset: Double) {
        guard isValidPersistedPath(path),
              verticalScrollOffset.isFinite,
              verticalScrollOffset >= 0.0
        else {
            return nil
        }
        self.path = path
        self.verticalScrollOffset = verticalScrollOffset == 0.0 ? 0.0 : verticalScrollOffset
    }

    private enum CodingKeys: String, CodingKey {
        case path
        case verticalScrollOffset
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
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(path, forKey: .path)
        try container.encode(verticalScrollOffset, forKey: .verticalScrollOffset)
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
