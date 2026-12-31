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
        #expect(try files(url).count == 2, "the previous version still has its list")
        try await store.save(configuration(domains: 2_001), keyIdentifier: "one", expectedRevision: 3)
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
        try await store.save(configuration(domains: 999), keyIdentifier: "one", expectedRevision: 2)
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

    /// The service holds the rules in memory while a list file goes bad on disk. A save found a file of that name, left it, and reported
    /// success; the list was gone at the next start.
    @Test("a save replaces the file of an unchanged list that was damaged since", arguments: ["cut short", "one bit", "empty", "another list's bytes"])
    func aSaveReplacesTheFileOfAnUnchangedListThatWasDamagedSince(damage: String) async throws {
        let url = try scratch.directory().appendingPathComponent("configuration.enc")
        let store = EncryptedConfigurationStore(url: url, keys: Keys())
        try await store.save(configuration(domains: 1_000), keyIdentifier: "one", expectedRevision: nil)
        let list = url.appendingPathExtension("lists").appendingPathComponent(try #require(try files(url).first))
        var bytes = try Data(contentsOf: list)
        switch damage {
        case "cut short": bytes.removeLast(bytes.count / 3)
        case "one bit": bytes[bytes.count / 2] ^= 1
        case "empty": bytes = Data()
        default: bytes = try BlocklistFile.seal(Data("=x\tdother.example\n".utf8), keyIdentifier: "one", key: Keys().key(for: "one"))
        }
        try bytes.write(to: list)
        try await store.save(configuration(domains: 1_000, extra: [Rule(id: "mine", action: .allow)]), keyIdentifier: "one", expectedRevision: 1)
        let started = try #require(try await EncryptedConfigurationStore(url: url, keys: Keys()).loadOrRestore())
        #expect(started.configuration.policy.rules.count == 1_001)
        #expect(started.repairs == StoredConfiguration.Repairs(previousVersion: false, emptiedLists: []))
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

    // MARK: damage

    /// Truncated at every length a cut-short write could leave, and with one bit changed.
    @Test("a damaged configuration file gives way to its copy without a loss, and with that damaged too to the version before the last change")
    func aDamagedConfigurationGivesWay() async throws {
        let url = try scratch.directory().appendingPathComponent("configuration.enc")
        let store = EncryptedConfigurationStore(url: url, keys: Keys())
        try await store.save(configuration(domains: 1_000), keyIdentifier: "one", expectedRevision: nil)
        try await store.save(configuration(domains: 1_000, extra: [Rule(id: "mine", action: .allow)]), keyIdentifier: "one", expectedRevision: 1)
        let good = try Data(contentsOf: url)
        let previous = try Data(contentsOf: PreviousVersion.previous(url))
        var flipped = good
        flipped[good.count / 2] ^= 1
        for bad in [Data(), Data(good.prefix(1)), Data(good.prefix(good.count / 2)), Data(good.dropLast()), flipped] {
            try bad.write(to: url, options: .atomic)
            await #expect(throws: (any Error).self, "a strict load reports it") { _ = try await store.load() }
            let whole = try #require(try await store.loadOrRestore())
            #expect(whole.repairs == StoredConfiguration.Repairs() && whole.revision == 2)
            #expect(try Data(contentsOf: url) == good && Data(contentsOf: PreviousVersion.copy(url)) == good)

            for file in [url, PreviousVersion.copy(url)] { try bad.write(to: file, options: .atomic) }
            try previous.write(to: PreviousVersion.previous(url), options: .atomic)
            let stored = try #require(try await store.loadOrRestore())
            #expect(stored.repairs == StoredConfiguration.Repairs(previousVersion: true))
            #expect(stored.revision == 1 && stored.configuration.policy.rules.count == 1_000)
            #expect(try Data(contentsOf: PreviousVersion.damaged(url)) == bad)
            for file in [url, PreviousVersion.copy(url)] { try good.write(to: file, options: .atomic) }
        }
        try previous.write(to: url, options: .atomic)
        #expect(try await store.save(configuration(domains: 1_000), keyIdentifier: "one", expectedRevision: 1) == 2, "the next save goes on from it")
    }

    @Test("a damaged list is left out, everything else stays, and the same list can be saved again")
    func aDamagedListIsLeftOut() async throws {
        let url = try scratch.directory().appendingPathComponent("configuration.enc")
        let store = EncryptedConfigurationStore(url: url, keys: Keys())
        let whole = configuration(domains: 1_000, extra: [Rule(id: "mine", action: .allow)])
        try await store.save(whole, keyIdentifier: "one", expectedRevision: nil)
        let list = url.appendingPathExtension("lists").appendingPathComponent(try #require(try files(url).first))
        try Data("bad".utf8).write(to: list)
        let stored = try #require(try await store.loadOrRestore())
        #expect(stored.repairs == StoredConfiguration.Repairs(emptiedLists: ["ads"]))
        #expect(stored.configuration.policy.rules.map(\.id) == ["mine"])
        #expect(stored.configuration.policy.groups?.map(\.id) == ["ads"], "the group stays, so its updater fills it again")
        try await store.save(whole, keyIdentifier: "one", expectedRevision: 1)
        #expect(try await store.load()?.configuration.policy.rules.count == 1_001)
    }

    /// A list the user imported has no updater. Its name only lived in memory, so the next save and restart made the loss invisible: the
    /// group stood there, on, and blocked nothing.
    @Test("a lost list is reported at every start until it is back, and its damaged file stays that long")
    func aLostListIsReportedUntilItIsBack() async throws {
        let url = try scratch.directory().appendingPathComponent("configuration.enc")
        func started() async throws -> (EncryptedConfigurationStore, StoredConfiguration) {
            let store = EncryptedConfigurationStore(url: url, keys: Keys())
            return (store, try #require(try await store.loadOrRestore()))
        }
        try await EncryptedConfigurationStore(url: url, keys: Keys()).save(configuration(domains: 1_000), keyIdentifier: "one", expectedRevision: nil)
        let name = try #require(try files(url).first)
        let damaged = url.appendingPathExtension("lists").appendingPathComponent(name + ".damaged")
        try Data("bad".utf8).write(to: url.appendingPathExtension("lists").appendingPathComponent(name))
        for revision in 1...3 as ClosedRange<UInt64> {
            let (store, stored) = try await started()
            #expect(stored.repairs == StoredConfiguration.Repairs(emptiedLists: ["ads"]), "start \(revision)")
            #expect(try Data(contentsOf: damaged) == Data("bad".utf8), "start \(revision)")
            var changed = stored.configuration
            changed.policy.rules.append(Rule(id: "mine-\(revision)", action: .allow))
            try await store.save(changed, keyIdentifier: "one", expectedRevision: revision)
        }
        let (store, _) = try await started()
        try await store.save(configuration(domains: 5), keyIdentifier: "one", expectedRevision: 4)
        #expect(try await started().1.repairs == StoredConfiguration.Repairs(), "any rules in the group end it")
        #expect(try version(url) == 1)
        try await store.save(configuration(domains: 5), keyIdentifier: "one", expectedRevision: 5)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("lists").path))
    }

    @Test("a save that fails does not end the report of a lost list")
    func aSaveThatFailsDoesNotEndTheReportOfALostList() async throws {
        let folder = try scratch.directory()
        let url = folder.appendingPathComponent("configuration.enc")
        let store = EncryptedConfigurationStore(url: url, keys: Keys())
        try await store.save(configuration(domains: 1_000), keyIdentifier: "one", expectedRevision: nil)
        let name = try #require(try files(url).first)
        try Data("bad".utf8).write(to: url.appendingPathExtension("lists").appendingPathComponent(name))
        let stored = try #require(try await store.loadOrRestore())
        #expect(stored.repairs.emptiedLists == ["ads"])
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        await #expect(throws: (any Error).self, "the list is back, but not on the disk") {
            try await store.save(configuration(domains: 5), keyIdentifier: "one", expectedRevision: 1)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try await store.save(stored.configuration, keyIdentifier: "one", expectedRevision: 1)
        #expect(try files(url) == [name + ".damaged"])
        #expect(try await EncryptedConfigurationStore(url: url, keys: Keys()).loadOrRestore()?.repairs.emptiedLists == ["ads"])
    }

    @Test("deleting the group of a lost list ends the report")
    func deletingTheGroupOfALostListEndsTheReport() async throws {
        let url = try scratch.directory().appendingPathComponent("configuration.enc")
        let store = EncryptedConfigurationStore(url: url, keys: Keys())
        try await store.save(configuration(domains: 1_000), keyIdentifier: "one", expectedRevision: nil)
        try FileManager.default.removeItem(at: url.appendingPathExtension("lists").appendingPathComponent(#require(try files(url).first)))
        #expect(try await store.loadOrRestore()?.repairs.emptiedLists == ["ads"])
        try await store.save(Configuration(policy: Policy(rules: [])), keyIdentifier: "one", expectedRevision: 1)
        #expect(try await store.loadOrRestore()?.repairs == StoredConfiguration.Repairs())
    }

    @Test("a wrong key restores nothing, and a new key leaves no copy under the old one")
    func keysAndThePreviousVersion() async throws {
        struct Other: ConfigurationKeyProvider {
            func key(for identifier: String) throws -> SymmetricKey { SymmetricKey(size: .bits256) }
        }
        let url = try scratch.directory().appendingPathComponent("configuration.enc")
        let store = EncryptedConfigurationStore(url: url, keys: Keys())
        for revision in [nil, 1] as [UInt64?] { try await store.save(configuration(domains: 1), keyIdentifier: "one", expectedRevision: revision) }
        let before = try Data(contentsOf: url)
        await #expect(throws: (any Error).self) { _ = try await EncryptedConfigurationStore(url: url, keys: Other()).loadOrRestore() }
        #expect(try Data(contentsOf: url) == before)
        #expect(!FileManager.default.fileExists(atPath: PreviousVersion.damaged(url).path))
        try await store.save(configuration(domains: 1), keyIdentifier: "two", expectedRevision: 2)
        #expect(!FileManager.default.fileExists(atPath: PreviousVersion.previous(url).path))
        #expect(try Data(contentsOf: PreviousVersion.copy(url)) == Data(contentsOf: url))
    }

    @Test("the previous version comes back with its own list, and a list neither version names is deleted")
    func thePreviousVersionKeepsItsList() async throws {
        let url = try scratch.directory().appendingPathComponent("configuration.enc")
        let store = EncryptedConfigurationStore(url: url, keys: Keys())
        try await store.save(configuration(domains: 1_000), keyIdentifier: "one", expectedRevision: nil)
        try await store.save(configuration(domains: 1_001), keyIdentifier: "one", expectedRevision: 1)
        try await store.save(configuration(domains: 1_002), keyIdentifier: "one", expectedRevision: 2)
        #expect(try files(url).count == 2)
        for file in [url, PreviousVersion.copy(url)] { try Data("bad".utf8).write(to: file) }
        let stored = try #require(try await store.loadOrRestore())
        #expect(stored.repairs == StoredConfiguration.Repairs(previousVersion: true))
        #expect(stored.configuration.policy.rules.count == 1_001)
    }
}
