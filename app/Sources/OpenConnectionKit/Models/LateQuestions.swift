import PolicyCore

extension RuleStore {
    /// Which of these connections, given up by macOS before an answer came, would lead to a question again, by `Flow.id`. None while no answer could be
    /// given, or while nothing is asked: the service is away, rules are locked, the filter is off, everything is blocked, or questions answer themselves.
    func stillAsked(_ flows: [Flow]) -> Set<String> {
        guard isRemote, !editingLocked, settings.general.filterEnabled, !settings.general.blockAllTraffic, !settings.alert.timeoutEnabled,
            var policy = try? configuration.policy(forProfile: activeProfileID)
        else { return [] }
        // A connection to a site on a blocklist was never asked about. The lists hold most of the rules.
        let lists = Set(blocklists.map(\.id))
        policy.rules.removeAll { $0.groupID.map(lists.contains) == true }
        guard var engine = try? PolicyEngine(policy: policy) else { return [] }
        return Set(
            flows.filter { flow in
                var next = flow
                next.timestamp = now
                return engine.evaluate(next).action == .ask
            }.map(\.id))
    }
}
