import Darwin
import Foundation

/// What became of the file of an open document.
enum FileWhereabouts: Sendable, Equatable {
    case inPlace
    case moved(to: URL)
    /// Deleted, in the Trash, or nowhere to be found without asking for a disk or a password.
    case gone
}

/// Finds a file again after another app has moved or renamed it. Every use asks the disk.
struct FileTrace: Sendable {
    private let bookmark: Data
    private let device: dev_t
    private let inode: ino_t
    /// Spelled as on the disk, which matters where the disk ignores case.
    private let realPath: String

    init?(of url: URL) {
        var info = stat()
        guard stat(url.path, &info) == 0,
              let realPath = Self.realPath(of: url),
              let bookmark = try? url.bookmarkData(options: .minimalBookmark)
        else {
            return nil
        }
        self.bookmark = bookmark
        self.device = info.st_dev
        self.inode = info.st_ino
        self.realPath = realPath
    }

    /// Follows links.
    func leads(to url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_dev == device && info.st_ino == inode
    }

    /// `url` with its name as it is spelled now, when only upper and lower case of the path have changed.
    func respelled(_ url: URL) -> URL? {
        var info = stat()
        guard leads(to: url), lstat(url.path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK,
              let path = Self.realPath(of: url), path != realPath
        else {
            return nil
        }
        return url.deletingLastPathComponent().appendingPathComponent((path as NSString).lastPathComponent)
    }

    func find() -> URL? {
        var isStale = false
        // A bookmark goes by the path first, so another file can be there. And a link that was moved can lead elsewhere.
        guard let url = try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withoutUI, .withoutMounting],
            bookmarkDataIsStale: &isStale
        ), leads(to: url), !Self.isInTrash(url) else {
            return nil
        }
        return url.standardizedFileURL
    }

    private static func isInTrash(_ url: URL) -> Bool {
        var relationship = FileManager.URLRelationship.other
        try? FileManager.default.getRelationship(&relationship, of: .trashDirectory, in: [], toItemAt: url)
        // iCloud Drive has a Trash of its own.
        return relationship == .contains || url.pathComponents.contains(".Trash")
    }

    private static func realPath(of url: URL) -> String? {
        guard let path = Darwin.realpath(url.path, nil) else {
            return nil
        }
        defer { Darwin.free(path) }
        return String(cString: path)
    }
}
