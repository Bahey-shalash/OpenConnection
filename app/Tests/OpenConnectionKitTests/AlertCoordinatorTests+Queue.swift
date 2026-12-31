import PolicyCore
import PortsTestSupport
@testable import OpenConnectionKit
import Foundation
import Testing

/// How the alert jobs hand over to each other: the queue's front, the countdown and the status text.
extension AlertCoordinatorTests {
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

    @Test("a refresh drops what the source no longer has and keeps the order")
    func refreshDropsWhatTheSourceNoLongerHasAndKeepsTheOrder() async {
        let first = sampleRequest()
        let second = sampleRequest()
        let third = sampleRequest()
        let (c, source) = await make([first, second])
        #expect(c.status == "2 waiting")
        await source.setRequests([second, third])
        await c.refresh()
        #expect(c.queue.pending.map(\.id) == [second.id, third.id])
        #expect(c.queue.current?.id == second.id)
    }

    @Test("a refresh brings news about the connection shown, and never another connection")
    func refreshUpdatesTheAlertShown() async {
        func request(_ id: UUID, flow: String, address: String, ended: Bool?) -> AlertRequest {
            AlertRequest(id: id, flowID: flow, processPath: "/bin/a", remoteAddress: address, remotePort: 443, processEnded: ended)
        }
        let id = UUID()
        let (c, source) = await make([request(id, flow: "a", address: "192.0.2.7", ended: false)])
        c.queue.choice.notes = "typed"
        await source.setRequests([request(id, flow: "a", address: "192.0.2.7", ended: true)])
        await c.refresh()
        #expect(c.queue.current?.processEnded == true)
        await source.setRequests([request(id, flow: "b", address: "192.0.2.8", ended: false)])
        await c.refresh()
        #expect(c.queue.current?.remoteAddress == "192.0.2.7", "the connection shown closed and an equal one waits")
        #expect(c.queue.choice.notes == "typed")
    }

    /// The attempt an alert shows can close while equal ones wait. The count used to stop there, with the alert kept as it was.
    @Test("the count of attempts goes on when the attempt shown closes")
    func countOfAttemptsGoesOnWhenTheAttemptShownCloses() async {
        let id = UUID()
        func request(flow: String, attempts: Int?) -> AlertRequest {
            var r = AlertRequest(id: id, flowID: flow, processPath: "/bin/a", remoteAddress: "192.0.2.7", remotePort: 443)
            r.attempts = attempts
            return r
        }
        let (c, source) = await make([request(flow: "a", attempts: nil)])
        #expect(c.queue.current?.attempts == nil)
        for (flow, attempts) in [("a", 2), ("b", 12), ("b", 11)] {
            await source.setRequests([request(flow: flow, attempts: attempts)])
            await c.refresh()
            #expect(c.queue.current?.attempts == attempts)
        }
        #expect(c.queue.current?.flowID == "a", "the alert still shows the connection it opened with")
    }

    @Test("a new front alert gets new defaults and its own countdown")
    func newFrontGetsNewDefaultsAndItsOwnCountdown() async {
        let (c, _) = await make([sampleRequest(), sampleRequest()], timeout: 10)
        #expect(c.countdown.remainingSeconds == 10)
        await c.tick()
        #expect(c.countdown.remainingSeconds == 9)
        c.queue.choice.notes = "typed"
        c.queue.choice.lifetime = .once
        await c.submit(.allow)
        #expect(c.countdown.remainingSeconds == 10, "the alert behind starts counting from the top")
        #expect(c.countdown.totalSeconds == 10)
        #expect(c.queue.choice.notes == "", "the choice is back to the defaults")
    }

    /// The front stays "unchanged" when the last alert goes, so the countdown fields keep their values until the next alert.
    @Test("answering the last alert leaves the countdown fields until the next one")
    func answeringTheLastAlertLeavesTheCountdownFieldsUntilTheNextOne() async {
        let (c, _) = await make([sampleRequest()], timeout: 10)
        c.queue.choice.lifetime = .once
        await c.submit(.deny)
        #expect(c.queue.current == nil)
        #expect(c.countdown.remainingSeconds == 10)
        #expect(c.queue.shownAt != nil)
        await c.tick()
        #expect(c.countdown.remainingSeconds == 10, "with no alert a tick does nothing")
        c.enqueue(sampleRequest())
        #expect(c.countdown.remainingSeconds == 10)
    }

    /// An alert removed from behind a refresh, not by an answer, does clear the fields.
    @Test("a refresh that empties the queue clears the countdown")
    func refreshThatEmptiesTheQueueClearsTheCountdown() async {
        let (c, source) = await make([sampleRequest()], timeout: 10)
        await source.setRequests([])
        await c.refresh()
        #expect(c.countdown.remainingSeconds == nil)
        #expect(c.countdown.totalSeconds == nil)
        #expect(c.queue.shownAt == nil)
    }

    @Test("the status says what each job did")
    func statusSaysWhatEachJobDid() async {
        let request = sampleRequest()
        let (c, _) = await make([request])
        c.dismissCurrent()
        #expect(c.status == "The question about curl was closed without an answer. Nothing gets through.")
        let another = sampleRequest()
        c.enqueue(another)
        c.cancelCurrent()
        #expect(c.status == "Cancelled the attempt by curl.")
        c.enqueue(sampleRequest())
        c.disableIdentityCheck(by: .person)
        #expect(c.status == "The signature of curl is not checked for this answer. The rule knows it only by its location.")
    }

    @Test("disabling the identity check makes a path rule")
    func disablingTheIdentityCheckMakesAPathRule() async throws {
        let store = makeStore()
        let c = AlertCoordinator(clock: ManualClock())
        c.context.authoring = store.repository
        c.enqueue(sampleRequest())
        c.disableIdentityCheck(by: .person)
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        #expect(store.rules.first?.process?.path == "/usr/bin/curl")
        #expect(store.rules.first?.process?.codeIdentifier == nil)
    }

    @Test("a keep-minimized alert stays minimized for the next one")
    func keepMinimizedAlertStaysMinimizedForTheNextOne() async {
        let (c, _) = await make([sampleRequest(), sampleRequest()])
        c.queue.keepMinimized = true
        c.queue.minimize()
        c.queue.choice.lifetime = .once
        await c.submit(.allow)
        #expect(c.queue.isMinimized)
        c.queue.keepMinimized = false
        c.queue.choice.lifetime = .once
        await c.submit(.allow)
        #expect(c.queue.isMinimized, "the last alert going does not touch it")
    }

    @Test("a failed automatic answer is forgotten when the front alert changes")
    func failedAutomaticAnswerIsForgottenWhenTheFrontChanges() async throws {
        let store = makeStore()
        let first = sampleRequest()
        let second = sampleRequest()
        let (c, source) = await make([first, second], timeout: 1)
        c.context.authoring = store.repository
        await source.setFail(true)
        await c.tick()
        #expect(c.queue.current?.id == first.id, "the answer failed, the alert stays")
        #expect(c.countdown.remainingSeconds == 1)
        await source.setFail(false)
        await source.setRequests([second, first])
        await c.refresh()
        #expect(c.queue.current?.id == first.id, "merging keeps the order on screen")
        c.queue.choice.lifetime = .once
        await c.submit(.deny)
        #expect(c.queue.current?.id == second.id)
        await c.tick()
        #expect(store.rules.contains { $0.notes?.contains(RuleRepository.alertTimeoutMarker) == true }, "the next alert's timer answer saves a rule again")
    }
}

extension FakeSource {
    func setRequests(_ list: [AlertRequest]) { requests = list }
}
