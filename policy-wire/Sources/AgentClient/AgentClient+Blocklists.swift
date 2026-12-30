import Foundation
import PolicyCore
import PolicyWire

extension AgentClient {
    /// The configuration with the blocklists that `lists` takes. The rules come first and then those lists in pages, so that no answer is too
    /// large however long the lists are. The rules keep the service's order when every list is asked for.
    ///
    /// A service from before the pages is asked for everything at once. When that is too large, `.all` throws `oversizedReply`, and any other
    /// choice gets the rules without the lists.
    public func configuration(with lists: BlocklistChoice) async throws -> ConfigurationSnapshot {
        var attempts = 5
        while true {
            let snapshot = try await configuration(includeBlocklistRules: false)
            let wanted = snapshot.omittedRuleCounts.filter { $0.value > 0 && lists.takes($0.value) }
            guard !wanted.isEmpty else { return snapshot }
            do { return try await adding(wanted, to: snapshot) } catch AgentClientError.service(.revisionConflict) where attempts > 1 {
                // The rules changed while the lists were read.
                attempts -= 1
            } catch AgentClientError.service(.unavailable) {
                do { return try await configuration(includeBlocklistRules: true) } catch AgentClientError.oversizedReply where lists != .all { return snapshot }
            }
        }
    }

    private func adding(_ lists: [String: Int], to snapshot: ConfigurationSnapshot) async throws -> ConfigurationSnapshot {
        var runs: [RuleRun] = []
        for (id, count) in lists.sorted(by: { $0.key < $1.key }) {
            var start = 0
            while start < count {
                let page = try await blocklistEntries(BlocklistEntriesRequest(groupID: id, revision: snapshot.revision, start: start))
                guard page.count > 0 else { throw AgentClientError.malformedReply }
                runs += page.runs
                start += page.count
            }
        }
        var snapshot = snapshot
        snapshot.omittedRuleCounts = snapshot.omittedRuleCounts.filter { lists[$0.key] == nil }
        let rules = snapshot.configuration.policy.rules
        if snapshot.omittedRuleCounts.values.allSatisfy({ $0 == 0 }) {
            guard let whole = rules.weaving(runs) else { throw AgentClientError.malformedReply }
            snapshot.configuration.policy.rules = whole
        } else {
            // With a list missing, the places say nothing.
            snapshot.configuration.policy.rules = runs.reduce(into: rules) { $0.append($1.rules) }
        }
        return snapshot
    }
    private func blocklistEntries(_ request: BlocklistEntriesRequest) async throws -> BlocklistEntriesPage {
        let payload = try WireCoding.encoder.encode(request)
        return try await call { proxy, reply in Self.optional(proxy.blocklistEntries?(payload: payload, withReply: reply), else: reply) }
    }
}
