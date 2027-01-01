import Foundation
import PolicyCore
import PolicyWire

// What the policy coordinator hands out and the seams it calls: its errors, its decisions and who hears about them.

public enum ServiceError: Error, Equatable {
    case stopped, flowIdentityConflict, promptLimit, unauthorized, invalidResponse, stalePrompt
    /// Optimistic-concurrency failure; `current` is the revision the caller should re-read.
    case revisionConflict(current: UInt64)
    /// A configuration change or reply rule failed validation. The message is safe to show to the user.
    case invalidConfiguration(String)
    /// The change was valid but could not be saved; nothing was applied.
    case storageFailure
    /// A prompt can only be cancelled once the service has seen its process end.
    case processStillRunning
    /// The traffic statistics store is not usable. `rollback` when an older copy of it was detected.
    case statisticsUnavailable(rollback: Bool)
    /// A prompt that carries an application change cannot be allowed until the change is resolved (accepted or the check disabled).
    case identityChangePending
}
/// Whose prompts a caller sees and answers: those of every program of its own user, whatever session it runs in (a login over the network,
/// a background job), and for an administrator those of macOS's service accounts too. Nobody logs in as root, so without this a system
/// program would wait for an answer that nobody can give, and be denied.
struct PromptAudience: Sendable {
    let userID: UInt32
    let isAdministrator: Bool
    func includes(_ prompt: Prompt) -> Bool {
        prompt.flow.userID == userID || (isAdministrator && SystemAccounts.contains(prompt.flow.userID))
    }
}
/// Why a flow reached its final decision.
public enum DecisionSource: String, Codable, Sendable {
    case policy, userResponse, promptExpired, policyChanged, serviceStopped
    /// The user cancelled a prompt whose process had already ended. The flow is dead; no verdict was ever chosen.
    case cancelled
}
/// A flow's final decision, delivered once per flow in the order the coordinator made them.
public struct DecisionEvent: Sendable {
    public let flow: Flow
    public let decision: ServiceDecision
    public let source: DecisionSource
    public let at: Date
    /// The connection was allowed and counted before, on an earlier connection of the filter.
    let isKnown: Bool
    public init(flow: Flow, decision: ServiceDecision, source: DecisionSource, at: Date, isKnown: Bool = false) {
        self.flow = flow
        self.decision = decision
        self.source = source
        self.at = at
        self.isKnown = isKnown
    }
}
/// Receives final decisions synchronously from inside the coordinator actor. Implementations must not block
/// and must not call back into the coordinator; hand the event to a queue.
public protocol DecisionObserver: Sendable { func decisionMade(_ event: DecisionEvent) }

/// What a provider-role call may learn about the active profile (see `ProviderRPC.activeDNSProfile`).
public protocol ActiveProfileProviding: Sendable {
    func activeProfileState() async -> ActiveProfileState
    /// Changes with every change of the service's settings. nil from a source that keeps none.
    func settingsRevision() async -> UInt64?
}
extension ActiveProfileProviding {
    public func settingsRevision() async -> UInt64? { nil }
}
/// What happens to prompts that are still waiting when the policy is replaced.
public enum PendingPolicyChange: Sendable {
    /// Existing behaviour: every waiting prompt is denied.
    case deny
    /// Re-evaluate each waiting flow against the new policy. Flows the new policy decides are finished with that
    /// decision; flows that still ask stay pending with their original deadline.
    case reevaluate
}
public enum Evaluation: Sendable { case decided(ServiceDecision), pending(Prompt) }
