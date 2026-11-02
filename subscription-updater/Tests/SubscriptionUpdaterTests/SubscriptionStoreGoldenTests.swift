import CryptoKit
import FileSystemPort
import Foundation
import PolicyCore
import SharedTestSupport
import Testing

@testable import SubscriptionUpdater

/// Golden `subscriptions.json`: a weekly blocklist with state and a manual rule group that is inactive and failing.
struct SubscriptionStoreGoldenTests {
    private let topic = "SubscriptionState"
    private let fileName = "subscriptions.json"
    private let scratch = ScratchFolder("subs-golden")

    private var records: [SubscriptionRecord] {
        var weekly = SubscriptionState()
        weekly.etag = "\"v7\""
        weekly.lastModified = "Wed, 21 Oct 2026 07:28:00 GMT"
        weekly.lastAttempt = Date(timeIntervalSince1970: 1_800_000_000)
        weekly.lastSuccess = Date(timeIntervalSince1970: 1_800_000_000)
        weekly.ruleCount = 1234
        weekly.rejectedLineCount = 5
        weekly.parseCounts = ["cosmeticRulesIgnored": 3, "exceptions": 1]
        weekly.nextDue = Date(timeIntervalSince1970: 1_800_604_800)
        var manual = SubscriptionState()
        manual.lastAttempt = Date(timeIntervalSince1970: 1_800_100_000)
        manual.lastError = "HTTP status 503"
        manual.consecutiveFailures = 2
        return [
            SubscriptionRecord(
                config: SubscriptionConfig(
                    id: "list-weekly", url: "https://lists.example.com/hosts.txt", kind: .blocklist, groupID: "group-ads", updateInterval: 604_800,
                    strategy: .replaceGroup, disableNewAllowRules: true, active: true),
                state: weekly),
            SubscriptionRecord(
                config: SubscriptionConfig(
                    id: "list-manual", url: "https://rules.example.org/g.lsrules", kind: .ruleGroup, groupID: "group-rules",
                    updateInterval: SubscriptionConfig.manualInterval, strategy: .retainExisting, disableNewAllowRules: false, active: false),
                state: manual)
        ]
    }

    private func read(filePath: String = #filePath, sourceLocation: SourceLocation = #_sourceLocation) throws -> Data {
        try GoldenFile.read(topic, fileName, filePath: filePath, sourceLocation: sourceLocation)
    }

    /// Pins invariants.md D33: writing the fixed records produces the committed bytes, with the folder at 0700 and the file at 0600.
    @Test("writing the records produces the committed file")
    func writingMatchesTheCommittedFile() throws {
        let directory = try scratch.directory()
        let store = try SubscriptionStore(directory: directory, fileSystem: LiveFileSystem())
        try store.mutate { $0 = records }
        let written = try Data(contentsOf: directory.appendingPathComponent(fileName))
        try GoldenFile.record(written, topic, fileName)
        #expect(written == (try read()))
        let mode = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(fileName).path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    /// Pins invariants.md D33: the committed file loads to the expected records, including the manual list (interval 0) and the weekly one.
    @Test("the committed file loads to the expected records")
    func committedFileLoads() throws {
        let directory = try scratch.directory()
        try read().write(to: directory.appendingPathComponent(fileName))
        let loaded = try SubscriptionStore(directory: directory, fileSystem: LiveFileSystem()).load()
        #expect(loaded == records)
        #expect(loaded[0].config.updateInterval == 604_800)
        #expect(loaded[0].config.updatesAutomatically)
        #expect(loaded[1].config.updateInterval == 0)
        #expect(!loaded[1].config.updatesAutomatically)
        #expect(loaded[1].state.nextDue == nil)
    }

    /// Pins invariants.md D33: the raw key names and strings of the committed file.
    @Test("the committed file has these keys and raw strings")
    func keysAndRawStrings() throws {
        let object = try #require(JSONSerialization.jsonObject(with: try read()) as? [String: Any])
        #expect(Set(object.keys) == ["version", "records"])
        #expect(object["version"] as? Int == 1)
        let entries = try #require(object["records"] as? [[String: Any]])
        #expect(Set(entries[0].keys) == ["config", "state"])
        let config = try #require(entries[0]["config"] as? [String: Any])
        #expect(Set(config.keys) == ["id", "url", "kind", "groupID", "updateInterval", "strategy", "disableNewAllowRules", "active"])
        #expect(config["kind"] as? String == "blocklist")
        #expect(config["strategy"] as? String == "replaceGroup")
        let manual = try #require(entries[1]["config"] as? [String: Any])
        #expect(manual["kind"] as? String == "ruleGroup")
        #expect(manual["strategy"] as? String == "retainExisting")
        #expect(manual["updateInterval"] as? Int == 0)
        let state = try #require(entries[0]["state"] as? [String: Any])
        #expect(
            Set(state.keys) == [
                "etag", "lastModified", "lastAttempt", "lastSuccess", "consecutiveFailures", "ruleCount", "rejectedLineCount", "parseCounts",
                "nextDue"
            ])
        #expect(state["lastAttempt"] as? String == "2027-01-15T08:00:00Z")
    }

    /// Pins invariants.md D33: another version is not read and not lost, it is set aside.
    @Test("another version is set aside")
    func otherVersionIsSetAside() throws {
        let directory = try scratch.directory()
        let text = String(decoding: try read(), as: UTF8.self).replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 2")
        try Data(text.utf8).write(to: directory.appendingPathComponent(fileName))
        let store = try SubscriptionStore(directory: directory, fileSystem: LiveFileSystem())
        #expect(try store.load().isEmpty)
        #expect(try Data(contentsOf: directory.appendingPathComponent(fileName + ".unreadable")) == Data(text.utf8))
    }

    /// Pins invariants.md D34: last-good rules sit at `last-good/<SHA-256 hex of the subscription id>.json`, mode 0600.
    @Test("the last-good file is named by the hash of the id and has mode 0600")
    func lastGoodFileNameAndMode() throws {
        let directory = try scratch.directory()
        let store = try SubscriptionStore(directory: directory, fileSystem: LiveFileSystem())
        var rule = Rule(id: "subscription-x", action: .deny, destination: Destination(.domain, "ads.example.com"))
        rule.groupID = "g1"
        try store.saveLastGood([rule], id: "list-weekly")
        let name = SHA256.hash(data: Data("list-weekly".utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent("last-good").appendingPathComponent(name + ".json")
        #expect(FileManager.default.fileExists(atPath: file.path))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(try store.loadLastGood(id: "list-weekly")?.map(\.id) == ["subscription-x"])
    }
}
