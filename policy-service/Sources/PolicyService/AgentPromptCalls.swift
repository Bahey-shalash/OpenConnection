import Foundation
import PolicyCore
import PolicyWire

/// The agent calls on the prompts the caller may answer (SRP-SVC-04): list, answer with or without a rule, cancel the ones whose process
/// ended, and resolve an application change, with the code requirements behind it. The coordinator checks that each prompt is
/// one of them (`PromptAudience`).
struct AgentPromptCalls: Sendable {
    let authority: AgentAuthority
    let coordinator: PolicyCoordinator
    var service: ConfigurationService { get throws { try available(authority.configuration) } }

    func respondWithRule(_ payload: Data) async throws -> Data {
        let request = try AgentPayload.decode(PromptReply.self, payload)
        return try AgentPayload.encode(try await service.respond(request, principal: authority.principal, as: authority.actor))
    }
    func takeHeld() async throws -> Data { try AgentPayload.encode(await coordinator.takeHeldQuestions(for: authority.principal.userID)) }
    func cancel(_ payload: Data) async throws -> Data {
        let request = try AgentPayload.decode(PromptCancelRequest.self, payload)
        let tokens = try await coordinator.cancelPrompt(
            token: request.token, principal: authority.principal, administrator: authority.actor.isAdministrator,
            includeOtherTerminatedOfSameExecutable: request.includeOtherTerminatedOfSameExecutable)
        return try AgentPayload.encode(PromptCancelResult(cancelled: tokens))
    }
    func cancelTerminated() async throws -> Data {
        try AgentPayload.encode(
            PromptCancelResult(
                cancelled: try await coordinator.cancelTerminatedPrompts(
                    principal: authority.principal, administrator: authority.actor.isAdministrator)))
    }
    func codeRequirements() async throws -> Data {
        guard coordinator.identityGuard != nil else { throw ServiceReplyError.unavailable }
        return try AgentPayload.encode(await service.codeRequirements())
    }
    func resolveIdentityChange(_ payload: Data) async throws -> Data {
        let request = try AgentPayload.decode(IdentityChangeReply.self, payload)
        return try AgentPayload.encode(try await service.resolveIdentityChange(request, principal: authority.principal, as: authority.actor))
    }
    func removeCodeRequirement(_ payload: Data) async throws -> Data {
        let request = try AgentPayload.decode(CodeRequirementRemoval.self, payload)
        return try AgentPayload.encode(try await service.removeCodeRequirement(key: request.key, as: authority.actor))
    }

    // MARK: legacy calls (plain-text errors, kept as they are on the wire)

    /// The caller's waiting prompts. Throws only when they cannot be encoded.
    func outstanding() async throws -> Data {
        try AgentPayload.encode(await coordinator.outstandingPrompts(for: authority.principal, administrator: authority.actor.isAdministrator))
    }
    /// A bare answer to one prompt.
    func respond(token: UUID, action: Action) async throws -> Data {
        try AgentPayload.encode(
            try await coordinator.respond(token: token, action: action, principal: authority.principal, administrator: authority.actor.isAdministrator))
    }
}
