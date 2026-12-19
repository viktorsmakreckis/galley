public enum BufferSyncEvent: Sendable, Equatable, Hashable {
    case bufferEdited
    case bufferRevertedToBase
    case didSave(FileIdentity)
    case externalDiskChange(FileIdentity)
    case reloadFromDisk
    case keepMyEdits
}

public enum BufferSyncEffect: Sendable, Equatable, Hashable {
    case none
    case echoIgnored
    case autoReload(FileIdentity)
    case conflictDetected(FileIdentity)
    case reloadFromDisk(FileIdentity)
    case conflictDismissed
}

public struct BufferSyncTransition: Sendable, Equatable, Hashable {
    public let state: BufferSyncState
    public let effect: BufferSyncEffect
    public let matchedPendingSelfSave: FileIdentity?

    public init(
        state: BufferSyncState,
        effect: BufferSyncEffect,
        matchedPendingSelfSave: FileIdentity? = nil
    ) {
        self.state = state
        self.effect = effect
        self.matchedPendingSelfSave = matchedPendingSelfSave
    }
}

public enum BufferSyncReducer: Sendable {
    public static func reduce(
        state: BufferSyncState,
        event: BufferSyncEvent,
        pendingSelfSaves: Set<FileIdentity> = []
    ) -> BufferSyncTransition {
        switch event {
        case .externalDiskChange(let disk):
            if pendingSelfSaves.contains(disk) {
                return BufferSyncTransition(
                    state: state,
                    effect: .echoIgnored,
                    matchedPendingSelfSave: disk
                )
            }
            switch state {
            case .clean(_, let sha256):
                if disk.sha256 == sha256 {
                    return BufferSyncTransition(
                        state: .clean(inode: disk.inode, sha256: sha256),
                        effect: .echoIgnored
                    )
                }
                return BufferSyncTransition(
                    state: .clean(inode: disk.inode, sha256: disk.sha256),
                    effect: .autoReload(disk)
                )
            case .dirty(let baseInode, let baseSHA256):
                if disk.sha256 == baseSHA256 {
                    return BufferSyncTransition(
                        state: .dirty(baseInode: disk.inode, baseSHA256: baseSHA256),
                        effect: .echoIgnored
                    )
                }
                return BufferSyncTransition(
                    state: .conflict(baseInode: baseInode, diskInode: disk.inode, diskSHA256: disk.sha256),
                    effect: .conflictDetected(disk)
                )
            case .conflict(let baseInode, _, let diskSHA256):
                if disk.sha256 == diskSHA256 {
                    return BufferSyncTransition(
                        state: .conflict(baseInode: baseInode, diskInode: disk.inode, diskSHA256: diskSHA256),
                        effect: .echoIgnored
                    )
                }
                return BufferSyncTransition(
                    state: .conflict(baseInode: baseInode, diskInode: disk.inode, diskSHA256: disk.sha256),
                    effect: .conflictDetected(disk)
                )
            }

        case .bufferEdited:
            switch state {
            case .clean(let inode, let sha256):
                return BufferSyncTransition(
                    state: .dirty(baseInode: inode, baseSHA256: sha256),
                    effect: .none
                )
            case .dirty, .conflict:
                return BufferSyncTransition(state: state, effect: .none)
            }

        case .bufferRevertedToBase:
            switch state {
            case .dirty(let baseInode, let baseSHA256):
                return BufferSyncTransition(
                    state: .clean(inode: baseInode, sha256: baseSHA256),
                    effect: .none
                )
            case .clean, .conflict:
                return BufferSyncTransition(state: state, effect: .none)
            }

        case .didSave(let saved):
            return BufferSyncTransition(
                state: .clean(inode: saved.inode, sha256: saved.sha256),
                effect: .none
            )

        case .reloadFromDisk:
            switch state {
            case .conflict(_, let diskInode, let diskSHA256):
                let identity = FileIdentity(inode: diskInode, sha256: diskSHA256)
                return BufferSyncTransition(
                    state: .clean(inode: diskInode, sha256: diskSHA256),
                    effect: .reloadFromDisk(identity)
                )
            case .clean, .dirty:
                return BufferSyncTransition(state: state, effect: .none)
            }

        case .keepMyEdits:
            switch state {
            case .conflict(_, let diskInode, let diskSHA256):
                return BufferSyncTransition(
                    state: .dirty(baseInode: diskInode, baseSHA256: diskSHA256),
                    effect: .conflictDismissed
                )
            case .clean, .dirty:
                return BufferSyncTransition(state: state, effect: .none)
            }
        }
    }
}
