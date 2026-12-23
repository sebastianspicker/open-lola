// Writes the run token owner-only, without following links and without replacing a file that is not a token of this app.
import Darwin
import Foundation

/// The token file is in the way of a run. The message names the path, never a token.
struct AppSessionTokenFileError: Error, LocalizedError, Equatable {
    let path: String

    var errorDescription: String? {
        "The run was not started: \(path) holds something other than a session token of this app and is not replaced. "
            + "Move it or choose another report path."
    }
}

enum AppSessionTokenFile {
    /// Longest content still read as a token; a UUID with a newline is shorter.
    private static let maximumTokenBytes = 64

    /// Creates the file, or rewrites an earlier token through the same descriptor that was checked,
    /// so no other file can take its place between the check and the write.
    static func write(_ token: String, path: String) throws {
        var created = true
        var descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        if descriptor < 0, errno == EEXIST {
            created = false
            descriptor = open(path, O_RDWR | O_NOFOLLOW | O_NONBLOCK)
        }
        guard descriptor >= 0 else {
            if errno == ELOOP || errno == EISDIR {
                throw AppSessionTokenFileError(path: path)
            }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(descriptor) }
        if !created, !holdsToken(descriptor) {
            throw AppSessionTokenFileError(path: path)
        }
        let bytes = Array(token.utf8)
        guard fchmod(descriptor, mode_t(0o600)) == 0,
              bytes.withUnsafeBytes({ pwrite(descriptor, $0.baseAddress, $0.count, 0) }) == bytes.count,
              ftruncate(descriptor, off_t(bytes.count)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// A regular file of this user, with one name, whose whole content is a UUID. An empty one is what an
    /// interrupted write leaves; it holds nothing to lose.
    private static func holdsToken(_ descriptor: Int32) -> Bool {
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1,
              info.st_uid == getuid(),
              info.st_size <= maximumTokenBytes else {
            return false
        }
        if info.st_size == 0 {
            return true
        }
        var buffer = [UInt8](repeating: 0, count: maximumTokenBytes)
        let count = buffer.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, $0.count, 0) }
        guard count > 0, let text = String(bytes: buffer.prefix(count), encoding: .utf8) else {
            return false
        }
        return UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
    }
}
