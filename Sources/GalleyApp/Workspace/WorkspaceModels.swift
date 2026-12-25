import AppKit
import Darwin
import Foundation
import GalleyCore

public enum WorkspaceKind: Sendable, Equatable, Hashable {
    case directory(rootURL: URL)
    case standaloneFile(fileURL: URL)
    case scratch

    public var defaultChromeMode: EditorChromeMode {
        switch self {
        case .directory:
            return .technicalIDE
        case .standaloneFile, .scratch:
            return .monospaceWriter
        }
    }

    public var canonicalRootPath: String? {
        switch self {
        case .directory(let rootURL):
            return CanonicalFilePath(url: rootURL).path
        case .standaloneFile(let fileURL):
            return CanonicalFilePath(url: fileURL).path
        case .scratch:
            return nil
        }
    }

    /// The path as it was opened. `canonicalRootPath` follows links, and has to ask the disk for that.
    var rootPath: String? {
        switch self {
        case .directory(let url), .standaloneFile(let url):
            return url.path(percentEncoded: false)
        case .scratch:
            return nil
        }
    }

    public var isPersistable: Bool {
        switch self {
        case .directory, .standaloneFile:
            return true
        case .scratch:
            return false
        }
    }

    public var workspaceRootURL: URL? {
        switch self {
        case .directory(let rootURL):
            return rootURL
        case .standaloneFile, .scratch:
            return nil
        }
    }

    public var watchRootURL: URL? {
        switch self {
        case .directory(let rootURL):
            return rootURL
        case .standaloneFile(let fileURL):
            return fileURL.deletingLastPathComponent()
        case .scratch:
            return nil
        }
    }
}

extension GalleyEditorController {
    /// The page and the selection in a form that outlives the text. `nil` for an empty document.
    var place: DocumentPlace? {
        readingPosition.map { position in
            DocumentPlace(
                top: position.character,
                distanceFromTop: position.y,
                selection: textView.selectedRange(),
                in: textView.galleyTextStorage.string as NSString
            )
        }
    }

    /// Without a place, `change` decides what the page shows.
    func goBack(to place: DocumentPlace?, _ change: () -> Void = {}) {
        guard let place else {
            return change()
        }
        let text = textView.galleyTextStorage.string as NSString
        keepingText(at: ReadingPosition(character: place.top(in: text), y: place.distanceFromTop)) {
            change()
            setSelection(Self.clampedSafeUTF16Selection(place.selection(in: text), in: text))
        }
    }
}

public struct WorkspaceSwitchMetrics: Sendable, Equatable {
    public let workspaceId: WorkspaceID
    public let wasWarmHit: Bool
    public let evictedWorkspaceId: WorkspaceID?
    public let reusedPooledShell: Bool
    public let durationMilliseconds: Double

    public init(
        workspaceId: WorkspaceID,
        wasWarmHit: Bool,
        evictedWorkspaceId: WorkspaceID?,
        reusedPooledShell: Bool,
        durationMilliseconds: Double
    ) {
        self.workspaceId = workspaceId
        self.wasWarmHit = wasWarmHit
        self.evictedWorkspaceId = evictedWorkspaceId
        self.reusedPooledShell = reusedPooledShell
        self.durationMilliseconds = durationMilliseconds
    }
}

public struct WarmWorkspaceCacheStats: Sendable, Equatable {
    public var warmCount: Int
    public var warmCapacity: Int
    public var pooledShellCount: Int
    public var warmHits: Int
    public var evictions: Int
    public var rehydrations: Int
    public var shellAllocations: Int
    public var shellRecycles: Int

    public init(
        warmCount: Int = 0,
        warmCapacity: Int = 6,
        pooledShellCount: Int = 0,
        warmHits: Int = 0,
        evictions: Int = 0,
        rehydrations: Int = 0,
        shellAllocations: Int = 0,
        shellRecycles: Int = 0
    ) {
        self.warmCount = warmCount
        self.warmCapacity = warmCapacity
        self.pooledShellCount = pooledShellCount
        self.warmHits = warmHits
        self.evictions = evictions
        self.rehydrations = rehydrations
        self.shellAllocations = shellAllocations
        self.shellRecycles = shellRecycles
    }
}

public struct ProcessResourceSnapshot: Sendable, Equatable {
    public let physFootprintBytes: UInt64
    public let openFileDescriptorCount: Int

    public var physFootprintMiB: Double {
        Double(physFootprintBytes) / (1024.0 * 1024.0)
    }

    public init(physFootprintBytes: UInt64, openFileDescriptorCount: Int) {
        self.physFootprintBytes = physFootprintBytes
        self.openFileDescriptorCount = openFileDescriptorCount
    }

    public static func capture() -> ProcessResourceSnapshot {
        ProcessResourceSnapshot(
            physFootprintBytes: currentPhysFootprintBytes(),
            openFileDescriptorCount: currentOpenFileDescriptorCount()
        )
    }

    private static func currentPhysFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let status = withUnsafeMutablePointer(to: &info) { infoPtr in
            infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { reboundPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), reboundPtr, &count)
            }
        }
        guard status == KERN_SUCCESS else {
            return 0
        }
        return info.phys_footprint
    }

    private static func currentOpenFileDescriptorCount() -> Int {
        guard let dir = Darwin.opendir("/dev/fd") else {
            return 0
        }
        defer {
            _ = Darwin.closedir(dir)
        }

        var count = 0
        while let entry = Darwin.readdir(dir) {
            let nameLen = Int(entry.pointee.d_namlen)
            if nameLen == 1 || nameLen == 2 {
                let isDotOrDotDot = withUnsafePointer(to: &entry.pointee.d_name) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: CChar.self, capacity: nameLen + 1) { chars in
                        if nameLen == 1 {
                            return chars[0] == CChar(UInt8(ascii: "."))
                        }
                        return chars[0] == CChar(UInt8(ascii: "."))
                            && chars[1] == CChar(UInt8(ascii: "."))
                    }
                }
                if isDotOrDotDot {
                    continue
                }
            }
            count += 1
        }

        return max(0, count - 1)
    }
}

public struct PendingSessionRestoreState: Sendable, Equatable {
    public let persisted: PersistedWorkspace
}
