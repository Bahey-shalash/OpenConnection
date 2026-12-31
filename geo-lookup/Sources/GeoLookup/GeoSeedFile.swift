import Darwin
import FileSystemPort
import Foundation

/// Reads the database shipped inside the app. That folder may be writable by the app's owner while the reader is root, and the file system
/// port's `read` follows links, so the file is opened here: once, without following a link, and only a regular file is read.
enum GeoSeedFile {
    /// As much as an update may download; the shipped database has about 50 MB.
    static let maximumBytes = 400_000_000
    /// How much of the file is held at a time while it is copied.
    static let pieceBytes = 1 << 20

    /// The whole file, or nil when there is none (a build without a database). For when no copy can be made of it.
    static func read(_ url: URL) throws(GeoError) -> Data? {
        guard let (handle, size) = try open(url) else { return nil }
        guard size <= maximumBytes else { throw .tooLarge }
        do { return try handle.read(upToCount: size) ?? Data() } catch { throw .invalidInput("it cannot be read") }
    }

    /// Writes the file as `destination`, for the owner alone, a piece at a time, so that the whole of it is never held in memory. False,
    /// with nothing written, when there is none.
    static func copy(_ url: URL, to destination: URL, using fileSystem: any FileSystem) throws -> Bool {
        guard let file = try open(url) else { return false }
        guard file.size <= maximumBytes else { throw GeoError.tooLarge }
        try fileSystem.replace(destination, mode: 0o600, durable: true) { sink in
            var piece = [UInt8](repeating: 0, count: pieceBytes)
            var left = file.size
            while left > 0 {
                let count = piece.withUnsafeMutableBytes { Darwin.read(file.handle.fileDescriptor, $0.baseAddress, min($0.count, left)) }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw GeoError.invalidInput("it cannot be read")
                }
                if count == 0 { break }
                try piece.withUnsafeBytes { try sink.write(UnsafeRawBufferPointer(rebasing: $0[..<count])) }
                left -= count
            }
        }
        return true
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
