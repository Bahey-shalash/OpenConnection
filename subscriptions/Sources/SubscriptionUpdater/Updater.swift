import Foundation
import PolicyCore

public struct BackoffPolicy: Sendable, Equatable {
    public var base: TimeInterval
    public var maximum: TimeInterval
    public init(base: TimeInterval = 300, maximum: TimeInterval = 86_400) {
        self.base = base
        self.maximum = maximum
    }
    /// base * 2^(failures-1), capped. failures >= 1.
    public func delay(afterFailures failures: Int) -> TimeInterval {
        let exponent = Double(min(max(failures, 1) - 1, 30))
        return min(maximum, base * pow(2, exponent))
    }
}

/// Fetches, validates, parses and applies subscriptions. The caller owns the Policy and persists it;
/// this actor returns the new Policy and persists only subscription bookkeeping and last-good rules.
public actor SubscriptionUpdater {
    private let store: SubscriptionStore
    private let fetcher: SubscriptionFetching
    private let clock: @Sendable () -> Date
    private let backoff: BackoffPolicy
    private let lsrulesParser: LSRulesParser?

    public init(
        store: SubscriptionStore, fetcher: SubscriptionFetching, clock: @escaping @Sendable () -> Date = { Date() }, backoff: BackoffPolicy = BackoffPolicy(),
        lsrulesParser: LSRulesParser? = nil
    ) {
        self.store = store
        self.fetcher = fetcher
        self.clock = clock
        self.backoff = backoff
        self.lsrulesParser = lsrulesParser
    }

    // MARK: management

    public func add(_ config: SubscriptionConfig) throws {
        try config.validate()
        try store.mutate { records in
            guard !records.contains(where: { $0.config.id == config.id }) else { throw PolicyError.invalid("Duplicate online list id") }
            var state = SubscriptionState()
            state.nextDue = clock()
            records.append(SubscriptionRecord(config: config, state: state))
        }
    }
    public func remove(id: String) throws {
        try store.mutate { $0.removeAll { $0.config.id == id } }
        try store.removeLastGood(id: id)
    }
    public func setActive(id: String, _ active: Bool) throws {
        try store.mutate { records in
            guard let i = records.firstIndex(where: { $0.config.id == id }) else { throw PolicyError.invalid("Unknown online list") }
            records[i].config.active = active
        }
    }
    /// Changes how often the list is fetched. A list not yet downloaded keeps its pending first download; otherwise the
    /// next automatic update counts from the last success, and a manual list has none.
    public func setInterval(id: String, _ interval: TimeInterval) throws {
        try store.mutate { records in
            guard let i = records.firstIndex(where: { $0.config.id == id }) else { throw PolicyError.invalid("Unknown online list") }
            var config = records[i].config
            config.updateInterval = interval
            try config.validate()
            records[i].config = config
            if let success = records[i].state.lastSuccess { records[i].state.nextDue = nextScheduled(config, after: success) }
        }
    }
    public func statuses() throws -> [SubscriptionStatus] { try store.load().map(status) }
    public func dueIDs() throws -> [String] {
        let now = clock()
        return try store.load().filter { record in record.config.active && record.state.nextDue.map { $0 <= now } == true }.map { $0.config.id }
    }
    /// Earliest nextDue among active subscriptions, for a scheduler to sleep until.
    public func nextWake() throws -> Date? { try store.load().filter { $0.config.active }.compactMap { $0.state.nextDue }.min() }

    // MARK: updating

    public func updateDue(policy: Policy) async throws -> (Policy, [UpdateResult]) {
        var current = policy
        var results: [UpdateResult] = []
        for id in try dueIDs() {
            // A store failure on a later list must not discard the lists already updated (their state is saved): return those,
            // the remaining ones stay due. The failure itself is thrown when nothing was updated.
            let result: UpdateResult
            do { result = try await update(id: id, policy: current) } catch {
                if results.isEmpty { throw error }
                break
            }
            current = result.policy
            results.append(result)
        }
        return (current, results)
    }

    /// `force` ignores the schedule and sends no validators ("update without cache").
    public func update(id: String, policy: Policy, force: Bool = false) async throws -> UpdateResult {
        guard let record = try store.load().first(where: { $0.config.id == id }) else { throw PolicyError.invalid("Unknown online list") }
        let now = clock()
        guard record.config.active else { return UpdateResult(policy: policy, status: status(record), outcome: .skipped) }
        if !force, let due = record.state.nextDue, due > now { return UpdateResult(policy: policy, status: status(record), outcome: .skipped) }
        var state = record.state
        state.lastAttempt = now
        do {
            let url = try BlocklistParser.validateSubscriptionURL(record.config.url)
            let response = try await fetcher.fetch(FetchRequest(url: url, etag: force ? nil : state.etag, lastModified: force ? nil : state.lastModified))
            switch response {
            case .notModified:
                var next = policy
                // Restore the retained rules if the caller's policy does not hold them: a previous apply may have been lost
                // (failure, restart) after its validators were saved (BUG-SUB-05).
                if let kept = try store.loadLastGood(id: id), Self.lacksLastGood(kept, in: policy, config: record.config) {
                    next = try apply(kept, config: record.config, to: policy)
                }
                state.lastSuccess = now
                state.lastError = nil
                state.consecutiveFailures = 0
                state.nextDue = nextScheduled(record.config, after: now)
                try save(state, id: id)
                return UpdateResult(policy: next, status: status(SubscriptionRecord(config: record.config, state: state)), outcome: .notModified)
            case .content(let data, let etag, let lastModified, let contentType):
                let (rules, rejected, counts) = try parse(data, contentType: contentType, config: record.config)
                let merged = try apply(rules, config: record.config, to: policy)
                try store.saveLastGood(rules, id: id)
                state.etag = etag
                state.lastModified = lastModified
                state.lastSuccess = now
                state.lastError = nil
                state.consecutiveFailures = 0
                state.ruleCount = rules.count
                state.rejectedLineCount = rejected
                state.parseCounts = counts.isEmpty ? nil : counts
                state.nextDue = nextScheduled(record.config, after: now)
                try save(state, id: id)
                return UpdateResult(
                    policy: merged, status: status(SubscriptionRecord(config: record.config, state: state)), outcome: .updated(ruleCount: rules.count))
            }
        } catch FetchError.cancelled {
            // Cancelled by the caller: not a failure of the list, so no backoff and no state change.
            throw FetchError.cancelled
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Keep the last good version: the policy is returned untouched, ruleCount and validators are not changed.
            state.consecutiveFailures += 1
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            state.lastError = message
            // A manual list retries on its own only until its first download has worked.
            let retries = record.config.updatesAutomatically || state.lastSuccess == nil
            state.nextDue = retries ? now.addingTimeInterval(backoff.delay(afterFailures: state.consecutiveFailures)) : nil
            try save(state, id: id)
            return UpdateResult(policy: policy, status: status(SubscriptionRecord(config: record.config, state: state)), outcome: .failed(message))
        }
    }

    // MARK: internals

    /// True when the group in `policy` is not the last-good version: a last-good rule is missing, or (replaceGroup) the group holds rules
    /// that the last-good version no longer has. Compared by rule id; a rule the user changed or disabled does not count as different.
    private static func lacksLastGood(_ kept: [Rule], in policy: Policy, config: SubscriptionConfig) -> Bool {
        let current = Set(policy.rules.filter { $0.groupID == config.groupID }.map(\.id))
        let wanted = Set(kept.map(\.id))
        if !wanted.isSubset(of: current) { return true }
        return config.strategy == .replaceGroup && !current.isSubset(of: wanted)
    }

    private func save(_ state: SubscriptionState, id: String) throws {
        try store.mutate { records in
            if let i = records.firstIndex(where: { $0.config.id == id }) { records[i].state = state }
        }
    }

    /// When the next automatic update is due, nil for a manual list.
    private func nextScheduled(_ config: SubscriptionConfig, after now: Date) -> Date? {
        config.updatesAutomatically ? now.addingTimeInterval(config.updateInterval) : nil
    }
    private func status(_ r: SubscriptionRecord) -> SubscriptionStatus {
        let phase: SubscriptionPhase =
            !r.config.active ? .disabled : r.state.consecutiveFailures > 0 ? .failing : r.state.lastSuccess == nil ? .neverUpdated : .upToDate
        return SubscriptionStatus(
            id: r.config.id, phase: phase, lastSuccess: r.state.lastSuccess, lastError: r.state.lastError, lastAttempt: r.state.lastAttempt,
            ruleCount: r.state.ruleCount, nextDue: r.state.nextDue, consecutiveFailures: r.state.consecutiveFailures)
    }

    private func parse(_ data: Data, contentType: String?, config: SubscriptionConfig) throws -> ([Rule], Int, [String: Int]) {
        let format = try ContentSniffer.detect(data, contentType: contentType)
        switch format {
        case .domainList:
            guard config.kind == .blocklist else { throw FetchError.unexpectedContent("rule group requires .lsrules JSON, got a domain list") }
            var body = data
            if body.starts(with: [0xEF, 0xBB, 0xBF]) { body.removeFirst(3) }
            let parsed = try BlocklistParser.parse(body)
            guard !parsed.domains.isEmpty else { throw FetchError.unexpectedContent("no valid domains (\(parsed.rejectedLineNumbers.count) rejected lines)") }
            return (BlocklistParser.rules(from: parsed, groupID: config.groupID), parsed.rejectedLineNumbers.count, [:])
        case .adblock:
            guard config.kind == .blocklist else { throw FetchError.unexpectedContent("rule group requires .lsrules JSON, got an Adblock list") }
            let parsed = try AdblockListParser.parse(data)
            guard !parsed.domains.isEmpty else {
                throw FetchError.unexpectedContent(
                    "no blockable domains (\(parsed.unsupportedRuleCount) unsupported, \(parsed.cosmeticRuleCount) cosmetic, "
                        + "\(parsed.invalidLineNumbers.count) invalid)"
                )
            }
            let rejected = parsed.invalidLineNumbers.count + parsed.unsupportedRuleCount
            return (
                AdblockListParser.rules(from: parsed, groupID: config.groupID), rejected,
                [
                    "cosmeticRulesIgnored": parsed.cosmeticRuleCount, "unsupportedRules": parsed.unsupportedRuleCount,
                    "exceptions": parsed.exceptionDomains.count, "removedByExceptions": parsed.domainsRemovedByExceptions,
                    "unrepresentableExceptions": parsed.unrepresentableExceptions
                ]
            )
        case .addressList:
            guard config.kind == .blocklist else { throw FetchError.unexpectedContent("rule group requires .lsrules JSON, got an address list") }
            let parsed = try AddressListParser.parse(data)
            guard !parsed.entries.isEmpty else { throw FetchError.unexpectedContent("no valid addresses (\(parsed.rejectedLineNumbers.count) rejected lines)") }
            return (
                AddressListParser.rules(from: parsed, groupID: config.groupID), parsed.rejectedLineNumbers.count,
                [
                    "ipv4": parsed.ipv4Count, "ipv6": parsed.ipv6Count, "wholeSpaceRefused": parsed.wholeSpaceEntryCount
                ]
            )
        case .lsrules:
            guard let lsrulesParser else { throw FetchError.unexpectedContent(".lsrules parser not configured") }
            let rules = try lsrulesParser(data, config.groupID)
            if config.kind == .blocklist, rules.contains(where: { $0.action != .deny }) {
                throw FetchError.unexpectedContent("blocklist .lsrules must be deny-only")
            }
            guard !rules.isEmpty else { throw FetchError.unexpectedContent("no rules") }
            return (rules, 0, [:])
        }
    }

    /// Applies through clone's import strategies. Existing disabled state is carried over by rule id
    /// (needed for replaceGroup and preferImported, which would otherwise reset it), and new allow rules
    /// can be imported disabled. The group is created if missing and its enabled flag is never changed.
    private func apply(_ imported: [Rule], config: SubscriptionConfig, to policy: Policy) throws -> Policy {
        var base = policy
        var groups = base.groups ?? []
        if !groups.contains(where: { $0.id == config.groupID }) {
            groups.append(RuleGroup(id: config.groupID, enabled: true, isBlocklist: config.kind == .blocklist))
        }
        base.groups = groups
        let existing = Dictionary(base.rules.filter { $0.groupID == config.groupID }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var incoming = imported
        for i in incoming.indices {
            if let old = existing[incoming[i].id] {
                if old.enabled == false { incoming[i].enabled = false }
            } else if config.disableNewAllowRules, incoming[i].action == .allow {
                incoming[i].enabled = false
            }
        }
        return try RuleImporter.merge(incoming, into: base, groupID: config.groupID, strategy: config.strategy)
    }
}
