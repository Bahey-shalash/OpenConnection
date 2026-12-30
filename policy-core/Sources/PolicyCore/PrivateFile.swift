import Foundation

/// How the encrypted stores put a file on the disk.
public enum PrivateFile {
    /// Whether something has this name. Only "no such file" means no: any other failure (a folder that cannot be searched, an I/O error) is
    /// an error, because a store that takes it for an empty one starts over on top of what is there.
    public static func exists(_ url: URL) throws -> Bool {
        var status = stat()
        if lstat(url.path, &status) == 0 { return true }
        let failure = errno
        guard failure == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO) }
        return false
    }

    /// Writes `data` to a temporary file in the same folder that is created with mode 0600, puts it on the disk and renames it over `url`.
    /// The file never exists with a wider mode, not even for an instant (invariants D03, BUG-CORE-08), and a power cut leaves the old file or
    /// the new one, never an empty one. A thrown error always means the old file is still in place: no step that can fail follows the rename
    /// (BUG-SVC-07). A file that only repeats another need not be `isDurable`. `beforeRename` runs on the finished temporary file.
    public static func write(_ data: Data, to url: URL, isDurable: Bool = true, beforeRename: (URL) throws -> Void = { _ in }) throws {
        let folder = url.deletingLastPathComponent()
        let temporary = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: temporary.path]) }
        // The umask can only narrow the mode; make it exactly 0600 so the owner can read the file back.
        let modeSet = fchmod(descriptor, 0o600) == 0
        close(descriptor)
        do {
            guard modeSet else { throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: temporary.path]) }
            // The file exists with mode 0600, and writing to it in place keeps that mode.
            try data.write(to: temporary, options: [.completeFileProtectionUnlessOpen])
            if isDurable { try flush(temporary) }
            try beforeRename(temporary)
            guard rename(temporary.path, url.path) == 0 else {
                let cause = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path, NSUnderlyingErrorKey: cause])
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        // The new name counts from here on. That it is on the disk too is worth trying for, and not worth reporting the save as failed.
        if isDurable { try? flush(folder) }
    }

    private static func flush(_ file: URL) throws {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
