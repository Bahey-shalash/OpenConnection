import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import PolicyService

struct PolicyCoordinatorTests {
    let appleID = "audit-token:apple", otherID = "audit-token:other", ownID = "audit-token:own"
    let exemptions = BlockAllExemptions(identities: [.init(team: "TEAM123456", codeIdentifiers: ["local.openconnection.app"])])
    let neutral = TrafficControls(allowApplePrograms: false, blockAllTraffic: false)
    let helperID = "audit-token:helper"
    let now = Date(timeIntervalSince1970: 1_000)
    var principal: AgentPrincipal { AgentPrincipal(userID: 501, sessionID: "session-A") }

    func flow(_ id: String = "flow-A") -> Flow {
        var result = Flow(
            id: id, process: ProcessIdentity(path: "/test/app", instanceID: "instance-A"), userID: 501, direction: .outgoing, transport: .tcp,
            remoteAddress: "203.0.113.1", remotePort: 443, timestamp: now)
        result.loginSessionID = "session-A"
        return result
    }

    @Test("prompt binding and duplicate response")
    func promptBindingAndDuplicateResponse() async throws {
        let service = try PolicyCoordinator(policy: Policy(rules: []), clock: ManualClock(now: now))
        guard case .pending(let prompt) = try await service.evaluate(flow(), principal: principal) else {
            Issue.record("Expected ask")
            return
        }
        guard case .pending(let repeated) = try await service.evaluate(flow(), principal: principal) else {
            Issue.record("Expected same ask")
            return
        }
        #expect(prompt.token == repeated.token)
        let hidden = await service.outstandingPrompts(for: AgentPrincipal(userID: 502, sessionID: "session-A"))
        #expect(hidden.isEmpty)
        await #expect(throws: ServiceError.unauthorized, "another person's answer accepted") {
            _ = try await service.respond(
                token: prompt.token, action: .allow, principal: AgentPrincipal(userID: 502, sessionID: "session-A"), administrator: true)
        }
        let result = try await service.respond(token: prompt.token, action: .allow, principal: principal)
        #expect(result.action == .allow)
        await #expect(throws: ServiceError.stalePrompt, "Duplicate response accepted") {
            _ = try await service.respond(token: prompt.token, action: .deny, principal: principal)
        }
    }

    @Test("identity mutation and session claims rejected")
    func identityMutationAndSessionClaimsRejected() async throws {
        let service = try PolicyCoordinator(policy: Policy(rules: []), clock: ManualClock(now: now))
        _ = try await service.evaluate(flow(), principal: principal)
        var changed = flow()
        changed.remoteAddress = "203.0.113.2"
        await #expect(throws: ServiceError.flowIdentityConflict, "Flow ID reuse accepted") {
            _ = try await service.evaluate(changed, principal: principal)
        }
        changed = flow("other")
        changed.userID = 0
        await #expect(throws: ServiceError.unauthorized, "Owner spoof accepted") {
            _ = try await service.evaluate(changed, principal: principal)
        }
    }

    @Test("timeout and pending limit deny")
    func timeoutAndPendingLimitDeny() async throws {
        let clock = ManualClock(now: now)
        let service = try PolicyCoordinator(policy: Policy(rules: []), maximumFlows: 3, maximumPending: 1, askDuration: 2, clock: clock)
        guard case .pending(let prompt) = try await service.evaluate(flow(), principal: principal) else {
            Issue.record("failed")
            return
        }
        guard case .decided(let overflow) = try await service.evaluate(flow("second"), principal: principal) else {
            Issue.record("failed")
            return
        }
        #expect(overflow.action == .deny)
        clock.advance(by: 2)
        let expired = await service.decision(for: "flow-A")
        #expect(expired?.action == .deny)
        await #expect(throws: ServiceError.stalePrompt, "Late response accepted") {
            clock.advance(by: 1)
            _ = try await service.respond(token: prompt.token, action: .allow, principal: principal)
        }
    }

    @Test("rule verdict preserved across policy change")
    func ruleVerdictPreservedAcrossPolicyChange() async throws {
        let allow = Rule(id: "allow", action: .allow)
        let service = try PolicyCoordinator(policy: Policy(rules: [allow]), clock: ManualClock(now: now))
        guard case .decided(let initial) = try await service.evaluate(flow(), principal: principal) else {
            Issue.record("failed")
            return
        }
        #expect(initial.action == .allow)
        try await service.replacePolicy(Policy(rules: [Rule(id: "deny", action: .deny)]))
        let historical = await service.decision(for: "flow-A")
        #expect(historical?.action == .allow)
        guard case .decided(let updated) = try await service.evaluate(flow("new"), principal: principal) else {
            Issue.record("failed")
            return
        }
        #expect(updated.action == .deny)
    }

    @Test("policy change and stop cancel pending")
    func policyChangeAndStopCancelPending() async throws {
        let service = try PolicyCoordinator(policy: Policy(rules: []), clock: ManualClock(now: now))
        _ = try await service.evaluate(flow(), principal: principal)
        try await service.replacePolicy(Policy(rules: []))
        let cancelled = await service.decision(for: "flow-A")
        #expect(cancelled?.action == .deny)
        _ = try await service.evaluate(flow("other"), principal: principal)
        await service.stop()
        let stopped = await service.decision(for: "other")
        #expect(stopped?.action == .deny)
        await #expect(throws: ServiceError.stopped, "Stopped service accepted flow") {
            _ = try await service.evaluate(flow("new"), principal: principal)
        }
    }

    @Test("provider lease prevents takeover and stale connection retirement")
    func providerLeasePreventsTakeoverAndStaleConnectionRetirement() async throws {
        let service = try PolicyCoordinator(policy: Policy(rules: [Rule(id: "allow", action: .allow)]), clock: ManualClock(now: now))
        let first = UUID()
        let second = UUID()
        _ = try await service.evaluateProvider(flow(), principal: principal, owner: first)
        await #expect(throws: ServiceError.flowIdentityConflict, "Flow lease takeover") {
            _ = try await service.evaluateProvider(flow(), principal: principal, owner: second)
        }
        let wrongRetire = await service.retireProvider(flowID: "flow-A", owner: second)
        #expect(!wrongRetire)
        let retired = await service.retireProvider(flowID: "flow-A", owner: first)
        #expect(retired)
        _ = try await service.evaluateProvider(flow(), principal: principal, owner: second)
        let staleRetire = await service.retireProvider(flowID: "flow-A", owner: first)
        #expect(!staleRetire)
        let result = try await service.providerDecision(for: "flow-A", owner: second)
        #expect(result?.action == .allow)
    }
}
