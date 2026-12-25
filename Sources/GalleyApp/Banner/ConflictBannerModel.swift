import Foundation
import GalleyCore

public struct DiskConflictDetails: Sendable, Equatable {
    public let fileURL: URL
    public let diskInode: UInt64
    public let diskSHA256: Data
    public let diskText: String
    public let detectedAt: Date

    public init(
        fileURL: URL,
        diskInode: UInt64,
        diskSHA256: Data,
        diskText: String,
        detectedAt: Date = Date()
    ) {
        self.fileURL = fileURL
        self.diskInode = diskInode
        self.diskSHA256 = diskSHA256
        self.diskText = diskText
        self.detectedAt = detectedAt
    }

    func about(_ fileURL: URL) -> DiskConflictDetails {
        DiskConflictDetails(
            fileURL: fileURL, diskInode: diskInode, diskSHA256: diskSHA256, diskText: diskText, detectedAt: detectedAt
        )
    }

    public func relativeSubtitle(relativeTo now: Date = Date()) -> String {
        let elapsed = max(0, now.timeIntervalSince(detectedAt))
        if elapsed < 2 {
            return "Modified just now · unsaved edits kept"
        }
        let seconds = Int(elapsed)
        if seconds < 60 {
            return "Modified \(seconds)s ago · unsaved edits kept"
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return "Modified \(minutes)m ago · unsaved edits kept"
        }
        let hours = minutes / 60
        return "Modified \(hours)h ago · unsaved edits kept"
    }
}

public enum ConflictBannerState: Sendable, Equatable {
    case hidden
    case visible(DiskConflictDetails)

    public var isVisible: Bool {
        switch self {
        case .hidden:
            return false
        case .visible:
            return true
        }
    }

    public var details: DiskConflictDetails? {
        switch self {
        case .hidden:
            return nil
        case .visible(let details):
            return details
        }
    }
}

public enum ConflictBannerAction: Sendable, Equatable {
    case reloadFromDisk
    case keepMyEdits
    case viewDiff
}

public struct UndoCleanTracker: Sendable, Equatable {
    public private(set) var depth: Int
    public private(set) var cleanDepth: Int?

    public init(depth: Int = 0, cleanDepth: Int? = 0) {
        self.depth = depth
        self.cleanDepth = cleanDepth
    }

    public var isAtCleanPoint: Bool {
        cleanDepth == depth
    }

    public mutating func resetToClean() {
        depth = 0
        cleanDepth = 0
    }

    public mutating func invalidateCleanPoint() {
        cleanDepth = nil
    }

    public mutating func recordEditGroup() {
        if let clean = cleanDepth, depth < clean {
            cleanDepth = nil
        }
        depth += 1
    }

    @discardableResult
    public mutating func recordUndo() -> Bool {
        depth -= 1
        return cleanDepth == depth
    }

    @discardableResult
    public mutating func recordRedo() -> Bool {
        depth += 1
        return cleanDepth == depth
    }
}

public enum ConflictDiffRow: Sendable, Equatable {
    case fileHeader(diskLabel: String, memoryLabel: String)
    case hunkHeader(String)
    case line(DiffLine)
    case noNewlineMarker

    public var displayText: String {
        switch self {
        case .fileHeader(let diskLabel, let memoryLabel):
            return "--- \(diskLabel) / +++ \(memoryLabel)"
        case .hunkHeader(let header):
            return header
        case .line(let line):
            let prefix: String
            switch line.kind {
            case .context:
                prefix = " "
            case .removed:
                prefix = "-"
            case .added:
                prefix = "+"
            }
            return prefix + DamagedByte.replaced(in: line.text)
        case .noNewlineMarker:
            return "\\ No newline at end of file"
        }
    }

    public static func buildRows(
        from diffResult: BufferDiffResult,
        diskLabel: String = "disk",
        memoryLabel: String = "buffer"
    ) -> [ConflictDiffRow] {
        guard !diffResult.hunks.isEmpty else {
            return []
        }

        var rows: [ConflictDiffRow] = [
            .fileHeader(diskLabel: diskLabel, memoryLabel: memoryLabel)
        ]
        for hunk in diffResult.hunks {
            rows.append(.hunkHeader(hunk.header))
            for line in hunk.lines {
                rows.append(.line(line))
                if !line.hasTrailingNewline {
                    rows.append(.noNewlineMarker)
                }
            }
        }
        return rows
    }
}

public struct ConflictDiffSummary: Sendable, Equatable {
    public let hunkCount: Int
    public let diskOnlyLines: Int
    public let memoryOnlyLines: Int

    public init(hunkCount: Int, diskOnlyLines: Int, memoryOnlyLines: Int) {
        self.hunkCount = hunkCount
        self.diskOnlyLines = diskOnlyLines
        self.memoryOnlyLines = memoryOnlyLines
    }

    public init(diffResult: BufferDiffResult) {
        var diskOnly = 0
        var memoryOnly = 0
        for hunk in diffResult.hunks {
            for line in hunk.lines {
                switch line.kind {
                case .removed:
                    diskOnly += 1
                case .added:
                    memoryOnly += 1
                case .context:
                    break
                }
            }
        }
        self.hunkCount = diffResult.hunks.count
        self.diskOnlyLines = diskOnly
        self.memoryOnlyLines = memoryOnly
    }

    public var summaryText: String {
        guard hunkCount > 0 else {
            return "No differences between disk and unsaved buffer"
        }
        let hunkWord = hunkCount == 1 ? "hunk" : "hunks"
        return "\(hunkCount) \(hunkWord) · -\(diskOnlyLines) disk · +\(memoryOnlyLines) buffer"
    }
}
