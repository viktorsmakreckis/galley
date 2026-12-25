import Darwin

/// The calls in which a disk can say late that it didn't take the text. A network share often keeps what it gets to
/// itself at first, and only here it says that it is full. Each answers with an error number, or 0. Tests put a disk
/// that fails in their place.
public struct DiskCalls: Sendable {
    /// What disks answer that don't know the question. The text can be there all the same.
    private static let unknownCall: Set<Int32> = [ENOTSUP, EOPNOTSUPP, ENOTTY, EINVAL, ENOSYS]

    var fsync: @Sendable (Int32) -> Int32 = { Darwin.fsync($0) == 0 ? 0 : errno }
    var fcntl: @Sendable (Int32, Int32) -> Int32 = { Darwin.fcntl($0, $1) == 0 ? 0 : errno }
    var close: @Sendable (Int32) -> Int32 = { Darwin.close($0) == 0 ? 0 : errno }
    var fstat: @Sendable (Int32, UnsafeMutablePointer<stat>) -> Int32 = { Darwin.fstat($0, $1) == 0 ? 0 : errno }

    public init() {}

    static func isRefusal(_ code: Int32) -> Bool {
        code != 0 && !unknownCall.contains(code)
    }

    /// `command` is `F_BARRIERFSYNC` or `F_FULLFSYNC`. NFS reports an error only once, so nobody is asked again after one.
    func sync(_ fd: Int32, _ command: Int32) -> Int32 {
        let code = fcntl(fd, command)
        return code == EPERM || Self.unknownCall.contains(code) ? fsync(fd) : code
    }

    /// Waits until the disk has the file at `path` and its name for good.
    func flush(_ path: String) -> (operation: String, code: Int32) {
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            return ("open", errno)
        }
        let synced = sync(fd, F_FULLFSYNC)
        // SMB keeps an error for the next `close`, which is this one.
        let closed = close(fd)
        return Self.isRefusal(synced) || closed == 0 ? ("fsync", synced) : ("close", closed)
    }
}
