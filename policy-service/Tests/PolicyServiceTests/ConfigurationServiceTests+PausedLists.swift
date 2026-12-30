import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// A long list that the service left out of memory after several crashes: its entries are on the disk only, and nothing that happens meanwhile
/// may lose them.
extension ConfigurationServiceTests {
    private static let ads = BlocklistParser.rules(for: (0..<3_000).map { "ads\($0).example" }, groupID: "ads")
    private static let short = BlocklistParser.rules(for: (0..<500).map { "short\($0).example" }, groupID: "short")
    private static let mine = Rule(id: "mine", action: .allow)

    private func carefulStart(switchedOff: Set<String> = []) async throws -> (service: ConfigurationService, onDisk: () async throws -> RuleList?) {
        let groups = [RuleGroup(id: "ads", isBlocklist: true), RuleGroup(id: "short", isBlocklist: true)]
        var policy = Policy(rules: Self.ads + [Self.mine] + Self.short, groups: groups)
        policy.rules.switchOff(switchedOff)
        let first = try await fixture(Configuration(policy: policy))
        let url = first.directory.appendingPathComponent("configuration.enc")
        let store = EncryptedConfigurationStore(url: url, keys: keys)
        let loaded = try #require(try await store.loadOrRestore(leavingOutLists: true))
        let service = try await ConfigurationService(
            store: store, settingsStore: first.settings, keyIdentifier: "k1", loaded: loaded, activeProfileID: nil, coordinator: first.coordinator)
        return (service, { [keys] in try await EncryptedConfigurationStore(url: url, keys: keys).load()?.configuration.policy.rules })
    }
    private func change(_ service: ConfigurationService, _ operations: ConfigurationOperation...) async throws {
        _ = try await service.apply(ConfigurationChange(expectedRevision: await service.revisions().revision, operations: operations), as: .internal)
    }

    @Test("a snapshot names a paused list, a page of it is empty, and edits around it keep it whole on the disk")
    func aPausedListStaysWhole() async throws {
        let (service, onDisk) = try await carefulStart()
        for withLists in [true, false] {
            let snapshot = await service.snapshot(includeBlocklistRules: withLists)
            #expect(snapshot.pausedLists == ["ads"])
            #expect(snapshot.omittedRuleCounts == (withLists ? [:] : ["short": 500]))
        }
        let rules = try await service.rules(at: 1)
        #expect(rules.runs(inGroup: "ads", skipping: 0, limit: 10).isEmpty)
        #expect(rules.runs(inGroup: "short", skipping: 0, limit: 1_000).flatMap { Array($0.rules) } == Array(Self.short))

        try await change(service, .upsertRule(Rule(id: "new", action: .deny)), .deleteRule(id: "mine"))
        try await change(service, .setRuleEnabled(id: Self.short[3].id, enabled: false))
        let stored = try #require(try await onDisk())
        #expect(stored.rules(inGroup: "ads") == Self.ads)
        #expect(stored.rules(inGroup: "short").switchedOffIDs == [Self.short[3].id])
        #expect(stored.count == 3_501 && stored.rule("new") != nil)
    }

    /// The first entry in memory takes the place of the whole list on the disk.
    @Test("one entry cannot be added to a paused list, and a new list takes its place")
    func aPausedListIsReplacedOnlyAsAWhole() async throws {
        let (service, onDisk) = try await carefulStart()
        var entry = Rule(id: "entry", action: .deny, destination: Destination(.domain, "more.example"))
        entry.groupID = "ads"
        let refused = await error { try await change(service, .upsertRule(Self.mine), .upsertRule(entry)) }
        guard case .invalidConfiguration(let reason)? = refused else { throw refused ?? .storageFailure }
        #expect(reason.contains("off until"))
        #expect(await service.revisions().revision == 1)
        #expect(try await onDisk()?.rules(inGroup: "ads") == Self.ads)

        try await change(service, .replaceNameList(group: RuleGroup(id: "ads", isBlocklist: true), names: ["only.example"]))
        #expect(await service.snapshot().pausedLists?.isEmpty != false)
        #expect(try await onDisk()?.rules(inGroup: "ads").map(\.destination?.value) == ["only.example"])
        try await change(service, .upsertRule(entry))
        #expect(try await onDisk()?.rules(inGroup: "ads").count == 2)
    }

    /// Blocking again what the person had allowed, without a word.
    @Test("an entry the person had switched off stays off in the next version of a paused list", arguments: [true, false])
    func switchedOffEntriesStayOff(isImport: Bool) async throws {
        let off = [Self.ads[2].id, Self.ads[5].id]
        let (service, onDisk) = try await carefulStart(switchedOff: Set(off))
        // The new version has the first of them and not the second.
        let names = ["ads0.example", "ads2.example", "new.example"]
        if isImport {
            try await change(service, .replaceNameList(group: RuleGroup(id: "ads", isBlocklist: true), names: names))
        } else {
            _ = try await service.replaceGroupRules(groupID: "ads", rules: BlocklistParser.rules(for: names, groupID: "ads"), creating: nil)
        }
        let stored = try #require(try await onDisk()).rules(inGroup: "ads")
        #expect(stored.count == 3 && stored.switchedOffIDs == [off[0]])
    }
}
