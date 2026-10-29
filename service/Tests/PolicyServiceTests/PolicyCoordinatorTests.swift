import XCTest
import PolicyCore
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
        let service = try PolicyCoordinator(policy: Policy(rules: []))
        guard case .pending(let prompt) = try await service.evaluate(flow(), principal: principal, now: now) else { return XCTFail("Expected ask") }
        guard case .pending(let repeated) = try await service.evaluate(flow(), principal: principal, now: now) else { return XCTFail("Expected same ask") }
        XCTAssertEqual(prompt.token, repeated.token)
        let hidden = await service.outstandingPrompts(for: AgentPrincipal(userID: 502, sessionID: "session-A"), now: now)
        XCTAssertTrue(hidden.isEmpty)
        do {
            _ = try await service.respond(token: prompt.token, action: .allow, principal: AgentPrincipal(userID: 501, sessionID: "session-B"), now: now)
            XCTFail("Session spoof accepted")
        } catch { XCTAssertEqual(error as? ServiceError, .unauthorized) }
        let result = try await service.respond(token: prompt.token, action: .allow, principal: principal, now: now)
        XCTAssertEqual(result.action, .allow)
        do {
            _ = try await service.respond(token: prompt.token, action: .deny, principal: principal, now: now)
            XCTFail("Duplicate response accepted")
        } catch { XCTAssertEqual(error as? ServiceError, .stalePrompt) }
    }
    func testIdentityMutationAndSessionClaimsRejected() async throws {
        let service = try PolicyCoordinator(policy: Policy(rules: []))
        _ = try await service.evaluate(flow(), principal: principal, now: now)
        var changed = flow()
        changed.remoteAddress = "203.0.113.2"
        do {
            _ = try await service.evaluate(changed, principal: principal, now: now)
            XCTFail("Flow ID reuse accepted")
        } catch { XCTAssertEqual(error as? ServiceError, .flowIdentityConflict) }
        changed = flow("other")
        changed.userID = 0
        do {
            _ = try await service.evaluate(changed, principal: principal, now: now)
            XCTFail("Owner spoof accepted")
        } catch { XCTAssertEqual(error as? ServiceError, .unauthorized) }
    }
    func testTimeoutAndPendingLimitDeny() async throws {
        let service = try PolicyCoordinator(policy: Policy(rules: []), maximumFlows: 3, maximumPending: 1, askDuration: 2)
        guard case .pending(let prompt) = try await service.evaluate(flow(), principal: principal, now: now) else { return XCTFail() }
        guard case .decided(let overflow) = try await service.evaluate(flow("second"), principal: principal, now: now) else { return XCTFail() }
        XCTAssertEqual(overflow.action, .deny)
        let expired = await service.decision(for: "flow-A", now: now.addingTimeInterval(2))
        XCTAssertEqual(expired?.action, .deny)
        do {
            _ = try await service.respond(token: prompt.token, action: .allow, principal: principal, now: now.addingTimeInterval(3))
            XCTFail("Late response accepted")
        } catch { XCTAssertEqual(error as? ServiceError, .stalePrompt) }
    }
    func testRuleVerdictPreservedAcrossPolicyChange() async throws {
        let allow = Rule(id: "allow", action: .allow)
        let service = try PolicyCoordinator(policy: Policy(rules: [allow]))
        guard case .decided(let initial) = try await service.evaluate(flow(), principal: principal, now: now) else { return XCTFail() }
        XCTAssertEqual(initial.action, .allow)
        try await service.replacePolicy(Policy(rules: [Rule(id: "deny", action: .deny)]))
        let historical = await service.decision(for: "flow-A", now: now)
        XCTAssertEqual(historical?.action, .allow)
        guard case .decided(let updated) = try await service.evaluate(flow("new"), principal: principal, now: now) else { return XCTFail() }
        XCTAssertEqual(updated.action, .deny)
    }
    func testPolicyChangeAndStopCancelPending() async throws {
        let service = try PolicyCoordinator(policy: Policy(rules: []))
        _ = try await service.evaluate(flow(), principal: principal, now: now)
        try await service.replacePolicy(Policy(rules: []))
        let cancelled = await service.decision(for: "flow-A", now: now)
        XCTAssertEqual(cancelled?.action, .deny)
        _ = try await service.evaluate(flow("other"), principal: principal, now: now)
        await service.stop()
        let stopped = await service.decision(for: "other", now: now)
        XCTAssertEqual(stopped?.action, .deny)
        do {
            _ = try await service.evaluate(flow("new"), principal: principal, now: now)
            XCTFail("Stopped service accepted flow")
        } catch { XCTAssertEqual(error as? ServiceError, .stopped) }
    }
    func testProviderLeasePreventsTakeoverAndStaleConnectionRetirement() async throws {
        let service = try PolicyCoordinator(policy: Policy(rules: [Rule(id: "allow", action: .allow)]))
        let first = UUID()
        let second = UUID()
        _ = try await service.evaluateProvider(flow(), principal: principal, owner: first, now: now)
        do {
            _ = try await service.evaluateProvider(flow(), principal: principal, owner: second, now: now)
            XCTFail("Flow lease takeover")
        } catch { XCTAssertEqual(error as? ServiceError, .flowIdentityConflict) }
        let wrongRetire = await service.retireProvider(flowID: "flow-A", owner: second)
        XCTAssertFalse(wrongRetire)
        let retired = await service.retireProvider(flowID: "flow-A", owner: first)
        XCTAssertTrue(retired)
        _ = try await service.evaluateProvider(flow(), principal: principal, owner: second, now: now)
        let staleRetire = await service.retireProvider(flowID: "flow-A", owner: first)
        XCTAssertFalse(staleRetire)
        let result = try await service.providerDecision(for: "flow-A", owner: second, now: now)
        XCTAssertEqual(result?.action, .allow)
    }

}
