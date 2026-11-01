import FileSystemPort
import Foundation
import SharedTestSupport
import Testing

@testable import OpenConnectionUpdater

/// Golden `updates.json`: pretty, sorted keys, ISO 8601 dates.
struct FilePreferencesStoreGoldenTests {
    private let topic = "UpdatePreferences"
    private let fileName = "updates.json"
    private let scratch = ScratchFolder("updater-golden")

    private var preferences: UpdatePreferences {
        var value = UpdatePreferences()
        value.automaticChecks = false
        value.checkInterval = 604_800
        value.retryInterval = 7200
        value.channel = .beta
        value.skippedVersions = [Version("1.5")!, Version("2.0-beta.1")!]
        value.lastCheck = Date(timeIntervalSince1970: 1_800_000_000)
        value.lastCheckFailed = true
        return value
    }
    private let trust = FeedTrustState(newestFeedDate: Date(timeIntervalSince1970: 1_799_990_000))

    private func stateFile() throws -> URL { try scratch.directory().appendingPathComponent("Updates").appendingPathComponent(fileName) }

    private func read(filePath: String = #filePath, sourceLocation: SourceLocation = #_sourceLocation) throws -> Data {
        try GoldenFile.read(topic, fileName, filePath: filePath, sourceLocation: sourceLocation)
    }

    /// Pins invariants.md D48: saving the fixed preferences produces the committed bytes.
    @Test("saving the preferences produces the committed file")
    func savingMatchesTheCommittedFile() throws {
        let url = try stateFile()
        let store = FilePreferencesStore(url: url, fileSystem: LiveFileSystem())
        try store.saveOrThrow(preferences)
        try store.saveTrust(trust)
        let written = try Data(contentsOf: url)
        try GoldenFile.record(written, topic, fileName)
        #expect(written == (try read()))
    }

    /// Pins invariants.md D48: the committed file loads to the expected preferences, including the replay date.
    @Test("the committed file loads to the expected preferences")
    func committedFileLoads() throws {
        let url = try stateFile()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try read().write(to: url)
        let store = FilePreferencesStore(url: url, fileSystem: LiveFileSystem())
        let loaded = try store.loadOrThrow()
        #expect(loaded == preferences)
        #expect(try store.loadTrust() == trust)
        #expect(try store.loadTrust().newestFeedDate == Date(timeIntervalSince1970: 1_799_990_000))
        #expect(loaded.channel == .beta)
        #expect(loaded.skippedVersions.map(\.description) == ["1.5", "2-beta.1"])
    }

    /// Pins invariants.md D48: the raw key names and strings.
    @Test("the committed file has these keys and raw strings")
    func keysAndRawStrings() throws {
        let object = try #require(JSONSerialization.jsonObject(with: try read()) as? [String: Any])
        #expect(
            Set(object.keys) == [
                "automaticChecks", "checkInterval", "retryInterval", "channel", "skippedVersions", "lastCheck", "lastCheckFailed", "newestFeedDate"
            ])
        #expect(object["channel"] as? String == "beta")
        // `Version` drops trailing zero components, so "2.0-beta.1" is stored as "2-beta.1".
        #expect(object["skippedVersions"] as? [String] == ["1.5", "2-beta.1"])
        #expect(object["lastCheck"] as? String == "2027-01-15T08:00:00Z")
    }

    /// Pins invariants.md D48: defaults for a first run (checks on, 24 h interval, 1 h retry, stable channel, no replay date).
    @Test("a first run has the default preferences")
    func defaultsOfAFirstRun() throws {
        let store = FilePreferencesStore(url: try stateFile(), fileSystem: LiveFileSystem())
        let value = try store.loadOrThrow()
        #expect(value.automaticChecks)
        #expect(value.checkInterval == 86_400)
        #expect(value.retryInterval == 3600)
        #expect(value.channel == .stable)
        #expect(value.skippedVersions.isEmpty)
        #expect(try store.loadTrust().newestFeedDate == nil)
    }
}
