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
    private let created: timespec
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
        self.created = info.st_birthtimespec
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

    /// Where the file that was at `url` is now. `sha256` is the version of it that Galley knows.
    func find(from url: URL, knownAs sha256: Data) -> URL? {
        (findByBookmark() ?? findNextTo(url, knownAs: sha256)).flatMap { Self.isInTrash($0) ? nil : $0.standardizedFileURL }
    }

    /// On a disk like ExFAT, a bookmark knows a file only by its path. There, a renamed file is found in its old folder.
    private func findNextTo(_ url: URL, knownAs sha256: Data) -> URL? {
        let folder = url.deletingLastPathComponent()
        guard let disk = try? folder.resourceValues(forKeys: [.volumeSupportsPersistentIDsKey]),
              disk.volumeSupportsPersistentIDs == false,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        else {
            return nil
        }
        let neighbors = names.lazy.map { (name: String) -> URL in folder.appendingPathComponent(name) }
        return neighbors.first { (neighbor: URL) -> Bool in
            // FAT gives the number of a deleted file to the next new one at once, and its creation times are coarse. So the
            // bytes have to be the same too.
            var info = stat()
            return lstat(neighbor.path, &info) == 0 && info.st_dev == device && info.st_ino == inode
                && info.st_birthtimespec.tv_sec == created.tv_sec && info.st_birthtimespec.tv_nsec == created.tv_nsec
                && TextFileCheck.holds(sha256, byteCount: nil, at: neighbor)
        }
    }

    private func findByBookmark() -> URL? {
        var isStale = false
        // A bookmark goes by the path first, so another file can be there. And a link that was moved can lead elsewhere.
        guard let url = try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withoutUI, .withoutMounting],
            bookmarkDataIsStale: &isStale
        ), leads(to: url) else {
            return nil
        }
        return url
    }

    private static func isInTrash(_ url: URL) -> Bool {
        var relationship = FileManager.URLRelationship.other
        try? FileManager.default.getRelationship(&relationship, of: .trashDirectory, in: [], toItemAt: url)
        // iCloud Drive has a Trash of its own, and so can a folder of notes in Obsidian.
        return relationship == .contains || url.pathComponents.contains { $0.lowercased() == ".trash" }
    }

    /// `sed -i.bak` renames “a.md” to “a.md.bak” and writes a new “a.md”. When that is renamed at once, the trace leads
    /// to the old version. Then a file next to it is as new as that rename.
    static func isOldVersion(_ newURL: URL, of url: URL) -> Bool {
        let folder = newURL.deletingLastPathComponent()
        let newName = newURL.lastPathComponent
        var info = stat()
        guard newName != url.lastPathComponent, newName.hasPrefix(url.lastPathComponent),
              CanonicalFilePath(url: folder) == CanonicalFilePath(url: url.deletingLastPathComponent()),
              lstat(newURL.path, &info) == 0,
              let neighbors = try? FileManager.default.contentsOfDirectory(
                  at: folder, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles
              )
        else {
            return false
        }
        // The new version is written shortly before or after the old one is renamed.
        let renamed = TimeInterval(info.st_ctimespec.tv_sec) + TimeInterval(info.st_ctimespec.tv_nsec) / 1e9
        let justBefore = Date(timeIntervalSince1970: renamed - 1)
        return neighbors.contains { neighbor in
            let created = try? neighbor.resourceValues(forKeys: [.creationDateKey]).creationDate
            return neighbor.lastPathComponent != newName && created.map { $0 >= justBefore } == true
        }
    }

    private static func realPath(of url: URL) -> String? {
        guard let path = Darwin.realpath(url.path, nil) else {
            return nil
        }
        defer { Darwin.free(path) }
        return String(cString: path)
    }
}
