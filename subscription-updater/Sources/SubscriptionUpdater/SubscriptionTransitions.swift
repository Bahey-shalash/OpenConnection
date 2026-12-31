import Foundation
import PolicyCore

// What a download, a 304 and a failure do to a subscription's bookkeeping, and how that bookkeeping reads as a status (SRP-SUB-01).
// All of it is pure: the updater decides nothing about state itself, so each rule can be tested without a fetcher, a store or a clock.

/// What a download that changed the list reports about itself: its cache validators and what the parse found.
struct SubscriptionDownload {
    var etag: String?
    var lastModified: String?
    var ruleCount: Int
    var rejectedLineCount: Int
    var parseCounts: [String: Int]
    var publicSuffixExamples: [String] = []
}

extension SubscriptionState {
    /// The state after a download whose rules were parsed and merged: new validators and counts, failures forgotten.
    func recordingSuccess(at now: Date, nextDue: Date?, download: SubscriptionDownload) -> SubscriptionState {
        var next = recordingNotModified(at: now, nextDue: nextDue)
        next.etag = download.etag
        next.lastModified = download.lastModified
        next.ruleCount = download.ruleCount
        next.rejectedLineCount = download.rejectedLineCount
        next.parseCounts = download.parseCounts.isEmpty ? nil : download.parseCounts
        next.publicSuffixExamples = download.publicSuffixExamples.isEmpty ? nil : download.publicSuffixExamples
        return next
    }

    /// A list this short changes too much by nature for the share of entries left to mean anything.
    static let smallestGuardedList = 100

    /// Whether a new version with `entries` entries is so much smaller than the last good one, fewer than half, that it is taken for a
    /// broken download or a publisher's mistake. Accepting it would unblock most of what the list blocks with nobody watching.
    func isMuchSmaller(_ entries: Int) -> Bool { ruleCount >= Self.smallestGuardedList && entries * 2 < ruleCount }

    /// The state after the server confirmed the list is unchanged: a success that keeps the validators and counts.
    func recordingNotModified(at now: Date, nextDue: Date?) -> SubscriptionState {
        var next = self
        next.lastAttempt = now
        next.lastSuccess = now
        next.lastError = nil
        next.consecutiveFailures = 0
        next.nextDue = nextDue
        return next
    }

    /// The state after a failed attempt: the validators and counts of the last good version stay, the failure count grows, and the next
    /// attempt follows the backoff when the list `retries` on its own (nil: nothing is scheduled).
    func recordingFailure(at now: Date, message: String, backoff: BackoffPolicy, retries: Bool) -> SubscriptionState {
        var next = self
        next.lastAttempt = now
        next.consecutiveFailures += 1
        next.lastError = message
        next.nextDue = retries ? now.addingTimeInterval(backoff.delay(afterFailures: next.consecutiveFailures)) : nil
        return next
    }
}

extension SubscriptionConfig {
    /// When the next automatic update is due after one at `now`, nil for a manual list.
    func nextScheduledUpdate(after now: Date) -> Date? { updatesAutomatically ? now.addingTimeInterval(updateInterval) : nil }
}

extension SubscriptionRecord {
    /// When the list is due, nil when nothing is scheduled. A saved time that a clock running ahead must have left behind counts as due
    /// now, or the list would wait, without a word, until the real time catches up. It is one saved by an attempt later than `now` (or
    /// before any attempt: a new list is due at once), or one further away than any wait the schedule or the backoff sets.
    func nextDue(at now: Date, backoff: BackoffPolicy) -> Date? {
        guard let due = state.nextDue, due > now else { return state.nextDue }
        guard let attempt = state.lastAttempt, attempt <= now else { return now }
        let longestWait = max(config.updateInterval, state.consecutiveFailures > 0 ? backoff.maximum : 0)
        return due.timeIntervalSince(now) > longestWait ? now : due
    }
}

extension SubscriptionStatus {
    init(_ record: SubscriptionRecord) { self.init(record.config, record.state) }

    /// The status a person sees: the phase follows from the configuration and the state, and is never stored.
    init(_ config: SubscriptionConfig, _ state: SubscriptionState) {
        let phase: SubscriptionPhase =
            !config.active ? .disabled : state.consecutiveFailures > 0 ? .failing : state.lastSuccess == nil ? .neverUpdated : .upToDate
        self.init(
            id: config.id, phase: phase, lastSuccess: state.lastSuccess, lastError: state.lastError, lastAttempt: state.lastAttempt,
            ruleCount: state.ruleCount, nextDue: state.nextDue, consecutiveFailures: state.consecutiveFailures)
    }
}

extension RuleList {
    /// The IDs of the rules of this group whose switch is the person's: one noted before, or one that stands otherwise than the publisher
    /// shipped it. Without a note, as saved before there was one, nobody knows who switched a rule off, so each of those counts.
    func switchedByUser(noted: [String]?, shippedOff: Set<String>) -> Set<String> {
        let off = switchedOffIDs
        var ids = Set(noted ?? Array(off))
        ids.formUnion(off.subtracting(shippedOff))
        let on = shippedOff.subtracting(off)
        if !on.isEmpty { ids.formUnion(on.intersection(map(\.id))) }
        return ids
    }

    /// Those of `switched` that comparing this group with `shipped`, kept as the last good version, will not show next time: the note to save.
    func unseen(of switched: Set<String>, against shipped: RuleList) -> [String] {
        guard !switched.isEmpty else { return [] }
        let off = switchedOffIDs
        let shippedOff = shipped.switchedOffIDs
        var ids = switched.subtracting(off.subtracting(shippedOff))
        let on = shippedOff.subtracting(off)
        if !on.isEmpty { ids.subtract(on.intersection(map(\.id))) }
        // Only what the list still has: every entry of a long list makes a rule here, so it is asked for when something is left.
        return ids.isEmpty ? [] : ids.intersection(shipped.map(\.id)).sorted()
    }

    /// These rules under the IDs of `existing` where only the note tells two apart: a publisher who words a rule anew has not made another
    /// one, and what the user switched goes by the ID.
    func keepingIDs(of existing: RuleList) throws -> RuleList {
        let old = existing.individual
        let new = individual
        guard !old.isEmpty, !new.isEmpty else { return self }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        func content(_ rule: Rule) throws -> Data {
            var rule = rule
            (rule.id, rule.notes, rule.enabled, rule.groupID) = ("", nil, nil, nil)
            return try encoder.encode(rule)
        }
        let taken = Set(new.map(\.id))
        var free: [Data: [String]] = [:]
        for rule in old where !taken.contains(rule.id) { free[try content(rule), default: []].append(rule.id) }
        guard !free.isEmpty else { return self }
        let known = Set(old.map(\.id))
        return try mapIndividual { rule in
            var rule = rule
            if !known.contains(rule.id), let id = free[try content(rule)]?.popLast() { rule.id = id }
            return rule
        }
    }
}
