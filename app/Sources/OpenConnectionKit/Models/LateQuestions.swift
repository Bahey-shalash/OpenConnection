import PolicyCore

extension RuleStore {
    /// Which of these connections, given up by macOS before an answer came, would lead to a question again, by `Flow.id`. None while no answer could be
    /// given, or while nothing is asked: the service is away, rules are locked, the filter is off, everything is blocked, or questions answer themselves.
    /// `answers` are rules the service has saved and this app has not read back yet.
    func stillAsked(_ flows: [Flow], after answers: [Rule] = []) -> Set<String> {
        guard isRemote, !editingLocked, settings.general.filterEnabled, !settings.general.blockAllTraffic, !settings.alert.timeoutEnabled else { return [] }
        return asked(flows, with: answers) ?? []
    }
    /// Which of these connections `rule` decides that were asked about without it.
    func settled(_ flows: [Flow], by rule: Rule) -> Set<String> {
        guard let before = asked(flows, with: []), let after = asked(flows, with: [rule]) else { return [] }
        return before.subtracting(after)
    }
    private func asked(_ flows: [Flow], with answers: [Rule]) -> Set<String>? {
        guard var policy = try? configuration.policy(forProfile: activeProfileID) else { return nil }
        // A connection to a site on a blocklist was never asked about. The lists hold most of the rules.
        policy.rules = policy.rules.rules(outside: Set(blocklists.map(\.id)))
        let known = Set(policy.rules.map(\.id))
        policy.rules += answers.filter { !known.contains($0.id) }
        guard var engine = try? PolicyEngine(policy: policy) else { return nil }
        return Set(
            flows.filter { flow in
                var next = flow
                next.timestamp = now
                return engine.evaluate(next).action == .ask
            }.map(\.id))
    }
}
