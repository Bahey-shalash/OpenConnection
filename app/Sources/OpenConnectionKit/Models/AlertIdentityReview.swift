import AgentClient
import Foundation
import Observation
import PolicyCore
import PolicyWire

/// The panel for a program whose signature changed: the service's decision when it sent the old and new identity, else a local fallback.
@MainActor @Observable public final class AlertIdentityReview {
    /// What the service decided. The status text to show, whether the queue changed, and the verdict when the flow is finished.
    struct Outcome {
        var status: String?
        var queueChanged = false
        var answered: Action?
        /// The connection was answered, but the lasting block it was meant to leave behind was not saved.
        var unsaved = false
    }
    public private(set) var identityCheckDisabled: Set<UUID> = []
    private let context: AlertContext
    private let queue: AlertQueue
    init(context: AlertContext, queue: AlertQueue) {
        self.context = context
        self.queue = queue
    }

    /// True when the service decides the code-signature panel of this prompt (it sent the old and the new identity).
    public func identityViaService(_ r: AlertRequest) -> Bool { r.identityChange != nil }
    public func identityPanelVisible(_ r: AlertRequest) -> Bool { r.signatureIssue != nil && !identityCheckDisabled.contains(r.id) }
    /// Rules made in an alert whose check was turned off match by path only.
    func matchesByPathOnly(_ r: AlertRequest) -> Bool { identityCheckDisabled.contains(r.id) }

    /// Accept Modification, Deny Any Connection or Disable Identity Check, answered by the service. A finished flow leaves the
    /// queue. When the normal policy still asks, the same prompt comes back without the identity change and shows its usual buttons.
    func resolve(_ request: AlertRequest, action: IdentityChangeAction, source: any PromptSource) async -> Outcome {
        var outcome = Outcome()
        do {
            let r = try await source.resolveIdentityChange(request, action: action)
            if let ruleError = r.ruleError { outcome.status = tr("The connection was blocked, but the rule could not be saved: %@.", ruleError) }
            if r.answered {
                queue.remove([request.id])
                let verdict =
                    r.answeredAs.map {
                        $0 == .allow
                            ? tr("Allowed %@.", request.processName)
                            : $0 == .deny ? tr("Blocked %@.", request.processName) : tr("Answered %@.", request.processName)
                    } ?? tr("Answered %@.", request.processName)
                outcome.unsaved = action == .denyAnyConnection && r.ruleError != nil && r.ruleID == nil
                let result =
                    switch action {
                    case .denyAnyConnection where outcome.unsaved:
                        tr("The connection was blocked, but the rule could not be saved: %@.", r.ruleError ?? "")
                    case .denyAnyConnection: tr("Every connection of this app is now blocked.")
                    case .acceptModification: tr("The new signature was accepted.")
                    case .disableIdentityCheck: tr("Its identity is no longer checked.")
                    }
                outcome.status = verdict + " " + result
                outcome.queueChanged = true
                outcome.answered = r.answeredAs ?? .deny
            } else if let next = r.next, queue.replace(request.id, with: next) {
                outcome.queueChanged = true
                outcome.status =
                    action == .acceptModification
                    ? tr("The new signature was accepted. The connection still needs your answer.")
                    : tr("Identity checking is off for %@. The connection still needs your answer.", request.processName)
            }
        } catch { outcome.status = Self.describe(error) }
        return outcome
    }
    static func describe(_ error: any Error) -> String {
        if case AgentClientError.service(let reply) = error {
            if reply.failure == .identityChangePending {
                return tr("This app has changed. Decide about that first.")
            }
            return ServiceText.describe(reply)
        }
        return errorText(error)
    }

    /// Stops validating this process: rules made in this alert match by path only. Returns the status text.
    func disableCheck(for request: AlertRequest) -> String {
        identityCheckDisabled.insert(request.id)
        return tr("The signature of %@ is not checked for this answer. The rule knows it only by its location.", request.processName)
    }
}
