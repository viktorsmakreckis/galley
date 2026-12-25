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
    public enum ReadOnlyReason: Sendable, Equatable {
        case permissions
        /// “Locked” in the Finder.
        case locked
        case disk
    }

    case invalidDestinationURL(URL)
    case posixError(operation: String, code: Int32, path: String)
    case targetChanged(path: String)
    case targetMissing(path: String)
    case linksInACircle(path: String)
    case folderMissing(path: String)
    case linkChanged(path: String)
    case readOnly(path: String, reason: ReadOnlyReason)
    /// Nothing was written. A new file in place of the old one would lose something that belongs to it, or isn't
    /// allowed. Bring the text to safety and call `writeInPlace`.
    case needsWriteInPlace(path: String)
    /// A write in place stopped halfway, and the file holds neither the old text nor the new one for sure.
    case leftDamaged(path: String, code: Int32)

    /// Whether `flush` found out that the disk doesn't have the text. A file that can't be opened again says nothing
    /// about that, because it can have been moved, unless the disk is gone.
    public var isRefusal: Bool {
        guard case .posixError(let operation, let code, _) = self else {
            return false
        }
        return operation == "open" ? code == EIO || code == ENXIO : DiskCalls.isRefusal(code)
    }
}

public enum AtomicFileWriter: Sendable {
    private static let kernelManagedXattrs: Set<String> = [
        "com.apple.provenance",
        "com.apple.macl"
    ]
    private static let maxXattrRangeRetries = 8
    /// As many as the kernel follows.
    private static let maxLinks = 32
    private static let temporaryPrefix = ".galley-tmp-"
    private static let temporarySuffix = ".tmp"

    /// Whether a save uses `name` for the file it writes before it takes the place of the real one.
    public static func isTemporaryFile(named name: some StringProtocol) -> Bool {
        name.hasPrefix(temporaryPrefix) && name.hasSuffix(temporarySuffix)
    }

    /// Removes the files that saves left behind because their process ended before the rename.
    public static func removeLeftovers(in folderURL: URL) {
        let folderPath = folderURL.path(percentEncoded: false)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folderPath)) ?? []
        for name in names where isTemporaryFile(named: name) {
            let path = (folderPath as NSString).appendingPathComponent(name)
            var info = stat()
            if Darwin.lstat(path, &info) == 0, isLeftover(name, info) {
                _ = Darwin.unlink(path)
            }
        }
    }

    /// A file that is younger than a day can still be in use, on a shared disk also by another Mac.
    static func isLeftover(_ name: String, _ info: stat, now: time_t = time(nil)) -> Bool {
        let id = name.dropFirst(temporaryPrefix.count).dropLast(temporarySuffix.count)
        return isTemporaryFile(named: name) && UUID(uuidString: String(id)) != nil
            && info.st_mode & S_IFMT == S_IFREG && info.st_uid == geteuid()
            && now - info.st_mtimespec.tv_sec > 24 * 60 * 60
    }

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

    /// Puts a new file in place of the one at `destinationURL`. Whatever goes wrong, the old one or the new one is there
    /// as a whole. The new one takes over what belongs to the old one, and `permissionsOfNewFile` count only without one.
    ///
    /// With `replaceable`, the file at `destinationURL` stays as it is unless it is one of those.
    public static func write(
        _ data: Data,
        to destinationURL: URL,
        permissionsOfNewFile: UInt16 = 0o644,
        replacing replaceable: ReplaceableFile? = nil,
        disk: DiskCalls = DiskCalls(),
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

        let isRegularFile = targetExists && existingStat.st_mode & S_IFMT == S_IFREG
        func isDenied(_ code: Int32) -> Bool {
            isRegularFile && (code == EACCES || code == EPERM)
        }
        if isRegularFile {
            // Only `open` knows. A network share has rules of its own, and `access` doesn't ask it.
            _ = Darwin.close(try openForWriting(targetPath, O_WRONLY))
            if existingStat.st_nlink > 1 || Darwin.access(targetPath, _DELETE_OK) != 0 && isDenied(errno) {
                throw AtomicFileWriterError.needsWriteInPlace(path: targetPath)
            }
        }
        let resolvedPermissions = (targetExists ? UInt16(existingStat.st_mode) : permissionsOfNewFile) & 0o7777

        let tempName = "\(temporaryPrefix)\(UUID().uuidString)\(temporarySuffix)"
        let tempPath = destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(tempName, isDirectory: false)
            .path(percentEncoded: false)

        let fd = Darwin.open(
            tempPath,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
            mode_t(0o600)
        )
        if fd < 0 {
            let code = errno
            throw isDenied(code)
                ? AtomicFileWriterError.needsWriteInPlace(path: targetPath)
                : AtomicFileWriterError.posixError(operation: "open", code: code, path: tempPath)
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
        // The rules a new file gets from its folder can forbid to rename and even to delete it.
        let inheritedRules = AccessRules(at: tempPath)
        if inheritedRules != nil {
            AccessRules.removeAll(at: tempPath)
        }

        try writeAllBytes(data, to: fd, path: tempPath)
        let digest = FileIdentity.sha256(of: data)

        var tempStat = stat()
        let statCode = disk.fstat(fd, &tempStat)
        guard statCode == 0 else {
            throw AtomicFileWriterError.posixError(operation: "fstat", code: statCode, path: tempPath)
        }
        // Nobody but the administrator can give a file away.
        if isRegularFile, existingStat.st_uid != tempStat.st_uid
            || existingStat.st_gid != tempStat.st_gid && Darwin.fchown(fd, uid_t.max, existingStat.st_gid) != 0
        {
            throw AtomicFileWriterError.needsWriteInPlace(path: targetPath)
        }

        if targetExists {
            try copyExtendedAttributes(from: targetPath, to: fd, tempPath: tempPath)
            setCreationDate(existingStat.st_birthtimespec, of: fd)
        }
        // Last, because rules and mode can forbid the steps above. The rules go first, because the mode alone can let
        // somebody in whom they keep out.
        if targetExists, let rules = AccessRules(at: targetPath), !rules.set(at: tempPath) {
            throw AtomicFileWriterError.needsWriteInPlace(path: targetPath)
        }
        if Darwin.fchmod(fd, mode_t(resolvedPermissions)) != 0 {
            throw AtomicFileWriterError.posixError(operation: "fchmod", code: errno, path: tempPath)
        }

        // A power cut must not leave the name on a file whose text never got to the disk.
        let syncCode = disk.sync(fd, F_BARRIERFSYNC)
        guard !DiskCalls.isRefusal(syncCode) else {
            throw AtomicFileWriterError.posixError(operation: "fsync", code: syncCode, path: tempPath)
        }

        fdOpen = false
        let closeCode = disk.close(fd)
        guard closeCode == 0 else {
            throw AtomicFileWriterError.posixError(operation: "close", code: closeCode, path: tempPath)
        }

        try replaceable?.check(path: targetPath)

        let identity = FileIdentity(inode: UInt64(tempStat.st_ino), sha256: digest)
        beforeRename?(identity)

        if replaceable != nil, !targetExists {
            renamed = try renameIfNothingIsThere(tempPath, to: targetPath)
        }
        if !renamed, Darwin.rename(tempPath, targetPath) != 0 {
            let code = errno
            throw isDenied(code)
                ? AtomicFileWriterError.needsWriteInPlace(path: targetPath)
                : AtomicFileWriterError.posixError(operation: "rename", code: code, path: targetPath)
        }
        renamed = true
        if !targetExists {
            _ = inheritedRules?.set(at: targetPath)
        }

        return AtomicWriteResult(
            identity: identity,
            bytesWritten: data.count,
            posixPermissions: resolvedPermissions
        )
    }

    /// Writes into the file itself, which keeps all that belongs to it, its other names too. A crash halfway leaves a
    /// damaged file, so the text has to be in a safe place before.
    public static func writeInPlace(
        _ data: Data,
        to fileURL: URL,
        replacing replaceable: ReplaceableFile? = nil,
        disk: DiskCalls = DiskCalls(),
        beforeWriting: ((FileIdentity) -> Void)? = nil
    ) throws -> AtomicWriteResult {
        let path = fileURL.path(percentEncoded: false)
        let fd = try openForWriting(path, O_RDWR)
        var fdOpen = true
        defer {
            if fdOpen {
                _ = Darwin.close(fd)
            }
        }
        // From here on, everything is about the open file, even if another one gets its name.
        let old = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() ?? Data()
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0 else {
            throw AtomicFileWriterError.posixError(operation: "fstat", code: errno, path: path)
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size == old.count else {
            throw AtomicFileWriterError.targetChanged(path: path)
        }
        try replaceable?.check(path: path, info: info, contents: old)

        let identity = FileIdentity(inode: UInt64(info.st_ino), sha256: FileIdentity.sha256(of: data))
        beforeWriting?(identity)
        // Also when nothing seems to change. After a write that a share refused, its cache can still show the new text.
        fdOpen = false
        try replaceContents(of: fd, old: old, with: data, path: path, disk: disk)

        var current = stat()
        guard Darwin.lstat(path, &current) == 0 else {
            throw AtomicFileWriterError.targetMissing(path: path)
        }
        guard current.st_ino == info.st_ino, current.st_dev == info.st_dev else {
            throw AtomicFileWriterError.targetChanged(path: path)
        }
        return AtomicWriteResult(
            identity: identity,
            bytesWritten: data.count,
            posixPermissions: UInt16(info.st_mode & 0o7777)
        )
    }

    /// Closes `fd` as well, because that can be the only call that fails.
    private static func replaceContents(
        of fd: Int32, old: Data, with new: Data, path: String, disk: DiskCalls
    ) throws {
        func sync() throws {
            let code = disk.fsync(fd)
            if DiskCalls.isRefusal(code) {
                throw AtomicFileWriterError.posixError(operation: "fsync", code: code, path: path)
            }
        }
        func setLength(_ length: Int) throws {
            guard Darwin.ftruncate(fd, off_t(length)) == 0 else {
                throw AtomicFileWriterError.posixError(operation: "ftruncate", code: errno, path: path)
            }
        }
        func put(_ text: Data) throws {
            try writeAllBytes(text.prefix(old.count), to: fd, path: path)
            // NFS forgets that a write failed when the length changes.
            try sync()
            try setLength(text.count)
            try sync()
        }
        func leftDamaged(_ error: any Error) -> AtomicFileWriterError {
            guard case AtomicFileWriterError.posixError(_, let code, _) = error else {
                return .leftDamaged(path: path, code: EIO)
            }
            return .leftDamaged(path: path, code: code)
        }

        // Most disks need room only for the part that makes the file longer. It goes first, while the old text is
        // still whole.
        if new.count > old.count {
            do {
                try writeAllBytes(new.dropFirst(old.count), to: fd, at: old.count, path: path)
                try sync()
            } catch {
                defer { _ = disk.close(fd) }
                guard (try? setLength(old.count)) != nil else {
                    throw leftDamaged(error)
                }
                throw error
            }
        }
        do {
            try put(new)
        } catch {
            let isOldTextBack = (try? put(old)) != nil
            guard disk.close(fd) == 0, isOldTextBack else {
                throw leftDamaged(error)
            }
            throw error
        }
        let code = disk.close(fd)
        guard code == 0 else {
            throw AtomicFileWriterError.leftDamaged(path: path, code: code)
        }
    }

    /// Waits until the disk has the file for good. Until then a power cut can bring the old text back. A slow disk
    /// takes seconds for this, and many USB disks and network shares can't do it.
    public static func flush(_ fileURL: URL, disk: DiskCalls = DiskCalls()) throws {
        let path = fileURL.path(percentEncoded: false)
        let (operation, code) = disk.flush(path)
        guard code == 0 else {
            throw AtomicFileWriterError.posixError(operation: operation, code: code, path: path)
        }
    }

    private static func openForWriting(_ path: String, _ access: Int32) throws -> Int32 {
        let fd = Darwin.open(path, access | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd < 0 else {
            return fd
        }
        switch errno {
        case EROFS:
            throw AtomicFileWriterError.readOnly(path: path, reason: .disk)
        case let code where code == EACCES || code == EPERM:
            var info = stat()
            let locks = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)
            let isLocked = Darwin.lstat(path, &info) == 0 && info.st_flags & locks != 0
            throw AtomicFileWriterError.readOnly(path: path, reason: isLocked ? .locked : .permissions)
        case ENOENT:
            throw AtomicFileWriterError.targetMissing(path: path)
        case ELOOP:
            // `path` is where all links have ended, so this one is new.
            throw AtomicFileWriterError.linkChanged(path: path)
        case let code:
            throw AtomicFileWriterError.posixError(operation: "open", code: code, path: path)
        }
    }

    private static func setCreationDate(_ date: timespec, of fd: Int32) {
        var date = date
        var attributes = attrlist()
        attributes.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        _ = Darwin.fsetattrlist(fd, &attributes, &date, MemoryLayout<timespec>.size, 0)
    }

    /// An access control list (ACL). Disks that know none count as having none.
    private final class AccessRules {
        private let list: acl_t

        init?(at path: String) {
            guard let list = acl_get_link_np(path, ACL_TYPE_EXTENDED) else {
                return nil
            }
            self.list = list
        }

        deinit {
            acl_free(UnsafeMutableRawPointer(list))
        }

        func set(at path: String) -> Bool {
            acl_set_link_np(path, ACL_TYPE_EXTENDED, list) == 0
        }

        static func removeAll(at path: String) {
            guard let none = acl_init(1) else {
                return
            }
            acl_set_link_np(path, ACL_TYPE_EXTENDED, none)
            acl_free(UnsafeMutableRawPointer(none))
        }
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

    private static func writeAllBytes(_ data: Data, to fd: Int32, at offset: Int = 0, path: String) throws {
        try data.withUnsafeBytes { bytes in
            var rest = bytes[...]
            while !rest.isEmpty {
                let written = Darwin.pwrite(
                    fd, UnsafeRawBufferPointer(rebasing: rest).baseAddress, rest.count, off_t(offset + rest.startIndex)
                )
                if written < 0, errno == EINTR {
                    continue
                }
                guard written > 0 else {
                    throw AtomicFileWriterError.posixError(operation: "write", code: written < 0 ? errno : EIO, path: path)
                }
                rest = rest.dropFirst(written)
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
