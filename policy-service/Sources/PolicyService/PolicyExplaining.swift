import Foundation
import PolicyCore
import PolicyWire

/// What the policy in force says about one connection, without the configuration around it.
struct PolicyAnswer: Sendable {
    var lookup: ExplainedLookup?
    var connection: ExplainedVerdict
    var connectionOtherwise: ExplainedVerdict?
    var matching: [ExplainedRule]
    var exceptions: [ExplainedException]
}

extension PolicyCoordinator {
    /// Explains `flow` through the stages and matchers a real connection and lookup go through (`verdicts`, `engines`), so the
    /// answer cannot differ from what is enforced. Nothing is admitted, asked, recorded or used up. No process runs that the service could
    /// check, so `ofApple`, the instances that are Apple's, is what the asker says.
    func explain(_ flow: Flow, ofApple: Set<String>, dnsBlockingEnabled: Bool) -> PolicyAnswer {
        let pipeline = ConnectionVerdictPipeline(
            controls: verdicts.controls, exemptions: verdicts.exemptions, appleVerifier: StatedAppleVerifier(ofApple: ofApple))
        let policy = engines.compiled(for: flow.userID)
        let engine = policy.engine
        let decided = verdict(flow, leavingOut: nil, by: pipeline, engine)
        let otherwise = decided.verdict.rule.map { verdict(flow, leavingOut: RuleOmission(of: $0), by: pipeline, engine).verdict }
        let name = flow.verifiedHostnames?.first
        return PolicyAnswer(
            lookup: name.map { lookup($0, flow, policy, enabled: dnsBlockingEnabled) }, connection: decided.verdict, connectionOtherwise: otherwise,
            matching: decided.matching.compactMap(engine.explain(ruleID:)), exceptions: name.map { engine.exceptions(for: $0, at: flow.timestamp) } ?? [])
    }

    private func verdict(_ flow: Flow, leavingOut omission: RuleOmission?, by pipeline: ConnectionVerdictPipeline, _ engine: PolicyEngine)
        -> (verdict: ExplainedVerdict, matching: [String])
    {
        switch pipeline.verdict(
            for: flow, identityChange: nil, occasion: .admission(pendingFull: false), policy: { engine.preview(flow, leavingOut: omission) })
        {
        case .decided(let decision, let stage):
            let rule = decision.ruleID.flatMap(engine.explain(ruleID:))
            return (
                ExplainedVerdict(action: decision.action, rule: rule, reason: decision.reason, cause: ExplainedCause(stage)),
                decision.policyEvidence?.matchingRuleIDs ?? []
            )
        case .ask(let decision):
            let rule = decision.ruleID.flatMap(engine.explain(ruleID:))
            return (ExplainedVerdict(action: .ask, rule: rule, reason: decision.reason), decision.matchingRuleIDs)
        }
    }

    /// The name itself is judged as before a lookup, then the names it was last seen to point to, as when the answer arrives.
    private func lookup(_ name: String, _ flow: Flow, _ policy: PolicyEngines.Compiled, enabled: Bool) -> ExplainedLookup {
        guard enabled else { return ExplainedLookup(blockingEnabled: false) }
        let observed = observedAliases.aliases(of: name, userID: flow.userID, now: flow.timestamp)
        func blocker(leavingOut omission: RuleOmission?) -> (rule: ExplainedRule, alias: String?)? {
            for aliases in [nil, observed] {
                let decision = policy.dnsBlocker.decision(
                    name: name, aliases: aliases, process: flow.process.path.isEmpty ? nil : flow.process, userID: flow.userID, now: flow.timestamp,
                    bootID: flow.bootID, loginSessionID: flow.loginSessionID, leavingOut: omission)
                if let decision, let rule = policy.engine.explain(ruleID: decision.ruleID) { return (rule, decision.alias) }
            }
            return nil
        }
        let blocked = blocker(leavingOut: nil)
        let otherwise = blocked.flatMap { blocker(leavingOut: RuleOmission(of: $0.rule)) }
        return ExplainedLookup(
            blockingEnabled: true, blockedBy: blocked?.rule, otherwiseBlockedBy: otherwise?.rule, aliases: observed, blockedAlias: blocked?.alias,
            otherwiseBlockedAlias: otherwise?.alias)
    }
}

/// The asker's word on whether a program is Apple's, for an explanation only: a verdict is never made with it.
private struct StatedAppleVerifier: ApplePlatformVerifying {
    let ofApple: Set<String>
    func isAppleProgram(instanceID: String) -> Bool { ofApple.contains(instanceID) }
}

extension ExplainedCause {
    init?(_ stage: ConnectionVerdictPipeline.Stage) {
        switch stage {
        case .blockAll: self = .blockEverything
        case .filterOff: self = .protectionOff
        case .ownTraffic: self = .ownTraffic
        case .nameLookup: self = .nameLookup
        case .applePrograms: self = .appleProgram
        case .questionHeld, .pendingLimit, .policy: return nil
        }
    }
}
