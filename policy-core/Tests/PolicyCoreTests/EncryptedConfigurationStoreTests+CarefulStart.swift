import CryptoKit
import Foundation
import SharedTestSupport
import Testing
@testable import PolicyCore

/// How a service that keeps failing with its configuration still starts: the version before it, or no long blocklists in memory.
struct EncryptedConfigurationStoreCarefulStartTests {
    private struct Keys: ConfigurationKeyProvider {
        func key(for identifier: String) throws -> SymmetricKey { SymmetricKey(data: SHA256.hash(data: Data(identifier.utf8))) }
    }
    private let scratch = ScratchFolder("careful-start")

    private func newFile() throws -> URL { try scratch.directory().appendingPathComponent("configuration.enc") }
    private func store(_ url: URL) -> EncryptedConfigurationStore { EncryptedConfigurationStore(url: url, keys: Keys()) }
    private func names(_ group: String, _ count: Int = 1_000) -> [Rule] {
        (0..<count).map { number in
            var rule = Rule(id: "\(group)-\(number)", action: .deny, destination: Destination(.domain, "\(group)\(number).example"))
            rule.groupID = group
            return rule
        }
    }
    private func configuration(_ rules: [Rule], groups: [String] = ["ads", "spy"]) -> Configuration {
        Configuration(policy: Policy(rules: rules, groups: groups.map { RuleGroup(id: $0, isBlocklist: true) }))
    }
    /// Writes a configuration the service itself would never save: the seal is right, the rules are not.
    private func seal(_ configuration: Configuration, revision: UInt64, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let metadata = Data("OpenConnection.Configuration\u{0}1\u{0}one\u{0}\(revision)".utf8)
        let box = try AES.GCM.seal(encoder.encode(configuration), using: Keys().key(for: "one"), authenticating: metadata)
        let envelope: [String: Any] = [
            "format": "OpenConnection.Configuration", "version": 1, "keyIdentifier": "one", "revision": revision,
            "sealedData": try #require(box.combined).base64EncodedString()
        ]
        try JSONSerialization.data(withJSONObject: envelope).write(to: url, options: .atomic)
        PreviousVersion.double(url)
    }

    /// It was read, found invalid and refused at every start for ever, with a good version lying beside it.
    @Test("rules that can be read but are not valid give way to the version before them, and are kept")
    func invalidRulesGiveWay() async throws {
        let url = try newFile()
        let good = configuration([Rule(id: "mine", action: .allow)])
        try await store(url).save(good, keyIdentifier: "one", expectedRevision: nil)
        try await store(url).save(good, keyIdentifier: "one", expectedRevision: 1)
        var bad = good
        bad.policy.rules[0].profileID = "gone"
        try seal(bad, revision: 3, to: url)
        let sealed = try Data(contentsOf: url)
        await #expect(throws: PolicyError.self) { _ = try await store(url).load() }
        let stored = try #require(try await store(url).loadOrRestore())
        #expect(stored.revision == 1 && stored.repairs.previousVersion)
        #expect(try Data(contentsOf: url.appendingPathExtension("damaged")) == sealed)
    }

    @Test("a start puts back a copy that is missing or of an earlier version", arguments: [nil, Data("old".utf8)])
    func aStartPutsTheCopyBack(found: Data?) async throws {
        let url = try newFile()
        let copy = PreviousVersion.copy(url)
        try await store(url).save(configuration([Rule(id: "mine", action: .allow)]), keyIdentifier: "one", expectedRevision: nil)
        try FileManager.default.removeItem(at: copy)
        try found?.write(to: copy)
        #expect(try await store(url).loadOrRestore()?.repairs.previousVersion == false)
        #expect(try Data(contentsOf: copy) == Data(contentsOf: url))
    }

    @Test("long lists left out are not in memory, stay named through every save, and are back at the next start")
    func pausedListsAreBackAtTheNextStart() async throws {
        let url = try newFile()
        var mine = Rule(id: "mine", action: .allow)
        try await store(url).save(configuration(names("ads") + [mine] + names("spy")), keyIdentifier: "one", expectedRevision: nil)
        let careful = store(url)
        let stored = try #require(try await careful.loadOrRestore(leavingOutLists: true))
        #expect(stored.configuration.policy.rules.map(\.id) == ["mine"])
        #expect(stored.repairs == StoredConfiguration.Repairs(pausedLists: ["ads", "spy"]))
        var edited = stored.configuration
        mine.enabled = false
        edited.policy.rules = [mine, Rule(id: "new", action: .deny)]
        for revision in 1...3 { try await careful.save(edited, keyIdentifier: "one", expectedRevision: UInt64(revision)) }
        let next = try #require(try await store(url).loadOrRestore())
        #expect(next.repairs == StoredConfiguration.Repairs())
        #expect(Set(next.configuration.policy.rules.map(\.id)) == Set((names("ads") + names("spy")).map(\.id) + ["mine", "new"]))
        #expect(next.configuration.policy.rules.first?.enabled == false)
    }

    @Test("a list that got rules again or whose group is gone is no longer paused, and the other one stays")
    func aPausedListEndsWithItsGroup() async throws {
        let url = try newFile()
        try await store(url).save(configuration(names("ads") + names("spy")), keyIdentifier: "one", expectedRevision: nil)
        let careful = store(url)
        _ = try await careful.loadOrRestore(leavingOutLists: true)
        try await careful.save(configuration(names("ads", 3)), keyIdentifier: "one", expectedRevision: 1)
        #expect(try await store(url).load()?.configuration.policy.rules.count == 1_003)
        // Empty once more by a person's choice, it stays empty.
        try await careful.save(configuration([]), keyIdentifier: "one", expectedRevision: 2)
        #expect(try await store(url).load()?.configuration.policy.rules.count == 1_000)
        try await careful.save(configuration([], groups: ["ads"]), keyIdentifier: "one", expectedRevision: 3)
        #expect(try await store(url).load()?.configuration.policy.rules.isEmpty == true)
    }

    /// Long lists are packed in memory, and one that is left out is not there at all. What is saved around it must find its place again.
    @Test("packed lists beside a paused one are saved around it, and every list is whole at the next start")
    func packedListsAroundAPausedOne() async throws {
        let url = try newFile()
        func entries(_ group: String, _ count: Int) -> RuleList {
            BlocklistParser.rules(for: (0..<count).map { "\(group)\($0).example" }, groupID: group)
        }
        func lists(_ rules: RuleList) -> Configuration {
            Configuration(policy: Policy(rules: rules, groups: ["ads", "short", "new"].map { RuleGroup(id: $0, isBlocklist: true) }))
        }
        var ads = entries("ads", 3_000)
        ads.switchOff([ads[7].id])
        let (short, new) = (entries("short", 500), entries("new", 2_000))
        let mine = Rule(id: "mine", action: .allow)
        try await store(url).save(lists(short + [mine] + ads), keyIdentifier: "one", expectedRevision: nil)

        let careful = store(url)
        let stored = try #require(try await careful.loadOrRestore(leavingOutLists: true))
        #expect(stored.repairs.pausedLists == ["ads"])
        #expect(stored.configuration.policy.rules == short + [mine], "a list that lies in the file itself is in force")
        // Another long list comes, and rules move on both sides of it.
        let edited = new + [Rule(id: "first", action: .deny)] + short + [mine]
        try await careful.save(lists(edited), keyIdentifier: "one", expectedRevision: 1)
        try await careful.save(lists(edited + [Rule(id: "last", action: .deny)]), keyIdentifier: "one", expectedRevision: 2)

        let next = try #require(try await store(url).load()).configuration.policy.rules
        #expect(next == edited + [Rule(id: "last", action: .deny)] + ads)
        #expect(next.rule(ads[7].id)?.enabled == false)
        #expect(next.segments.contains { if case .entries(let run) = $0 { run.groupID == "ads" && run.count == 3_000 } else { false } })
    }

    @Test("paused lists move to a new key with everything else")
    func pausedListsMoveToANewKey() async throws {
        let url = try newFile()
        try await store(url).save(configuration(names("ads")), keyIdentifier: "one", expectedRevision: nil)
        let careful = store(url)
        _ = try await careful.loadOrRestore(leavingOutLists: true)
        try await careful.save(configuration([]), keyIdentifier: "two", expectedRevision: 1)
        try await careful.save(configuration([]), keyIdentifier: "two", expectedRevision: 2)
        let stored = try #require(try await store(url).load())
        #expect(stored.keyIdentifier == "two" && stored.configuration.policy.rules.count == 1_000)
    }

    @Test("going back names the version before the last change, and only when it is allowed to")
    func goingBack() async throws {
        let url = try newFile()
        try await store(url).save(configuration([Rule(id: "first", action: .allow)]), keyIdentifier: "one", expectedRevision: nil)
        try await store(url).save(configuration([Rule(id: "second", action: .allow)]), keyIdentifier: "one", expectedRevision: 1)
        #expect(try await !store(url).goBack { current, earlier in current.policy.rules[0].id == "second" && earlier.policy.rules[0].id == "first" })
        #expect(try await store(url).load()?.revision == 2)
        #expect(try await store(url).goBack { _, _ in false })
        #expect(try await store(url).load()?.configuration.policy.rules.map(\.id) == ["first"])
    }
}
