import Foundation
import Testing

@testable import SubscriptionUpdater

/// SRP-SUB-01: what a download, a 304 and a failure do to a subscription's bookkeeping, without a fetcher, a store or a clock.
struct SubscriptionStateTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let due = Date(timeIntervalSince1970: 1_800_003_600)
    private let backoff = BackoffPolicy(base: 300, maximum: 3600)

    private var failing: SubscriptionState {
        var state = SubscriptionState()
        state.etag = "\"old\""
        state.lastModified = "yesterday"
        state.ruleCount = 7
        state.lastSuccess = now.addingTimeInterval(-10_000)
        state.consecutiveFailures = 2
        state.lastError = "HTTP status 500"
        return state
    }

    @Test("a success takes the new validators and counts and forgets the failures")
    func successTakesTheNewValidatorsAndCountsAndForgetsFailures() {
        let download = SubscriptionDownload(
            etag: "\"new\"", lastModified: nil, ruleCount: 9, rejectedLineCount: 3, parseCounts: ["ipv4": 9])
        let state = failing.recordingSuccess(at: now, nextDue: due, download: download)
        #expect(state.etag == "\"new\"")
        #expect(state.lastModified == nil, "a download without the header drops the old validator")
        #expect(state.ruleCount == 9)
        #expect(state.rejectedLineCount == 3)
        #expect(state.parseCounts == ["ipv4": 9])
        #expect(state.lastAttempt == now)
        #expect(state.lastSuccess == now)
        #expect(state.lastError == nil)
        #expect(state.consecutiveFailures == 0)
        #expect(state.nextDue == due)
    }

    @Test("no counts are stored as nil, not as an empty dictionary")
    func noCountsAreStoredAsNilNotAsAnEmptyDictionary() {
        let download = SubscriptionDownload(etag: nil, lastModified: nil, ruleCount: 1, rejectedLineCount: 0, parseCounts: [:])
        #expect(failing.recordingSuccess(at: now, nextDue: nil, download: download).parseCounts == nil)
    }

    @Test("a not-modified answer keeps the validators and counts and forgets the failures")
    func notModifiedKeepsTheValidatorsAndCountsAndForgetsFailures() {
        let state = failing.recordingNotModified(at: now, nextDue: due)
        #expect(state.etag == "\"old\"")
        #expect(state.lastModified == "yesterday")
        #expect(state.ruleCount == 7)
        #expect(state.lastSuccess == now)
        #expect(state.lastAttempt == now)
        #expect(state.lastError == nil)
        #expect(state.consecutiveFailures == 0)
        #expect(state.nextDue == due)
    }

    @Test("a failure keeps the last good version and backs off")
    func failureKeepsTheLastGoodVersionAndBacksOff() {
        let state = failing.recordingFailure(at: now, message: "boom", backoff: backoff, retries: true)
        #expect(state.etag == "\"old\"")
        #expect(state.ruleCount == 7)
        #expect(state.lastSuccess == failing.lastSuccess)
        #expect(state.lastAttempt == now)
        #expect(state.lastError == "boom")
        #expect(state.consecutiveFailures == 3)
        #expect(state.nextDue == now.addingTimeInterval(1200), "300 s doubled twice for the third failure")
    }

    @Test("a list that does not retry has nothing scheduled after a failure")
    func listThatDoesNotRetryHasNothingScheduledAfterAFailure() {
        #expect(failing.recordingFailure(at: now, message: "boom", backoff: backoff, retries: false).nextDue == nil)
    }
}
