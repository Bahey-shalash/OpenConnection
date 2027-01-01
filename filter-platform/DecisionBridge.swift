import Foundation
import PolicyWire

/// How long a flow waited before the bridge was asked about it, because the service was away or the bridge before this one failed.
struct EarlierWait: Equatable, Sendable {
    var duration: TimeInterval = 0
    /// An alert was open for it, so running out of time denies it, as it does for any alert nobody answers.
    var questionWasOpen = false
    static let none = EarlierWait()
}

/// Implement with authenticated IPC to a local policy service. The service resolves audit tokens
/// to code identity and user ownership, then evaluates PolicyCore and presents asks in the user agent.
/// It must bind responses to the request UUID, enforce caller authorization and never trust a path,
/// UID, hostname or signature state supplied by an untrusted UI client.
protocol DecisionBridge: AnyObject, Sendable {
    func start(completion: @escaping @Sendable (Error?) -> Void)
    /// Nonblocking. Completion may arrive on any queue; the adapter serializes and deduplicates it. A case decided without the
    /// service should complete before `decide` returns, so `handleNewFlow` returns it instead of pausing the flow.
    /// An interactive ask completes only when resolved, canceled or denied by service policy.
    /// A bridge that does not run, or that loses its service meanwhile, completes nothing: the adapter still holds the flow and asks the
    /// next bridge.
    /// - Parameter wait: what the flow already used of its time.
    func decide(_ flow: CapturedFlow, after wait: EarlierWait, completion: @escaping @Sendable (FlowAnswer) -> Void)
    /// Asks about a flow that runs already, after the ones asked about before; it keeps running meanwhile. Completes unless the bridge fails.
    func readmit(_ flow: CapturedFlow, as state: RunningFlow, completion: @escaping @Sendable (FlowAnswer) -> Void)
    func cancel(flowID: UUID)
    func report(flowID: UUID, disposition: BridgeVerdict, sent: UInt64, received: UInt64, closed: Bool, observedAt: Date)
    func stop()
    /// Called once if a started bridge loses its service, at once if that happened before the handler was set, with the flows it leaves
    /// that an alert was open for.
    func setFailureHandler(_ handler: @escaping @Sendable (_ openQuestions: Set<UUID>) -> Void)
    /// Called with running flows the policy allowed before and forbids now: the adapter drops them. Set before `start`.
    func setEndHandler(_ handler: @escaping @Sendable ([UUID]) -> Void)
    /// Called with a running flow whose first report the service refused, because it let go of a connection that had never reported: the
    /// adapter asks about it again. Set before `start`.
    func setForgottenHandler(_ handler: @escaping @Sendable (UUID) -> Void)
}

extension DecisionBridge {
    /// Asks about a new flow.
    func decide(_ flow: CapturedFlow, completion: @escaping @Sendable (FlowAnswer) -> Void) { decide(flow, after: .none, completion: completion) }
}
