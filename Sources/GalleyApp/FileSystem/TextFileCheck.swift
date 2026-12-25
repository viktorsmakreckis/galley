import Darwin
import Foundation

/// Which files Galley loads. It looks at no more than the start of a file, so the answer is there at once.
enum TextFileCheck {
    static let largestSizeWithoutAsking = 5 * 1024 * 1024

    private static let headLength = 8 * 1024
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
        let head = head(of: fd)
        if head.contains(0), !byteOrderMarks.contains(where: head.starts(with:)) {
            throw CoordinatedDocumentIOError.binaryFile(path: path)
        }
        let isMarkdown = markdownExtensions.contains((path as NSString).pathExtension.lowercased())
        if byteCount > largestSizeWithoutAsking, !isMarkdown, !allowsLargeFile {
            throw CoordinatedDocumentIOError.largeNonMarkdownFile(path: path, byteCount: byteCount)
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
