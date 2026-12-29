import Clocks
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

/// Fetches, validates, parses and applies subscriptions. The caller owns the Policy and persists it; this actor returns the new Policy
/// and persists only subscription bookkeeping and last-good rules, and records a new version only when the caller commits it.
public actor SubscriptionUpdater {
    private let store: SubscriptionStore
    private let fetcher: SubscriptionFetching
    private let clock: any WallClock
    private let backoff: BackoffPolicy
    private let lsrulesParser: LSRulesParser?
    private let isPublicSuffix: @Sendable (String) -> Bool

    /// - Parameter isPublicSuffix: a list line with such a name (`co.uk`) is refused (`BlocklistParser.parse`).
    public init(
        store: SubscriptionStore, fetcher: SubscriptionFetching, clock: any WallClock, backoff: BackoffPolicy = BackoffPolicy(),
        lsrulesParser: LSRulesParser? = nil, isPublicSuffix: @escaping @Sendable (String) -> Bool
    ) {
        self.store = store
        self.fetcher = fetcher
        self.clock = clock
        self.backoff = backoff
        self.lsrulesParser = lsrulesParser
        self.isPublicSuffix = isPublicSuffix
    }

    // MARK: management

    public func add(_ config: SubscriptionConfig) throws {
        try config.validate()
        try store.mutate { records in
            guard !records.contains(where: { $0.config.id == config.id }) else { throw PolicyError.invalid("Duplicate online list id") }
            var state = SubscriptionState()
            state.nextDue = clock.now()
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
            if let success = records[i].state.lastSuccess { records[i].state.nextDue = config.nextScheduledUpdate(after: success) }
        }
    }
    public func statuses() throws -> [SubscriptionStatus] { try store.load().map(SubscriptionStatus.init) }
    public func dueIDs() throws -> [String] {
        let now = clock.now()
        return try store.load().filter { record in record.config.active && record.state.nextDue.map { $0 <= now } == true }.map { $0.config.id }
    }
    /// Earliest nextDue among active subscriptions, for a scheduler to sleep until.
    public func nextWake() throws -> Date? { try store.load().filter { $0.config.active }.compactMap { $0.state.nextDue }.min() }

    // MARK: updating

    /// Prepares every due list one after the other, each on the policy the one before returned. Nothing is committed: the caller
    /// applies the final policy and then commits each result's `pending` (see `commit`).
    public func updateDue(policy: Policy) async throws -> (Policy, [UpdateResult]) {
        var current = policy
        var results: [UpdateResult] = []
        for id in try dueIDs() {
            // A store failure on a later list must not discard the lists already prepared: return those, the remaining ones stay due.
            // The failure itself is thrown when nothing was prepared.
            let result: UpdateResult
            do { result = try await prepare(id: id, policy: current) } catch {
                if results.isEmpty { throw error }
                break
            }
            current = result.policy
            results.append(result)
        }
        return (current, results)
    }

    /// Fetches one list and applies it to `policy`, without recording a new version as accepted: a download that changed the list (or a
    /// 304 that only moves the schedule) comes back with a `pending` update that the caller commits once it has stored `result.policy`
    /// (SRP-SUB-03). A failure is recorded at once, since it changes no rules. `force` ignores the schedule and sends no validators
    /// ("update without cache").
    public func prepare(id: String, policy: Policy, force: Bool = false) async throws -> UpdateResult {
        guard let record = try store.load().first(where: { $0.config.id == id }) else { throw PolicyError.invalid("Unknown online list") }
        let now = clock.now()
        if !record.config.active || (!force && record.state.nextDue.map({ $0 > now }) == true) {
            return UpdateResult(policy: policy, status: SubscriptionStatus(record), outcome: .skipped)
        }
        do {
            let url = try BlocklistParser.validateSubscriptionURL(record.config.url)
            let validators = force ? SubscriptionState() : record.state
            var response = try await fetcher.fetch(FetchRequest(url: url, etag: validators.etag, lastModified: validators.lastModified))
            // "Nothing changed" is worth nothing without the version it speaks of: a list whose rules and copy are both damaged would stay
            // empty until its publisher changes it. Asked again without validators, the server has to send the list.
            if response == .notModified, ((try? store.loadLastGood(id: id)) ?? nil) == nil {
                response = try await fetcher.fetch(FetchRequest(url: url))
            }
            switch response {
            case .notModified: return try notModified(record, at: now, policy: policy)
            case .content(let data, let etag, let lastModified, let contentType):
                return try content(data, etag: etag, lastModified: lastModified, contentType: contentType, record: record, at: now, policy: policy)
            }
        } catch FetchError.cancelled {
            // Cancelled by the caller: not a failure of the list, so no backoff and no state change.
            throw FetchError.cancelled
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Keep the last good version: the policy is returned untouched, ruleCount and validators are not changed.
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            // A manual list retries on its own only until its first download has worked.
            let retries = record.config.updatesAutomatically || record.state.lastSuccess == nil
            let state = record.state.recordingFailure(at: now, message: message, backoff: backoff, retries: retries)
            try save(state, id: id)
            return UpdateResult(policy: policy, status: SubscriptionStatus(record.config, state), outcome: .failed(message))
        }
    }

    /// `policy` with the last good version of a list back in its group, without the network; nil when there is none on disk. For a group whose
    /// rules were lost with their file, which would otherwise block nothing until the list's next update.
    public func restoringLastGood(id: String, in policy: Policy) throws -> Policy? {
        guard let config = try store.load().first(where: { $0.config.id == id })?.config, let kept = try store.loadLastGood(id: id), !kept.isEmpty
        else { return nil }
        return try apply(kept, config: config, to: policy)
    }

    /// Records a prepared update as the live version: the last-good rules first, then the validators, success time, rule count and next
    /// due time. Call it after the policy the result carried was stored. Until then the old version stays recorded, so a failed apply or
    /// a restart in between fetches the list again instead of answering 304 for rules that never went live (BUG-SUB-05). A list that was
    /// removed in the meantime is left removed.
    public func commit(_ pending: PendingUpdate) throws {
        guard try store.load().contains(where: { $0.config.id == pending.id }) else { return }
        if let rules = pending.lastGood { try store.saveLastGood(rules, id: pending.id) }
        try save(pending.state, id: pending.id)
    }

    private func notModified(_ record: SubscriptionRecord, at now: Date, policy: Policy) throws -> UpdateResult {
        var next = policy
        // Restore the retained rules if the caller's policy does not hold them: a previous apply may have been lost
        // (failure, restart) before its version was committed (BUG-SUB-05).
        if let kept = try store.loadLastGood(id: record.config.id), Self.lacksLastGood(kept, in: policy, config: record.config) {
            next = try apply(kept, config: record.config, to: policy)
        }
        let state = record.state.recordingNotModified(at: now, nextDue: record.config.nextScheduledUpdate(after: now))
        return UpdateResult(
            policy: next, status: SubscriptionStatus(record.config, state), outcome: .notModified,
            pending: PendingUpdate(id: record.config.id, state: state, lastGood: nil))
    }

    private func content(
        _ data: Data, etag: String?, lastModified: String?, contentType: String?, record: SubscriptionRecord, at now: Date, policy: Policy
    ) throws -> UpdateResult {
        let (rules, rejected, counts) = try parse(data, contentType: contentType, config: record.config)
        let merged = try apply(rules, config: record.config, to: policy)
        let state = record.state.recordingSuccess(
            at: now, nextDue: record.config.nextScheduledUpdate(after: now),
            download: SubscriptionDownload(etag: etag, lastModified: lastModified, ruleCount: rules.count, rejectedLineCount: rejected, parseCounts: counts))
        return UpdateResult(
            policy: merged, status: SubscriptionStatus(record.config, state), outcome: .updated(ruleCount: rules.count),
            pending: PendingUpdate(id: record.config.id, state: state, lastGood: rules))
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

    private func parse(_ data: Data, contentType: String?, config: SubscriptionConfig) throws -> ([Rule], Int, [String: Int]) {
        let format = try ContentSniffer.detect(data, contentType: contentType)
        switch format {
        case .domainList:
            guard config.kind == .blocklist else { throw FetchError.unexpectedContent("rule group requires .lsrules JSON, got a domain list") }
            let parsed = try BlocklistParser.parse(data, isPublicSuffix: isPublicSuffix)
            guard !parsed.domains.isEmpty else {
                throw FetchError.unexpectedContent(
                    "no valid domains (\(parsed.rejectedLineNumbers.count) rejected lines, \(parsed.cosmeticRuleCount) cosmetic)")
            }
            // Only what the list has: a plain list reports none of these.
            let counts = [
                "cosmeticRulesIgnored": parsed.cosmeticRuleCount, "unsupportedRules": parsed.unsupportedRuleCount,
                "publicSuffixes": parsed.publicSuffixCount,
                "exceptions": parsed.exceptionDomains.count, "removedByExceptions": parsed.domainsRemovedByExceptions,
                "unrepresentableExceptions": parsed.unrepresentableExceptions
            ]
            return (BlocklistParser.rules(from: parsed, groupID: config.groupID), parsed.rejectedLineNumbers.count, counts.filter { $0.value > 0 })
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
