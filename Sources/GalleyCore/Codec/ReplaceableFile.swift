import Darwin
import Foundation

/// Which file a save writes, and what it may find there: the file that was there when the user asked for
/// the save, or nothing if there was none. Anything else got there later and must not be overwritten.
public struct ReplaceableFile: Sendable, Equatable {
    private struct Stamp: Sendable, Equatable {
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
    }

    private var path: String?
    /// The file at the end of every link at the path. `nil` when that couldn't be told, and then the
    /// save fails too.
    public private(set) var fileURL: URL?
    private var mayBeMissing = false
    /// Set for a file whose contents Galley hasn't read.
    private var stamp: Stamp?
    private var knownVersions: Set<Data> = []

    /// A save that may only replace the versions added to `self` later.
    public init() {}

    /// The file at `path` as it is now.
    public init(path: String) {
        self.path = path
        fileURL = Self.fileAtTheEnd(of: path)
        var info = stat()
        if stat(path, &info) == 0 {
            stamp = Self.stamp(of: info)
        } else {
            mayBeMissing = errno == ENOENT && fileURL != nil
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

    /// `path` is where the save is about to write.
    func check(path: String) throws {
        var info = stat()
        if stat(path, &info) == 0 {
            try check(path: path, info: info, contents: Data(contentsOf: URL(fileURLWithPath: path)))
        } else {
            guard errno == ENOENT else {
                throw AtomicFileWriterError.posixError(operation: "stat", code: errno, path: path)
            }
            guard mayBeMissing else {
                throw AtomicFileWriterError.targetMissing(path: path)
            }
            try checkLink()
        }
    }

    /// `info` and `contents` are those of the file the save is about to write.
    func check(path: String, info: stat, contents: @autoclosure () throws -> Data) throws {
        if stamp != Self.stamp(of: info) {
            guard !knownVersions.isEmpty, info.st_mode & S_IFMT == S_IFREG,
                  knownVersions.contains(FileIdentity.sha256(of: try contents()))
            else {
                throw AtomicFileWriterError.targetChanged(path: path)
            }
        }
        try checkLink()
    }

    private func checkLink() throws {
        if let asked = path, Self.fileAtTheEnd(of: asked) != fileURL {
            throw AtomicFileWriterError.linkChanged(path: asked)
        }
    }

    private static func fileAtTheEnd(of path: String) -> URL? {
        try? AtomicFileWriter.followingLinks(URL(fileURLWithPath: path, isDirectory: false))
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
