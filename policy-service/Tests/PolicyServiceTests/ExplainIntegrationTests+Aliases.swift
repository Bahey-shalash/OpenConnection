import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing

@testable import PolicyService

/// A name blocked because of what it points to. The service explains it from the lookups it saw and makes none.
extension ExplainIntegrationTests {
    /// Tells the service what the DNS proxy tells it when the answer for `name` points to `aliases`.
    private func observe(_ name: String, aliases: [String], by token: Data, _ h: ServiceHarness) async throws {
        let request = DNSBlockRequest(queries: [DNSBlockQuery(name: name, queryType: 1, appAuditToken: token, aliases: aliases)])
        let payload = try WireCoding.encoder.encode(request)
        _ = try await h.providerCall(h.connectProvider()) { $0.dnsBlockDecisions(payload: payload, withReply: $1) }
    }
    private func aliasHarness(_ extra: [Rule] = []) async throws -> (h: ServiceHarness, mine: Data, other: Data) {
        let mine = Data(repeating: 7, count: 32)
        let other = Data(repeating: 8, count: 32)
        let identities = FakeIdentities()
        identities.set(mine, DNSQueryIdentity(process: ProcessIdentity(path: "/bin/app", instanceID: "a"), userID: geteuid(), loginSessionID: nil))
        identities.set(other, DNSQueryIdentity(process: ProcessIdentity(path: "/bin/app", instanceID: "b"), userID: geteuid() + 1, loginSessionID: nil))
        var entry = Rule(id: "entry", action: .deny, destination: Destination(.domain, "ads.example"))
        entry.groupID = "ads"
        let cdn = Rule(id: "cdn", action: .deny, destination: Destination(.domain, "cdn.example"))
        let h = try await ServiceHarness.make(
            rules: [entry, cdn] + extra, groups: [RuleGroup(id: "ads", isBlocklist: true, name: "Ads")], queryIdentity: identities)
        return (h, mine, other)
    }

    @Test("a name blocked for what it points to is explained with the rule")
    func aNameBlockedBehindAnAliasIsExplained() async throws {
        let (h, mine, _) = try await aliasHarness()
        try await observe("WWW.shop.example", aliases: ["www.shop.example.edge.cdn.example"], by: mine, h)
        let reply = try await explain(ExplainRequest(host: "www.shop.example"), h, h.connectAgent())
        #expect(reply.lookup?.blockedBy?.ruleID == "cdn")
        #expect(reply.lookup?.blockedAlias == "www.shop.example.edge.cdn.example")
        #expect(reply.lookup?.otherwiseBlockedBy == nil)
        #expect(reply.lookup?.aliases == ["www.shop.example.edge.cdn.example"])
        await h.shutdown()
    }

    @Test("what else blocks the name is told, the name itself before what it points to")
    func whatElseBlocksTheNameIsTold() async throws {
        let (h, mine, _) = try await aliasHarness([Rule(id: "own", action: .deny, destination: Destination(.domain, "shop.example"))])
        try await observe("www.shop.example", aliases: ["x.ads.example", "y.cdn.example"], by: mine, h)
        let agent = h.connectAgent()
        let own = try await explain(ExplainRequest(host: "www.shop.example"), h, agent).lookup
        #expect(own?.blockedBy?.ruleID == "own" && own?.blockedAlias == nil)
        #expect(own?.otherwiseBlockedBy?.groupID == "ads" && own?.otherwiseBlockedAlias == "x.ads.example")
        try await observe("www.other.example", aliases: ["x.ads.example", "y.cdn.example"], by: mine, h)
        let other = try await explain(ExplainRequest(host: "www.other.example"), h, agent).lookup
        #expect(other?.blockedBy?.groupID == "ads" && other?.blockedAlias == "x.ads.example")
        #expect(other?.otherwiseBlockedBy?.ruleID == "cdn" && other?.otherwiseBlockedAlias == "y.cdn.example")
        await h.shutdown()
    }

    @Test("an allow rule for the asked name is followed, and a name never seen has no aliases")
    func anAllowRuleIsFollowedAndNothingSeenIsSaid() async throws {
        let (h, mine, _) = try await aliasHarness([Rule(id: "ok", action: .allow, destination: Destination(.host, "www.shop.example"))])
        try await observe("www.shop.example", aliases: ["y.cdn.example"], by: mine, h)
        let agent = h.connectAgent()
        let allowed = try await explain(ExplainRequest(host: "www.shop.example"), h, agent).lookup
        #expect(allowed?.blockedBy == nil && allowed?.aliases == ["y.cdn.example"])
        let unseen = try await explain(ExplainRequest(host: "never.example"), h, agent).lookup
        #expect(unseen?.blockedBy == nil && unseen?.aliases == nil)
        await h.shutdown()
    }

    @Test("what another user looked up is not told")
    func whatAnotherUserLookedUpIsNotTold() async throws {
        let (h, _, other) = try await aliasHarness()
        try await observe("www.shop.example", aliases: ["y.cdn.example"], by: other, h)
        let lookup = try await explain(ExplainRequest(host: "www.shop.example"), h, h.connectAgent()).lookup
        #expect(lookup?.blockedBy == nil && lookup?.aliases == nil)
        await h.shutdown()
    }
}
