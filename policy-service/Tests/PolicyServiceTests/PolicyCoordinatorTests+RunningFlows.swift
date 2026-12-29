import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import PolicyService

/// Connections that run already when the switches or the policy change.
extension PolicyCoordinatorTests {
    private var owner: UUID { UUID(uuidString: "00000000-0000-4000-8000-0000000000A1")! }

    private func flow(_ id: String, to address: String) -> Flow {
        var result = flow(id)
        result.remoteAddress = address
        return result
    }
    /// A coordinator that allowed `a` (203.0.113.1) and `b` (203.0.113.2) for one provider connection.
    private func running(_ policy: Policy, clock: ManualClock) async throws -> PolicyCoordinator {
        let service = try PolicyCoordinator(policy: policy, clock: clock, appleVerifier: ScriptedApple([]), blockAllExemptions: exemptions)
        for (id, address) in [("a", "203.0.113.1"), ("b", "203.0.113.2")] {
            guard case .decided(let decision) = try await service.evaluateProvider(flow(id, to: address), principal: principal, owner: owner) else {
                Issue.record("\(id) must be decided")
                continue
            }
            #expect(decision.action == .allow)
        }
        return service
    }
    /// What the provider is told to end so far; a sentinel flow of Block All proves that nothing else was due.
    private func ended(_ service: PolicyCoordinator) async -> [String] { await service.flowsToEnd(owner: owner) { true }.sorted() }

    @Test("Block All ends every running connection once and keeps their decisions")
    func blockAllEndsEveryRunningConnection() async throws {
        let service = try await running(Policy(rules: [], mode: .silentAllow), clock: ManualClock(now: now))
        await service.setControls(TrafficControls(blockAllTraffic: true))
        #expect(await ended(service) == ["a", "b"])
        #expect(await service.decision(for: "a")?.action == .allow, "what was decided stays on record")
        _ = try await service.evaluateProvider(flow("loopback", to: "127.0.0.1"), principal: principal, owner: owner)
        await service.setControls(TrafficControls())
        _ = try await service.evaluateProvider(flow("c", to: "203.0.113.3"), principal: principal, owner: owner)
        await service.setControls(TrafficControls(blockAllTraffic: true))
        #expect(await ended(service) == ["c"], "a connection ends once, and loopback is exempt")
    }

    @Test("a new deny rule ends the connections it matches")
    func aNewDenyRuleEndsTheConnectionsItMatches() async throws {
        let service = try await running(Policy(rules: [], mode: .silentAllow), clock: ManualClock(now: now))
        let deny = Rule(id: "deny", action: .deny, destination: Destination(.ip, "203.0.113.2"))
        try await service.replacePolicy(Policy(rules: [deny], mode: .silentAllow), pending: .reevaluate)
        #expect(await ended(service) == ["b"])
    }

    /// The person may have allowed exactly this connection in an alert, and Block mode only covers what no rule matches.
    @Test("a mode that blocks or asks ends no running connection")
    func aModeEndsNoRunningConnection() async throws {
        let service = try await running(Policy(rules: [], mode: .silentAllow), clock: ManualClock(now: now))
        for mode in [OperationMode.silentDeny, .interactive] { try await service.replacePolicy(Policy(rules: [], mode: mode), pending: .reevaluate) }
        let deny = Rule(id: "deny", action: .deny, destination: Destination(.ip, "203.0.113.1"))
        try await service.replacePolicy(Policy(rules: [deny], mode: .silentDeny), pending: .reevaluate)
        #expect(await ended(service) == ["a"], "only the rule ended one")
    }

    @Test("switching the filter back on ends what the rules deny")
    func switchingTheFilterBackOnEndsWhatTheRulesDeny() async throws {
        let deny = Rule(id: "deny", action: .deny, destination: Destination(.ip, "203.0.113.1"))
        let service = try PolicyCoordinator(policy: Policy(rules: [deny], mode: .silentAllow), clock: ManualClock(now: now))
        await service.setControls(TrafficControls(filterEnabled: false))
        _ = try await service.evaluateProvider(flow("a", to: "203.0.113.1"), principal: principal, owner: owner)
        await service.setControls(TrafficControls(filterEnabled: true))
        #expect(await ended(service) == ["a"])
    }

    /// A rule that ran out since the connection opened no longer protects it.
    @Test("an expired allow rule no longer holds a connection open")
    func anExpiredAllowRuleNoLongerHoldsAConnectionOpen() async throws {
        let clock = ManualClock(now: now)
        var allow = Rule(id: "allow", action: .allow, destination: Destination(.ip, "203.0.113.1"))
        allow.priority = 1
        allow.lifetime = Lifetime(.untilDate, deadline: now.addingTimeInterval(60))
        let service = try await running(Policy(rules: [allow], mode: .silentAllow), clock: clock)
        let policy = Policy(rules: [allow, Rule(id: "deny", action: .deny)], mode: .silentAllow)
        try await service.replacePolicy(policy, pending: .reevaluate)
        #expect(await ended(service) == ["b"], "the live allow rule wins for a")
        clock.advance(by: 61)
        try await service.replacePolicy(policy, pending: .reevaluate)
        #expect(await ended(service) == ["a"])
    }

    @Test("a closed provider connection waits for nothing")
    func aClosedProviderConnectionWaitsForNothing() async throws {
        let service = try await running(Policy(rules: [], mode: .silentAllow), clock: ManualClock(now: now))
        #expect(await service.flowsToEnd(owner: owner) { false }.isEmpty)
    }

    /// A flow that opened before this service ran. Without a decision so far it gets the one a new flow would get, except that nobody is
    /// asked; with one, only Block All or a deny rule ends it.
    @Test(
        "a flow that runs already is decided without asking",
        arguments: [
            (OperationMode.interactive, RunningFlow.undecided, Action.allow), (.silentDeny, .undecided, .deny), (.silentDeny, .allowed, .allow),
            (.interactive, .allowed, .allow), (.silentAllow, .undecided, .allow)
        ])
    func aFlowThatRunsAlreadyIsDecidedWithoutAsking(mode: OperationMode, state: RunningFlow, expected: Action) async throws {
        let deny = Rule(id: "deny", action: .deny, destination: Destination(.ip, "203.0.113.9"))
        let service = try PolicyCoordinator(policy: Policy(rules: [deny], mode: mode), clock: ManualClock(now: now), appleVerifier: ScriptedApple([]))
        func action(_ id: String, _ address: String) async throws -> Action? {
            guard
                case .decided(let decision) = try await service.evaluateProvider(flow(id, to: address), principal: principal, owner: owner, running: state)
            else { return nil }
            return decision.action
        }
        #expect(try await action("free", "203.0.113.1") == expected)
        #expect(try await action("denied", "203.0.113.9") == .deny)
        await service.setControls(TrafficControls(blockAllTraffic: true))
        #expect(try await action("blocked", "203.0.113.2") == .deny)
        #expect(await service.pendingCount == 0)
    }
}
