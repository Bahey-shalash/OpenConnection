import CryptoKit
import Foundation
import SharedTestSupport
import Testing
@testable import PolicyCore

private struct TestKeys: ConfigurationKeyProvider {
    let value: SymmetricKey
    func key(for identifier: String) throws -> SymmetricKey { value }
}

/// Writes real files, so the suite is `.serialized`: `theFileNeverExistsWiderThan0600` sets the process `umask` to 0 and restores it
/// in `defer`. Every test works in its own folder inside `scratch`.
@MainActor
@Suite(.serialized)
struct EncryptedConfigurationStoreTests {
    private let scratch = ScratchFolder("configuration-store")

    @Test("a saved configuration is read back sealed, private, revision checked and tamper evident")
    func savedConfigurationIsReadBackSealedPrivateRevisionCheckedAndTamperEvident() async throws {
        let url = try scratch.directory().appendingPathComponent("config.encrypted.json")
        let keys = TestKeys(value: SymmetricKey(size: .bits256))
        let store = EncryptedConfigurationStore(url: url, keys: keys)
        let secretRule = Rule(id: "sensitive-rule-name", action: .deny, destination: Destination(.domain, "private.example"))
        let configuration = Configuration(policy: Policy(rules: [secretRule]))
        let first = try await store.save(configuration, keyIdentifier: "test-key", expectedRevision: nil)
        #expect(first == 1)
        let loaded = try await store.load()
        #expect(loaded?.configuration.policy.rules.first?.id == secretRule.id)
        let raw = try Data(contentsOf: url)
        #expect(!String(decoding: raw, as: UTF8.self).contains("private.example"))
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
        await #expect(throws: ConfigurationStoreError.revisionConflict(expected: nil, actual: 1), "a stale write is rejected") {
            _ = try await store.save(configuration, keyIdentifier: "test-key", expectedRevision: nil)
        }
        let second = try await store.save(configuration, keyIdentifier: "test-key", expectedRevision: 1)
        #expect(second == 2)
        let wrongKeys = EncryptedConfigurationStore(url: url, keys: TestKeys(value: SymmetricKey(size: .bits256)))
        await #expect(throws: (any Error).self, "a wrong key fails authentication") { _ = try await wrongKeys.load() }
        var envelope = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        envelope["revision"] = 3
        try JSONSerialization.data(withJSONObject: envelope).write(to: url)
        await #expect(throws: (any Error).self, "tampering with the metadata fails authentication") { _ = try await store.load() }
    }

    @Test("a missing file reads as nothing, a corrupt one throws and an unsupported version is named")
    func missingFileReadsAsNothingACorruptOneThrowsAndAnUnsupportedVersionIsNamed() async throws {
        let url = try scratch.directory().appendingPathComponent("config.encrypted.json")
        let store = EncryptedConfigurationStore(url: url, keys: TestKeys(value: SymmetricKey(size: .bits256)))
        let missing = try await store.load()
        #expect(missing == nil)
        try Data("not-json".utf8).write(to: url)
        await #expect(throws: (any Error).self, "corruption must throw") { _ = try await store.load() }
        try FileManager.default.removeItem(at: url)
        _ = try await store.save(Configuration(policy: Policy(rules: [])), keyIdentifier: "key", expectedRevision: nil)
        var envelope = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        envelope["version"] = 999
        try JSONSerialization.data(withJSONObject: envelope).write(to: url)
        await #expect(throws: ConfigurationStoreError.unsupportedVersion(999), "an unknown version must throw") { _ = try await store.load() }
    }

    /// BUG-CORE-08: the file is created with mode 0600 from the start. With an open umask the temporary file would be world-readable
    /// if its mode came from the umask, so the mode is read on the finished temporary file just before the rename.
    @Test("the file never exists wider than 0600")
    func theFileNeverExistsWiderThan0600() throws {
        let directory = try scratch.directory()
        let url = directory.appendingPathComponent("config.encrypted.json")
        let previous = umask(0)
        defer { umask(previous) }
        func mode(_ file: URL) throws -> Int { (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1 }
        var seen: [Int] = []
        try EncryptedConfigurationStore.writePrivately(Data("one".utf8), to: url) { seen.append(try mode($0)) }
        #expect(seen == [0o600], "the temporary file is already 0600 before the rename")
        #expect(try mode(url) == 0o600)
        // An older file with a wider mode is replaced by a 0600 one.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try EncryptedConfigurationStore.writePrivately(Data("two".utf8), to: url) { seen.append(try mode($0)) }
        #expect(seen == [0o600, 0o600])
        #expect(try mode(url) == 0o600)
        #expect(try Data(contentsOf: url) == Data("two".utf8))
        // A failure before the rename leaves the old file and no temporary file behind.
        struct Refused: Error {}
        #expect(throws: (any Error).self) { try EncryptedConfigurationStore.writePrivately(Data("three".utf8), to: url) { _ in throw Refused() } }
        #expect(try Data(contentsOf: url) == Data("two".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["config.encrypted.json"])
    }
}
