import Darwin
import Foundation

public struct AtomicWriteResult: Sendable, Equatable, Hashable {
    public let identity: FileIdentity
    public let bytesWritten: Int
    public let posixPermissions: UInt16

    public init(identity: FileIdentity, bytesWritten: Int, posixPermissions: UInt16) {
        self.identity = identity
        self.bytesWritten = bytesWritten
        self.posixPermissions = posixPermissions
    }
}

public enum AtomicFileWriterError: Error, Sendable, Equatable {
    case invalidDestinationURL(URL)
    case posixError(operation: String, code: Int32, path: String)
    case targetChanged(path: String)
    case targetMissing(path: String)
    case linksInACircle(path: String)
    case folderMissing(path: String)
    case linkChanged(path: String)
}

public enum AtomicFileWriter: Sendable {
    private static let kernelManagedXattrs: Set<String> = [
        "com.apple.provenance",
        "com.apple.macl"
    ]
    private static let maxXattrRangeRetries = 8
    /// As many as the kernel follows.
    private static let maxLinks = 32

    /// The file a save to `destinationURL` has to write: the one at the end of every link, also when it
    /// doesn't exist yet. `write` replaces what is at its path, so a link there would become a file.
    public static func followingLinks(_ destinationURL: URL) throws -> URL {
        let startPath = destinationURL.path(percentEncoded: false)
        var path = startPath
        var linksFollowed = 0
        while let target = try linkTarget(at: path) {
            linksFollowed += 1
            guard linksFollowed <= maxLinks else {
                throw AtomicFileWriterError.linksInACircle(path: startPath)
            }
            path = target.hasPrefix("/") ? target : (path as NSString).deletingLastPathComponent + "/" + target
        }

        // Only the file system knows what “..” means behind a link to a folder.
        let folderPath = (path as NSString).deletingLastPathComponent
        guard let folder = Darwin.realpath(folderPath, nil) else {
            switch errno {
            case ENOENT, ENOTDIR:
                throw AtomicFileWriterError.folderMissing(path: folderPath)
            case ELOOP:
                throw AtomicFileWriterError.linksInACircle(path: startPath)
            case let code:
                throw AtomicFileWriterError.posixError(operation: "realpath", code: code, path: folderPath)
            }
        }
        defer { Darwin.free(folder) }
        return URL(fileURLWithPath: String(cString: folder), isDirectory: true)
            .appendingPathComponent((path as NSString).lastPathComponent, isDirectory: false)
    }

    /// `nil` when there is no link at `path`.
    private static func linkTarget(at path: String) throws -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let length = buffer.withUnsafeMutableBytes { rawBuffer in
            Darwin.readlink(path, rawBuffer.baseAddress?.assumingMemoryBound(to: CChar.self), rawBuffer.count)
        }
        guard length < 0 else {
            return String(decoding: buffer[..<length], as: UTF8.self)
        }
        switch errno {
        case EINVAL, ENOENT, ENOTDIR:
            return nil
        case ELOOP:
            throw AtomicFileWriterError.linksInACircle(path: path)
        case let code:
            throw AtomicFileWriterError.posixError(operation: "readlink", code: code, path: path)
        }
    }

    /// With `replaceable`, the file at `destinationURL` stays as it is unless it is one of those.
    public static func write(
        _ data: Data,
        to destinationURL: URL,
        permissions: UInt16? = nil,
        replacing replaceable: ReplaceableFile? = nil,
        beforeRename: ((FileIdentity) -> Void)? = nil
    ) throws -> AtomicWriteResult {
        guard destinationURL.isFileURL, !destinationURL.hasDirectoryPath else {
            throw AtomicFileWriterError.invalidDestinationURL(destinationURL)
        }

        let targetPath = destinationURL.path(percentEncoded: false)
        guard !targetPath.isEmpty, targetPath != "/" else {
            throw AtomicFileWriterError.invalidDestinationURL(destinationURL)
        }

        let directoryPath = destinationURL.deletingLastPathComponent().path(percentEncoded: false)
        guard !directoryPath.isEmpty else {
            throw AtomicFileWriterError.invalidDestinationURL(destinationURL)
        }

        var existingStat = stat()
        let targetExists: Bool
        if Darwin.lstat(targetPath, &existingStat) == 0 {
            if (existingStat.st_mode & S_IFMT) == S_IFDIR {
                throw AtomicFileWriterError.posixError(operation: "lstat", code: EISDIR, path: targetPath)
            }
            targetExists = true
        } else {
            let err = errno
            if err == ENOENT {
                targetExists = false
            } else {
                throw AtomicFileWriterError.posixError(operation: "lstat", code: err, path: targetPath)
            }
        }

        let resolvedPermissions: UInt16
        if let permissions {
            resolvedPermissions = permissions & 0o7777
        } else if targetExists {
            resolvedPermissions = UInt16(existingStat.st_mode & 0o7777)
        } else {
            resolvedPermissions = 0o644
        }

        let tempName = ".galley-tmp-\(UUID().uuidString).tmp"
        let tempPath = destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(tempName, isDirectory: false)
            .path(percentEncoded: false)

        let fd = Darwin.open(
            tempPath,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,
            mode_t(0o600)
        )
        if fd < 0 {
            throw AtomicFileWriterError.posixError(operation: "open", code: errno, path: tempPath)
        }

        var fdOpen = true
        var renamed = false
        defer {
            if fdOpen {
                _ = Darwin.close(fd)
            }
            if !renamed {
                _ = Darwin.unlink(tempPath)
            }
        }

        let totalBytes = data.count
        try writeAllBytes(data, to: fd, tempPath: tempPath)
        let digest = FileIdentity.sha256(of: data)

        if Darwin.fchmod(fd, mode_t(resolvedPermissions)) != 0 {
            throw AtomicFileWriterError.posixError(operation: "fchmod", code: errno, path: tempPath)
        }

        if targetExists {
            try copyExtendedAttributes(from: targetPath, to: fd, tempPath: tempPath)
        }

        var tempStat = stat()
        if Darwin.fstat(fd, &tempStat) != 0 {
            throw AtomicFileWriterError.posixError(operation: "fstat", code: errno, path: tempPath)
        }

        fdOpen = false
        if Darwin.close(fd) != 0 {
            throw AtomicFileWriterError.posixError(operation: "close", code: errno, path: tempPath)
        }

        try replaceable?.check(path: targetPath)

        let identity = FileIdentity(inode: UInt64(tempStat.st_ino), sha256: digest)
        beforeRename?(identity)

        if replaceable != nil, !targetExists {
            renamed = try renameIfNothingIsThere(tempPath, to: targetPath)
        }
        if !renamed, Darwin.rename(tempPath, targetPath) != 0 {
            throw AtomicFileWriterError.posixError(operation: "rename", code: errno, path: targetPath)
        }
        renamed = true

        return AtomicWriteResult(
            identity: identity,
            bytesWritten: totalBytes,
            posixPermissions: resolvedPermissions
        )
    }

    /// Lets the volume decide whether the name is free, because each has its own idea of which names are
    /// the same. Returns `false` where the volume can't do that, such as on ExFAT.
    private static func renameIfNothingIsThere(_ tempPath: String, to targetPath: String) throws -> Bool {
        if Darwin.renamex_np(tempPath, targetPath, UInt32(RENAME_EXCL)) == 0 {
            return true
        }
        switch errno {
        case ENOTSUP:
            return false
        case EEXIST:
            throw AtomicFileWriterError.targetChanged(path: targetPath)
        case let code:
            throw AtomicFileWriterError.posixError(operation: "rename", code: code, path: targetPath)
        }
    }

    private static func writeAllBytes(_ data: Data, to fd: Int32, tempPath: String) throws {
        let totalBytes = data.count
        guard totalBytes > 0 else {
            return
        }
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                return
            }
            var written = 0
            while written < totalBytes {
                let remaining = totalBytes - written
                let result = Darwin.write(fd, baseAddress.advanced(by: written), remaining)
                if result < 0 {
                    let err = errno
                    if err == EINTR {
                        continue
                    }
                    throw AtomicFileWriterError.posixError(operation: "write", code: err, path: tempPath)
                }
                if result == 0 {
                    throw AtomicFileWriterError.posixError(operation: "write", code: EIO, path: tempPath)
                }
                written += result
            }
        }
    }

    private static func copyExtendedAttributes(
        from sourcePath: String,
        to destinationFD: Int32,
        tempPath: String
    ) throws {
        let names = try listExtendedAttributeNames(at: sourcePath)
        for name in names {
            guard let value = try readExtendedAttribute(named: name, at: sourcePath) else {
                continue
            }
            let status: Int32
            if value.isEmpty {
                var emptyByte: UInt8 = 0
                status = Darwin.fsetxattr(destinationFD, name, &emptyByte, 0, 0, 0)
            } else {
                status = value.withUnsafeBytes { rawBuffer in
                    Darwin.fsetxattr(destinationFD, name, rawBuffer.baseAddress, value.count, 0, 0)
                }
            }
            if status != 0 {
                let err = errno
                if err == EPERM && kernelManagedXattrs.contains(name) {
                    continue
                }
                throw AtomicFileWriterError.posixError(operation: "fsetxattr", code: err, path: tempPath)
            }
        }
    }

    private static func listExtendedAttributeNames(at path: String) throws -> [String] {
        for _ in 0..<maxXattrRangeRetries {
            let requiredSize = Darwin.listxattr(path, nil, 0, XATTR_NOFOLLOW)
            if requiredSize < 0 {
                let err = errno
                if err == ENOTSUP {
                    return []
                }
                throw AtomicFileWriterError.posixError(operation: "listxattr", code: err, path: path)
            }
            if requiredSize == 0 {
                return []
            }

            var buffer = [UInt8](repeating: 0, count: requiredSize)
            let actualSize = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let baseAddress = rawBuffer.baseAddress?.assumingMemoryBound(to: CChar.self) else {
                    return 0
                }
                return Darwin.listxattr(path, baseAddress, requiredSize, XATTR_NOFOLLOW)
            }

            if actualSize < 0 {
                let err = errno
                if err == ERANGE {
                    continue
                }
                throw AtomicFileWriterError.posixError(operation: "listxattr", code: err, path: path)
            }

            var names: [String] = []
            var start = 0
            for index in 0..<actualSize where buffer[index] == 0 {
                if index > start {
                    names.append(String(decoding: buffer[start..<index], as: UTF8.self))
                }
                start = index + 1
            }
            return names
        }

        throw AtomicFileWriterError.posixError(operation: "listxattr", code: ERANGE, path: path)
    }

    private static func readExtendedAttribute(named name: String, at path: String) throws -> [UInt8]? {
        for _ in 0..<maxXattrRangeRetries {
            let requiredSize = Darwin.getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            if requiredSize < 0 {
                let err = errno
                if err == ENOATTR || (err == EPERM && kernelManagedXattrs.contains(name)) {
                    return nil
                }
                throw AtomicFileWriterError.posixError(operation: "getxattr", code: err, path: path)
            }
            if requiredSize == 0 {
                return []
            }

            var buffer = [UInt8](repeating: 0, count: requiredSize)
            let actualSize = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                Darwin.getxattr(path, name, rawBuffer.baseAddress, requiredSize, 0, XATTR_NOFOLLOW)
            }

            if actualSize < 0 {
                let err = errno
                if err == ERANGE {
                    continue
                }
                if err == ENOATTR || (err == EPERM && kernelManagedXattrs.contains(name)) {
                    return nil
                }
                throw AtomicFileWriterError.posixError(operation: "getxattr", code: err, path: path)
            }

            if actualSize < buffer.count {
                buffer.removeLast(buffer.count - actualSize)
            }
            return buffer
        }

        throw AtomicFileWriterError.posixError(operation: "getxattr", code: ERANGE, path: path)
    }
}
