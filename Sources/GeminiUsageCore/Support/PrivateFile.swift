import Foundation

/// Writes files that may hold personal data (e.g. the usage snapshot with the account e-mail).
public enum PrivateFile {
    /// Writes `data` to `url`, readable by the owner only from the first byte (mode 0600) and
    /// replaced atomically: the bytes go to an exclusive (O_EXCL) temporary file in the same
    /// directory, which is then renamed over `url`, so readers see the old or the new file, never
    /// a partial one. Missing parent folders are created with mode 0700. On failure `url` is left
    /// as it was and the temporary file is removed.
    public static func write(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let tempPath = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp").path
        let fd = open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var renamed = false
        defer {
            if !renamed { unlink(tempPath) }
        }
        let wroteAll = data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> Bool in
            guard var pointer = buffer.baseAddress else { return true }
            var remaining = buffer.count
            while remaining > 0 {
                let written = Darwin.write(fd, pointer, remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                pointer += written
                remaining -= written
            }
            return true
        }
        let closed = close(fd) == 0
        guard wroteAll, closed else { throw POSIXError(.EIO) }
        guard rename(tempPath, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        renamed = true
    }
}
