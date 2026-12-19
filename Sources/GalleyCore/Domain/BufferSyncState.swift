import Foundation

public enum BufferSyncState: Sendable, Equatable, Hashable {
    case clean(inode: UInt64, sha256: Data)
    case dirty(baseInode: UInt64, baseSHA256: Data)
    case conflict(baseInode: UInt64, diskInode: UInt64, diskSHA256: Data)

    public var isDirty: Bool {
        switch self {
        case .clean:
            return false
        case .dirty, .conflict:
            return true
        }
    }

    public var hasConflict: Bool {
        switch self {
        case .conflict:
            return true
        case .clean, .dirty:
            return false
        }
    }

    public var baseInode: UInt64 {
        switch self {
        case .clean(let inode, _):
            return inode
        case .dirty(let baseInode, _):
            return baseInode
        case .conflict(let baseInode, _, _):
            return baseInode
        }
    }
}
