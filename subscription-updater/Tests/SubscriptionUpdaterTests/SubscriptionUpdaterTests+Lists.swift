import Foundation
import PolicyCore
import Testing

@testable import SubscriptionUpdater

/// The Adblock and address list formats, end to end through the updater.
extension SubscriptionUpdaterTests {
    private func plainReply(_ s: String) -> StubNetwork.Reply { .init(status: 200, headers: ["Content-Type": "text/plain"], body: Data(s.utf8)) }

    @Test("Adblock and address lists are applied and their counts kept")
    func appliesAdblockAndAddressListsAndKeepsCounts() async throws {
        let store = try SubscriptionStore(directory: dir, fileSystem: fileSystem)
        let updater = try makeUpdater()
        let policy = Policy(rules: [], groups: [RuleGroup(id: "ab", enabled: true, isBlocklist: true), RuleGroup(id: "ip", enabled: true, isBlocklist: true)])
        try await updater.add(SubscriptionConfig(id: "ab", url: "https://lists.example.com/ab.txt", kind: .blocklist, groupID: "ab", updateInterval: 3600))
        try await updater.add(SubscriptionConfig(id: "ip", url: "https://lists.example.com/ip.txt", kind: .blocklist, groupID: "ip", updateInterval: 3600))
        net.reset { req in
            req.url.path.hasSuffix("ab.txt")
                ? self.plainReply("[Adblock Plus 2.0]\n||ads.example.com^\n||keep.example.com^\n@@||keep.example.com^\nsite.com##.x\n||x.com/path^\n||co.uk^\n")
                : self.plainReply("203.0.113.7\n198.51.100.0/24\n2001:db8::/32\nnot-an-address\n")
        }
        var current = policy
        let first = try await updater.update(id: "ab", policy: current)
        current = first.policy
        #expect(first.outcome == .updated(ruleCount: 1))
        #expect(current.rules.map { $0.destination?.value } == ["ads.example.com"])
        let second = try await updater.update(id: "ip", policy: current)
        current = second.policy
        #expect(second.outcome == .updated(ruleCount: 3))
        #expect(current.rules.filter { $0.groupID == "ip" }.count == 3)
        _ = try PolicyEngine(policy: current)
        let state = try store.load()
        #expect(state.first { $0.config.id == "ab" }?.state.parseCounts?["cosmeticRulesIgnored"] == 1)
        #expect(state.first { $0.config.id == "ab" }?.state.parseCounts?["unsupportedRules"] == 1)
        #expect(state.first { $0.config.id == "ab" }?.state.rejectedLineCount == 2)
        #expect(state.first { $0.config.id == "ab" }?.state.parseCounts?["publicSuffixes"] == 1)
        #expect(state.first { $0.config.id == "ip" }?.state.parseCounts?["ipv6"] == 1)
        #expect(state.first { $0.config.id == "ip" }?.state.rejectedLineCount == 1)
    }

    @Test("the new formats are refused for rule groups and when nothing usable is left")
    func rejectsNewFormatsForRuleGroupsAndEmptyResults() async throws {
        let updater = try makeUpdater()
        let policy = Policy(rules: [], groups: [RuleGroup(id: "g", enabled: true, isBlocklist: false), RuleGroup(id: "b", enabled: true, isBlocklist: true)])
        try await updater.add(SubscriptionConfig(id: "rg", url: "https://lists.example.com/a", kind: .ruleGroup, groupID: "g", updateInterval: 3600))
        try await updater.add(SubscriptionConfig(id: "bl", url: "https://lists.example.com/b", kind: .blocklist, groupID: "b", updateInterval: 3600))
        net.reset { _ in self.plainReply("||a.example^\n") }
        var r = try await updater.update(id: "rg", policy: policy)
        let m1 = try #require(r.outcome.failureMessage, "rule group must refuse adblock")
        #expect(m1.contains("got a domain list"))
        net.reset { _ in self.plainReply("example.com##.x\n||x.com/p^\n") }
        r = try await updater.update(id: "bl", policy: policy)
        let m2 = try #require(r.outcome.failureMessage, "only cosmetic and unsupported rules must fail")
        #expect(m2.contains("no valid domains (1 rejected lines, 1 cosmetic)"))
        net.reset { _ in self.plainReply("0.0.0.0/0\n::/0\n") }
        r = try await updater.update(id: "bl", policy: policy, force: true)
        let m3 = try #require(r.outcome.failureMessage, "whole-space list must fail")
        #expect(m3.contains("no valid addresses"))
        #expect(r.policy.rules.isEmpty)
    }
}
