import XCTest
import Foundation
import PolicyCore
@testable import PolicyService
import PolicyWire

/// The verdict pipeline on its own (SRP-SVC-02): the stage order, which occasion applies the pending limit, the reason each occasion
/// puts in front of an engine answer, and how a waiting prompt ends. `PolicyCoordinatorVerdictTests` runs the coordinator's four paths
/// over it.
final class ConnectionVerdictPipelineTests: XCTestCase {
    let exemptions = BlockAllExemptions(identities: [.init(team: "TEAM123456", codeIdentifiers: ["local.openconnection.app"])])

    func flow(instance: String = "audit-token:other", own: Bool = false) -> Flow {
        var result = Flow(
            id: "f", process: ProcessIdentity(path: "/usr/bin/curl", instanceID: instance), userID: 501, direction: .outgoing, transport: .tcp,
            remoteAddress: "203.0.113.9", remotePort: 443, timestamp: Date(timeIntervalSince1970: 1_000))
        if own {
            result.process.teamIdentifier = "TEAM123456"
            result.process.codeIdentifier = "local.openconnection.app"
        }
        return result
    }
    func engine(_ rules: [Rule] = [], for flow: Flow) throws -> Decision {
        var engine = try PolicyEngine(policy: Policy(rules: rules))
        return engine.evaluate(flow)
    }
    func pipeline(_ controls: TrafficControls = TrafficControls(), apple: Set<String> = ["audit-token:apple"]) -> ConnectionVerdictPipeline {
        ConnectionVerdictPipeline(controls: controls, exemptions: exemptions, appleVerifier: ScriptedApple(apple))
    }
    private func describe(_ verdict: ConnectionVerdictPipeline.Verdict) -> String {
        switch verdict {
        case .decided(let decision, let stage): "\(stage) \(decision.action.rawValue): \(decision.reason)"
        case .ask: "ask"
        }
    }

    func testBlockAllDecidesFirstAndConsultsNoRule() throws {
        let decision = try engine(for: flow())
        var consulted = false
        let verdict = pipeline(TrafficControls(blockAllTraffic: true)).verdict(for: flow(), identityChange: nil, occasion: .policyChanged) {
            consulted = true
            return decision
        }
        XCTAssertEqual(describe(verdict), "blockAll deny: \(TrafficControls.blockedReason)")
        XCTAssertFalse(consulted)
        // An exempt process is not blocked; it is then allowed as own traffic.
        let own = flow(instance: "audit-token:own", own: true)
        let ownDecision = try engine(for: own)
        let exempt = pipeline(TrafficControls(blockAllTraffic: true)).verdict(for: own, identityChange: nil, occasion: .admission(pendingFull: false)) {
            ownDecision
        }
        XCTAssertEqual(describe(exempt), "ownTraffic allow: \(TrafficControls.ownTrafficReason)")
    }

    func testOwnTrafficComesBeforeApplePrograms() throws {
        let own = flow(instance: "audit-token:apple", own: true)
        let decision = try engine(for: own)
        let verdict = pipeline().verdict(for: own, identityChange: nil, occasion: .admission(pendingFull: false)) { decision }
        XCTAssertEqual(describe(verdict), "ownTraffic allow: \(TrafficControls.ownTrafficReason)")
        let apple = flow(instance: "audit-token:apple")
        let appleDecision = try engine(for: apple)
        let allowed = pipeline().verdict(for: apple, identityChange: nil, occasion: .admission(pendingFull: false)) { appleDecision }
        XCTAssertEqual(describe(allowed), "applePrograms allow: \(TrafficControls.appleAllowedReason)")
        let off = pipeline(TrafficControls(allowApplePrograms: false)).verdict(for: apple, identityChange: nil, occasion: .admission(pendingFull: false)) {
            appleDecision
        }
        XCTAssertEqual(describe(off), "ask")
    }

    func testTheOverlaysStepAsideForAnApplicationChange() throws {
        let change = IdentityChange(severity: .modified, subjects: [])
        for subject in [flow(instance: "audit-token:apple"), flow(instance: "audit-token:own", own: true)] {
            let decision = try engine(for: subject)
            let verdict = pipeline().verdict(for: subject, identityChange: change, occasion: .controlsChanged) { decision }
            XCTAssertEqual(describe(verdict), "ask", subject.process.instanceID ?? "")
        }
    }

    func testEachOccasionPutsItsOwnTextInFrontOfAnEngineAnswer() throws {
        let deny = Rule(id: "deny-ip", action: .deny, destination: Destination(.ip, "203.0.113.9"))
        let decision = try engine([deny], for: flow())
        let expected: [(ConnectionVerdictPipeline.Occasion, String)] = [
            (.admission(pendingFull: false), ""), (.controlsChanged, ""), (.policyChanged, "Policy changed: "),
            (.identityResolved, "Application change resolved: ")
        ]
        for (occasion, prefix) in expected {
            let verdict = pipeline().verdict(for: flow(), identityChange: nil, occasion: occasion) { decision }
            XCTAssertEqual(describe(verdict), "policy deny: \(prefix)\(decision.reason)", "\(occasion)")
            guard case .decided(let decided, _) = verdict else { continue }
            XCTAssertEqual(decided.ruleID, "deny-ip")
            XCTAssertEqual(decided.policyEvidence?.ruleID, "deny-ip")
        }
    }

    func testThePendingLimitDeniesOnlyANewFlow() throws {
        let decision = try engine(for: flow())
        XCTAssertEqual(decision.action, .ask)
        let full = pipeline().verdict(for: flow(), identityChange: nil, occasion: .admission(pendingFull: true)) { decision }
        XCTAssertEqual(describe(full), "pendingLimit deny: Pending prompt limit reached")
        let room = pipeline().verdict(for: flow(), identityChange: nil, occasion: .admission(pendingFull: false)) { decision }
        XCTAssertEqual(describe(room), "ask")
        // A flow already waiting is never denied for the limit.
        for occasion in [ConnectionVerdictPipeline.Occasion.controlsChanged, .policyChanged, .identityResolved] {
            XCTAssertEqual(describe(pipeline().verdict(for: flow(), identityChange: nil, occasion: occasion) { decision }), "ask", "\(occasion)")
        }
    }

    func testHowAWaitingPromptEnds() throws {
        let decision = try engine(for: flow())
        let prompt = Prompt(
            token: UUID(), flow: flow(), principal: AgentPrincipal(userID: 501, sessionID: "s"), ruleID: "asked", hideFromMonitor: true,
            policyEvidence: decision)
        let ends: [(ConnectionVerdictPipeline.PromptEnd, Action, String, String?)] = [
            (.answered(.allow, ruleID: nil), .allow, "Authenticated user response", "asked"),
            (.answered(.deny, ruleID: "new"), .deny, "Authenticated user response with new rule", "new"),
            (.expired, .deny, "Prompt deadline expired", "asked"), (.policyReplaced, .deny, "Policy changed while awaiting response", "asked"),
            (.serviceStopped, .deny, "Policy service stopped", "asked"), (.cancelled, .deny, "Cancelled: the process ended", nil)
        ]
        for (end, action, reason, ruleID) in ends {
            let decided = pipeline().ending(prompt, end)
            XCTAssertEqual(decided.action, action, "\(end)")
            XCTAssertEqual(decided.reason, reason, "\(end)")
            XCTAssertEqual(decided.ruleID, ruleID, "\(end)")
            XCTAssertTrue(decided.hideFromMonitor, "\(end)")
            XCTAssertEqual(decided.policyEvidence?.action, .ask, "\(end): the original ask stays on record")
        }
    }
}
