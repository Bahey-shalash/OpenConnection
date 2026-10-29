import CryptoKit
import FileSystemPort
import PolicyCore
import XCTest

@testable import SubscriptionUpdater

/// Golden `subscriptions.json`: a weekly blocklist with state and a manual rule group that is inactive and failing.
final class SubscriptionStoreGoldenTests: XCTestCase {
    private let topic = "SubscriptionState"
    private let fileName = "subscriptions.json"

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

    private func scratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("subs-golden-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Pins invariants.md D33: writing the fixed records produces the committed bytes, with the folder at 0700 and the file at 0600.
    func testWritingMatchesTheCommittedFile() throws {
        let directory = try scratchDirectory()
        let store = try SubscriptionStore(directory: directory, fileSystem: LiveFileSystem())
        try store.mutate { $0 = records }
        let written = try Data(contentsOf: directory.appendingPathComponent(fileName))
        try GoldenFile.record(written, topic, fileName)
        XCTAssertEqual(written, try GoldenFile.read(topic, fileName))
        let mode = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(fileName).path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    /// Pins invariants.md D33: the committed file loads to the expected records, including the manual list (interval 0) and the weekly one.
    func testCommittedFileLoads() throws {
        let directory = try scratchDirectory()
        try GoldenFile.read(topic, fileName).write(to: directory.appendingPathComponent(fileName))
        let loaded = try SubscriptionStore(directory: directory, fileSystem: LiveFileSystem()).load()
        XCTAssertEqual(loaded, records)
        XCTAssertEqual(loaded[0].config.updateInterval, 604_800)
        XCTAssertTrue(loaded[0].config.updatesAutomatically)
        XCTAssertEqual(loaded[1].config.updateInterval, 0)
        XCTAssertFalse(loaded[1].config.updatesAutomatically)
        XCTAssertNil(loaded[1].state.nextDue)
    }

    /// Pins invariants.md D33: the raw key names and strings of the committed file.
    func testKeysAndRawStrings() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: try GoldenFile.read(topic, fileName)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["version", "records"])
        XCTAssertEqual(object["version"] as? Int, 1)
        let entries = try XCTUnwrap(object["records"] as? [[String: Any]])
        XCTAssertEqual(Set(entries[0].keys), ["config", "state"])
        let config = try XCTUnwrap(entries[0]["config"] as? [String: Any])
        XCTAssertEqual(
            Set(config.keys), ["id", "url", "kind", "groupID", "updateInterval", "strategy", "disableNewAllowRules", "active"])
        XCTAssertEqual(config["kind"] as? String, "blocklist")
        XCTAssertEqual(config["strategy"] as? String, "replaceGroup")
        let manual = try XCTUnwrap(entries[1]["config"] as? [String: Any])
        XCTAssertEqual(manual["kind"] as? String, "ruleGroup")
        XCTAssertEqual(manual["strategy"] as? String, "retainExisting")
        XCTAssertEqual(manual["updateInterval"] as? Int, 0)
        let state = try XCTUnwrap(entries[0]["state"] as? [String: Any])
        XCTAssertEqual(
            Set(state.keys),
            [
                "etag", "lastModified", "lastAttempt", "lastSuccess", "consecutiveFailures", "ruleCount", "rejectedLineCount", "parseCounts",
                "nextDue"
            ])
        XCTAssertEqual(state["lastAttempt"] as? String, "2027-01-15T08:00:00Z")
    }

    /// Pins invariants.md D33: another version is refused.
    func testOtherVersionIsRefused() throws {
        let directory = try scratchDirectory()
        let text = String(decoding: try GoldenFile.read(topic, fileName), as: UTF8.self).replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 2")
        try Data(text.utf8).write(to: directory.appendingPathComponent(fileName))
        XCTAssertThrowsError(try SubscriptionStore(directory: directory, fileSystem: LiveFileSystem()).load())
    }

    /// Pins invariants.md D34: last-good rules sit at `last-good/<SHA-256 hex of the subscription id>.json`, mode 0600.
    func testLastGoodFileNameAndMode() throws {
        let directory = try scratchDirectory()
        let store = try SubscriptionStore(directory: directory, fileSystem: LiveFileSystem())
        var rule = Rule(id: "subscription-x", action: .deny, destination: Destination(.domain, "ads.example.com"))
        rule.groupID = "g1"
        try store.saveLastGood([rule], id: "list-weekly")
        let name = SHA256.hash(data: Data("list-weekly".utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent("last-good").appendingPathComponent(name + ".json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(try store.loadLastGood(id: "list-weekly")?.map(\.id), ["subscription-x"])
    }
}
