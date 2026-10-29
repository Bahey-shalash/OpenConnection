import XCTest
import PolicyCore
import PortsTestSupport
@testable import PolicyService
import PolicyWire

final class PolicyCoordinatorTests: XCTestCase, @unchecked Sendable {
    let now = Date(timeIntervalSince1970: 1_000)
    var principal: AgentPrincipal { AgentPrincipal(userID: 501, sessionID: "session-A") }
    func flow(_ id: String = "flow-A") -> Flow {
        var result = Flow(
            id: id, process: ProcessIdentity(path: "/test/app", instanceID: "instance-A"), userID: 501, direction: .outgoing, transport: .tcp,
            remoteAddress: "203.0.113.1", remotePort: 443, timestamp: now)
        result.loginSessionID = "session-A"
        return result
    }
    func testPromptBindingAndDuplicateResponse() async throws {
        let service = try PolicyCoordinator(policy: Policy(rules: []), clock: ManualClock(now: now))
        guard case .pending(let prompt) = try await service.evaluate(flow(), principal: principal) else { return XCTFail("Expected ask") }
        guard case .pending(let repeated) = try await service.evaluate(flow(), principal: principal) else { return XCTFail("Expected same ask") }
        XCTAssertEqual(prompt.token, repeated.token)
        let hidden = await service.outstandingPrompts(for: AgentPrincipal(userID: 502, sessionID: "session-A"))
        XCTAssertTrue(hidden.isEmpty)
        do {
            _ = try await service.respond(token: prompt.token, action: .allow, principal: AgentPrincipal(userID: 501, sessionID: "session-B"))
            XCTFail("Session spoof accepted")
        } catch { XCTAssertEqual(error as? ServiceError, .unauthorized) }
        let result = try await service.respond(token: prompt.token, action: .allow, principal: principal)
        XCTAssertEqual(result.action, .allow)
        do {
            _ = try await service.respond(token: prompt.token, action: .deny, principal: principal)
            XCTFail("Duplicate response accepted")
        } catch { XCTAssertEqual(error as? ServiceError, .stalePrompt) }
    }
    func testIdentityMutationAndSessionClaimsRejected() async throws {
        let service = try PolicyCoordinator(policy: Policy(rules: []), clock: ManualClock(now: now))
        _ = try await service.evaluate(flow(), principal: principal)
        var changed = flow()
        changed.remoteAddress = "203.0.113.2"
        do {
            _ = try await service.evaluate(changed, principal: principal)
            XCTFail("Flow ID reuse accepted")
        } catch { XCTAssertEqual(error as? ServiceError, .flowIdentityConflict) }
        changed = flow("other")
        changed.userID = 0
        do {
            _ = try await service.evaluate(changed, principal: principal)
            XCTFail("Owner spoof accepted")
        } catch { XCTAssertEqual(error as? ServiceError, .unauthorized) }
    }
    func testTimeoutAndPendingLimitDeny() async throws {
        let clock = ManualClock(now: now)
        let service = try PolicyCoordinator(policy: Policy(rules: []), maximumFlows: 3, maximumPending: 1, askDuration: 2, clock: clock)
        guard case .pending(let prompt) = try await service.evaluate(flow(), principal: principal) else { return XCTFail() }
        guard case .decided(let overflow) = try await service.evaluate(flow("second"), principal: principal) else { return XCTFail() }
        XCTAssertEqual(overflow.action, .deny)
        clock.advance(by: 2)
        let expired = await service.decision(for: "flow-A")
        XCTAssertEqual(expired?.action, .deny)
        do {
            clock.advance(by: 1)
            _ = try await service.respond(token: prompt.token, action: .allow, principal: principal)
            XCTFail("Late response accepted")
        } catch { XCTAssertEqual(error as? ServiceError, .stalePrompt) }
    }
    func testRuleVerdictPreservedAcrossPolicyChange() async throws {
        let allow = Rule(id: "allow", action: .allow)
        let service = try PolicyCoordinator(policy: Policy(rules: [allow]), clock: ManualClock(now: now))
        guard case .decided(let initial) = try await service.evaluate(flow(), principal: principal) else { return XCTFail() }
        XCTAssertEqual(initial.action, .allow)
        try await service.replacePolicy(Policy(rules: [Rule(id: "deny", action: .deny)]))
        let historical = await service.decision(for: "flow-A")
        XCTAssertEqual(historical?.action, .allow)
        guard case .decided(let updated) = try await service.evaluate(flow("new"), principal: principal) else { return XCTFail() }
        XCTAssertEqual(updated.action, .deny)
    }
    func testPolicyChangeAndStopCancelPending() async throws {
        let service = try PolicyCoordinator(policy: Policy(rules: []), clock: ManualClock(now: now))
        _ = try await service.evaluate(flow(), principal: principal)
        try await service.replacePolicy(Policy(rules: []))
        let cancelled = await service.decision(for: "flow-A")
        XCTAssertEqual(cancelled?.action, .deny)
        _ = try await service.evaluate(flow("other"), principal: principal)
        await service.stop()
        let stopped = await service.decision(for: "other")
        XCTAssertEqual(stopped?.action, .deny)
        do {
            _ = try await service.evaluate(flow("new"), principal: principal)
            XCTFail("Stopped service accepted flow")
        } catch { XCTAssertEqual(error as? ServiceError, .stopped) }
    }
    func testProviderLeasePreventsTakeoverAndStaleConnectionRetirement() async throws {
        let service = try PolicyCoordinator(policy: Policy(rules: [Rule(id: "allow", action: .allow)]), clock: ManualClock(now: now))
        let first = UUID()
        let second = UUID()
        _ = try await service.evaluateProvider(flow(), principal: principal, owner: first)
        do {
            _ = try await service.evaluateProvider(flow(), principal: principal, owner: second)
            XCTFail("Flow lease takeover")
        } catch { XCTAssertEqual(error as? ServiceError, .flowIdentityConflict) }
        let wrongRetire = await service.retireProvider(flowID: "flow-A", owner: second)
        XCTAssertFalse(wrongRetire)
        let retired = await service.retireProvider(flowID: "flow-A", owner: first)
        XCTAssertTrue(retired)
        _ = try await service.evaluateProvider(flow(), principal: principal, owner: second)
        let staleRetire = await service.retireProvider(flowID: "flow-A", owner: first)
        XCTAssertFalse(staleRetire)
        let result = try await service.providerDecision(for: "flow-A", owner: second)
        XCTAssertEqual(result?.action, .allow)
    }

}
