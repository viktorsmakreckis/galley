import CryptoKit
import Darwin
import Foundation

/// Which files Galley loads. It looks at no more than the start of a file, so the answer is there at once.
enum TextFileCheck {
    static let largestSizeWithoutAsking = 5 * 1024 * 1024

    static let headLength = 8 * 1024
    private static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdx"]
    /// UTF-16 text is full of zero bytes, and its mark says so.
    private static let byteOrderMarks: [[UInt8]] = [[0xFF, 0xFE], [0xFE, 0xFF], [0xEF, 0xBB, 0xBF]]

    /// Says nothing about a file that can't be opened. Reading it tells why.
    static func check(_ url: URL, allowsLargeFile: Bool) throws {
        let path = url.path(percentEncoded: false)
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            return
        }
        defer {
            _ = Darwin.close(fd)
        }
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0 else {
            return
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw CoordinatedDocumentIOError.notRegularFile(path: path)
        }
        try check(fd, path: path, byteCount: Int64(info.st_size), allowsLargeFile: allowsLargeFile)
    }

    /// Leaves the position in the file where it is.
    static func check(_ fd: Int32, path: String, byteCount: Int64, allowsLargeFile: Bool) throws {
        try check(head: head(of: fd)[...], path: path, byteCount: byteCount, allowsLargeFile: allowsLargeFile)
    }

    /// `head` is the start of the file, no longer than `headLength`.
    static func check(head: ArraySlice<UInt8>, path: String, byteCount: Int64, allowsLargeFile: Bool) throws {
        if head.contains(0), !byteOrderMarks.contains(where: head.starts(with:)) {
            throw CoordinatedDocumentIOError.binaryFile(path: path)
        }
        if byteCount > largestSizeWithoutAsking, !allowsLargeFile, !isMarkdown(path) {
            throw CoordinatedDocumentIOError.largeNonMarkdownFile(path: path, byteCount: byteCount)
        }
    }

    private static func isMarkdown(_ path: String) -> Bool {
        markdownExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// Whether the file holds the version with `sha256`, without keeping it in memory. `byteCount` is the size of that
    /// version, if it is known. A log that grows is not read again and again then.
    static func holds(_ sha256: Data, byteCount: Int?, at url: URL) -> Bool {
        let fd = Darwin.open(url.path(percentEncoded: false), O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            return false
        }
        defer {
            _ = Darwin.close(fd)
        }
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0, byteCount == nil || info.st_size == off_t(byteCount ?? 0) else {
            return false
        }
        var hash = SHA256()
        var chunk = [UInt8](repeating: 0, count: 1024 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                chunk.withUnsafeBytes { hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<count])) }
            } else if count == 0 {
                return Data(hash.finalize()) == sha256
            } else if errno != EINTR {
                return false
            }
        }
    }

    private static func head(of fd: Int32) -> [UInt8] {
        var head = [UInt8](repeating: 0, count: headLength)
        var length = 0
        while length < headLength {
            let count = head.withUnsafeMutableBytes { buffer in
                Darwin.pread(fd, buffer.baseAddress! + length, headLength - length, off_t(length))
            }
            if count > 0 {
                length += count
            } else if count == 0 || errno != EINTR {
                break
            }
        }
        return Array(head[..<length])
    }
}
