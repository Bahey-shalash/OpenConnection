import FileSystemPort
import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// The app's local state file (`configuration.json`) and the "Export App State" file share one format: `PersistedState`.
@MainActor final class PersistedStateGoldenTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("oc-persisted-\(UUID().uuidString)", isDirectory: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    /// Pins invariants.md D19: the file's bytes (pretty, sorted keys, ISO 8601), its mode 0600, and that the golden file loads.
    func testTheLocalStateFileIsPlainPrettyJSONWithSortedKeysAndMode0600() throws {
        let persistence = JSONFilePersistence(url: folder.appendingPathComponent("configuration.json"))
        try persistence.save(FixedAppState.state())
        try LegacyGoldenFile.assertMatches(Data(contentsOf: persistence.url), "PersistedState", "configuration.json")
        let mode = try FileManager.default.attributesOfItem(atPath: persistence.url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        let text = String(decoding: try Data(contentsOf: persistence.url), as: UTF8.self)
        XCTAssertTrue(text.contains("\"createdAt\" : \"2027-01-15T08:00:00Z\""), "dates are ISO 8601 strings")
        XCTAssertTrue(text.contains("\n  \"activeProfileID\""), "pretty-printed, keys sorted")
        let keys = ["activeProfileID", "configuration", "groupMetadata", "ruleMetadata", "settings"]
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: persistence.url)) as? [String: Any])
        XCTAssertEqual(object.keys.sorted(), keys)
    }

    /// Pins invariants.md D19 and D27: a committed file of that form loads with every value, key name and `kind` string.
    func testTheCommittedFileLoadsWithRulesMetadataAndSettings() throws {
        _ = try LegacyGoldenFile.read("PersistedState", "configuration.json")
        let loaded = try XCTUnwrap(JSONFilePersistence(url: LegacyGoldenFile.url("PersistedState", "configuration.json")).load())
        XCTAssertEqual(loaded.configuration.policy.rules.map(\.id), ["RULE-A", "RULE-B"])
        XCTAssertEqual(loaded.configuration.policy.mode, .silentDeny)
        XCTAssertEqual(loaded.configuration.profiles.map(\.id), ["PROFILE-1"])
        XCTAssertEqual(loaded.activeProfileID, "PROFILE-1")
        let a = try XCTUnwrap(loaded.ruleMetadata["RULE-A"])
        XCTAssertEqual(a.createdAt, FixedAppState.created)
        XCTAssertEqual(a.modifiedAt, FixedAppState.modified)
        XCTAssertEqual(a.lastUsedAt, FixedAppState.used)
        XCTAssertEqual(a.useCount, 3)
        XCTAssertTrue(a.approved)
        XCTAssertFalse(try XCTUnwrap(loaded.ruleMetadata["RULE-B"]).approved)
        let list = try XCTUnwrap(loaded.groupMetadata["GROUP-LIST"])
        XCTAssertEqual(list.kind, .builtIn)
        XCTAssertEqual(list.builtInID, "ads")
        XCTAssertEqual(list.subscriptionURL, "https://lists.example.com/ads.txt")
        XCTAssertEqual(list.lastChecked, FixedAppState.used)
        XCTAssertEqual(list.lastError, "timed out")
        let local = try XCTUnwrap(loaded.groupMetadata["GROUP-LOCAL"])
        XCTAssertEqual(local.name, "Mine")
        XCTAssertEqual(local.details, "Hand made")
        XCTAssertTrue(local.disableNewAllowRules)
        XCTAssertEqual(loaded.settings, FixedAppState.settings())
    }

    /// Pins invariants.md D27: the metadata key names and the four `kind` strings.
    func testMetadataKeyNamesAndGroupKindStrings() throws {
        XCTAssertEqual(
            [GroupKind.local, .subscribed, .imported, .builtIn].map(\.rawValue), ["local", "subscribed", "imported", "builtIn"])
        let state = FixedAppState.state()
        let rule = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state.ruleMetadata["RULE-A"])) as? [String: Any])
        XCTAssertEqual(rule.keys.sorted(), ["approved", "createdAt", "lastUsedAt", "modifiedAt", "useCount"])
        let group = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state.groupMetadata["GROUP-LIST"])) as? [String: Any])
        XCTAssertEqual(
            group.keys.sorted(),
            [
                "builtInID", "details", "disableNewAllowRules", "kind", "lastChanged", "lastChecked", "lastError", "name", "subscriptionURL"
            ])
    }

    /// Pins invariants.md D21 and M29: the export file is the same bytes as the state file, and importing it gives the state back.
    func testExportAppStateIsTheSameBytesAsTheStateFileAndImportsBack() throws {
        let data = try LegacyGoldenFile.read("PersistedState", "configuration.json")
        let store = makeStore()
        try store.repository.importBackup(data)
        XCTAssertEqual(try store.exportBackup(), data, "import then export reproduces the committed file byte for byte")
        XCTAssertEqual(store.rules.map(\.id), ["RULE-A", "RULE-B"])
        XCTAssertEqual(store.activeProfileID, "PROFILE-1")
        XCTAssertEqual(store.settings, FixedAppState.settings())
        XCTAssertEqual(store.metadata(for: "RULE-A").useCount, 3)
        XCTAssertEqual(store.repository.groupMetadata["GROUP-LIST"]?.kind, .builtIn)
        let other = makeStore()
        XCTAssertThrowsError(try other.repository.importBackup(Data("{}".utf8)), "a file without the five sections is refused")
    }

    /// Pins invariants.md D19: the state directory comes from `OPENCONNECTION_STATE_DIR` and the file is `configuration.json`.
    func testTheStateDirectoryAndFileNameFollowTheEnvironment() throws {
        setenv("OPENCONNECTION_STATE_DIR", folder.path, 1)
        defer { unsetenv("OPENCONNECTION_STATE_DIR") }
        let persistence = try XCTUnwrap(AppLocations.persistence(fileSystem: LiveFileSystem()) as? JSONFilePersistence)
        XCTAssertEqual(persistence.url.standardizedFileURL.path, folder.appendingPathComponent("configuration.json").standardizedFileURL.path)
        XCTAssertEqual(
            AppLocations.backupDirectory().standardizedFileURL.path, folder.appendingPathComponent("Backups").standardizedFileURL.path)
    }

    /// Pins invariants.md D19: a store attached to the service does not write the local file.
    func testAStoreAttachedToTheServiceDoesNotWriteTheLocalFile() async throws {
        let url = folder.appendingPathComponent("configuration.json")
        let store = makeStore(persistence: JSONFilePersistence(url: url))
        await store.attach(FakeBackend())
        try store.add(domainRule(id: "remote"))
        store.settings.alert.timeoutSeconds = 12
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
