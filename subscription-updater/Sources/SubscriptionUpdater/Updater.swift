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

    /// - Parameter isPublicSuffix: a list line with such a name (`co.uk`) is skipped and counted, in a list of names
    ///   (`BlocklistParser.parse`) and in a `.lsrules` blocklist alike.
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
        return try store.load().filter { record in record.config.active && record.nextDue(at: now, backoff: backoff).map { $0 <= now } == true }
            .map { $0.config.id }
    }
    /// Earliest due time among active subscriptions, for a scheduler to sleep until.
    public func nextWake() throws -> Date? {
        let now = clock.now()
        return try store.load().filter { $0.config.active }.compactMap { $0.nextDue(at: now, backoff: backoff) }.min()
    }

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
    /// (SRP-SUB-03). A failure is recorded at once, since it changes no rules. `force` ignores the schedule, sends no validators
    /// ("update without cache") and accepts a version however much smaller than the last one.
    /// `asked` is a person's "Update Now": it ignores the schedule too, and is otherwise an ordinary update.
    public func prepare(id: String, policy: Policy, force: Bool = false, asked: Bool = false) async throws -> UpdateResult {
        guard let record = try store.load().first(where: { $0.config.id == id }) else { throw PolicyError.invalid("Unknown online list") }
        let now = clock.now()
        if !record.config.active || (!force && !asked && record.nextDue(at: now, backoff: backoff).map({ $0 > now }) == true) {
            return UpdateResult(policy: policy, status: SubscriptionStatus(record), outcome: .skipped)
        }
        do {
            let url = try BlocklistParser.validateSubscriptionURL(record.config.url)
            let validators = force ? SubscriptionState() : record.state
            var response = try await fetcher.fetch(FetchRequest(url: url, etag: validators.etag, lastModified: validators.lastModified))
            // "Nothing changed" is worth nothing without the version it speaks of: a list whose rules and copy are both damaged would stay
            // empty until its publisher changes it. Asked again without validators, the server has to send the list.
            // Read once: what shows that the copy is usable is also what may have to be restored.
            var copy: SubscriptionStore.LastGoodCopy?
            if response == .notModified {
                copy = (try? store.loadLastGoodCopy(id: id)) ?? nil
                if copy == nil { response = try await fetcher.fetch(FetchRequest(url: url)) }
            }
            switch response {
            case .notModified:
                // A server may say "nothing changed" even so: then a missing copy restores nothing and a damaged one is the failure.
                return try notModified(record, copy: try copy ?? store.loadLastGoodCopy(id: id), at: now, policy: policy)
            case .content(let data, let etag, let lastModified, let contentType):
                return try content(
                    data, etag: etag, lastModified: lastModified, contentType: contentType, record: record, at: now, policy: policy, force: force)
            }
        } catch FetchError.cancelled {
            // Cancelled by the caller: not a failure of the list, so no backoff and no state change.
            throw FetchError.cancelled
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Keep the last good version: the policy is returned untouched, ruleCount and validators are not changed.
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            // The schedule may have been changed during the download: what is saved now has to follow the list as it is now.
            let current = try store.load().first { $0.config.id == id } ?? record
            // A manual list retries on its own only until its first download has worked.
            let retries = current.config.updatesAutomatically || current.state.lastSuccess == nil
            let state = current.state.recordingFailure(at: now, message: message, backoff: backoff, retries: retries)
            try save(state, id: id)
            return UpdateResult(policy: policy, status: SubscriptionStatus(current.config, state), outcome: .failed(message))
        }
    }

    /// `policy` with the last good version of a list back in its group, without the network; nil when there is none on disk. For a group whose
    /// rules were lost with their file, which would otherwise block nothing until the list's next update.
    public func restoringLastGood(id: String, in policy: Policy) throws -> Policy? {
        guard let config = try store.load().first(where: { $0.config.id == id })?.config, let kept = try lastGood(config), !kept.isEmpty
        else { return nil }
        return try apply(kept, since: kept, config: config, to: policy)
    }

    /// Records a prepared update as the live version: the last-good rules first, then the validators, success time, rule count and next
    /// due time. Call it after the policy the result carried was stored. Until then the old version stays recorded, so a failed apply or
    /// a restart in between fetches the list again instead of answering 304 for rules that never went live (BUG-SUB-05). A list that was
    /// removed in the meantime is left removed, and one whose schedule was changed in the meantime follows the new schedule.
    public func commit(_ pending: PendingUpdate) throws {
        guard let config = try store.load().first(where: { $0.config.id == pending.id })?.config else { return }
        if let rules = pending.lastGood { try store.saveLastGood(rules, id: pending.id) }
        // Best effort: the old copy is as good as before, so a disk that refuses does not keep the success from being recorded.
        if let rules = pending.oldFormCopy { try? store.replaceOldFormLastGood(rules, id: pending.id) }
        var state = pending.state
        state.nextDue = state.lastSuccess.flatMap { config.nextScheduledUpdate(after: $0) }
        try save(state, id: pending.id)
    }

    /// Records that a fetched version could not be stored by the caller. Nothing about that version becomes live: the validators and counts
    /// stay, the list shows as failing with `message`, and `retryAt` is when the caller tries again.
    public func recordUnstored(id: String, message: String, retryAt: Date) throws {
        guard let record = try store.load().first(where: { $0.config.id == id }) else { return }
        var state = record.state.recordingFailure(at: clock.now(), message: message, backoff: backoff, retries: true)
        state.nextDue = retryAt
        try save(state, id: id)
    }

    private func notModified(_ record: SubscriptionRecord, copy: SubscriptionStore.LastGoodCopy?, at now: Date, policy: Policy) throws -> UpdateResult {
        var next = policy
        // Restore the retained rules if the caller's policy does not hold them: a previous apply may have been lost
        // (failure, restart) before its version was committed (BUG-SUB-05).
        if let copy {
            let kept = try Self.allowed(copy.rules, for: record.config)
            if Self.lacksLastGood(kept, in: policy, config: record.config) {
                next = try apply(kept, since: kept, config: record.config, to: policy)
            }
        }
        let state = record.state.recordingNotModified(at: now, nextDue: record.config.nextScheduledUpdate(after: now))
        return UpdateResult(
            policy: next, status: SubscriptionStatus(record.config, state), outcome: .notModified,
            pending: PendingUpdate(
                id: record.config.id, state: state, lastGood: nil, oldFormCopy: copy.flatMap { $0.isOldForm ? $0.rules : nil }))
    }

    private func content(
        _ data: Data, etag: String?, lastModified: String?, contentType: String?, record: SubscriptionRecord, at now: Date, policy: Policy,
        force: Bool
    ) throws -> UpdateResult {
        let parsed = try parse(data, contentType: contentType, config: record.config)
        let rules = try parsed.rules.keepingIDs(of: policy.rules.rules(inGroup: record.config.groupID))
        if !force, record.state.isMuchSmaller(rules.count) { throw FetchError.muchSmaller(entries: rules.count, previous: record.state.ruleCount) }
        // An unreadable copy of the last version only means that every switched-off rule stays off.
        let previous = (try? lastGood(record.config)) ?? nil
        let existing = policy.rules.rules(inGroup: record.config.groupID)
        let switched = existing.switchedByUser(noted: record.state.switchedByUser, shippedOff: previous?.switchedOffIDs ?? [])
        let merged = try apply(rules, since: previous, switched: switched, config: record.config, to: policy)
        var state = record.state.recordingSuccess(
            at: now, nextDue: record.config.nextScheduledUpdate(after: now),
            download: SubscriptionDownload(
                etag: etag, lastModified: lastModified, ruleCount: rules.count, rejectedLineCount: parsed.rejectedLineCount,
                parseCounts: parsed.counts, publicSuffixExamples: parsed.publicSuffixExamples))
        state.switchedByUser = existing.unseen(of: switched, against: rules)
        return UpdateResult(
            policy: merged, status: SubscriptionStatus(record.config, state), outcome: .updated(ruleCount: rules.count),
            pending: PendingUpdate(id: record.config.id, state: state, lastGood: rules))
    }

    // MARK: internals

    /// The last good version of a list.
    private func lastGood(_ config: SubscriptionConfig) throws -> RuleList? {
        try store.loadLastGood(id: config.id).map { try Self.allowed($0, for: config) }
    }

    /// A copy saved before too wide addresses were refused must not bring them back.
    private static func allowed(_ kept: RuleList, for config: SubscriptionConfig) throws -> RuleList {
        config.kind == .blocklist ? try kept.withoutTooWideAddresses().rules : kept
    }

    /// True when the group in `policy` is not the last-good version: a last-good rule is missing, or (replaceGroup) the group holds rules
    /// that the last-good version no longer has. Compared by rule id; a rule the user changed or disabled does not count as different.
    private static func lacksLastGood(_ kept: RuleList, in policy: Policy, config: SubscriptionConfig) -> Bool {
        let current = policy.rules.rules(inGroup: config.groupID)
        // The usual case, told without a set of every ID: an ID is in a policy once, so what `current` has besides is what it has more.
        if current.holdsInOrder(kept) { return config.strategy == .replaceGroup && current.count > kept.count }
        if !kept.ids(missingIn: current).isEmpty { return true }
        return config.strategy == .replaceGroup && !current.ids(missingIn: kept).isEmpty
    }

    private func save(_ state: SubscriptionState, id: String) throws {
        try store.mutate { records in
            if let i = records.firstIndex(where: { $0.config.id == id }) { records[i].state = state }
        }
    }

    private struct ParsedList {
        var rules: RuleList
        var rejectedLineCount: Int
        var counts: [String: Int] = [:]
        var publicSuffixExamples: [String] = []
    }

    private static let exampleLimit = 5

    private static func note(_ name: String, in examples: inout [String]) {
        if examples.count < exampleLimit, !examples.contains(name) { examples.append(name) }
    }

    private func parse(_ data: Data, contentType: String?, config: SubscriptionConfig) throws -> ParsedList {
        let format = try ContentSniffer.detect(data, contentType: contentType)
        switch format {
        case .domainList:
            guard config.kind == .blocklist else { throw FetchError.unexpectedContent("rule group requires .lsrules JSON, got a domain list") }
            var examples: [String] = []
            let parsed = try BlocklistParser.parse(data) { name in
                guard isPublicSuffix(name) else { return false }
                Self.note(name, in: &examples)
                return true
            }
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
            return ParsedList(
                rules: BlocklistParser.rules(from: parsed, groupID: config.groupID), rejectedLineCount: parsed.rejectedLineNumbers.count,
                counts: counts.filter { $0.value > 0 }, publicSuffixExamples: examples)
        case .addressList:
            guard config.kind == .blocklist else { throw FetchError.unexpectedContent("rule group requires .lsrules JSON, got an address list") }
            let parsed = try AddressListParser.parse(data)
            guard !parsed.entries.isEmpty else { throw FetchError.unexpectedContent("no valid addresses (\(parsed.rejectedLineNumbers.count) rejected lines)") }
            return ParsedList(
                rules: RuleList(AddressListParser.rules(from: parsed, groupID: config.groupID)), rejectedLineCount: parsed.rejectedLineNumbers.count,
                counts: ["ipv4": parsed.ipv4Count, "ipv6": parsed.ipv6Count, "wholeSpaceRefused": parsed.wholeSpaceEntryCount])
        case .lsrules:
            guard let lsrulesParser else { throw FetchError.unexpectedContent(".lsrules parser not configured") }
            let rules = try lsrulesParser(data, config.groupID)
            if config.kind == .blocklist, rules.contains(where: { $0.action != .deny }) {
                throw FetchError.unexpectedContent("blocklist .lsrules must be deny-only")
            }
            let list = config.kind == .blocklist ? try blocklistEntries(RuleList(rules)) : ParsedList(rules: RuleList(rules), rejectedLineCount: 0)
            guard !list.rules.isEmpty else { throw FetchError.unexpectedContent("no rules") }
            return list
        }
    }

    /// A `.lsrules` blocklist as blocklist entries. The importer marks every deny "outgoing", which a blocklist group refuses, so the mark is
    /// dropped: an entry there means an outgoing deny already. Its domains are held to the same rule as a list of names, since `co.uk` or
    /// `com` blocks as much here, and its addresses to the limit of an address list. A rule group is someone's rules and not a list of names:
    /// it is left as written.
    private func blocklistEntries(_ rules: RuleList) throws -> ParsedList {
        let limited = try rules.withoutTooWideAddresses()
        var list = ParsedList(rules: [], rejectedLineCount: 0)
        var skipped = 0
        for var rule in limited.rules {
            if rule.direction == .outgoing { rule.direction = nil }
            guard let destination = rule.destination, destination.kind == .domain else {
                list.rules.append(rule)
                continue
            }
            let listed = destination.values ?? destination.value.map { [$0] } ?? []
            let kept = listed.filter { name in
                guard !name.contains(".") || isPublicSuffix(name) else { return true }
                skipped += 1
                Self.note(name, in: &list.publicSuffixExamples)
                return false
            }
            if kept.count < listed.count {
                if kept.isEmpty { continue }
                rule.destination?.values = kept
            }
            list.rules.append(rule)
        }
        list.rules.pack()
        list.rejectedLineCount = skipped + limited.refused
        if skipped > 0 { list.counts["publicSuffixes"] = skipped }
        if limited.refused > 0 { list.counts["wholeSpaceRefused"] = limited.refused }
        return list
    }

    /// Applies through clone's import strategies. What the person switched is carried over by rule id
    /// (needed for replaceGroup and preferImported, which would otherwise reset it), and new allow rules
    /// can be imported disabled. The group is created if missing and its enabled flag is never changed.
    /// `previous` is the version the list had until now: a rule it switched off itself is the publisher's to switch, not the person's,
    /// unless it is one of `switched`, whose switch stays as it stands in `policy`.
    private func apply(
        _ imported: RuleList, since previous: RuleList?, switched: Set<String> = [], config: SubscriptionConfig, to policy: Policy
    ) throws -> Policy {
        var base = policy
        var groups = base.groups ?? []
        if !groups.contains(where: { $0.id == config.groupID }) {
            groups.append(RuleGroup(id: config.groupID, enabled: true, isBlocklist: config.kind == .blocklist))
        }
        base.groups = groups
        let existing = base.rules.rules(inGroup: config.groupID)
        var incoming = imported
        let off = existing.switchedOffIDs
        var publisherOff = previous?.switchedOffIDs ?? []
        // Where new allow rules wait for the person, one that is off waits too: a publisher cannot ship it switched off and switch it on later.
        if config.disableNewAllowRules { publisherOff.subtract(existing.individual.filter { $0.action == .allow && off.contains($0.id) }.map(\.id)) }
        incoming.switchOff(off.subtracting(publisherOff.subtracting(switched)))
        let on = publisherOff.union(switched).subtracting(off)
        if !on.isEmpty { incoming.setEnabled(true, of: on.intersection(existing.map(\.id))) }
        if config.disableNewAllowRules, incoming.individual.contains(where: { $0.action == .allow }) {
            let known = Set(existing.map(\.id))
            incoming = incoming.mapIndividual { rule in
                var rule = rule
                if rule.action == .allow, !known.contains(rule.id) { rule.enabled = false }
                return rule
            }
        }
        return try RuleImporter.merge(incoming, into: base, groupID: config.groupID, strategy: config.strategy)
    }
}

extension RuleList {
    /// Whether this has the ID of every rule of `kept` in the same order, with other rules between them or not. Where the two begin and
    /// end alike, their packed entries are compared as they are and no rule is made.
    fileprivate func holdsInOrder(_ kept: RuleList) -> Bool {
        let changed = changes(from: kept)
        var wanted = changed.start
        for position in changed.start..<changed.end where wanted < changed.oldEnd && self[position].id == kept[wanted].id { wanted += 1 }
        return wanted == changed.oldEnd
    }
}
