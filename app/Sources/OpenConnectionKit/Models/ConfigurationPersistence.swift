import Clocks
import FileSystemPort
import Foundation

/// Storage seam. A service-backed implementation can replace the local one once the daemon exposes configuration writes.
public protocol ConfigurationPersisting: Sendable {
    func load() throws -> PersistedState?
    func save(_ state: PersistedState) throws
    /// Moves what `load()` could not read out of the way, so that the next `save` does not destroy it. Returns where it went,
    /// or nil when this storage has nothing it can move.
    func setAsideUnreadable(at date: Date) throws -> URL?
}
extension ConfigurationPersisting {
    public func setAsideUnreadable(at date: Date) throws -> URL? { nil }
}

/// Keeps a file that could not be read: renames it next to itself as `<name>.unreadable-<UTC time>`, never over an older copy.
enum UnreadableFile {
    static func setAside(_ url: URL, at date: Date, fileSystem: any FileSystem) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        guard let kept = try fileSystem.moveAside(url, suffix: "unreadable-" + formatter.string(from: date)) else { throw FileSystemError.notFound(url.path) }
        return kept
    }
}
public struct InMemoryPersistence: ConfigurationPersisting {
    public init() {}
    public func load() throws -> PersistedState? { nil }
    public func save(_ state: PersistedState) throws {}
}
/// Plain JSON file. The caller chooses the directory; nothing is written until the first edit.
public struct JSONFilePersistence: ConfigurationPersisting {
    public let url: URL
    private let fileSystem: any FileSystem
    public init(url: URL, fileSystem: any FileSystem = LiveFileSystem()) {
        self.url = url
        self.fileSystem = fileSystem
    }
    public func load() throws -> PersistedState? {
        guard let data = try fileSystem.readIfPresent(url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(PersistedState.self, from: data)
    }
    public func save(_ state: PersistedState) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try fileSystem.createDirectory(url.deletingLastPathComponent(), mode: 0o755)
        try fileSystem.replace(url, with: encoder.encode(state), mode: 0o600, durable: false)
    }
    public func setAsideUnreadable(at date: Date) throws -> URL? {
        guard fileSystem.exists(url) else { return nil }
        return try UnreadableFile.setAside(url, at: date, fileSystem: fileSystem)
    }
}

/// The configuration file as the repository sees it: what the launch found in it, and saving, which stays off when a file that
/// could not be read also could not be moved aside.
final class LocalConfigurationFile {
    /// What the file held at launch, nil on a first run or when it could not be read.
    let loaded: PersistedState?
    /// What to tell the user when the file could not be read.
    let problem: String?
    private let persistence: any ConfigurationPersisting
    private let savingBlocked: Bool

    init(persistence: any ConfigurationPersisting, clock: any WallClock) {
        self.persistence = persistence
        var state: PersistedState?
        var problem: String?
        var blocked = false
        do { state = try persistence.load() } catch {
            // A file that exists but cannot be read is not a first run: keep it, and never save over it.
            let notice = Self.unreadableNotice(error, persistence: persistence, at: clock.now())
            problem = notice.message
            blocked = notice.blocksSaving
        }
        loaded = state
        self.problem = problem
        savingBlocked = blocked
    }

    /// Saves unless saving is off. Returns what to tell the user when the save failed.
    func save(_ state: PersistedState) -> String? {
        guard !savingBlocked else { return nil }
        do {
            try persistence.save(state)
            return nil
        } catch { return tr("Your rules and settings could not be saved. %@", errorText(error)) }
    }

    /// What to tell the user when the saved configuration could not be read, and whether saving must stay off.
    private static func unreadableNotice(_ error: any Error, persistence: any ConfigurationPersisting, at date: Date) -> (message: String, blocksSaving: Bool) {
        let reason = errorText(error)
        do {
            if let kept = try persistence.setAsideUnreadable(at: date) {
                return (
                    tr(
                        "Your saved rules and settings could not be read, so OpenConnection started without them. The old file was kept as %@. (%@)",
                        kept.lastPathComponent, reason), false
                )
            }
        } catch {
            return (
                tr(
                    """
                    Your saved rules and settings could not be read, and the file could not be moved aside. Changes are not saved, so that the file \
                    is not overwritten. (%@ %@)
                    """,
                    reason, errorText(error)), true
            )
        }
        return (tr("Your saved rules and settings could not be read. Changes are not saved, so that the file is not overwritten. (%@)", reason), true)
    }
}
