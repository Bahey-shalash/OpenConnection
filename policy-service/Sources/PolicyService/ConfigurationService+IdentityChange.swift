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
                PromptReply(token: reply.token, action: .deny, rule: rule, rememberIdentity: false), principal: principal, as: actor)
            return IdentityChangeResult(
                action: reply.action, decision: answered.decision, prompt: nil, records: [], removedKeys: [],
                ruleID: answered.ruleStored ? answered.ruleID : nil, ruleError: answered.ruleError)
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
}
