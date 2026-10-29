import FileSystemPort
import Foundation
import Synchronization

/// User-facing update settings plus the little state the checker needs between launches.
/// Mirrors the vendor keys: automatic checks, interval, retry interval, pre-releases, skipped versions. The replay-protection date
/// is not one of them: it is the `FeedTrustState`.
public struct UpdatePreferences: Codable, Equatable, Sendable {
    public var automaticChecks = true
    public var checkInterval: TimeInterval = 24 * 3600
    public var retryInterval: TimeInterval = 3600
    public var channel: Channel = .stable
    public var skippedVersions: [Version] = []
    public var lastCheck: Date?
    public var lastCheckFailed = false
    public init() {}

    /// Whether a background check is due. A failed check retries sooner.
    public func isCheckDue(now: Date) -> Bool {
        guard automaticChecks else { return false }
        guard let last = lastCheck else { return true }
        return now.timeIntervalSince(last) >= (lastCheckFailed ? retryInterval : checkInterval)
    }
}

public protocol PreferencesStore: AnyObject, Sendable {
    func load() -> UpdatePreferences
    func save(_ prefs: UpdatePreferences)
    /// Reads the preferences, applies `change` and writes them back as one step, so two writers (the app's settings and the update
    /// check) never overwrite each other's change. Best effort like `save`: it does nothing while the stored state is unreadable.
    func update(_ change: (inout UpdatePreferences) -> Void)
    /// For the update check: throws when stored state exists but cannot be read, so replay protection never starts
    /// from defaults (BUG-UPD-03).
    func loadOrThrow() throws -> UpdatePreferences
    /// For the update check: throws when the state could not be saved, so a newer feed date is never lost silently.
    func saveOrThrow(_ prefs: UpdatePreferences) throws
    /// `update` for the update check: throws like `loadOrThrow` and `saveOrThrow`, and returns the preferences as stored.
    @discardableResult
    func updateOrThrow(_ change: (inout UpdatePreferences) -> Void) throws -> UpdatePreferences
}

/// Preferences and feed trust state in memory, for tests and previews.
public final class InMemoryPreferencesStore: PreferencesStore, FeedTrustStore {
    private let state: Mutex<(preferences: UpdatePreferences, trust: FeedTrustState)>
    public init(_ initial: UpdatePreferences = UpdatePreferences()) { state = Mutex((initial, FeedTrustState())) }
    public func load() -> UpdatePreferences { state.withLock { $0.preferences } }
    public func save(_ p: UpdatePreferences) { state.withLock { $0.preferences = p } }
    public func update(_ change: (inout UpdatePreferences) -> Void) { state.withLock { change(&$0.preferences) } }
    public func loadOrThrow() throws -> UpdatePreferences { load() }
    public func saveOrThrow(_ p: UpdatePreferences) throws { save(p) }
    @discardableResult
    public func updateOrThrow(_ change: (inout UpdatePreferences) -> Void) throws -> UpdatePreferences {
        state.withLock {
            change(&$0.preferences)
            return $0.preferences
        }
    }
    public func loadTrust() throws -> FeedTrustState { state.withLock { $0.trust } }
    public func saveTrust(_ trust: FeedTrustState) throws { state.withLock { $0.trust = trust } }
}

/// The JSON of `updates.json`: the preferences and the feed trust state side by side under the keys the file has always had, so a file
/// written before the two were separate types reads the same and a file written now reads in the old versions.
private struct StoredUpdateState: Codable {
    var preferences = UpdatePreferences()
    var trust = FeedTrustState()
    init() {}
    init(from decoder: any Decoder) throws {
        preferences = try UpdatePreferences(from: decoder)
        trust = try FeedTrustState(from: decoder)
    }
    func encode(to encoder: any Encoder) throws {
        try preferences.encode(to: encoder)
        try trust.encode(to: encoder)
    }
}

/// JSON file store (the app can put it in its settings folder). It holds both the preferences and the feed trust state, and changes to
/// one never touch the other: saving or resetting preferences keeps the trust state, and the controller's trust writes keep the
/// preferences. Every read-modify-write is one step under a lock.
/// A missing file is a first run (defaults). A file that exists but cannot be read or decoded is never treated as
/// defaults by the update check and is never overwritten, because it holds the replay protection (`newestFeedDate`).
public final class FilePreferencesStore: PreferencesStore, FeedTrustStore {
    private let url: URL
    private let fileSystem: any FileSystem
    private let lock = Mutex(())
    /// The one public initializer the app's composition root calls; it defaults to the live file system.
    public init(url: URL, fileSystem: any FileSystem = LiveFileSystem()) {
        self.url = url
        self.fileSystem = fileSystem
    }

    /// Defaults when the file is unreadable, for display only; the update check uses `loadOrThrow`.
    public func load() -> UpdatePreferences { (try? loadOrThrow()) ?? UpdatePreferences() }

    /// Best effort. Does nothing while the stored file is unreadable, so defaults never replace it.
    public func save(_ p: UpdatePreferences) { update { $0 = p } }

    public func update(_ change: (inout UpdatePreferences) -> Void) { _ = try? updateOrThrow(change) }

    public func loadOrThrow() throws -> UpdatePreferences { try lock.withLock { _ in try read().preferences } }

    public func saveOrThrow(_ p: UpdatePreferences) throws { try updateOrThrow { $0 = p } }

    @discardableResult
    public func updateOrThrow(_ change: (inout UpdatePreferences) -> Void) throws -> UpdatePreferences {
        try lock.withLock { _ in
            var stored = try read()
            change(&stored.preferences)
            try write(stored)
            return stored.preferences
        }
    }

    public func loadTrust() throws -> FeedTrustState { try lock.withLock { _ in try read().trust } }

    public func saveTrust(_ trust: FeedTrustState) throws {
        try lock.withLock { _ in
            var stored = try read()
            stored.trust = trust
            try write(stored)
        }
    }

    private func read() throws -> StoredUpdateState {
        let d: Data
        do {
            guard let stored = try fileSystem.readIfPresent(url) else { return StoredUpdateState() }
            d = stored
        } catch { throw UpdateError.preferencesUnreadable("\(url.path): \(error)") }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        do { return try dec.decode(StoredUpdateState.self, from: d) } catch { throw UpdateError.preferencesUnreadable("\(url.path): \(error)") }
    }

    /// Replaced in one step and synced, so a crash leaves the old state (and its replay date) or the new one, never a torn file.
    private func write(_ stored: StoredUpdateState) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let d = try enc.encode(stored)
            try fileSystem.createDirectory(url.deletingLastPathComponent(), mode: 0o755)
            try fileSystem.replace(url, with: d, mode: 0o644, durable: true)
        } catch {
            throw UpdateError.preferencesUnwritable("\(url.path): \(error)")
        }
    }
}
