import Foundation
import PolicyCore
import SharedTestSupport
import Testing
@testable import OpenConnectionKit

/// The app's local state file (`configuration.json`) and the "Export App State" file share one format: `PersistedState`.
@MainActor struct PersistedStateGoldenTests {
    private let scratch = ScratchFolder("persisted")
    /// A folder that does not exist yet: the persistence creates it when it saves.
    private var folder: URL { scratch.url.appendingPathComponent("state", isDirectory: true) }

    /// Pins invariants.md D19: the file's bytes (pretty, sorted keys, ISO 8601), its mode 0600, and that the golden file loads.
    @Test("the local state file is plain pretty JSON with sorted keys and mode 0600")
    func localStateFileIsPlainPrettyJSONWithSortedKeysAndMode0600() throws {
        let persistence = JSONFilePersistence(url: folder.appendingPathComponent("configuration.json"))
        try persistence.save(FixedAppState.state())
        try GoldenFile.expectBytes(Data(contentsOf: persistence.url), "PersistedState", "configuration.json")
        let mode = try FileManager.default.attributesOfItem(atPath: persistence.url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let text = String(decoding: try Data(contentsOf: persistence.url), as: UTF8.self)
        #expect(text.contains("\"createdAt\" : \"2027-01-15T08:00:00Z\""), "dates are ISO 8601 strings")
        #expect(text.contains("\n  \"activeProfileID\""), "pretty-printed, keys sorted")
        let keys = ["activeProfileID", "configuration", "groupMetadata", "ruleMetadata", "settings"]
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: persistence.url)) as? [String: Any])
        #expect(object.keys.sorted() == keys)
    }

    /// Pins invariants.md D19 and D27: a committed file of that form loads with every value, key name and `kind` string.
    @Test("the committed file loads with rules, metadata and settings")
    func committedFileLoadsWithRulesMetadataAndSettings() throws {
        _ = try GoldenFile.read("PersistedState", "configuration.json")
        let loaded = try #require(try JSONFilePersistence(url: GoldenFile.url("PersistedState", "configuration.json")).load())
        #expect(loaded.configuration.policy.rules.map(\.id) == ["RULE-A", "RULE-B"])
        #expect(loaded.configuration.policy.mode == .silentDeny)
        #expect(loaded.configuration.profiles.map(\.id) == ["PROFILE-1"])
        #expect(loaded.activeProfileID == "PROFILE-1")
        let a = try #require(loaded.ruleMetadata["RULE-A"])
        #expect(a.createdAt == FixedAppState.created)
        #expect(a.modifiedAt == FixedAppState.modified)
        #expect(a.lastUsedAt == FixedAppState.used)
        #expect(a.useCount == 3)
        #expect(a.approved)
        let b = try #require(loaded.ruleMetadata["RULE-B"])
        #expect(!b.approved)
        let list = try #require(loaded.groupMetadata["GROUP-LIST"])
        #expect(list.kind == .builtIn)
        #expect(list.builtInID == "ads")
        #expect(list.subscriptionURL == "https://lists.example.com/ads.txt")
        #expect(list.lastChecked == FixedAppState.used)
        #expect(list.lastError == "timed out")
        let local = try #require(loaded.groupMetadata["GROUP-LOCAL"])
        #expect(local.name == "Mine")
        #expect(local.details == "Hand made")
        #expect(local.disableNewAllowRules)
        #expect(loaded.settings == FixedAppState.settings())
    }

    /// Pins invariants.md D27: the metadata key names and the four `kind` strings.
    @Test("the metadata keeps its key names and the group kinds their strings")
    func metadataKeepsItsKeyNamesAndTheGroupKindsTheirStrings() throws {
        #expect([GroupKind.local, .subscribed, .imported, .builtIn].map(\.rawValue) == ["local", "subscribed", "imported", "builtIn"])
        let state = FixedAppState.state()
        let rule = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state.ruleMetadata["RULE-A"])) as? [String: Any])
        #expect(rule.keys.sorted() == ["approved", "createdAt", "lastUsedAt", "modifiedAt", "useCount"])
        let group = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state.groupMetadata["GROUP-LIST"])) as? [String: Any])
        #expect(
            group.keys.sorted()
                == ["builtInID", "details", "disableNewAllowRules", "kind", "lastChanged", "lastChecked", "lastError", "name", "subscriptionURL"])
    }

    /// Pins invariants.md D21 and M29: the export file is the same bytes as the state file, and importing it gives the state back.
    @Test("the exported app state is the same bytes as the state file and imports back")
    func exportedAppStateIsTheSameBytesAsTheStateFileAndImportsBack() throws {
        let data = try GoldenFile.read("PersistedState", "configuration.json")
        let store = makeStore()
        try store.repository.importBackup(data)
        #expect(try store.exportBackup() == data, "import then export reproduces the committed file byte for byte")
        #expect(store.rules.map(\.id) == ["RULE-A", "RULE-B"])
        #expect(store.activeProfileID == "PROFILE-1")
        #expect(store.settings == FixedAppState.settings())
        #expect(store.metadata(for: "RULE-A").useCount == 3)
        #expect(store.repository.groupMetadata["GROUP-LIST"]?.kind == .builtIn)
        let other = makeStore()
        #expect(throws: (any Error).self, "a file without the five sections is refused") { try other.repository.importBackup(Data("{}".utf8)) }
    }
}
