import Foundation

/// Why a file operation failed. `notFound` is told apart because callers often treat a missing file as "nothing stored yet".
public enum FileSystemError: Error, Equatable, Sendable {
    case notFound(String)
    case permissionDenied(String)
    /// The volume cannot do this operation (for example an atomic swap on a file system without `RENAME_SWAP`).
    case unsupported(String)
    case io(String, code: Int32)
}

public enum FileKind: Equatable, Sendable { case regular, directory, symbolicLink, other }

/// What a security check needs to know about a path, read without following a final symbolic link.
public struct FileAttributes: Equatable, Sendable {
    public var kind: FileKind
    public var size: Int64
    /// Permission bits only (`0o777` mask).
    public var mode: UInt16
    public var ownerID: UInt32
    public var groupID: UInt32
    public var modified: Date

    public init(kind: FileKind, size: Int64, mode: UInt16, ownerID: UInt32, groupID: UInt32, modified: Date) {
        self.kind = kind
        self.size = size
        self.mode = mode
        self.ownerID = ownerID
        self.groupID = groupID
        self.modified = modified
    }
}

/// The file-system port. Stores, installers and the daemon's storage checks go through it, so a test can make any single
/// operation fail and check the recovery path. `LiveFileSystem` is the adapter; `InMemoryFileSystem` in PortsTestSupport is
/// the fake. Both pass the same contract suite.
public protocol FileSystem: Sendable {
    /// The whole file. Throws `notFound` when there is no file.
    func read(_ url: URL) throws(FileSystemError) -> Data
    func exists(_ url: URL) -> Bool
    func attributes(_ url: URL) throws(FileSystemError) -> FileAttributes
    /// The entries of a directory, sorted by name, without `.` and `..`.
    func list(_ directory: URL) throws(FileSystemError) -> [URL]
    /// Creates the directory and any missing parents. An existing directory is not an error; its mode is left alone.
    func createDirectory(_ url: URL, mode: UInt16) throws(FileSystemError)
    /// Replaces the file in one step: a reader sees the old bytes or the new ones, never a mix. The new file gets `mode`.
    /// With `durable`, the bytes and the directory entry are synced to disk before it returns.
    func replace(_ url: URL, with data: Data, mode: UInt16, durable: Bool) throws(FileSystemError)
    /// `replace` for content that is produced in pieces (a header and a body, a 50 MB database): `body` writes into the new file and
    /// nothing is assembled in memory. If `body` throws, the target is untouched, no temporary file is left, and the error propagates.
    func replace(_ url: URL, mode: UInt16, durable: Bool, writing body: (any FileSink) throws -> Void) throws
    /// Copies a file or a directory tree (modes kept) to `destination`, which must not exist. Nothing is replaced.
    func copy(_ source: URL, to destination: URL) throws(FileSystemError)
    /// Renames `source` to `destination`, replacing a file there.
    func move(_ source: URL, to destination: URL) throws(FileSystemError)
    /// Exchanges two existing paths in one step. Throws `unsupported` where the volume cannot.
    func swap(_ first: URL, _ second: URL) throws(FileSystemError)
    /// Renames a file that cannot be used to a free name beside it (`name.<suffix>`, then `name.<suffix>-2`, …) and returns
    /// the new path, or nil when there was no file. Nothing is deleted.
    func moveAside(_ url: URL, suffix: String) throws(FileSystemError) -> URL?
    /// Removes a file or a directory tree. A missing path is not an error.
    func remove(_ url: URL) throws(FileSystemError)
    func setMode(_ url: URL, mode: UInt16) throws(FileSystemError)
}

/// Where `FileSystem.replace(_:mode:durable:writing:)` sends the new file's bytes, in order.
public protocol FileSink {
    func write(_ bytes: UnsafeRawBufferPointer) throws(FileSystemError)
}

extension FileSink {
    public func write(_ data: Data) throws(FileSystemError) {
        var failure: FileSystemError?
        data.withUnsafeBytes { raw in
            do throws(FileSystemError) { try write(raw) } catch { failure = error }
        }
        if let failure { throw failure }
    }
}

private final class CollectingSink: FileSink {
    var data = Data()
    func write(_ bytes: UnsafeRawBufferPointer) throws(FileSystemError) { data.append(contentsOf: bytes) }
}

extension FileSystem {
    /// Collects the pieces and calls `replace(_:with:...)`. Adapters that can stream override it.
    public func replace(_ url: URL, mode: UInt16, durable: Bool, writing body: (any FileSink) throws -> Void) throws {
        let sink = CollectingSink()
        try body(sink)
        try replace(url, with: sink.data, mode: mode, durable: durable)
    }

    /// The file, or nil when there is none. Any other failure still throws.
    public func readIfPresent(_ url: URL) throws(FileSystemError) -> Data? {
        do { return try read(url) } catch .notFound { return nil }
    }
}
