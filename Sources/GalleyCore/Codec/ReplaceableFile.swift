import Darwin
import Foundation

/// What a save may find at its path: the file that was there when the user asked for the save, or
/// nothing if there was none. Anything else got there later and must not be overwritten.
public struct ReplaceableFile: Sendable, Equatable {
    private struct Stamp: Sendable, Equatable {
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
    }

    private var mayBeMissing = false
    /// Set for a file whose contents Galley hasn't read.
    private var stamp: Stamp?
    private var knownVersions: Set<Data> = []

    /// A save that may only replace the versions added to `self` later.
    public init() {}

    /// The file at `path` as it is now.
    public init(path: String) {
        var info = stat()
        if stat(path, &info) == 0 {
            stamp = Self.stamp(of: info)
        } else {
            mayBeMissing = errno == ENOENT
        }
    }

    /// Only this version counts, even if the file at the path is another one by now.
    public mutating func limitToKnownVersion(sha256: Data) {
        stamp = nil
        knownVersions = [sha256]
    }

    public mutating func addKnownVersion(sha256: Data) {
        knownVersions.insert(sha256)
    }

    func check(path: String) throws {
        var info = stat()
        guard stat(path, &info) == 0 else {
            guard errno == ENOENT else {
                throw AtomicFileWriterError.posixError(operation: "stat", code: errno, path: path)
            }
            guard mayBeMissing else {
                throw AtomicFileWriterError.targetMissing(path: path)
            }
            return
        }
        if let stamp, stamp == Self.stamp(of: info) {
            return
        }
        guard !knownVersions.isEmpty, info.st_mode & S_IFMT == S_IFREG,
              knownVersions.contains(FileIdentity.sha256(of: try Data(contentsOf: URL(fileURLWithPath: path))))
        else {
            throw AtomicFileWriterError.targetChanged(path: path)
        }
    }

    private static func stamp(of info: stat) -> Stamp {
        Stamp(
            inode: UInt64(info.st_ino),
            size: Int64(info.st_size),
            modifiedSeconds: info.st_mtimespec.tv_sec,
            modifiedNanoseconds: info.st_mtimespec.tv_nsec
        )
    }
}
