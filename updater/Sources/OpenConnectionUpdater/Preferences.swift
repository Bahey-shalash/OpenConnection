import Foundation

/// User-facing update settings plus the little state the checker needs between launches.
/// Mirrors the vendor keys: automatic checks, interval, retry interval, pre-releases, skipped versions.
public struct UpdatePreferences: Codable, Equatable, Sendable {
    public var automaticChecks = true
    public var checkInterval: TimeInterval = 24 * 3600
    public var retryInterval: TimeInterval = 3600
    public var channel: Channel = .stable
    public var skippedVersions: [Version] = []
    public var lastCheck: Date?
    public var lastCheckFailed = false
    /// Newest feed `generatedAt` ever accepted: older feeds are replays.
    public var newestFeedDate: Date?
    public init() {}

    /// Whether a background check is due. A failed check retries sooner.
    public func isCheckDue(now: Date) -> Bool {
        guard automaticChecks else { return false }
        guard let last = lastCheck else { return true }
        return now.timeIntervalSince(last) >= (lastCheckFailed ? retryInterval : checkInterval)
    }
}

public protocol PreferencesStore: AnyObject {
    func load() -> UpdatePreferences
    func save(_ prefs: UpdatePreferences)
    /// For the update check: throws when stored state exists but cannot be read, so replay protection never starts
    /// from defaults (BUG-UPD-03).
    func loadOrThrow() throws -> UpdatePreferences
    /// For the update check: throws when the state could not be saved, so a newer feed date is never lost silently.
    func saveOrThrow(_ prefs: UpdatePreferences) throws
}

extension PreferencesStore {
    public func loadOrThrow() throws -> UpdatePreferences { load() }
    public func saveOrThrow(_ prefs: UpdatePreferences) throws { save(prefs) }
}

public final class InMemoryPreferencesStore: PreferencesStore {
    private var prefs: UpdatePreferences
    public init(_ initial: UpdatePreferences = UpdatePreferences()) { prefs = initial }
    public func load() -> UpdatePreferences { prefs }
    public func save(_ p: UpdatePreferences) { prefs = p }
}

/// JSON file store (the app can put it in its settings folder).
/// A missing file is a first run (defaults). A file that exists but cannot be read or decoded is never treated as
/// defaults by the update check and is never overwritten, because it holds the replay protection (`newestFeedDate`).
public final class FilePreferencesStore: PreferencesStore {
    private let url: URL
    public init(url: URL) { self.url = url }

    /// Defaults when the file is unreadable, for display only; the update check uses `loadOrThrow`.
    public func load() -> UpdatePreferences { (try? loadOrThrow()) ?? UpdatePreferences() }

    /// Best effort. Does nothing while the stored file is unreadable, so defaults never replace it.
    public func save(_ p: UpdatePreferences) {
        guard (try? loadOrThrow()) != nil else { return }
        try? saveOrThrow(p)
    }

    public func loadOrThrow() throws -> UpdatePreferences {
        let d: Data
        do { d = try Data(contentsOf: url) } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
            return UpdatePreferences()
        } catch {
            throw UpdateError.preferencesUnreadable("\(url.path): \(error.localizedDescription)")
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        do { return try dec.decode(UpdatePreferences.self, from: d) } catch { throw UpdateError.preferencesUnreadable("\(url.path): \(error)") }
    }

    public func saveOrThrow(_ p: UpdatePreferences) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let d = try enc.encode(p)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try d.write(to: url, options: .atomic)
        } catch {
            throw UpdateError.preferencesUnwritable("\(url.path): \(error.localizedDescription)")
        }
    }
}
