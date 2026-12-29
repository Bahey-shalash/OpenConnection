import Foundation
import PolicyWire

/// Implement with authenticated IPC to a local policy service. The service resolves audit tokens
/// to code identity and user ownership, then evaluates PolicyCore and presents asks in the user agent.
/// It must bind responses to the request UUID, enforce caller authorization and never trust a path,
/// UID, hostname or signature state supplied by an untrusted UI client.
protocol DecisionBridge: AnyObject, Sendable {
    func start(completion: @escaping @Sendable (Error?) -> Void)
    /// Nonblocking. Completion may arrive on any queue; the adapter serializes and deduplicates it. A case decided without the
    /// service should complete before `decide` returns, so `handleNewFlow` returns it instead of pausing the flow.
    /// An interactive ask completes only when resolved, canceled or denied by service policy.
    func decide(_ flow: CapturedFlow, completion: @escaping @Sendable (FlowAnswer) -> Void)
    /// Asks about a flow that runs already, after the ones asked about before; it keeps running meanwhile. Completes unless the bridge fails.
    func readmit(_ flow: CapturedFlow, as state: RunningFlow, completion: @escaping @Sendable (FlowAnswer) -> Void)
    func cancel(flowID: UUID)
    func report(flowID: UUID, disposition: BridgeVerdict, sent: UInt64, received: UInt64, closed: Bool, observedAt: Date)
    func stop()
    /// Called once if a started bridge loses its service, at once if that happened before the handler was set.
    /// Its pending flows have already been completed with the fail mode's verdict.
    func setFailureHandler(_ handler: @escaping @Sendable (Error) -> Void)
    /// Called with running flows the policy allowed before and forbids now: the adapter drops them. Set before `start`.
    func setEndHandler(_ handler: @escaping @Sendable ([UUID]) -> Void)
}
