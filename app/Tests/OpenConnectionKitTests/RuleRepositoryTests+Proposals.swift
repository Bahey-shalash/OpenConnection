import PolicyCore
import PolicyWire
import Testing
@testable import OpenConnectionKit

/// Rules that programs suggested: what the owner's answer makes of them.
extension RuleRepositoryTests {
    private func suggested(_ id: String = "proposed-1") -> Rule {
        var rule = domainRule(.allow, "api.example.com", process: "/usr/bin/curl", id: id)
        rule.enabled = false
        rule.userID = 501
        return rule
    }

    /// Pins invariants.md F36: the rule comes in force as the owner saw it, and the suggestion is gone.
    @Test("a suggested rule is allowed as it was seen")
    func aSuggestedRuleIsAllowedAsSeen() async throws {
        let backend = FakeBackend(rules: [suggested(), domainRule(.deny, "other.example.com", id: "mine")])
        await backend.setPush(false)
        let store = makeStore()
        await store.attach(backend)
        #expect(store.repository.proposals.map(\.id) == ["proposed-1"])
        let allowed = try store.repository.approveProposal("proposed-1")
        #expect(store.repository.proposals.isEmpty)
        #expect(!allowed.id.hasPrefix(Rule.proposalIDPrefix))
        #expect(store.repository.isActive(allowed))
        #expect(store.repository.metadata(for: allowed.id).approved)
        await store.flushRemote()
        #expect(await backend.applied.count == 1, "one change, so the service takes both parts or neither")
        let rules = await backend.configuration.policy.rules
        #expect(Set(rules.map(\.id)) == [allowed.id, "mine"])
        let stored = try #require(rules.first { $0.id == allowed.id })
        #expect(stored.enabled != false)
        #expect(stored.userID == 501)
        #expect(stored.destination?.value == "api.example.com")
        #expect(stored.process?.path == "/usr/bin/curl")
    }

    @Test("discarding drops only a rule that waits")
    func discardingDropsOnlyARuleThatWaits() throws {
        let store = makeStore()
        try store.add(suggested())
        try store.add(domainRule(.deny, "other.example.com", id: "mine"))
        #expect(throws: StoreError.self) { try store.repository.rejectProposal("mine") }
        #expect(throws: StoreError.self) { try store.repository.approveProposal("mine") }
        try store.repository.rejectProposal("proposed-1")
        #expect(store.rules.map(\.id) == ["mine"])
    }
}
