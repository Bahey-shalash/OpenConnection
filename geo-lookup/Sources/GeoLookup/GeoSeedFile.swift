import Darwin
import Foundation

/// Reads the database shipped inside the app. That folder may be writable by the app's owner while the reader is root, and the file system
/// port's `read` follows links, so the file is opened here: once, without following a link, and only a regular file is read.
enum GeoSeedFile {
    /// As much as an update may download; the shipped database has about 50 MB.
    static let maximumBytes = 400_000_000

    /// The whole file, or nil when there is none (a build without a database).
    static func read(_ url: URL) throws(GeoError) -> Data? {
        guard let (handle, size) = try open(url) else { return nil }
        guard size <= maximumBytes else { throw .tooLarge }
        do { return try handle.read(upToCount: size) ?? Data() } catch { throw .invalidInput("it cannot be read") }
    }

    /// The dataset date in the header, without reading the file behind it; nil when there is no header to be had.
    static func datasetSeconds(_ url: URL) -> Int64? {
        guard let found = try? open(url), let header = try? found.handle.read(upToCount: GeoFormat.headerSize), header.count == GeoFormat.headerSize,
            Array(header.prefix(8)) == GeoFormat.magic
        else { return nil }
        return header.geoU64(16).map { Int64(bitPattern: $0) }
    }

    private static func open(_ url: URL) throws(GeoError) -> (handle: FileHandle, size: Int)? {
        // Without O_NONBLOCK a pipe with that name would hold the daemon up for ever.
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw .invalidInput(errno == ELOOP ? "it is a link" : "it cannot be opened (error \(errno))")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        // Asked of the open file, not of the path, so what is checked is what is read.
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { throw .invalidInput("it is not a plain file") }
        return (handle, Int(status.st_size))
    }
}
