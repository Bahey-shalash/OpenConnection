import PolicyCore

@testable import SubscriptionUpdater

extension SubscriptionUpdater {
    /// The old one-call form of an update: prepares it and commits it at once, as a caller that stores nothing separately would. The
    /// tests that look at what an update records read the same either way; the ones that need an apply between the two use
    /// `prepare` and `commit`.
    func update(id: String, policy: Policy, force: Bool = false) async throws -> UpdateResult {
        let result = try await prepare(id: id, policy: policy, force: force)
        if let pending = result.pending { try commit(pending) }
        return result
    }
}
