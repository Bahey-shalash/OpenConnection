import Foundation
import PolicyWire

/// The filter's open calls for the decision of a flow that waits for an answer (`ProviderRPC.poll`). The answer ends the call at once, so
/// nobody asks again and again. A value the coordinator owns.
struct DecisionWaits {
    typealias Call = CheckedContinuation<ServiceDecision?, Never>
    private var calls: [String: (owner: UUID, call: Call)] = [:]

    /// Keeps `call` open for the flow. A flow has one open call; an earlier one ends without a decision.
    mutating func add(_ call: Call, flowID: String, owner: UUID) { calls.updateValue((owner, call), forKey: flowID)?.call.resume(returning: nil) }
    /// Ends the flow's call: with its decision, or with nil when the flow is gone.
    mutating func end(flowID: String, with decision: ServiceDecision?) { calls.removeValue(forKey: flowID)?.call.resume(returning: decision) }
    /// Ends every call of a provider connection that closes.
    mutating func forget(_ owner: UUID) {
        for (flowID, wait) in calls where wait.owner == owner {
            calls.removeValue(forKey: flowID)
            wait.call.resume(returning: nil)
        }
    }
}
