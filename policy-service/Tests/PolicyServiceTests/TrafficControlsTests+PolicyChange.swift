import PolicyCore
import Testing

@testable import PolicyService

/// A question that waits while the policy changes is one the new policy asks: what comes next is judged by the new answer, not the old one.
extension TrafficControlsTests {
    private var ask: Rule { Rule(id: "ask", action: .ask, destination: Destination(.ip, "203.0.113.9")) }

    @Test("a rule that asks since a question opened keeps an Apple program from passing by the setting")
    func aNewAskRuleHoldsForAnOpenQuestion() async throws {
        let service = try await coordinator(controls: TrafficControls(allowApplePrograms: false))
        _ = try await service.evaluate(flow(), principal: principal)
        try await service.replacePolicy(Policy(rules: [ask]), pending: .reevaluate)
        #expect(await service.outstandingPrompts(for: principal).map(\.ruleID) == ["ask"])
        await service.setControls(TrafficControls(allowApplePrograms: true))
        #expect(await service.pendingCount == 1, "the rule asks, whatever the setting")
    }

    @Test("an Apple program passes by the setting once the rule that asked is gone")
    func aRemovedAskRuleNoLongerCounts() async throws {
        let service = try await coordinator(Policy(rules: [ask]), controls: TrafficControls(allowApplePrograms: false))
        _ = try await service.evaluate(flow(), principal: principal)
        try await service.replacePolicy(Policy(rules: []), pending: .reevaluate)
        #expect(await service.pendingCount == 1)
        await service.setControls(TrafficControls(allowApplePrograms: true))
        #expect(await service.pendingCount == 0)
        #expect(await service.decision(for: "f1")?.action == .allow)
    }

    @Test("the next attempt joins a question that was open before the policy changed")
    func theNextAttemptJoinsTheOpenQuestion() async throws {
        let service = try await coordinator(Policy(rules: [ask]), apple: ScriptedApple([]))
        _ = try await service.evaluate(flow(), principal: principal)
        try await service.replacePolicy(Policy(rules: []), pending: .reevaluate)
        _ = try await service.evaluate(flow("f2"), principal: principal)
        #expect(await service.outstandingPrompts(for: principal).map(\.attempts) == [2])
        // Both questions had their own rule before, and have none now. Each still ends by itself.
        var other = ask
        other.id = "other"
        other.destination = Destination(.ip, "203.0.113.9")
        try await service.replacePolicy(Policy(rules: [other]), pending: .reevaluate)
        _ = try await service.evaluate(flow("f3"), principal: principal)
        let prompts = await service.outstandingPrompts(for: principal)
        #expect(prompts.map(\.attempts) == [3])
        _ = try await service.respond(token: try #require(prompts.first).token, action: .deny, principal: principal)
        #expect(await service.pendingCount == 0)
        guard case .pending = try await service.evaluate(flow("f4"), principal: principal) else {
            Issue.record("An answer for one connection holds for the attempts that waited, not for later ones")
            return
        }
    }
}
