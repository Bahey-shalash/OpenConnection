import Foundation
import Testing

@testable import SubscriptionUpdater

/// When a list is due, how the schedule changes and how failures back off.
extension SubscriptionUpdaterTests {
    @Test("the schedule skips a list until it is due")
    func scheduleSkipsUntilDue() async throws {
        net.reset { _ in self.text("ads.example.com\n") }
        let u = try makeUpdater()
        try await u.add(config())
        var due = try await u.dueIDs()
        #expect(due == ["s1"])
        let r = try await u.update(id: "s1", policy: emptyPolicy())
        due = try await u.dueIDs()
        #expect(due == [])
        let again = try await u.update(id: "s1", policy: r.policy)
        #expect(again.outcome == .skipped)
        #expect(net.seen.count == 1)
        clock.advance(by: 3600)
        due = try await u.dueIDs()
        #expect(due == ["s1"])
        let wake = try await u.nextWake()
        #expect(wake != nil)
    }

    /// The default: fetched once when added (retried until that works), then only when asked. Nothing is scheduled.
    @Test("a manual list is fetched once and then only on request")
    func manualListIsFetchedOnceThenOnlyOnRequest() async throws {
        let manual = SubscriptionConfig(id: "s1", url: url, kind: .blocklist, groupID: "g1")
        #expect(!manual.updatesAutomatically)
        #expect(throws: Never.self) { try manual.validate() }
        net.reset { _ in .init(status: 503) }
        let u = try makeUpdater()
        try await u.add(manual)
        let failed = try await u.update(id: "s1", policy: emptyPolicy())
        #expect(failed.status.nextDue == clock.now().addingTimeInterval(300), "the first download is retried")
        clock.advance(by: 300)
        net.reset { _ in self.text("ads.example.com\n") }
        let first = try await u.update(id: "s1", policy: emptyPolicy())
        #expect(first.outcome == .updated(ruleCount: 1))
        #expect(first.status.nextDue == nil)
        clock.advance(by: 400 * 86_400)
        var due = try await u.dueIDs()
        #expect(due == [])
        var wake = try await u.nextWake()
        #expect(wake == nil)
        net.reset { _ in .init(status: 503) }
        let later = try await u.update(id: "s1", policy: first.policy, force: true)
        #expect(later.status.phase == .failing)
        #expect(later.status.nextDue == nil, "after a first success a failure is not retried on its own")
        due = try await u.dueIDs()
        #expect(due == [])
        wake = try await u.nextWake()
        #expect(wake == nil)
        #expect(throws: (any Error).self) {
            try SubscriptionConfig(id: "s1", url: url, kind: .blocklist, groupID: "g1", updateInterval: 60).validate()
        }
    }

    /// Changing the schedule after the list was added: the next update counts from the last success.
    @Test("the schedule can be changed later")
    func scheduleCanBeChangedLater() async throws {
        net.reset { _ in self.text("ads.example.com\n") }
        let u = try makeUpdater()
        try await u.add(SubscriptionConfig(id: "s1", url: url, kind: .blocklist, groupID: "g1"))
        try await u.setInterval(id: "s1", 604_800)
        var st = try await u.statuses()[0]
        #expect(st.nextDue == clock.now(), "the first download stays pending")
        let first = try await u.update(id: "s1", policy: emptyPolicy())
        let success = clock.now()
        #expect(first.status.nextDue == success.addingTimeInterval(604_800))
        clock.advance(by: 86_400)
        try await u.setInterval(id: "s1", 2_592_000)
        st = try await u.statuses()[0]
        #expect(st.nextDue == success.addingTimeInterval(2_592_000))
        try await u.setInterval(id: "s1", SubscriptionConfig.manualInterval)
        st = try await u.statuses()[0]
        #expect(st.nextDue == nil)
        let wake = try await u.nextWake()
        #expect(wake == nil)
        await #expect(throws: (any Error).self, "an interval under an hour is refused") { try await u.setInterval(id: "s1", 60) }
        st = try await u.statuses()[0]
        #expect(st.nextDue == nil, "a refused change leaves the list as it was")
    }

    @Test("failures back off exponentially on the injected clock")
    func exponentialBackoffWithInjectedClock() async throws {
        net.reset { _ in .init(status: 503) }
        let u = try makeUpdater()
        try await u.add(config())
        var delays: [TimeInterval] = []
        for _ in 0..<6 {
            let t0 = clock.now()
            let r = try await u.update(id: "s1", policy: emptyPolicy(), force: true)
            delays.append(try #require(r.status.nextDue).timeIntervalSince(t0))
            clock.advance(by: delays.last!)
        }
        #expect(delays == [300, 600, 1200, 2400, 3600, 3600])
        var due = try await u.dueIDs()
        #expect(due == ["s1"])
        let st = try await u.statuses()[0]
        #expect(st.consecutiveFailures == 6)
        // Not due before the backoff elapses
        _ = try await u.update(id: "s1", policy: emptyPolicy(), force: true)
        due = try await u.dueIDs()
        #expect(due == [])
        clock.advance(by: 3599)
        due = try await u.dueIDs()
        #expect(due == [])
        clock.advance(by: 1)
        due = try await u.dueIDs()
        #expect(due == ["s1"])
        // Success resets the counter
        net.reset { _ in self.text("ads.example.com\n") }
        let ok = try await u.update(id: "s1", policy: emptyPolicy())
        #expect(ok.status.consecutiveFailures == 0)
        #expect(ok.status.lastError == nil)
        #expect(BackoffPolicy().delay(afterFailures: 1000) == 86_400)
    }
}
