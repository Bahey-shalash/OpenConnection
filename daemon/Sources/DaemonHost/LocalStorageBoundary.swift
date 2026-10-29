import Darwin
import FileSystemPort
import Foundation

/// Protect the immediate file/directory boundary. The installer must provision trusted ancestors.
/// A system daemon must not place its configuration or archives below an untrusted directory.
/// The attributes come from the file-system port, read without following a final symbolic link; the rule itself is `permits`.
public struct LocalStorageBoundary: Sendable {
    private let fileSystem: any FileSystem
    private let effectiveUserID: UInt32

    /// `effectiveUserID` is the user besides root that may own storage: this process's.
    public init(fileSystem: any FileSystem, effectiveUserID: UInt32 = geteuid()) {
        self.fileSystem = fileSystem
        self.effectiveUserID = effectiveUserID
    }

    /// Whether `attributes` describe acceptable storage: a regular file (or, with `directory`, a directory, never a symbolic link),
    /// owned by root or `effectiveUserID`, and writable by neither its group nor others. Pure, so the rule has a table test.
    public static func permits(_ attributes: FileAttributes, directory: Bool, effectiveUserID: UInt32) -> Bool {
        attributes.kind == (directory ? .directory : .regular) && [0, effectiveUserID].contains(attributes.ownerID) && attributes.mode & 0o022 == 0
    }

    public func validateFile(_ url: URL, required: Bool) throws {
        guard url.isFileURL, url.path.hasPrefix("/") else { throw DaemonHostError.unsafePath("Absolute local file required") }
        let parent = url.deletingLastPathComponent()
        try check(try fileSystem.attributes(parent), path: parent.path, directory: true)
        do { try check(try fileSystem.attributes(url), path: url.path, directory: false) } catch FileSystemError.notFound {
            if required { throw DaemonHostError.configurationMissing }
        }
    }
    /// Same boundary for a directory the host owns (traffic statistics, subscriptions): its parent and itself, when present.
    public func validateDirectory(_ url: URL) throws {
        guard url.isFileURL, url.path.hasPrefix("/") else { throw DaemonHostError.unsafePath("Absolute local directory required") }
        let parent = url.deletingLastPathComponent()
        try check(try fileSystem.attributes(parent), path: parent.path, directory: true)
        do { try check(try fileSystem.attributes(url), path: url.path, directory: true) } catch FileSystemError.notFound {}
    }
    private func check(_ attributes: FileAttributes, path: String, directory: Bool) throws {
        guard Self.permits(attributes, directory: directory, effectiveUserID: effectiveUserID) else {
            throw DaemonHostError.unsafePath("Storage must be regular, owner/root controlled, and not group/world writable: \(path)")
        }
    }
}
