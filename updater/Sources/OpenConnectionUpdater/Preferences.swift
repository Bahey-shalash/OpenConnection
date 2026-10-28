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
}

public final class InMemoryPreferencesStore: PreferencesStore {
    private var prefs: UpdatePreferences
    public init(_ initial: UpdatePreferences = UpdatePreferences()) { prefs = initial }
    public func load() -> UpdatePreferences { prefs }
    public func save(_ p: UpdatePreferences) { prefs = p }
}

/// JSON file store (the app can put it in its settings folder).
public final class FilePreferencesStore: PreferencesStore {
    private let url: URL
    public init(url: URL) { self.url = url }
    public func load() -> UpdatePreferences {
        guard let d = try? Data(contentsOf: url) else { return UpdatePreferences() }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(UpdatePreferences.self, from: d)) ?? UpdatePreferences()
    }
    public func save(_ p: UpdatePreferences) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? enc.encode(p) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: url, options: .atomic)
    }
}
