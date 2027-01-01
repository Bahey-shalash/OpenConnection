import Foundation
import PolicyCore
import PolicyWire

/// Application change protection: the stored code requirements, and the answers to an alert about a changed program.
extension ConfigurationService {
    /// Every stored code requirement, newest key order. Empty without a guard.
    public func codeRequirements() async -> [CodeRequirementRecord] { await coordinator.identityGuard?.store.all() ?? [] }

    /// The alert's code-signature issue sub-panel (private research notes section 4.4). The prompt must carry an application
    /// change. Accepting a modification or disabling the check changes machine-wide trust data, so it needs an administrator (or
    /// "Allow Global Rule Editing"); denying only adds a deny rule and follows the ordinary rule authorization.
    public func resolveIdentityChange(_ reply: IdentityChangeReply, principal: AgentPrincipal, as actor: ConfigurationActor) async throws
        -> IdentityChangeResult
    {
        let protection = try changeProtection()
        try authorizer.authorize(.resolveIdentityChange, as: actor)
        let prompt = try await coordinator.pendingPrompt(token: reply.token, principal: principal, administrator: actor.isAdministrator)
        guard let change = prompt.identityChange else { throw ServiceError.invalidConfiguration("The prompt has no application change") }
        switch reply.action {
        case .acceptModification, .disableIdentityCheck:
            try authorizer.authorizeIdentityChange(reply.action, as: actor)
            let result = try await protection.trust(reply, flowID: prompt.flow.id, principal: principal, administrator: actor.isAdministrator)
            changes?.publish(.prompts)
            return result
        case .denyAnyConnection:
            let rule = try ConfigurationEdits.identityDenyRule(for: change, as: actor)
            let answered = try await respond(
                PromptReply(token: reply.token, action: .deny, rule: rule, rememberIdentity: false), principal: principal, as: actor,
                closingPlacesOf: change.subjects.first?.role)
            return IdentityChangeResult(
                action: reply.action, decision: answered.decision, prompt: nil, records: [], removedKeys: [],
                ruleID: answered.ruleStored ? answered.ruleID : nil, ruleError: answered.ruleError)
        }
    }

    /// "Block This App" means every connection, so no place that was allowed above the ordinary rank stays open. What the caller may not change stays.
    func closePlaces(of role: IdentityRole, in flow: Flow, as actor: ConfigurationActor, in configuration: inout Configuration) {
        guard let program = role == .process ? flow.process : flow.helper else { return }
        for rule in ConfigurationEdits.placesToClose(of: program, as: role, in: configuration.policy.rules) where authorizer.mayEdit(rule, actor) {
            if let position = configuration.policy.rules.position(ofID: rule.id) { configuration.policy.rules[position] = rule }
        }
    }

    /// Removes a stored requirement without a prompt (the identity check of that executable is off from now on).
    public func removeCodeRequirement(key: String, as actor: ConfigurationActor) async throws -> [CodeRequirementRecord] {
        let protection = try changeProtection()
        try authorizer.authorize(.removeCodeRequirement, as: actor)
        return try await protection.removeRequirement(key: key)
    }
    private func changeProtection() throws -> ApplicationChangeProtection {
        guard let guardian = coordinator.identityGuard else { throw ServiceReplyError.unavailable }
        return ApplicationChangeProtection(guardian: guardian, coordinator: coordinator)
    }

    /// The allows for the program of an answered flow that name the folder macOS ran it from at an earlier start. No connection of that person can
    /// match them again, and while one is there the program's requirement is not stored, so it would be asked about at every start. The answer
    /// takes their place. A block is never among them: it goes on following the program's name. Nor is what the caller may not change, or a rule
    /// of another person: macOS may still run their program, which can be another one of that name, from its folder.
    func outlivedAllows(answered flow: Flow, with rule: Rule, as actor: ConfigurationActor) async -> Set<String> {
        var paths = Set([flow.process.path, flow.helper?.path].compactMap { $0 })
        guard [rule.process?.path, rule.helper?.path].contains(where: { $0.map(paths.contains) == true }) else { return [] }
        // With a requirement on record an allow follows the program it was meant for.
        for path in paths where await coordinator.identityGuard?.store.record(forKey: ExecutableKey.key(forPath: path)) != nil { paths.remove(path) }
        let rules = ConfigurationEdits.allows(forEarlierFoldersOf: paths, in: configuration.policy.rules)
        return Set(rules.filter { ($0.userID == nil || $0.userID == flow.userID) && authorizer.mayEdit($0, actor) }.map(\.id))
    }

    /// The requirements to store with an answer, under the rules as they are after it. nil without a guard.
    func requirements(of flow: Flow, under configuration: Configuration) async -> [CodeRequirementRecord]? {
        let allows = configuration.policy.rules.individual.filter { $0.action == .allow }
        let paths = Set(allows.flatMap { [$0.process?.path, $0.helper?.path].compactMap { $0 } })
        return await coordinator.identityGuard?.requirements(flowID: flow.id, allowed: paths)
    }
    /// Stores them once the answer is saved. The paths of the new ones; empty when they could not be stored.
    func remember(_ requirements: [CodeRequirementRecord]?) async -> [String]? {
        guard let requirements, let guardian = coordinator.identityGuard else { return nil }
        do { return try await guardian.remember(requirements).map(\.path) } catch {
            Log.error(.config, "Could not store a code requirement")
            return []
        }
    }
}
