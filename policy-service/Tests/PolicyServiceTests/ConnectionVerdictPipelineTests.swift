import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// The verdict pipeline on its own (SRP-SVC-02): the stage order, which occasion applies the pending limit, the reason each occasion
/// puts in front of an engine answer, and how a waiting prompt ends. `PolicyCoordinatorTests` runs the coordinator's four paths
/// over it.
struct ConnectionVerdictPipelineTests {
    let exemptions = BlockAllExemptions(identities: [.init(team: "TEAM123456", codeIdentifiers: ["local.openconnection.app"])])

    func flow(instance: String = "audit-token:other", own: Bool = false) -> Flow {
        var result = Flow(
            id: "f", process: ProcessIdentity(path: "/usr/libexec/sharingd", instanceID: instance), userID: 501, direction: .outgoing, transport: .tcp,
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

    @Test("Block All decides first and consults no rule")
    func blockAllDecidesFirstAndConsultsNoRule() throws {
        let decision = try engine(for: flow())
        var consulted = false
        let verdict = pipeline(TrafficControls(blockAllTraffic: true)).verdict(for: flow(), identityChange: nil, occasion: .policyChanged) {
            consulted = true
            return decision
        }
        #expect(describe(verdict) == "blockAll deny: \(TrafficControls.blockedReason)")
        #expect(!consulted)
        // An exempt process is not blocked; it is then allowed as own traffic.
        let own = flow(instance: "audit-token:own", own: true)
        let ownDecision = try engine(for: own)
        let exempt = pipeline(TrafficControls(blockAllTraffic: true)).verdict(for: own, identityChange: nil, occasion: .admission(pendingFull: false)) {
            ownDecision
        }
        #expect(describe(exempt) == "ownTraffic allow: \(TrafficControls.ownTrafficReason)")
    }

    @Test("own traffic is judged before Apple programs")
    func ownTrafficComesBeforeApplePrograms() throws {
        let own = flow(instance: "audit-token:apple", own: true)
        let decision = try engine(for: own)
        let verdict = pipeline().verdict(for: own, identityChange: nil, occasion: .admission(pendingFull: false)) { decision }
        #expect(describe(verdict) == "ownTraffic allow: \(TrafficControls.ownTrafficReason)")
        let apple = flow(instance: "audit-token:apple")
        let appleDecision = try engine(for: apple)
        let allowed = pipeline().verdict(for: apple, identityChange: nil, occasion: .admission(pendingFull: false)) { appleDecision }
        #expect(describe(allowed) == "applePrograms allow: \(TrafficControls.appleAllowedReason)")
        let off = pipeline(TrafficControls(allowApplePrograms: false)).verdict(for: apple, identityChange: nil, occasion: .admission(pendingFull: false)) {
            appleDecision
        }
        #expect(describe(off) == "ask")
    }

    /// Found in the test VM: a listener written in Perl was let in without a question, because Apple signed Perl.
    @Test("a scripting tool from Apple gets no free pass, for itself or for the app it works for")
    func scriptingToolsAreNotCoveredByApplePrograms() throws {
        func verdict(_ flow: Flow) throws -> String {
            let decision = try engine(for: flow)
            return describe(pipeline().verdict(for: flow, identityChange: nil, occasion: .admission(pendingFull: false)) { decision })
        }
        var listener = flow(instance: "audit-token:apple")
        listener.process.path = "/usr/bin/perl"
        listener.direction = .incoming
        #expect(try verdict(listener) == "ask")
        var renamed = flow(instance: "audit-token:apple")
        renamed.process.codeIdentifier = "com.apple.curl"
        #expect(try verdict(renamed) == "ask", "a copy under another name keeps the signature's name")
        var terminal = flow(instance: "audit-token:apple")
        terminal.helper = ProcessIdentity(path: "/usr/bin/curl", instanceID: "audit-token:apple")
        #expect(try verdict(terminal) == "ask")
    }

    /// A lookup as the filter reports it: the program it is for, macOS's resolver as the helper, and the looked-up name.
    private func lookup(owner: String = "/usr/sbin/mDNSResponder", instance: String = "audit-token:apple", port: UInt16 = 53) -> Flow {
        var result = flow()
        result.helper = ProcessIdentity(path: owner, instanceID: instance)
        result.transport = .udp
        result.remotePort = port
        result.assertedHostname = "site.example"
        return result
    }

    /// Found in the test VM: Block mode dropped every lookup, so a site allowed by a rule could not be reached either.
    @Test("macOS's own name lookups are allowed in every mode unless a rule covers them")
    func systemLookupsAreAllowedUnlessARuleCoversThem() throws {
        let off = TrafficControls(allowApplePrograms: false)
        func verdict(_ flow: Flow, _ rules: [Rule] = [], change: IdentityChange? = nil, controls: TrafficControls? = nil) throws -> String {
            let decision = try engine(rules, for: flow)
            return describe(
                pipeline(controls ?? off).verdict(for: flow, identityChange: change, occasion: .admission(pendingFull: false)) { decision })
        }
        #expect(try verdict(lookup()) == "nameLookup allow: \(TrafficControls.nameLookupReason)")
        #expect(try verdict(lookup(instance: "audit-token:impostor")) == "ask", "the path alone proves nothing")
        #expect(try verdict(lookup(owner: "/usr/bin/curl")) == "ask", "another program asking a DNS server is an ordinary connection")
        #expect(try verdict(lookup(port: 443)) == "ask")
        #expect(try verdict(lookup(), change: IdentityChange(severity: .modified, subjects: [])) == "ask")
        var program = Rule(id: "deny-program", action: .deny)
        program.process = IdentityPattern(path: "/usr/libexec/sharingd")
        #expect(try verdict(lookup(), [program]).hasPrefix("policy deny"))
        #expect(try verdict(lookup(), controls: TrafficControls(blockAllTraffic: true)).hasPrefix("blockAll deny"))
    }

    @Test("the name being looked up is not the name of the connection to the DNS server")
    func theQueriedNameIsNotTheNameOfTheLookup() {
        #expect(pipeline().withoutQueriedName(lookup()).assertedHostname == nil)
        #expect(pipeline().withoutQueriedName(lookup(instance: "audit-token:impostor")).assertedHostname == "site.example")
        #expect(pipeline().withoutQueriedName(lookup(port: 443)).assertedHostname == "site.example")
    }

    @Test("the overlays step aside for an application change")
    func theOverlaysStepAsideForAnApplicationChange() throws {
        let change = IdentityChange(severity: .modified, subjects: [])
        for subject in [flow(instance: "audit-token:apple"), flow(instance: "audit-token:own", own: true)] {
            let decision = try engine(for: subject)
            let verdict = pipeline().verdict(for: subject, identityChange: change, occasion: .controlsChanged) { decision }
            #expect(describe(verdict) == "ask", "\(subject.process.instanceID ?? "")")
        }
    }

    @Test(
        "an occasion puts its own text in front of an engine answer",
        arguments: [
            (ConnectionVerdictPipeline.Occasion.admission(pendingFull: false), ""), (.controlsChanged, ""), (.policyChanged, "Policy changed: "),
            (.identityResolved, "Application change resolved: ")
        ])
    func eachOccasionPutsItsOwnTextInFrontOfAnEngineAnswer(occasion: ConnectionVerdictPipeline.Occasion, prefix: String) throws {
        let deny = Rule(id: "deny-ip", action: .deny, destination: Destination(.ip, "203.0.113.9"))
        let decision = try engine([deny], for: flow())
        let verdict = pipeline().verdict(for: flow(), identityChange: nil, occasion: occasion) { decision }
        #expect(describe(verdict) == "policy deny: \(prefix)\(decision.reason)", "\(occasion)")
        guard case .decided(let decided, _) = verdict else { return }
        #expect(decided.ruleID == "deny-ip")
        #expect(decided.policyEvidence?.ruleID == "deny-ip")
    }

    @Test("the pending limit denies only a new flow")
    func thePendingLimitDeniesOnlyANewFlow() throws {
        let decision = try engine(for: flow())
        #expect(decision.action == .ask)
        let full = pipeline().verdict(for: flow(), identityChange: nil, occasion: .admission(pendingFull: true)) { decision }
        #expect(describe(full) == "pendingLimit deny: Pending prompt limit reached")
        let room = pipeline().verdict(for: flow(), identityChange: nil, occasion: .admission(pendingFull: false)) { decision }
        #expect(describe(room) == "ask")
        // A flow already waiting is never denied for the limit.
        for occasion in [ConnectionVerdictPipeline.Occasion.controlsChanged, .policyChanged, .identityResolved] {
            #expect(describe(pipeline().verdict(for: flow(), identityChange: nil, occasion: occasion) { decision }) == "ask", "\(occasion)")
        }
    }

    @Test(
        "a waiting prompt ends with the action, reason and rule of its end",
        arguments: [
            (ConnectionVerdictPipeline.PromptEnd.answered(.allow, ruleID: nil), Action.allow, "Authenticated user response", "asked" as String?),
            (.answered(.deny, ruleID: "new"), .deny, "Authenticated user response with new rule", "new"),
            (.expired, .deny, "Prompt deadline expired", "asked"), (.policyReplaced, .deny, "Policy changed while awaiting response", "asked"),
            (.serviceStopped, .deny, "Policy service stopped", "asked"), (.cancelled, .deny, "Cancelled: the process ended", nil)
        ])
    func howAWaitingPromptEnds(end: ConnectionVerdictPipeline.PromptEnd, action: Action, reason: String, ruleID: String?) throws {
        let decision = try engine(for: flow())
        let prompt = Prompt(
            token: UUID(), flow: flow(), principal: AgentPrincipal(userID: 501, sessionID: "s"), ruleID: "asked", hideFromMonitor: true,
            policyEvidence: decision)
        let decided = pipeline().ending(prompt, end)
        #expect(decided.action == action, "\(end)")
        #expect(decided.reason == reason, "\(end)")
        #expect(decided.ruleID == ruleID, "\(end)")
        #expect(decided.hideFromMonitor, "\(end)")
        #expect(decided.policyEvidence?.action == .ask, "\(end): the original ask stays on record")
    }
}
