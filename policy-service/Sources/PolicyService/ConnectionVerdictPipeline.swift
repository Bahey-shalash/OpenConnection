import Foundation
import PolicyCore
import PolicyWire

/// The one place a flow's verdict is assembled (SRP-SVC-02). A new admission and every re-decision of a waiting flow (the switches
/// saved, the policy replaced, an application change resolved) run the same stages in the same order: Block All Traffic, the
/// filter switched off, own traffic, name lookups, Apple programs, then the engine's answer, with the questions a Focus holds and the
/// pending-prompt limit at admission only. The end of a prompt (an answer, the deadline, a replaced policy, the service stopping, a cancel) is built here
/// too. The coordinator's paths differ only in what they do with the result: record it, finish a prompt, or keep the prompt waiting.
struct ConnectionVerdictPipeline: Sendable {
    /// What brings the flow to the pipeline. It decides whether the pending limit applies and the text in front of an engine reason.
    enum Occasion: Sendable, Equatable {
        /// A new flow. `pendingFull` when the coordinator already holds its maximum of waiting prompts, `held` while a Focus holds the questions
        /// about it.
        case admission(pendingFull: Bool, held: Bool = false)
        /// The saved switches changed. The engine's answer is the prompt's stored evidence.
        case controlsChanged
        /// The policy was replaced and waiting flows are evaluated again (`PendingPolicyChange.reevaluate`).
        case policyChanged
        /// The identity guard accepted a modification or disabled the check, so the flow is evaluated with its new requirement state.
        case identityResolved

        /// Put in front of the engine's reason when the engine decides a flow that was waiting.
        var reasonPrefix: String {
            switch self {
            case .admission, .controlsChanged: ""
            case .policyChanged: "Policy changed: "
            case .identityResolved: "Application change resolved: "
            }
        }
    }
    /// The stage that decided.
    enum Stage: Sendable, Equatable { case blockAll, filterOff, ownTraffic, nameLookup, applePrograms, questionHeld, pendingLimit, policy }
    enum Verdict: Sendable {
        case decided(ServiceDecision, by: Stage)
        /// No stage decided: the flow asks (or keeps asking) with this evidence.
        case ask(Decision)
    }
    /// How a waiting prompt ends without a new evaluation.
    enum PromptEnd: Sendable, Equatable {
        /// The person answered. `ruleID` is the rule the answer stored, nil for an answer without one (the prompt's rule stays).
        case answered(Action, ruleID: String?)
        case expired
        /// The policy was replaced with `PendingPolicyChange.deny`.
        case policyReplaced
        case serviceStopped
        /// The process ended and the person cancelled the prompt: no verdict was chosen.
        case cancelled
    }

    var controls: TrafficControls
    let exemptions: BlockAllExemptions
    let appleVerifier: any ApplePlatformVerifying

    /// The verdict for `flow`. `policy` gives the engine's answer and is called only when neither switch decides, so a
    /// flow that Block All blocks or the filter lets through consults no rule.
    func verdict(for flow: Flow, identityChange: IdentityChange?, occasion: Occasion, policy: () -> Decision) -> Verdict {
        if controls.blockAllTraffic, !exemptions.exempts(flow) {
            return .decided(
                ServiceDecision(flowID: flow.id, action: .deny, ruleID: nil, reason: TrafficControls.blockedReason, hideFromMonitor: false), by: .blockAll)
        }
        guard controls.filterEnabled else {
            let off = Decision.filterDisabled(flowID: flow.id)
            return .decided(
                ServiceDecision(flowID: flow.id, action: off.action, ruleID: nil, reason: off.reason, hideFromMonitor: false, policyEvidence: off),
                by: .filterOff)
        }
        let decision = policy()
        if let allowed = ownAllowance(decision, flow: flow, identityChange: identityChange) { return .decided(allowed, by: .ownTraffic) }
        if let allowed = lookupAllowance(decision, flow: flow, identityChange: identityChange) { return .decided(allowed, by: .nameLookup) }
        if let allowed = appleAllowance(decision, flow: flow, identityChange: identityChange) { return .decided(allowed, by: .applePrograms) }
        guard decision.action == .ask else {
            let decided = ServiceDecision(
                flowID: flow.id, action: decision.action, ruleID: decision.ruleID, reason: occasion.reasonPrefix + decision.reason,
                hideFromMonitor: decision.hideFromMonitor, policyEvidence: decision)
            return .decided(decided, by: .policy)
        }
        // Holding a question only ever refuses.
        if case .admission(_, held: true) = occasion {
            let denied = ServiceDecision(
                flowID: flow.id, action: .deny, ruleID: decision.ruleID, reason: TrafficControls.heldReason, hideFromMonitor: decision.hideFromMonitor,
                policyEvidence: decision)
            return .decided(denied, by: .questionHeld)
        }
        // Overload has an explicit denied result; it does not silently become an allow.
        if case .admission(pendingFull: true, _) = occasion {
            let denied = ServiceDecision(
                flowID: flow.id, action: .deny, ruleID: decision.ruleID, reason: "Pending prompt limit reached", hideFromMonitor: decision.hideFromMonitor,
                policyEvidence: decision)
            return .decided(denied, by: .pendingLimit)
        }
        return .ask(decision)
    }

    /// Whether an allowed connection may no longer run: Block All is on, or a rule or blocklist denies it now. A mode that merely blocks or
    /// asks about what no rule covers leaves it alone, because the person may have allowed this very connection.
    func forbidsRunning(_ flow: Flow, policy: () -> Decision) -> Bool {
        if controls.blockAllTraffic, !exemptions.exempts(flow) { return true }
        guard controls.filterEnabled else { return false }
        let decision = policy()
        return decision.action == .deny && decision.noRuleMatched != true
    }

    /// The decision about a flow that runs already and is new to this service. Nobody is asked about it, and one that the service allowed
    /// before ends only for what `forbidsRunning` ends a connection for. `policy` is as in `verdict`.
    func verdict(forRunning flow: Flow, _ state: RunningFlow, identityChange: IdentityChange?, policy: () -> Decision) -> ServiceDecision {
        let evidence: Decision?
        switch verdict(for: flow, identityChange: identityChange, occasion: .admission(pendingFull: false), policy: policy) {
        case .decided(let decision, _):
            if decision.action == .allow || state == .undecided || decision.policyEvidence?.noRuleMatched != true { return decision }
            evidence = decision.policyEvidence
        case .ask(let decision): evidence = decision
        }
        return ServiceDecision(
            flowID: flow.id, action: .allow, ruleID: nil, reason: TrafficControls.runningReason, hideFromMonitor: evidence?.hideFromMonitor ?? false,
            policyEvidence: evidence)
    }

    /// The final decision of a waiting prompt that ends without a new evaluation. The prompt's rule, monitor flag and evidence stay,
    /// except that an answer which stored a rule names that rule.
    func ending(_ prompt: Prompt, _ end: PromptEnd) -> ServiceDecision {
        let action: Action
        let reason: String
        var ruleID = prompt.ruleID
        switch end {
        case .answered(let answer, let stored):
            action = answer
            reason = stored == nil ? "Authenticated user response" : "Authenticated user response with new rule"
            if let stored { ruleID = stored }
        case .expired: (action, reason) = (.deny, "Prompt deadline expired")
        case .policyReplaced: (action, reason) = (.deny, "Policy changed while awaiting response")
        case .serviceStopped: (action, reason) = (.deny, "Policy service stopped")
        case .cancelled:
            (action, reason) = (.deny, "Cancelled: the process ended")
            ruleID = nil
        }
        return ServiceDecision(
            flowID: prompt.flow.id, action: action, ruleID: ruleID, reason: reason, hideFromMonitor: prompt.hideFromMonitor,
            policyEvidence: prompt.policyEvidence)
    }

    /// OpenConnection's own connections that no rule covers (its location lookup, map tiles fetched by the app, list
    /// downloads, the DNS proxy's resolvers) are allowed whatever the mode, as the reference treats its own processes. A rule
    /// written for them still wins, and the processes are recognised only by validated signature facts (`BlockAllExemptions`).
    /// Like the Apple overlay, it steps aside for an application change: an identity change or an unsatisfied stored requirement.
    private func ownAllowance(_ decision: Decision, flow: Flow, identityChange: IdentityChange?) -> ServiceDecision? {
        guard decision.noRuleMatched == true, decision.action != .allow, Self.identityUnchanged(decision, flow: flow, identityChange: identityChange),
            ([flow.process] + (flow.helper.map { [$0] } ?? [])).allSatisfy(exemptions.exempts)
        else { return nil }
        return ServiceDecision(
            flowID: flow.id, action: .allow, ruleID: nil, reason: TrafficControls.ownTrafficReason, hideFromMonitor: decision.hideFromMonitor,
            policyEvidence: decision)
    }
    /// A name lookup macOS makes for a program is allowed when no rule covers it, whatever the mode: without it "allow this site" could not
    /// work in Block mode, and Ask mode would ask about the lookup before it asks about the connection. The DNS proxy still answers for
    /// denied names, and the connection that follows is decided on its own.
    private func lookupAllowance(_ decision: Decision, flow: Flow, identityChange: IdentityChange?) -> ServiceDecision? {
        guard decision.noRuleMatched == true, decision.action != .allow, Self.identityUnchanged(decision, flow: flow, identityChange: identityChange),
            isSystemLookup(flow)
        else { return nil }
        return ServiceDecision(
            flowID: flow.id, action: .allow, ruleID: nil, reason: TrafficControls.nameLookupReason, hideFromMonitor: decision.hideFromMonitor,
            policyEvidence: decision)
    }
    /// Whether macOS's own resolver opened this connection to a DNS server. The path only selects the candidate; the signature decides.
    private func isSystemLookup(_ flow: Flow) -> Bool {
        let owner = flow.helper ?? flow.process
        guard flow.direction == .outgoing, flow.remotePort == 53, flow.transport == .udp || flow.transport == .tcp,
            owner.path == TrafficControls.systemResolverPath
        else { return false }
        return owner.instanceID.map(appleVerifier.isAppleProgram) ?? false
    }
    /// The flow as the rules see it. macOS reports the name being looked up as the name of the connection to the DNS server, so a rule for
    /// that name would drop the lookup and the program would wait for a timeout instead of getting the DNS proxy's answer.
    func withoutQueriedName(_ flow: Flow) -> Flow {
        guard flow.assertedHostname != nil, isSystemLookup(flow) else { return flow }
        var lookup = flow
        lookup.assertedHostname = nil
        return lookup
    }
    /// The allow for a flow that no rule matched when "allow Apple programs" is on and the process (and helper) is Apple's. Rules, blocklists, an
    /// identity change and an unsatisfied stored requirement all keep their outcome: the engine says no rule matched only when none did.
    /// A tool that runs somebody else's script (`ScriptingTools`) gets no free pass, neither for itself nor for the app it works for.
    private func appleAllowance(_ decision: Decision, flow: Flow, identityChange: IdentityChange?) -> ServiceDecision? {
        guard controls.allowApplePrograms, decision.noRuleMatched == true, decision.action != .allow,
            Self.identityUnchanged(decision, flow: flow, identityChange: identityChange)
        else { return nil }
        let programs = [flow.process] + (flow.helper.map { [$0] } ?? [])
        guard !programs.contains(where: \.isScriptingTool) else { return nil }
        guard programs.allSatisfy({ $0.instanceID.map(appleVerifier.isAppleProgram) ?? false }) else { return nil }
        return ServiceDecision(
            flowID: flow.id, action: .allow, ruleID: nil, reason: TrafficControls.appleAllowedReason, hideFromMonitor: decision.hideFromMonitor,
            policyEvidence: decision)
    }
    /// No identity change and no unsatisfied stored requirement, so an overlay may allow the flow.
    private static func identityUnchanged(_ decision: Decision, flow: Flow, identityChange: IdentityChange?) -> Bool {
        identityChange == nil && decision.warnings?.contains(.identityRequirementUnsatisfied) != true
            && flow.process.storedRequirement != .unsatisfied && flow.helper?.storedRequirement != .unsatisfied
    }
}
