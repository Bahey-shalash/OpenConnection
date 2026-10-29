import XCTest

@testable import SubscriptionUpdater

/// SRP-SUB-01: what a download, a 304 and a failure do to a subscription's bookkeeping, without a fetcher, a store or a clock.
final class SubscriptionStateTransitionTests: XCTestCase {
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

    func testASuccessTakesTheNewValidatorsAndCountsAndForgetsFailures() {
        let download = SubscriptionDownload(
            etag: "\"new\"", lastModified: nil, ruleCount: 9, rejectedLineCount: 3, parseCounts: ["ipv4": 9])
        let state = failing.recordingSuccess(at: now, nextDue: due, download: download)
        XCTAssertEqual(state.etag, "\"new\"")
        XCTAssertNil(state.lastModified, "a download without the header drops the old validator")
        XCTAssertEqual(state.ruleCount, 9)
        XCTAssertEqual(state.rejectedLineCount, 3)
        XCTAssertEqual(state.parseCounts, ["ipv4": 9])
        XCTAssertEqual(state.lastAttempt, now)
        XCTAssertEqual(state.lastSuccess, now)
        XCTAssertNil(state.lastError)
        XCTAssertEqual(state.consecutiveFailures, 0)
        XCTAssertEqual(state.nextDue, due)
    }

    func testNoCountsAreStoredAsNilNotAsAnEmptyDictionary() {
        let download = SubscriptionDownload(etag: nil, lastModified: nil, ruleCount: 1, rejectedLineCount: 0, parseCounts: [:])
        XCTAssertNil(failing.recordingSuccess(at: now, nextDue: nil, download: download).parseCounts)
    }

    func testNotModifiedKeepsTheValidatorsAndCountsAndForgetsFailures() {
        let state = failing.recordingNotModified(at: now, nextDue: due)
        XCTAssertEqual(state.etag, "\"old\"")
        XCTAssertEqual(state.lastModified, "yesterday")
        XCTAssertEqual(state.ruleCount, 7)
        XCTAssertEqual(state.lastSuccess, now)
        XCTAssertEqual(state.lastAttempt, now)
        XCTAssertNil(state.lastError)
        XCTAssertEqual(state.consecutiveFailures, 0)
        XCTAssertEqual(state.nextDue, due)
    }

    func testAFailureKeepsTheLastGoodVersionAndBacksOff() {
        let state = failing.recordingFailure(at: now, message: "boom", backoff: backoff, retries: true)
        XCTAssertEqual(state.etag, "\"old\"")
        XCTAssertEqual(state.ruleCount, 7)
        XCTAssertEqual(state.lastSuccess, failing.lastSuccess)
        XCTAssertEqual(state.lastAttempt, now)
        XCTAssertEqual(state.lastError, "boom")
        XCTAssertEqual(state.consecutiveFailures, 3)
        XCTAssertEqual(state.nextDue, now.addingTimeInterval(1200), "300 s doubled twice for the third failure")
    }

    func testAListThatDoesNotRetryHasNothingScheduledAfterAFailure() {
        XCTAssertNil(failing.recordingFailure(at: now, message: "boom", backoff: backoff, retries: false).nextDue)
    }

    func testTheNextAutomaticUpdateFollowsTheIntervalAndAManualListHasNone() throws {
        var config = SubscriptionConfig(id: "a", url: "https://lists.example.com/a.txt", kind: .blocklist, groupID: "g", updateInterval: 7200)
        XCTAssertEqual(config.nextScheduledUpdate(after: now), now.addingTimeInterval(7200))
        config.updateInterval = SubscriptionConfig.manualInterval
        XCTAssertNil(config.nextScheduledUpdate(after: now))
    }

    func testThePhaseFollowsFromTheConfigurationAndTheState() {
        var config = SubscriptionConfig(id: "a", url: "https://lists.example.com/a.txt", kind: .blocklist, groupID: "g")
        XCTAssertEqual(SubscriptionStatus(config, SubscriptionState()).phase, .neverUpdated)
        XCTAssertEqual(SubscriptionStatus(config, failing).phase, .failing)
        XCTAssertEqual(SubscriptionStatus(config, failing.recordingNotModified(at: now, nextDue: nil)).phase, .upToDate)
        config.active = false
        XCTAssertEqual(SubscriptionStatus(config, failing).phase, .disabled, "disabled wins over failing")
    }
}
