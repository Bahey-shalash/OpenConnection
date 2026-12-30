import Foundation
import PolicyCore
import PolicyWire

/// Rules that programs suggested through the service and the owner has not decided about. They are off.
extension RuleRepository {
    public var proposals: [Rule] { policy.rules.individual.filter(\.isWaitingProposal) }

    /// Puts a suggested rule in force as the owner saw it. It gets an ID of its own, so whatever happens to the suggestion no longer touches it.
    @discardableResult public func approveProposal(_ id: String) throws -> Rule {
        try guardEditing()
        guard let index = policy.rules.firstIndex(where: { $0.id == id && $0.isWaitingProposal }) else { throw StoreError.notFound }
        var candidate = policy
        var rule = candidate.rules[index]
        rule.id = UUID().uuidString
        rule.enabled = nil
        candidate.rules[index] = rule
        try commit(candidate)
        ruleMetadata.removeValue(forKey: id)
        ruleMetadata[rule.id] = RuleMetadata(createdAt: now, approved: true)
        emit([.deleteRule(id: id), .upsertRule(rule)])
        persist()
        return rule
    }
    /// Drops a suggested rule. A rule that is in force is not touched.
    public func rejectProposal(_ id: String) throws {
        guard proposals.contains(where: { $0.id == id }) else { throw StoreError.notFound }
        try delete(ruleIDs: [id])
    }
}
