import Foundation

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
