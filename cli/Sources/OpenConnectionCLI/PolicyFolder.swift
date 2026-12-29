import Darwin
import Foundation
import PolicyCore

/// Files of a policy folder on disk. A list is opened part by part from the folder, and no part may be a symbolic link, so a policy file
/// cannot make the tool read anything outside its own folder, whatever changes in it meanwhile.
enum PolicyFolder {
    static let maximumListBytes = 16 * 1024 * 1024

    /// The bytes of `path`, whose parts were checked by `PolicyFile`, below `folder`.
    static func read(_ path: String, below folder: String) throws -> Data {
        var parts = path.split(separator: "/").map(String.init)
        guard let name = parts.popLast() else { throw CLIError.failure("no file named") }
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
        guard fstat(file, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { throw CLIError.failure("\(path) is not a plain file") }
        guard status.st_size <= maximumListBytes else { throw CLIError.failure("\(path) is larger than 16 MiB") }
        let data = try handle.read(upToCount: maximumListBytes + 1) ?? Data()
        guard data.count <= maximumListBytes else { throw CLIError.failure("\(path) is larger than 16 MiB") }
        return data
    }

    /// Writes `data` as `folder/name`, in a folder made for the owner alone if it is not there. A file with that name is replaced as a whole.
    static func write(_ data: Data, as name: String, in folder: String) throws {
        let folder = folder.isEmpty ? "." : folder
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { throw CLIError.failure("cannot make the folder \(folder)") }
        try CLIEnvironment.writeOwnerOnly(data, to: folder + "/" + name, replacing: true)
    }
    private static func unreadable(_ path: String) -> CLIError {
        if errno == ELOOP || errno == ENOTDIR { return CLIError.failure("\(path) goes through a link; only files of the folder itself are read") }
        return CLIError.failure("cannot read \(path): \(String(cString: strerror(errno)))")
    }
}
