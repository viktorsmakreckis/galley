import Foundation
import GalleyCore

public enum LinkFollowError: LocalizedError, Equatable {
    case missingFile(path: String)
    case folder(path: String)
    case notText(path: String)
    case noBaseFolder(path: String)
    case missingHeading(anchor: String, fileName: String)
    case cannotOpen(URL)

    public var errorDescription: String? {
        switch self {
        case .missingFile(let path):
            return "“\(path)” doesn’t exist."
        case .folder(let path):
            return "“\(path)” is a folder."
        case .notText(let path):
            return "“\(path)” isn’t a text file."
        case .noBaseFolder(let path):
            return "Galley can’t find “\(path)” from an unsaved document."
        case .missingHeading(let anchor, let fileName):
            return "“\(fileName)” has no heading “#\(anchor)”."
        case .cannotOpen(let url):
            return "No app could open “\(LinkAddress.shortened(url, limit: 200))”."
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .missingFile:
            return "Check the path in the link. It’s read from the folder of the file you’re editing."
        case .folder, .notText:
            return "Galley follows links to text files."
        case .noBaseFolder:
            return "Save the document first. Links are read from its folder."
        case .missingHeading:
            return "The heading may have been renamed or removed."
        case .cannotOpen:
            return nil
        }
    }
}

public enum LinkedFile {
    /// The existing text file a link's path names.
    ///
    /// Relative paths start at the folder of `documentURL`. A leading `/` means the workspace root,
    /// as it does on GitHub, and falls back to an absolute path when nothing is there.
    public static func locate(path: String, from documentURL: URL?, workspaceRoot: URL?) throws -> URL {
        let candidates = places(for: path, from: documentURL, workspaceRoot: workspaceRoot)
        guard !candidates.isEmpty else {
            throw LinkFollowError.noBaseFolder(path: path)
        }

        for url in candidates {
            var info = stat()
            guard stat(url.path(percentEncoded: false), &info) == 0 else {
                continue
            }
            let type = info.st_mode & S_IFMT
            guard type != S_IFDIR else {
                throw LinkFollowError.folder(path: path)
            }
            // Opening a FIFO blocks until something writes to it.
            guard type == S_IFREG, try looksLikeText(url) else {
                throw LinkFollowError.notText(path: path)
            }
            return url
        }
        throw LinkFollowError.missingFile(path: path)
    }

    /// Where the path can lead, first the place that wins. Nothing has to be there. Empty for a relative path without
    /// a folder to start from.
    static func places(for path: String, from documentURL: URL?, workspaceRoot: URL?) -> [URL] {
        var places: [URL] = []
        if path.hasPrefix("/") {
            if let workspaceRoot {
                places.append(workspaceRoot.appendingPathComponent(String(path.dropFirst())))
            }
            places.append(URL(fileURLWithPath: path))
        } else if let baseFolder = documentURL?.deletingLastPathComponent() ?? workspaceRoot {
            places.append(baseFolder.appendingPathComponent(path))
        }
        return places.map { URL(fileURLWithPath: $0.standardizedFileURL.path(percentEncoded: false)) }
    }

    /// Git's test for binary content: a NUL byte near the start. UTF-16 text has them too, so a
    /// byte order mark counts as text.
    private static func looksLikeText(_ url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: 8_000) ?? Data()
        let hasUTF16Mark = head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF])
        return hasUTF16Mark || !head.contains(0)
    }
}
