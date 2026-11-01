import PolicyCore
import PortsTestSupport
import XCTest
@testable import OpenConnectionKit

/// How the alert jobs hand over to each other: the queue's front, the countdown and the status text. Pinned before the coordinator was split.
@MainActor final class AlertJobsBehaviourTests: XCTestCase {
    private func make(_ requests: [AlertRequest] = [], timeout: Int? = nil) async -> (AlertCoordinator, FakeSource) {
        let source = FakeSource(requests)
        let c = AlertCoordinator(clock: ManualClock())
        c.context.source = source
        if let timeout {
            var s = AppSettings.Alert()
            s.timeoutEnabled = true
            s.timeoutSeconds = timeout
            c.context.settings = { s }
        }
        await c.refresh()
        return (c, source)
    }

    func testARefreshDropsWhatTheSourceNoLongerHasAndKeepsTheOrder() async {
        let first = sampleRequest()
        let second = sampleRequest()
        let third = sampleRequest()
        let (c, source) = await make([first, second])
        XCTAssertEqual(c.status, "2 pending")
        await source.setRequests([second, third])
        await c.refresh()
        XCTAssertEqual(c.queue.pending.map(\.id), [second.id, third.id])
        XCTAssertEqual(c.queue.current?.id, second.id)
    }

    func testANewFrontGetsNewDefaultsAndItsOwnCountdown() async {
        let (c, _) = await make([sampleRequest(), sampleRequest()], timeout: 10)
        XCTAssertEqual(c.countdown.remainingSeconds, 10)
        await c.tick()
        XCTAssertEqual(c.countdown.remainingSeconds, 9)
        c.queue.choice.notes = "typed"
        c.queue.choice.lifetime = .once
        await c.submit(.allow)
        XCTAssertEqual(c.countdown.remainingSeconds, 10, "the alert behind starts counting from the top")
        XCTAssertEqual(c.countdown.totalSeconds, 10)
        XCTAssertEqual(c.queue.choice.notes, "", "the choice is back to the defaults")
    }

    /// The front stays "unchanged" when the last alert goes, so the countdown fields keep their values until the next alert.
    func testAnsweringTheLastAlertLeavesTheCountdownFieldsUntilTheNextOne() async {
        let (c, _) = await make([sampleRequest()], timeout: 10)
        c.queue.choice.lifetime = .once
        await c.submit(.deny)
        XCTAssertNil(c.queue.current)
        XCTAssertEqual(c.countdown.remainingSeconds, 10)
        XCTAssertNotNil(c.queue.shownAt)
        await c.tick()
        XCTAssertEqual(c.countdown.remainingSeconds, 10, "with no alert a tick does nothing")
        c.enqueue(sampleRequest())
        XCTAssertEqual(c.countdown.remainingSeconds, 10)
    }

    /// An alert removed from behind a refresh, not by an answer, does clear the fields.
    func testARefreshThatEmptiesTheQueueClearsTheCountdown() async {
        let (c, source) = await make([sampleRequest()], timeout: 10)
        await source.setRequests([])
        await c.refresh()
        XCTAssertNil(c.countdown.remainingSeconds)
        XCTAssertNil(c.countdown.totalSeconds)
        XCTAssertNil(c.queue.shownAt)
    }

    func testTheStatusSaysWhatEachJobDid() async {
        let request = sampleRequest()
        let (c, _) = await make([request])
        c.dismissCurrent()
        XCTAssertEqual(c.status, "Dismissed curl without an answer. The service decides when it expires.")
        let another = sampleRequest()
        c.enqueue(another)
        c.cancelCurrent()
        XCTAssertEqual(c.status, "Cancelled the attempt by curl.")
        c.enqueue(sampleRequest())
        c.disableIdentityCheck()
        XCTAssertEqual(c.status, "Identity checks are off for curl in this alert. The rule matches by path only.")
    }

    func testDisablingTheIdentityCheckMakesAPathRule() async throws {
        let store = makeStore()
        let c = AlertCoordinator(clock: ManualClock())
        c.context.authoring = store.repository
        c.enqueue(sampleRequest())
        c.disableIdentityCheck()
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        XCTAssertEqual(store.rules.first?.process?.path, "/usr/bin/curl")
        XCTAssertNil(store.rules.first?.process?.codeIdentifier)
    }

    func testAKeepMinimizedAlertStaysMinimizedForTheNextOne() async {
        let (c, _) = await make([sampleRequest(), sampleRequest()])
        c.queue.keepMinimized = true
        c.queue.minimize()
        c.queue.choice.lifetime = .once
        await c.submit(.allow)
        XCTAssertTrue(c.queue.isMinimized)
        c.queue.keepMinimized = false
        c.queue.choice.lifetime = .once
        await c.submit(.allow)
        XCTAssertTrue(c.queue.isMinimized, "the last alert going does not touch it")
    }

    func testAFailedAutomaticAnswerIsForgottenWhenTheFrontChanges() async throws {
        let store = makeStore()
        let first = sampleRequest()
        let second = sampleRequest()
        let (c, source) = await make([first, second], timeout: 1)
        c.context.authoring = store.repository
        await source.setFail(true)
        await c.tick()
        XCTAssertEqual(c.queue.current?.id, first.id, "the answer failed, the alert stays")
        XCTAssertEqual(c.countdown.remainingSeconds, 1)
        await source.setFail(false)
        await source.setRequests([second, first])
        await c.refresh()
        XCTAssertEqual(c.queue.current?.id, first.id, "merging keeps the order on screen")
        c.queue.choice.lifetime = .once
        await c.submit(.deny)
        XCTAssertEqual(c.queue.current?.id, second.id)
        await c.tick()
        XCTAssertTrue(
            store.rules.contains { $0.notes?.contains(RuleRepository.alertTimeoutMarker) == true }, "the next alert's timer answer saves a rule again")
    }
}

extension FakeSource {
    func setRequests(_ list: [AlertRequest]) { requests = list }
}
