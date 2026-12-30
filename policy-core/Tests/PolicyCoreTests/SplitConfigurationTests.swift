import Foundation
import Testing
@testable import PolicyCore

/// Taking the long blocklists out of a configuration and putting them back must not move a rule: the order decides ties.
struct SplitConfigurationTests {
    private func rule(_ id: Int, group: String?) -> Rule {
        var rule = Rule(id: "r\(id)", action: .deny, destination: Destination(.domain, "n\(id).example"))
        rule.groupID = group
        return rule
    }
    private func configuration(_ rules: [Rule]) -> Configuration {
        Configuration(
            policy: Policy(
                rules: rules, groups: [RuleGroup(id: "ads", isBlocklist: true), RuleGroup(id: "trackers", isBlocklist: true), RuleGroup(id: "mine")]))
    }

    @Test("lists scattered between other rules come back in the same order")
    func scatteredListsComeBackInTheSameOrder() throws {
        let owners: [String?] = [nil, "ads", "ads", "trackers", "mine", "trackers", "ads"]
        let whole = configuration((0..<7_000).map { rule($0, group: owners[($0 / 3) % owners.count]) })
        let (parts, lists) = SplitConfiguration.split(whole)
        #expect(parts.lists.map(\.groupID) == ["ads", "trackers"])
        #expect(parts.configuration.policy.rules.allSatisfy { $0.groupID == nil || $0.groupID == "mine" })
        #expect(lists.map(\.count) == parts.lists.map(\.count))
        #expect(try parts.joined(with: lists).policy.rules.map(\.id) == whole.policy.rules.map(\.id))
    }

    @Test("only a blocklist of a thousand rules or more is stored apart")
    func onlyALongBlocklistIsStoredApart() {
        func separate(_ count: Int, _ group: String) -> Int { SplitConfiguration.split(configuration((0..<count).map { rule($0, group: group) })).rules.count }
        #expect(separate(999, "ads") == 0)
        #expect(separate(1_000, "ads") == 1)
        #expect(separate(1_000, "mine") == 0, "an ordinary group stays, however long it is")
    }

    @Test("lists that do not fit their recorded places are refused")
    func listsThatDoNotFitAreRefused() throws {
        let (parts, lists) = SplitConfiguration.split(configuration((0..<1_200).map { rule($0, group: "ads") }))
        #expect(throws: ConfigurationStoreError.malformedEnvelope) { try parts.joined(with: []) }
        #expect(throws: ConfigurationStoreError.malformedEnvelope) { try parts.joined(with: [RuleList(lists[0].dropLast())]) }
        var moved = parts
        moved.lists[0].runs[0].start = 5
        #expect(throws: ConfigurationStoreError.malformedEnvelope) { try moved.joined(with: lists) }
    }
}
