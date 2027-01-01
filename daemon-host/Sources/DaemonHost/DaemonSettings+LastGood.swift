import FileSystemPort
import Foundation
import PolicyCore
import PolicyWire

/// The settings file of the service when it is damaged. Nobody writes it but the setup, a new key and an administrator's editor, so there is no
/// "version before the last change" by itself: the service keeps a copy of the file it has run well with (`<file>.previous`).
extension DaemonSettings {
    /// What `loadOrRestore` found.
    public struct Loaded: Sendable {
        public let settings: DaemonSettings
        /// The file was no use and the copy took its place.
        public let restored: Bool
        /// The bytes the settings came from, for `keepLastGood`.
        let contents: Data
    }

    /// The settings, or the ones the service last ran well with when the file is damaged or says something that is not allowed. The bad file
    /// stays as `<file>.damaged`. A file at an unsafe place or of an unsafe owner is refused as before.
    public static func loadOrRestore(from url: URL, fileSystem: any FileSystem) throws -> Loaded {
        let found = try PreviousVersion.read(url, isDamage: isDamage) { file in
            (settings: try load(from: file, fileSystem: fileSystem), contents: try fileSystem.read(file))
        }
        guard let found else { throw DaemonHostError.configurationMissing }
        if found.restored { try separate(url, fileSystem: fileSystem) }
        return Loaded(settings: found.value.settings, restored: found.restored, contents: found.value.contents)
    }

    private static func isDamage(_ error: any Error) -> Bool {
        if case .invalidSettings? = error as? DaemonHostError { return true }
        // A peer pin or a key name that is not allowed.
        if error is PeerPinError || error as? KeyProviderError == .invalidIdentifier { return true }
        return PreviousVersion.isDamage(error)
    }

    /// Goes back to the settings the service last ran well with, if the file says something else now. Returns whether it did.
    static func goBack(at url: URL, fileSystem: any FileSystem) throws -> Bool {
        guard try PreviousVersion.goBack(url, { try load(from: $0, fileSystem: fileSystem) }, unless: { _, _ in false }) else { return false }
        try separate(url, fileSystem: fileSystem)
        return true
    }

    /// Makes the file that came back a file of its own again. It is only another name of the copy, and an editor that writes into it would
    /// change both.
    private static func separate(_ url: URL, fileSystem: any FileSystem) throws {
        try fileSystem.replace(url, with: fileSystem.read(url), mode: 0o600, durable: true)
    }

    /// Keeps the file the service was started with, now that it has run well with it.
    public static func keepLastGood(_ loaded: Loaded, of url: URL, fileSystem: any FileSystem) {
        let copy = PreviousVersion.previous(url)
        guard (try? fileSystem.read(copy)) != loaded.contents else { return }
        // Without the copy a damaged file stops the service as it did before; the next start that lasts tries again.
        try? fileSystem.replace(copy, with: loaded.contents, mode: 0o600, durable: true)
    }
}
