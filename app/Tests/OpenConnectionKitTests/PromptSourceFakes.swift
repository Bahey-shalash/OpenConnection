import AgentClient
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
@testable import OpenConnectionKit

/// A prompt source that stores rules itself, as the service does, and records what it was asked to answer.
actor RuleStoringSource: PromptSource {
    var requests: [AlertRequest]
    var failure: (any Error)?
    private(set) var received: [(Action, Rule?)] = []
    var outcome = PromptOutcome(ruleStored: true, ruleID: "prompt-1", revision: 5)
    init(_ r: [AlertRequest]) { requests = r }
    func setFailure(_ e: (any Error)?) { failure = e }
    func setOutcome(_ o: PromptOutcome) { outcome = o }
    func setRequests(_ r: [AlertRequest]) { requests = r }
    func fetchRequests() async throws -> [AlertRequest] { requests }
    func respond(to request: AlertRequest, action: Action) async throws { _ = try await respond(to: request, action: action, rule: nil) }
    func storesRules(for request: AlertRequest) async -> Bool { true }
    func respond(to request: AlertRequest, action: Action, rule: Rule?) async throws -> PromptOutcome {
        if let failure { throw failure }
        received.append((action, rule))
        requests.removeAll { $0.id == request.id }
        return outcome
    }
}
