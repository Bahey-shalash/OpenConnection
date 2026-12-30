import Foundation
import PolicyCore
import Testing

@testable import SubscriptionUpdater

/// One entry of a list must not block a whole address space, in any format and from any copy of the list.
extension SubscriptionUpdaterTests {
    private func lsrulesReply(_ body: String) -> StubNetwork.Reply {
        .init(status: 200, headers: ["Content-Type": "application/json", "ETag": "\"v1\""], body: Data(body.utf8))
    }
    private func addresses(_ policy: Policy) -> [String] { policy.rules.compactMap(\.destination).flatMap(\.allValues).sorted() }

    @Test("the too wide addresses of a .lsrules blocklist are skipped and counted, and a rule group is left as written")
    func lsrulesBlocklistSkipsTooWideAddresses() async throws {
        let body = """
            {"denied-remote-addresses": ["0.0.0.0/0", "::ffff:0:0/96", "::/1", "10.0.0.0/8", "203.0.113.7"],
             "rules": [{"action": "deny", "process": "any", "remote-addresses": "0.0.0.0/1, 198.51.100.0/24"}]}
            """
        net.reset { _ in self.lsrulesReply(body) }
        let updater = try makeUpdater(lsrules: LSRulesParsers.policyCore)
        try await updater.add(config())
        let result = try await updater.update(id: "s1", policy: emptyPolicy())
        #expect(addresses(result.policy) == ["10.0.0.0-10.255.255.255", "198.51.100.0-198.51.100.255", "203.0.113.7"])
        // The two spellings of the whole IPv4 space are one entry to the importer.
        let state = try #require(SubscriptionStore(directory: dir, fileSystem: fileSystem).load().first).state
        #expect(state.parseCounts?["wholeSpaceRefused"] == 3 && state.rejectedLineCount == 3)

        try await updater.add(SubscriptionConfig(id: "rg", url: url, kind: .ruleGroup, groupID: "g2"))
        let group = try await updater.update(id: "rg", policy: emptyPolicy())
        #expect(group.outcome == .updated(ruleCount: 5))
    }

    /// Versions before the limit saved such rules as the last good version of a list, and a 304 or a lost file brought them back.
    @Test("a too wide address in the saved copy of a list is not brought back")
    func savedCopyDoesNotBringATooWideAddressBack() async throws {
        net.reset { _ in self.text("203.0.113.7\n") }
        let updater = try makeUpdater()
        try await updater.add(config())
        let good = try await updater.update(id: "s1", policy: emptyPolicy()).policy
        var wide = Rule(id: "wide", action: .deny, destination: Destination(.cidr, "::ffff:0:0/96"))
        wide.groupID = "g1"
        try SubscriptionStore(directory: dir, fileSystem: fileSystem).saveLastGood(good.rules + [wide], id: "s1")

        let restored = try #require(try await updater.restoringLastGood(id: "s1", in: emptyPolicy()))
        #expect(addresses(restored) == ["203.0.113.7"])

        clock.advance(by: 3601)
        net.reset { _ in .init(status: 304) }
        var stored = good
        stored.rules.append(wide)
        let result = try await updater.update(id: "s1", policy: stored)
        #expect(result.outcome == .notModified)
        #expect(addresses(result.policy) == ["203.0.113.7"], "the rule that is live already goes as well")
    }
}
