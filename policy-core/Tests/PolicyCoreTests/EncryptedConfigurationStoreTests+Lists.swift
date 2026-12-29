import CryptoKit
import Foundation
import SharedTestSupport
import Testing
@testable import PolicyCore

/// Long blocklists live in files of their own, so that saving a rule does not rewrite them and a list of any usual size fits.
struct EncryptedConfigurationStoreListTests {
    private struct Keys: ConfigurationKeyProvider {
        func key(for identifier: String) throws -> SymmetricKey { SymmetricKey(data: SHA256.hash(data: Data(identifier.utf8))) }
    }
    private let scratch = ScratchFolder("configuration-lists")

    private func configuration(domains: Int, extra: [Rule] = []) -> Configuration {
        let rules = (0..<domains).map { number in
            var rule = Rule(id: "list-\(number)", action: .deny, destination: Destination(.domain, "ads\(number).example"))
            rule.groupID = "ads"
            return rule
        }
        return Configuration(policy: Policy(rules: rules + extra, groups: [RuleGroup(id: "ads", isBlocklist: true)]))
    }
    private func files(_ url: URL) throws -> [String] {
        let folder = url.appendingPathExtension("lists").path
        return FileManager.default.fileExists(atPath: folder) ? try FileManager.default.contentsOfDirectory(atPath: folder).sorted() : []
    }
    private func version(_ url: URL) throws -> Int? { try (JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["version"] as? Int }

    /// 150,000 names, an ordinary ad list, made a file over the 32 MiB limit, so the list was downloaded and then could not be saved.
    @Test("a configuration with an ordinary ad list is saved and read back")
    func aConfigurationWithAnOrdinaryAdListIsSavedAndReadBack() async throws {
        let url = try scratch.directory().appendingPathComponent("configuration.enc")
        let store = EncryptedConfigurationStore(url: url, keys: Keys())
        let whole = configuration(domains: 150_000, extra: [Rule(id: "mine", action: .allow)])
        try await store.save(whole, keyIdentifier: "one", expectedRevision: nil)
        let loaded = try #require(try await EncryptedConfigurationStore(url: url, keys: Keys()).load())
        #expect(loaded.configuration.policy.rules.map(\.id) == whole.policy.rules.map(\.id))
        #expect(try Data(contentsOf: url).count < 10_000, "the list is not in the configuration file")
    }

    @Test("saving a rule leaves the list's file alone, and a changed list replaces it")
    func savingARuleLeavesTheListAlone() async throws {
        let url = try scratch.directory().appendingPathComponent("configuration.enc")
        let store = EncryptedConfigurationStore(url: url, keys: Keys())
        try await store.save(configuration(domains: 2_000), keyIdentifier: "one", expectedRevision: nil)
        let first = try files(url)
        #expect(first.count == 1)
        #expect(try version(url) == 2)
        let list = url.appendingPathExtension("lists").appendingPathComponent(first[0])
        func written() throws -> (Any?, Any?) {
            let attributes = try FileManager.default.attributesOfItem(atPath: list.path)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
            return (attributes[.systemFileNumber], attributes[.modificationDate])
        }
        let before = try written()
        try await store.save(configuration(domains: 2_000, extra: [Rule(id: "mine", action: .allow)]), keyIdentifier: "one", expectedRevision: 1)
        #expect(try files(url) == first)
        let after = try written()
        #expect(before.0 as? Int == after.0 as? Int && before.1 as? Date == after.1 as? Date, "the same file, not a new copy")
        try await store.save(configuration(domains: 2_001), keyIdentifier: "one", expectedRevision: 2)
        let changed = try files(url)
        #expect(changed.count == 1 && changed != first)
        #expect(try await store.load()?.configuration.policy.rules.count == 2_001)
    }

    @Test("without a long list the format is the earlier one, and the list folder goes")
    func withoutALongListTheFormatIsTheEarlierOne() async throws {
        let url = try scratch.directory().appendingPathComponent("configuration.enc")
        let store = EncryptedConfigurationStore(url: url, keys: Keys())
        try await store.save(configuration(domains: 1_000), keyIdentifier: "one", expectedRevision: nil)
        try await store.save(configuration(domains: 999), keyIdentifier: "one", expectedRevision: 1)
        #expect(try version(url) == 1)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("lists").path))
        #expect(try await store.load()?.configuration.policy.rules.count == 999)
    }

    @Test("a new key rewrites the lists under it")
    func aNewKeyRewritesTheLists() async throws {
        let url = try scratch.directory().appendingPathComponent("configuration.enc")
        let store = EncryptedConfigurationStore(url: url, keys: Keys())
        try await store.save(configuration(domains: 1_000), keyIdentifier: "one", expectedRevision: nil)
        let first = try files(url)
        try await store.save(configuration(domains: 1_000), keyIdentifier: "two", expectedRevision: 1)
        let second = try files(url)
        #expect(second.count == 1 && second != first)
        #expect(try await store.load()?.keyIdentifier == "two")
    }

    @Test("a missing or damaged list is an error, never a shorter list")
    func aMissingOrDamagedListIsAnError() async throws {
        let url = try scratch.directory().appendingPathComponent("configuration.enc")
        let store = EncryptedConfigurationStore(url: url, keys: Keys())
        try await store.save(configuration(domains: 1_000), keyIdentifier: "one", expectedRevision: nil)
        let list = url.appendingPathExtension("lists").appendingPathComponent(try #require(try files(url).first))
        var bytes = try Data(contentsOf: list)
        #expect(bytes.range(of: Data("ads1.example".utf8)) == nil, "only ciphertext is on disk")
        bytes[bytes.count / 2] ^= 1
        try bytes.write(to: list)
        await #expect(throws: (any Error).self) { _ = try await store.load() }
        try FileManager.default.removeItem(at: list)
        await #expect(throws: (any Error).self) { _ = try await store.load() }
        // The service still holds the rules in memory, so its next save puts the list back.
        try await store.save(configuration(domains: 1_000), keyIdentifier: "one", expectedRevision: 1)
        #expect(try await store.load()?.configuration.policy.rules.count == 1_000)
    }

    /// What a machine that stopped between the list and the configuration file leaves behind.
    @Test("a list no configuration names is ignored and removed by the next save")
    func aListNoConfigurationNamesIsRemoved() async throws {
        let url = try scratch.directory().appendingPathComponent("configuration.enc")
        let store = EncryptedConfigurationStore(url: url, keys: Keys())
        try await store.save(configuration(domains: 1_000), keyIdentifier: "one", expectedRevision: nil)
        let stray = url.appendingPathExtension("lists").appendingPathComponent("stray.list")
        try Data("half".utf8).write(to: stray)
        #expect(try await store.load()?.configuration.policy.rules.count == 1_000)
        try await store.save(configuration(domains: 1_000), keyIdentifier: "one", expectedRevision: 1)
        #expect(try files(url).count == 1)
    }
}
