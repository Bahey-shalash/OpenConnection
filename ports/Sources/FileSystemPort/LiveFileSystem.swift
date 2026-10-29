import Darwin
import Foundation

/// The file-system adapter over POSIX calls. Every `replace` is the same sequence: a temporary file beside the target,
/// created exclusively with the final mode, written, synced, renamed over the target, then the directory synced, so one
/// implementation serves every store.
public struct LiveFileSystem: FileSystem {
    public init() {}

    public func read(_ url: URL) throws(FileSystemError) -> Data {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw Self.error(errno, url) }
        defer { close(fd) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw Self.error(errno, url)
            }
            if count == 0 { return data }
            data.append(contentsOf: buffer[0..<count])
        }
    }

    public func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    public func attributes(_ url: URL) throws(FileSystemError) -> FileAttributes {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw Self.error(errno, url) }
        let kind: FileKind =
            switch info.st_mode & S_IFMT {
            case S_IFREG: .regular
            case S_IFDIR: .directory
            case S_IFLNK: .symbolicLink
            default: .other
            }
        let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
        return FileAttributes(
            kind: kind, size: Int64(info.st_size), mode: UInt16(info.st_mode & 0o777), ownerID: info.st_uid, groupID: info.st_gid, modified: modified)
    }

    public func list(_ directory: URL) throws(FileSystemError) -> [URL] {
        guard let stream = opendir(directory.path) else { throw Self.error(errno, directory) }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if name != "." && name != ".." { names.append(name) }
        }
        return names.sorted().map { directory.appendingPathComponent($0) }
    }

    public func createDirectory(_ url: URL, mode: UInt16) throws(FileSystemError) {
        var info = stat()
        if lstat(url.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFDIR else { throw .io("not a directory: \(url.path)", code: ENOTDIR) }
            return
        }
        let parent = url.deletingLastPathComponent()
        if parent.path != url.path, !exists(parent) { try createDirectory(parent, mode: mode) }
        guard mkdir(url.path, mode_t(mode)) == 0 || errno == EEXIST else { throw Self.error(errno, url) }
        // mkdir applies the umask; set the mode that was asked for.
        guard chmod(url.path, mode_t(mode)) == 0 else { throw Self.error(errno, url) }
    }

    public func replace(_ url: URL, with data: Data, mode: UInt16, durable: Bool) throws(FileSystemError) {
        do {
            try replace(url, mode: mode, durable: durable) { sink in try sink.write(data) }
        } catch let error as FileSystemError {
            throw error
        } catch {
            throw .io("\(url.path): \(error)", code: EIO)
        }
    }

    public func replace(_ url: URL, mode: UInt16, durable: Bool, writing body: (any FileSink) throws -> Void) throws {
        let directory = url.deletingLastPathComponent()
        // One fixed name per target: a temporary file left by a crash is cleared by the next replace instead of piling up.
        // Writers of one file are serialised by the store that owns it.
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).tmp")
        unlink(temporary.path)
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(mode))
        guard fd >= 0 else { throw Self.error(errno, temporary) }
        var renamed = false
        defer { if !renamed { unlink(temporary.path) } }
        do {
            defer { close(fd) }
            // open applies the umask; set the mode that was asked for.
            guard fchmod(fd, mode_t(mode)) == 0 else { throw Self.error(errno, temporary) }
            try body(DescriptorSink(descriptor: fd, url: temporary))
            if durable, fsync(fd) != 0 { throw Self.error(errno, temporary) }
        }
        guard rename(temporary.path, url.path) == 0 else { throw Self.error(errno, url) }
        renamed = true
        if durable { try Self.syncDirectory(directory) }
    }

    public func copy(_ source: URL, to destination: URL) throws(FileSystemError) {
        do { try FileManager.default.copyItem(at: source, to: destination) } catch { throw Self.copyError(error, source, destination) }
    }

    public func move(_ source: URL, to destination: URL) throws(FileSystemError) {
        guard rename(source.path, destination.path) == 0 else { throw Self.error(errno, source) }
    }

    public func swap(_ first: URL, _ second: URL) throws(FileSystemError) {
        guard renamex_np(first.path, second.path, UInt32(RENAME_SWAP)) == 0 else {
            let code = errno
            if code == ENOTSUP || code == EINVAL { throw .unsupported("atomic swap on the volume of \(first.path)") }
            throw Self.error(code, first)
        }
    }

    public func moveAside(_ url: URL, suffix: String) throws(FileSystemError) -> URL? {
        guard exists(url) else { return nil }
        var candidate = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).\(suffix)")
        var attempt = 1
        while exists(candidate) {
            attempt += 1
            candidate = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).\(suffix)-\(attempt)")
        }
        try move(url, to: candidate)
        return candidate
    }

    public func remove(_ url: URL) throws(FileSystemError) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return }
            throw Self.error(errno, url)
        }
        if info.st_mode & S_IFMT == S_IFDIR {
            for entry in try list(url) { try remove(entry) }
            guard rmdir(url.path) == 0 || errno == ENOENT else { throw Self.error(errno, url) }
        } else {
            guard unlink(url.path) == 0 || errno == ENOENT else { throw Self.error(errno, url) }
        }
    }

    public func setMode(_ url: URL, mode: UInt16) throws(FileSystemError) {
        guard chmod(url.path, mode_t(mode)) == 0 else { throw Self.error(errno, url) }
    }

    // MARK: Helpers

    private struct DescriptorSink: FileSink {
        let descriptor: Int32
        let url: URL

        func write(_ bytes: UnsafeRawBufferPointer) throws(FileSystemError) {
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw LiveFileSystem.error(errno, url)
                }
                offset += written
            }
        }
    }

    private static func syncDirectory(_ directory: URL) throws(FileSystemError) {
        let fd = open(directory.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw error(errno, directory) }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw error(errno, directory) }
    }

    /// `FileManager` reports a copy failure as a Cocoa error; this gives it the POSIX meaning the other operations use.
    private static func copyError(_ error: Error, _ source: URL, _ destination: URL) -> FileSystemError {
        let underlying = ((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError).flatMap { $0.domain == NSPOSIXErrorDomain ? Int32($0.code) : nil }
        switch (error as? CocoaError)?.code {
        case .fileNoSuchFile, .fileReadNoSuchFile: return .notFound(source.path)
        case .fileWriteFileExists: return .io("already exists: \(destination.path)", code: EEXIST)
        case .fileReadNoPermission, .fileWriteNoPermission: return .permissionDenied(destination.path)
        default: return .io("\(source.path): \(error.localizedDescription)", code: underlying ?? EIO)
        }
    }

    static func error(_ code: Int32, _ url: URL) -> FileSystemError {
        switch code {
        case ENOENT: .notFound(url.path)
        case EACCES, EPERM: .permissionDenied(url.path)
        default: .io("\(url.path): \(String(cString: strerror(code)))", code: code)
        }
    }
}
