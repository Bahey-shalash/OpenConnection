import Foundation
import PolicyCore
import PolicyWire

/// What the alert's code-signature issue sub-panel and the requirement list change in the identity guard (SRP-SVC-03): trust a
/// modified program or stop checking it for a waiting prompt, then let the coordinator evaluate that flow again; and remove a
/// stored requirement. `ConfigurationService` authorizes each call first.
struct ApplicationChangeProtection: Sendable {
    let guardian: ApplicationIdentityGuard
    let coordinator: PolicyCoordinator

    /// Accepts the modification (`.acceptModification`) or switches the check off (`.disableIdentityCheck`) for the prompt's flow,
    /// then evaluates the flow again with the new requirement states. The result carries the decision, or the prompt that still waits.
    func trust(_ reply: IdentityChangeReply, flowID: String, principal: AgentPrincipal, administrator: Bool) async throws -> IdentityChangeResult {
        var records: [CodeRequirementRecord] = []
        var removed: [String] = []
        do {
            if reply.action == .acceptModification {
                records = try await guardian.acceptModification(flowID: flowID)
            } else {
                removed = try await guardian.disableCheck(flowID: flowID)
            }
        } catch let error as CodeRequirementStoreError { throw Self.serviceError(error) }
        guard let assessment = await guardian.assessment(forFlow: flowID) else { throw ServiceError.stalePrompt }
        let evaluation = try await coordinator.resolveIdentityPrompt(
            token: reply.token, principal: principal, administrator: administrator, assessment: assessment)
        var result = IdentityChangeResult(action: reply.action, decision: nil, prompt: nil, records: records, removedKeys: removed, ruleID: nil, ruleError: nil)
        switch evaluation {
        case .decided(let decision): result.decision = decision
        case .pending(let remaining): result.prompt = remaining
        }
        return result
    }

    /// Removes a stored requirement without a prompt (the identity check of that executable is off from now on), and returns the
    /// requirements left.
    func removeRequirement(key: String) async throws -> [CodeRequirementRecord] {
        do { guard try await guardian.store.remove(key: key) else { throw ServiceError.invalidConfiguration("Unknown code requirement") } } catch let error
            as CodeRequirementStoreError
        { throw Self.serviceError(error) }
        Log.notice(.config, "Code requirement removed")
        return await guardian.store.all()
    }

    private static func serviceError(_ error: CodeRequirementStoreError) -> ServiceError {
        error == .storageFailure ? .storageFailure : .invalidConfiguration("Code requirement rejected")
    }
}
