import Darwin
import Foundation

/// Why a file of a folder was not read or written, in words for the person who chose the folder.
public struct FolderFileError: Error, Equatable, Sendable, CustomStringConvertible {
    public let description: String
    init(_ description: String) { self.description = description }
}

/// Files of a folder that came from someone else, such as a policy file with its lists. A file is opened part by part from the folder, and no
/// part may be a symbolic link, so a name written in one of its files cannot reach anything outside the folder, whatever changes meanwhile.
public enum FolderFiles {
    public static let maximumBytes = 16 * 1024 * 1024

    /// The bytes of `path`, below `folder`.
    public static func read(_ path: String, below folder: String) throws -> Data {
        var parts = path.split(separator: "/").map(String.init)
        guard let name = parts.popLast() else { throw FolderFileError("no file named") }
        var directory = open(folder.isEmpty ? "." : folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw unreadable(folder) }
        defer { close(directory) }
        for part in parts {
            let next = openat(directory, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw unreadable(path) }
            close(directory)
            directory = next
        }
        // Without O_NONBLOCK a pipe with that name would hold the tool up for ever.
        let file = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw unreadable(path) }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var status = stat()
        guard fstat(file, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { throw FolderFileError("\(path) is not a plain file") }
        guard status.st_size <= maximumBytes else { throw FolderFileError("\(path) is larger than 16 MiB") }
        let data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
        guard data.count <= maximumBytes else { throw FolderFileError("\(path) is larger than 16 MiB") }
        return data
    }

    /// Writes `data` as `folder/path`; folders that are missing are made for the owner alone. A file with that name is replaced as a whole when
    /// `replacing`. No part of `path` may be a link: a folder that came from someone else must not choose a file outside itself to overwrite.
    public static func write(_ data: Data, as path: String, in folder: String, replacing: Bool) throws {
        var place = folder.isEmpty ? "." : folder
        try makeFolder(place)
        var parts = path.split(separator: "/").map(String.init)
        guard let name = parts.popLast() else { throw FolderFileError("no file named") }
        for part in parts {
            place += "/" + part
            guard let kind = try entryKind(place) else {
                try makeFolder(place)
                continue
            }
            guard kind == S_IFDIR else { throw FolderFileError("\(path) goes through something that is not a folder; nothing was written there") }
        }
        let file = place + "/" + name
        if let kind = try entryKind(file) {
            guard replacing else { throw FolderFileError("there is a file \(path) already") }
            guard kind == S_IFREG else { throw FolderFileError("\(file) is not a plain file; it was not replaced") }
        }
        guard replacing else { return try create(file, data) }
        do { try LiveFileSystem().replace(URL(fileURLWithPath: file), with: data, mode: 0o600, durable: false) } catch {
            throw FolderFileError("cannot write \(file): \(error)")
        }
    }
    /// A new file for the owner alone. One that appeared since it was looked for is kept, and a link is not followed.
    private static func create(_ path: String, _ data: Data) throws {
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw FolderFileError("cannot write \(path): \(String(cString: strerror(errno)))") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do { try handle.write(contentsOf: data) } catch { throw FolderFileError("cannot write \(path): \(error.localizedDescription)") }
    }
    private static func makeFolder(_ path: String) throws {
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { throw FolderFileError("cannot make the folder \(path)") }
    }

    /// Whether `folder` has anything called `name`, readable or not.
    public static func exists(_ name: String, in folder: String) throws -> Bool { try entryKind((folder.isEmpty ? "." : folder) + "/" + name) != nil }
    /// What a path names (`S_IFREG`, `S_IFLNK` and so on), without following a link at its end; nil for nothing.
    private static func entryKind(_ path: String) throws -> mode_t? {
        var status = stat()
        if lstat(path, &status) == 0 { return status.st_mode & S_IFMT }
        guard errno == ENOENT else { throw unreadable(path) }
        return nil
    }
    private static func unreadable(_ path: String) -> FolderFileError {
        if errno == ELOOP || errno == ENOTDIR { return FolderFileError("\(path) goes through a link; only files of the folder itself are read") }
        return FolderFileError("cannot read \(path): \(String(cString: strerror(errno)))")
    }
}
