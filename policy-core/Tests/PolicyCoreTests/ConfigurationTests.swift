import Foundation
import XCTest
import CryptoKit
@testable import PolicyCore

private struct TestKeys: ConfigurationKeyProvider {
    let value: SymmetricKey
    func key(for identifier: String) throws -> SymmetricKey { value }
}

@MainActor
final class ConfigurationTests: XCTestCase {
    func testEncryptedRoundTripRevisionAndTampering() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.encrypted.json")
        let keys = TestKeys(value: SymmetricKey(size: .bits256))
        let store = EncryptedConfigurationStore(url: url, keys: keys)
        let secretRule = Rule(id: "sensitive-rule-name", action: .deny, destination: Destination(.domain, "private.example"))
        let configuration = Configuration(policy: Policy(rules: [secretRule]))
        let first = try await store.save(configuration, keyIdentifier: "test-key", expectedRevision: nil)
        XCTAssertEqual(first, 1)
        let loaded = try await store.load()
        XCTAssertEqual(loaded?.configuration.policy.rules.first?.id, secretRule.id)
        let raw = try Data(contentsOf: url)
        XCTAssertFalse(String(decoding: raw, as: UTF8.self).contains("private.example"))
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)
        do {
            _ = try await store.save(configuration, keyIdentifier: "test-key", expectedRevision: nil)
            XCTFail("Expected stale write rejection")
        } catch ConfigurationStoreError.revisionConflict(let expected, let actual) {
            XCTAssertNil(expected)
            XCTAssertEqual(actual, 1)
        }
        let second = try await store.save(configuration, keyIdentifier: "test-key", expectedRevision: 1)
        XCTAssertEqual(second, 2)
        let wrongKeys = EncryptedConfigurationStore(url: url, keys: TestKeys(value: SymmetricKey(size: .bits256)))
        do {
            _ = try await wrongKeys.load()
            XCTFail("Wrong key must fail authentication")
        } catch {}
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        envelope["revision"] = 3
        try JSONSerialization.data(withJSONObject: envelope).write(to: url)
        do {
            _ = try await store.load()
            XCTFail("Metadata tampering must fail authentication")
        } catch {}
    }

    func testCorruptionAndUnsupportedVersionAreRejected() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = EncryptedConfigurationStore(url: url, keys: TestKeys(value: SymmetricKey(size: .bits256)))
        let missing = try await store.load()
        XCTAssertNil(missing)
        try Data("not-json".utf8).write(to: url)
        do {
            _ = try await store.load()
            XCTFail("Corruption must throw")
        } catch {}
        try FileManager.default.removeItem(at: url)
        _ = try await store.save(Configuration(policy: Policy(rules: [])), keyIdentifier: "key", expectedRevision: nil)
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        envelope["version"] = 999
        try JSONSerialization.data(withJSONObject: envelope).write(to: url)
        do {
            _ = try await store.load()
            XCTFail("Unknown version must throw")
        } catch ConfigurationStoreError.unsupportedVersion(let version) { XCTAssertEqual(version, 999) }
    }

    func testProfileSelectionAndReferences() throws {
        let work = Profile(id: "work", name: "Work", mode: .silentDeny, networks: [NetworkMatch(wifiSSID: "Office")])
        let vpn = Profile(id: "vpn", name: "VPN", priority: 1, networks: [NetworkMatch(vpnRemoteHostname: "vpn.example")])
        let configuration = Configuration(policy: Policy(rules: []), profiles: [work, vpn])
        try configuration.validate()
        XCTAssertEqual(configuration.automaticProfile(for: NetworkContext(wifiSSID: "Office"))?.id, "work")
        XCTAssertEqual(configuration.automaticProfile(for: NetworkContext(wifiSSID: "Office", vpnRemoteHostname: "VPN.EXAMPLE"))?.id, "vpn")
        XCTAssertNil(configuration.automaticProfile(for: NetworkContext(wifiSSID: "Elsewhere")))
        XCTAssertEqual(try configuration.policy(forProfile: "work").mode, .silentDeny)
        XCTAssertThrowsError(try configuration.policy(forProfile: "missing"))
        var rule = Rule(id: "profile-rule", action: .deny)
        rule.profileID = "missing"
        XCTAssertThrowsError(try Configuration(policy: Policy(rules: [rule]), profiles: [work]).validate())
        XCTAssertThrowsError(try Configuration(policy: Policy(rules: []), profiles: [Profile(id: "x", name: "X", networks: [NetworkMatch()])]).validate())
    }

    /// BUG-CORE-08: the file is created with mode 0600 from the start. With an open umask the temporary file would be world-readable
    /// if its mode came from the umask, so the mode is read on the finished temporary file just before the rename.
    func testScopingToAProfileKeepsTheUnscopedRulesAndThatProfilesOwn() {
        var work = Rule(id: "work", action: .allow)
        work.profileID = "work"
        var home = Rule(id: "home", action: .deny)
        home.profileID = "home"
        let policy = Policy(rules: [Rule(id: "everywhere", action: .deny), work, home])
        let scoped = policy.scoped(toProfile: "work")
        XCTAssertEqual(scoped.rules.map(\.id), ["everywhere", "work"])
        XCTAssertTrue(scoped.rules.allSatisfy { $0.profileID == nil })
        XCTAssertEqual(policy.scoped(toProfile: nil).rules.map(\.id), ["everywhere"])
    }

    func testTheFileNeverExistsWiderThan0600() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.encrypted.json")
        let previous = umask(0)
        defer { umask(previous) }
        func mode(_ file: URL) throws -> Int { (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1 }
        var seen: [Int] = []
        try EncryptedConfigurationStore.writePrivately(Data("one".utf8), to: url) { seen.append(try mode($0)) }
        XCTAssertEqual(seen, [0o600], "the temporary file is already 0600 before the rename")
        XCTAssertEqual(try mode(url), 0o600)
        // An older file with a wider mode is replaced by a 0600 one.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try EncryptedConfigurationStore.writePrivately(Data("two".utf8), to: url) { seen.append(try mode($0)) }
        XCTAssertEqual(seen, [0o600, 0o600])
        XCTAssertEqual(try mode(url), 0o600)
        XCTAssertEqual(try Data(contentsOf: url), Data("two".utf8))
        // A failure before the rename leaves the old file and no temporary file behind.
        struct Refused: Error {}
        XCTAssertThrowsError(try EncryptedConfigurationStore.writePrivately(Data("three".utf8), to: url) { _ in throw Refused() })
        XCTAssertEqual(try Data(contentsOf: url), Data("two".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["config.encrypted.json"])
    }
}
