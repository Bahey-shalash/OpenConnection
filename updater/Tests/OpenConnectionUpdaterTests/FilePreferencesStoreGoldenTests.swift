import FileSystemPort
import XCTest

@testable import OpenConnectionUpdater

/// Golden `updates.json`: pretty, sorted keys, ISO 8601 dates.
final class FilePreferencesStoreGoldenTests: XCTestCase {
    private let topic = "UpdatePreferences"
    private let fileName = "updates.json"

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

    private func scratch() -> URL {
        let url = Fixture.tempDir().appendingPathComponent("Updates").appendingPathComponent(fileName)
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }
        return url
    }

    /// Pins invariants.md D48: saving the fixed preferences produces the committed bytes.
    func testSavingMatchesTheCommittedFile() throws {
        let url = scratch()
        let store = FilePreferencesStore(url: url, fileSystem: LiveFileSystem())
        try store.saveOrThrow(preferences)
        try store.saveTrust(trust)
        let written = try Data(contentsOf: url)
        try GoldenFile.record(written, topic, fileName)
        XCTAssertEqual(written, try GoldenFile.read(topic, fileName))
    }

    /// Pins invariants.md D48: the committed file loads to the expected preferences, including the replay date.
    func testCommittedFileLoads() throws {
        let url = scratch()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try GoldenFile.read(topic, fileName).write(to: url)
        let store = FilePreferencesStore(url: url, fileSystem: LiveFileSystem())
        let loaded = try store.loadOrThrow()
        XCTAssertEqual(loaded, preferences)
        XCTAssertEqual(try store.loadTrust(), trust)
        XCTAssertEqual(try store.loadTrust().newestFeedDate, Date(timeIntervalSince1970: 1_799_990_000))
        XCTAssertEqual(loaded.channel, .beta)
        XCTAssertEqual(loaded.skippedVersions.map(\.description), ["1.5", "2-beta.1"])
    }

    /// Pins invariants.md D48: the raw key names and strings.
    func testKeysAndRawStrings() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: try GoldenFile.read(topic, fileName)) as? [String: Any])
        XCTAssertEqual(
            Set(object.keys),
            [
                "automaticChecks", "checkInterval", "retryInterval", "channel", "skippedVersions", "lastCheck", "lastCheckFailed", "newestFeedDate"
            ])
        XCTAssertEqual(object["channel"] as? String, "beta")
        // `Version` drops trailing zero components, so "2.0-beta.1" is stored as "2-beta.1".
        XCTAssertEqual(object["skippedVersions"] as? [String], ["1.5", "2-beta.1"])
        XCTAssertEqual(object["lastCheck"] as? String, "2027-01-15T08:00:00Z")
    }

    /// Pins invariants.md D48: defaults for a first run (checks on, 24 h interval, 1 h retry, stable channel, no replay date).
    func testDefaultsOfAFirstRun() throws {
        let store = FilePreferencesStore(url: scratch(), fileSystem: LiveFileSystem())
        let value = try store.loadOrThrow()
        XCTAssertTrue(value.automaticChecks)
        XCTAssertEqual(value.checkInterval, 86_400)
        XCTAssertEqual(value.retryInterval, 3600)
        XCTAssertEqual(value.channel, .stable)
        XCTAssertTrue(value.skippedVersions.isEmpty)
        XCTAssertNil(try store.loadTrust().newestFeedDate)
    }
}
