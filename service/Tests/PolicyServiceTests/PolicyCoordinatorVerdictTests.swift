import XCTest
import ProcessIdentityTestSupport
import PortsTestSupport
import Foundation
import PolicyCore
@testable import PolicyService
import PolicyWire

/// The coordinator's four verdict assembly paths (`evaluate`, `setControls`, `replacePolicy(.reevaluate)`, `resolveIdentityPrompt`)
/// run over the same inputs, with today's answers pinned (SRP-SVC-02), plus the service's own deny reasons and the order of the overlays.
final class PolicyCoordinatorVerdictTests: XCTestCase, @unchecked Sendable {
    let now = Date(timeIntervalSince1970: 1_000)
    let principal = AgentPrincipal(userID: 501, sessionID: "session-A")
    let appleID = "audit-token:apple", otherID = "audit-token:other", ownID = "audit-token:own"
    let exemptions = BlockAllExemptions(identities: [.init(team: "TEAM123456", codeIdentifiers: ["local.openconnection.app"])])
    let neutral = TrafficControls(allowApplePrograms: false, blockAllTraffic: false)

    func flow(_ id: String, instance: String, own: Bool = false, address: String = "203.0.113.9") -> Flow {
        var result = Flow(
            id: id, process: ProcessIdentity(path: "/usr/bin/curl", instanceID: instance), userID: 501, direction: .outgoing, transport: .tcp,
            remoteAddress: address, remotePort: 443, timestamp: now)
        result.loginSessionID = "session-A"
        if own {
            result.process.teamIdentifier = "TEAM123456"
            result.process.codeIdentifier = "local.openconnection.app"
        }
        return result
    }
    /// Every path's coordinator has an identity guard, so the engine models stored requirements the same way in all four.
    func coordinator(_ policy: Policy, _ controls: TrafficControls, maximumPending: Int = 256, recorder: DecisionRecorder? = nil) async throws
        -> PolicyCoordinator
    {
        let guardian = ApplicationIdentityGuard(store: try await CodeRequirementStore(), codeSigning: FakeCodeSigning(), clock: ManualClock(now: now))
        let service = try PolicyCoordinator(
            policy: policy, maximumPending: maximumPending, clock: ManualClock(now: now), observer: recorder, identityGuard: guardian,
            appleVerifier: ScriptedApple([appleID]), ancestry: ScriptedAncestry(chains: [:]), blockAllExemptions: exemptions)
        await service.setControls(controls)
        return service
    }

    /// What one path did with a flow: still asking, or decided with an action and reason, either when the flow was admitted
    /// (the path's own event then had nothing to decide) or by the event.
    struct Outcome: Equatable, CustomStringConvertible {
        var action: Action?
        var reason: String?
        var atAdmission = false
        static let pending = Outcome(action: nil, reason: nil)
        static func admitted(_ action: Action, _ reason: String) -> Outcome { Outcome(action: action, reason: reason, atAdmission: true) }
        static func event(_ action: Action, _ reason: String) -> Outcome { Outcome(action: action, reason: reason) }
        var description: String { action.map { "\(atAdmission ? "admitted" : "event") \($0.rawValue): \(reason ?? "")" } ?? "pending" }
    }
    struct Scenario {
        var name: String
        var flow: Flow
        var policy: Policy
        var controls: TrafficControls
    }
    enum Path: String, CaseIterable { case evaluate, setControls, replacePolicy, resolveIdentityPrompt }

    private func outcome(_ evaluation: Evaluation, atAdmission: Bool) -> Outcome {
        if case .decided(let decision) = evaluation { return Outcome(action: decision.action, reason: decision.reason, atAdmission: atAdmission) }
        return .pending
    }
    private func decisionNow(_ service: PolicyCoordinator, _ id: String) async -> Outcome {
        guard let decided = await service.decision(for: id, now: now) else { return .pending }
        return .event(decided.action, decided.reason)
    }

    /// Runs one scenario through one path. The final state of the flow is the same in every path: policy, controls and a satisfied
    /// stored requirement. Only the event that brings the flow there differs.
    func run(_ scenario: Scenario, _ path: Path) async throws -> Outcome {
        var final = scenario.flow
        final.process.storedRequirement = .satisfied
        switch path {
        case .evaluate:
            let service = try await coordinator(scenario.policy, scenario.controls)
            return outcome(try await service.evaluate(final, principal: principal, now: now), atAdmission: true)
        case .setControls:
            // Admitted with both switches off, then the scenario's switches are saved.
            let service = try await coordinator(scenario.policy, neutral)
            let admitted = try await service.evaluate(final, principal: principal, now: now)
            guard case .pending = admitted else { return outcome(admitted, atAdmission: true) }
            await service.setControls(scenario.controls)
            return await decisionNow(service, final.id)
        case .replacePolicy:
            // Admitted while an Ask rule covered everything, then the scenario's policy replaces it.
            let askAll = Policy(rules: [Rule(id: "ask-all", action: .ask)])
            let service = try await coordinator(askAll, scenario.controls)
            let admitted = try await service.evaluate(final, principal: principal, now: now)
            guard case .pending = admitted else { return outcome(admitted, atAdmission: true) }
            try await service.replacePolicy(scenario.policy, pending: .reevaluate)
            return await decisionNow(service, final.id)
        case .resolveIdentityPrompt:
            // Admitted with an unsatisfied stored requirement, then the person accepts the modification.
            var changed = final
            changed.process.storedRequirement = .unsatisfied
            let service = try await coordinator(scenario.policy, scenario.controls)
            let change = IdentityChange(severity: .modified, subjects: [])
            let admitted = try await service.evaluate(changed, principal: principal, now: now, identityChange: change)
            guard case .pending(let prompt) = admitted else { return outcome(admitted, atAdmission: true) }
            let assessment = ApplicationIdentityGuard.Assessment(process: .satisfied, helper: nil, change: nil)
            let resolved = try await service.resolveIdentityPrompt(token: prompt.token, principal: principal, assessment: assessment, now: now)
            return outcome(resolved, atAdmission: false)
        }
    }

    var scenarios: [Scenario] {
        let allowRule = Rule(id: "allow-ip", action: .allow, destination: Destination(.ip, "203.0.113.9"))
        let denyRule = Rule(id: "deny-ip", action: .deny, destination: Destination(.ip, "203.0.113.9"))
        return [
            Scenario(name: "unknown program, no rule", flow: flow("f", instance: otherID), policy: Policy(rules: []), controls: TrafficControls()),
            Scenario(name: "Apple program, no rule", flow: flow("f", instance: appleID), policy: Policy(rules: []), controls: TrafficControls()),
            Scenario(name: "own program, no rule", flow: flow("f", instance: ownID, own: true), policy: Policy(rules: []), controls: neutral),
            Scenario(
                name: "unknown program, Block All", flow: flow("f", instance: otherID), policy: Policy(rules: []),
                controls: TrafficControls(blockAllTraffic: true)),
            Scenario(name: "allow rule", flow: flow("f", instance: otherID), policy: Policy(rules: [allowRule]), controls: TrafficControls()),
            Scenario(name: "deny rule", flow: flow("f", instance: otherID), policy: Policy(rules: [denyRule]), controls: TrafficControls()),
            Scenario(
                name: "unknown program, Silent Deny", flow: flow("f", instance: otherID), policy: Policy(rules: [], mode: .silentDeny),
                controls: TrafficControls()),
            Scenario(
                name: "Apple program, Silent Deny", flow: flow("f", instance: appleID), policy: Policy(rules: [], mode: .silentDeny),
                controls: TrafficControls())
        ]
    }

    /// Pins SRP-SVC-02 and BUG-SVC-02 (and invariants.md F14, F15, F16, F18, F19): today's answer of each path for each input.
    func testTheFourVerdictPathsOverTheSameInputs() async throws {
        let apple = TrafficControls.appleAllowedReason
        let own = TrafficControls.ownTrafficReason
        let blocked = TrafficControls.blockedReason
        let matched = "Recovered mapped comparator and ordinary/blocklist gateway"
        let mode = "No matching rule; operation mode applies"
        let expected: [String: [Path: Outcome]] = [
            "unknown program, no rule": [.evaluate: .pending, .setControls: .pending, .replacePolicy: .pending, .resolveIdentityPrompt: .pending],
            // BUG-SVC-02 (fixed): `resolveIdentityPrompt` applies the Apple overlay once the modification is accepted.
            "Apple program, no rule": [
                .evaluate: .admitted(.allow, apple), .setControls: .event(.allow, apple), .replacePolicy: .event(.allow, apple),
                .resolveIdentityPrompt: .event(.allow, apple)
            ],
            // BUG-SVC-02 (fixed): `replacePolicy` applies the own-traffic overlay. Like the Apple overlay, the own-traffic overlay steps
            // aside for an unsatisfied stored requirement and an identity change, so the identity path asks until the change is accepted.
            "own program, no rule": [
                .evaluate: .admitted(.allow, own), .setControls: .admitted(.allow, own), .replacePolicy: .event(.allow, own),
                .resolveIdentityPrompt: .event(.allow, own)
            ],
            // Block All decides at admission; only `setControls` sees a waiting flow, because a waiting flow cannot outlive Block All.
            "unknown program, Block All": [
                .evaluate: .admitted(.deny, blocked), .setControls: .event(.deny, blocked), .replacePolicy: .admitted(.deny, blocked),
                .resolveIdentityPrompt: .admitted(.deny, blocked)
            ],
            // Same action everywhere; each re-decision path prefixes its own text to the engine's reason.
            "allow rule": [
                .evaluate: .admitted(.allow, matched), .setControls: .admitted(.allow, matched), .replacePolicy: .event(.allow, "Policy changed: " + matched),
                .resolveIdentityPrompt: .event(.allow, "Application change resolved: " + matched)
            ],
            // An unsatisfied requirement never holds back a deny rule, so the identity path decides at admission.
            "deny rule": [
                .evaluate: .admitted(.deny, matched), .setControls: .admitted(.deny, matched), .replacePolicy: .event(.deny, "Policy changed: " + matched),
                .resolveIdentityPrompt: .admitted(.deny, matched)
            ],
            "unknown program, Silent Deny": [
                .evaluate: .admitted(.deny, mode), .setControls: .admitted(.deny, mode), .replacePolicy: .event(.deny, "Policy changed: " + mode),
                .resolveIdentityPrompt: .admitted(.deny, mode)
            ],
            // Admitted with Apple programs off, Silent Deny decides at once, so `setControls` has nothing left to allow. Silent Deny
            // with an unsatisfied requirement denies without an alert (row 21), and the Apple overlay steps aside for an identity change.
            "Apple program, Silent Deny": [
                .evaluate: .admitted(.allow, apple), .setControls: .admitted(.deny, mode), .replacePolicy: .event(.allow, apple),
                .resolveIdentityPrompt: .admitted(.deny, mode)
            ]
        ]
        var actual: [String: [Path: Outcome]] = [:]
        for scenario in scenarios {
            for path in Path.allCases { actual[scenario.name, default: [:]][path] = try await run(scenario, path) }
        }
        for scenario in scenarios {
            for path in Path.allCases {
                XCTAssertEqual(actual[scenario.name]?[path], expected[scenario.name]?[path], "\(scenario.name) via \(path.rawValue)")
            }
        }
    }

    /// Pins BUG-SVC-02 as the correct rule: a re-decision gives the verdict a fresh admission gives.
    func testEveryPathAgreesWithAFreshAdmission() async throws {
        let cases: [(scenario: String, path: Path)] = [("Apple program, no rule", .resolveIdentityPrompt), ("own program, no rule", .replacePolicy)]
        for (name, path) in cases {
            let scenario = try XCTUnwrap(scenarios.first { $0.name == name })
            let reference = try await run(scenario, .evaluate)
            let found = try await run(scenario, path)
            XCTAssertEqual(found.action, reference.action, "\(name) via \(path.rawValue)")
            XCTAssertEqual(found.reason, reference.reason, "\(name) via \(path.rawValue)")
        }
    }

    /// Own traffic steps aside for an application change the way the Apple overlay does: an OpenConnection process whose stored code
    /// requirement no longer holds, or that carries an identity change, is not allowed as own traffic at admission.
    func testOwnTrafficStepsAsideForAnApplicationChange() async throws {
        let service = try await coordinator(Policy(rules: []), neutral)
        var unsatisfied = flow("own-unsatisfied", instance: ownID, own: true)
        unsatisfied.process.storedRequirement = .unsatisfied
        let first = try await service.evaluate(unsatisfied, principal: principal, now: now)
        XCTAssertEqual(outcome(first, atAdmission: true), .pending)
        var helperChanged = flow("own-helper-unsatisfied", instance: ownID, own: true)
        helperChanged.helper = helperChanged.process
        helperChanged.helper?.storedRequirement = .unsatisfied
        let second = try await service.evaluate(helperChanged, principal: principal, now: now)
        XCTAssertEqual(outcome(second, atAdmission: true), .pending)
        let change = IdentityChange(severity: .modified, subjects: [])
        let third = try await service.evaluate(flow("own-changed", instance: ownID, own: true), principal: principal, now: now, identityChange: change)
        XCTAssertEqual(outcome(third, atAdmission: true), .pending)
        // Without a change the exemption is as before.
        var satisfied = flow("own-satisfied", instance: ownID, own: true)
        satisfied.process.storedRequirement = .satisfied
        let fourth = try await service.evaluate(satisfied, principal: principal, now: now)
        XCTAssertEqual(outcome(fourth, atAdmission: true), .admitted(.allow, TrafficControls.ownTrafficReason))
    }

    /// Pins invariants.md F15 and F18: the overlay order is Block All, then own traffic, then Apple, then the engine.
    func testOverlayOrderBlockAllThenOwnThenApple() async throws {
        // A flow that is own and Apple at once (the verifier says Apple for its instance).
        var both = flow("both", instance: appleID, own: true)
        both.remoteAddress = "198.51.100.1"
        let blocking = try await coordinator(Policy(rules: [], mode: .silentDeny), TrafficControls(allowApplePrograms: true, blockAllTraffic: true))
        // Own processes are exempt from Block All, so the next overlay decides: own before Apple.
        let first = try await blocking.evaluate(both, principal: principal, now: now)
        XCTAssertEqual(outcome(first, atAdmission: true), .admitted(.allow, TrafficControls.ownTrafficReason))
        // An Apple program that is not own is blocked: Block All before Apple.
        let appleOnly = try await blocking.evaluate(flow("apple", instance: appleID), principal: principal, now: now)
        XCTAssertEqual(outcome(appleOnly, atAdmission: true), .admitted(.deny, TrafficControls.blockedReason))
        // A repeated admission returns the first answer, and the same ID with another fingerprint is refused.
        let again = try await blocking.evaluate(both, principal: principal, now: now)
        XCTAssertEqual(outcome(again, atAdmission: true), .admitted(.allow, TrafficControls.ownTrafficReason))
        var moved = both
        moved.remoteAddress = "198.51.100.2"
        do {
            _ = try await blocking.evaluate(moved, principal: principal, now: now)
            XCTFail("a changed flow under the same ID must be refused")
        } catch { XCTAssertEqual(error as? ServiceError, .flowIdentityConflict) }
    }

    /// Pins invariants.md F18: own traffic is allowed in every mode when no rule matched, and a rule written for it still wins.
    func testOwnTrafficInEveryModeAndARuleForItWins() async throws {
        for mode in [OperationMode.interactive, .silentDeny, .silentAllow] {
            let service = try await coordinator(Policy(rules: [], mode: mode), neutral)
            let result = try await service.evaluate(flow("own-\(mode.rawValue)", instance: ownID, own: true), principal: principal, now: now)
            // Silent Allow already allows, so the engine's own reason stays.
            let reason = mode == .silentAllow ? "No matching rule; operation mode applies" : TrafficControls.ownTrafficReason
            XCTAssertEqual(outcome(result, atAdmission: true), .admitted(.allow, reason), mode.rawValue)
        }
        var rule = Rule(id: "deny-own", action: .deny)
        rule.process = IdentityPattern(path: "/usr/bin/curl")
        let ruled = try await coordinator(Policy(rules: [rule], mode: .silentAllow), neutral)
        let denied = try await ruled.evaluate(flow("own-ruled", instance: ownID, own: true), principal: principal, now: now)
        guard case .decided(let decision) = denied else { return XCTFail("a deny rule decides") }
        XCTAssertEqual(decision.action, .deny)
        XCTAssertEqual(decision.ruleID, "deny-own")
    }

    /// Pins invariants.md F14: the service's own deny reasons, each with an injected clock.
    func testServiceDenyReasons() async throws {
        let clock = MutableClock(now)
        func make(maximumPending: Int = 256, recorder: DecisionRecorder? = nil) throws -> PolicyCoordinator {
            try PolicyCoordinator(
                policy: Policy(rules: []), maximumPending: maximumPending, clock: clock.clock, observer: recorder, appleVerifier: ScriptedApple(),
                ancestry: ScriptedAncestry(chains: [:]))
        }
        // More prompts than allowed: the next one is denied at once.
        let limited = try make(maximumPending: 1)
        _ = try await limited.evaluate(flow("p1", instance: otherID), principal: principal)
        let over = try await limited.evaluate(flow("p2", instance: otherID), principal: principal)
        XCTAssertEqual(outcome(over, atAdmission: true), .admitted(.deny, "Pending prompt limit reached"))
        let defaultLimit = try PolicyCoordinator(policy: Policy(rules: []))
        for index in 0..<256 { _ = try await defaultLimit.evaluate(flow("d\(index)", instance: otherID), principal: principal) }
        let overDefault = try await defaultLimit.evaluate(flow("d256", instance: otherID), principal: principal)
        XCTAssertEqual(outcome(overDefault, atAdmission: true).reason, "Pending prompt limit reached", "the default limit is 256 prompts")
        // The deadline is 30 seconds by default, judged by the service clock.
        let recorder = DecisionRecorder()
        let timed = try make(recorder: recorder)
        _ = try await timed.evaluate(flow("t", instance: otherID), principal: principal)
        let deadline = await timed.nextDeadline()
        XCTAssertEqual(deadline, now.addingTimeInterval(30))
        clock.advance(29)
        let early = await timed.decision(for: "t", now: clock.now)
        XCTAssertNil(early)
        clock.advance(1)
        await timed.expire(at: clock.now)
        let expired = await timed.decision(for: "t", now: clock.now)
        XCTAssertEqual(expired?.reason, "Prompt deadline expired")
        XCTAssertEqual(recorder.events.last?.source, .promptExpired)
        // A replacement with the deny behaviour, and a stop.
        let replaced = try make()
        _ = try await replaced.evaluate(flow("r", instance: otherID), principal: principal)
        try await replaced.replacePolicy(Policy(rules: []), pending: .deny)
        let changed = await replaced.decision(for: "r")
        XCTAssertEqual(changed?.reason, "Policy changed while awaiting response")
        _ = try await replaced.evaluate(flow("s", instance: otherID), principal: principal)
        await replaced.stop()
        let stopped = await replaced.decision(for: "s")
        XCTAssertEqual(stopped?.reason, "Policy service stopped")
        // The re-evaluate behaviour keeps a flow that still asks.
        let kept = try make()
        _ = try await kept.evaluate(flow("k", instance: otherID), principal: principal)
        try await kept.replacePolicy(Policy(rules: []), pending: .reevaluate)
        let waiting = await kept.decision(for: "k")
        XCTAssertNil(waiting)
    }
}
