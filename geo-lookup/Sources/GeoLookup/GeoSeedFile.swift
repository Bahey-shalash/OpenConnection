import Darwin
import Foundation

/// Reads the database shipped inside the app. That folder may be writable by the app's owner while the reader is root, and the file system
/// port's `read` follows links, so the file is opened here: once, without following a link, and only a regular file is read.
enum GeoSeedFile {
    /// As much as an update may download; the shipped database has about 50 MB.
    static let maximumBytes = 400_000_000

    /// The whole file, or nil when there is none (a build without a database).
    static func read(_ url: URL) throws(GeoError) -> Data? {
        // Without O_NONBLOCK a pipe with that name would hold the daemon up for ever.
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw .invalidInput(errno == ELOOP ? "it is a link" : "it cannot be opened (error \(errno))")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        // Asked of the open file, not of the path, so what is checked is what is read.
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { throw .invalidInput("it is not a plain file") }
        guard status.st_size <= maximumBytes else { throw .tooLarge }
        do { return try handle.read(upToCount: Int(status.st_size)) ?? Data() } catch { throw .invalidInput("it cannot be read") }
    }
}
