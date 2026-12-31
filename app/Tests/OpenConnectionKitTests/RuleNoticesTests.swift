import Clocks
import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// What the notifications of a rule say when an app makes many connections (F-24 of the December 2026 audit: one notification for each).
@MainActor struct RuleNoticesTests {
    private final class Log {
        var posted: [(body: String, slot: NotificationSlot)] = []
        var isWanted = true
    }
    private let clock = ManualClock()
    private let log = Log()
    private func makeNotices() -> RuleNotices {
        RuleNotices(clock: clock, isWanted: { [log] _ in log.isWanted }) { [log] _, body, slot, _ in log.posted.append((body, slot)) }
    }
    private func see(_ count: Int, in notices: RuleNotices, rule: String = "r1", process: String = "curl") {
        for number in 1...count { notices.connectionSeen(ruleID: rule, process: process, host: "\(number).example.com", outcome: "denied") }
    }
    /// Lets the task that slept until now say what it has to.
    private func advance(_ seconds: TimeInterval, until posted: Int) async {
        clock.advance(by: seconds)
        for _ in 0..<1_000 where log.posted.count < posted { await Task.yield() }
    }

    @Test("the first connection is said at once and the ones after it as one count a minute later")
    func theFirstIsSaidAtOnceAndTheRestAsOneCount() async throws {
        let notices = makeNotices()
        see(300, in: notices)
        try #require(log.posted.map(\.body) == ["curl → 1.example.com was denied."])
        await clock.waitForSleepers()
        #expect(clock.sleeperCount == 1)
        await advance(59, until: 2)
        #expect(log.posted.count == 1)
        await advance(1, until: 2)
        #expect(log.posted.last?.body == "299 more connections by curl, the last one to 300.example.com.")
        #expect(log.posted[0].slot == log.posted[1].slot, "the count takes the place of the notice before")
    }

    @Test("a count is said at most once a minute, and nothing is scheduled while there is nothing to say")
    func aCountIsSaidAtMostOnceAMinute() async throws {
        let notices = makeNotices()
        see(1, in: notices)
        #expect(clock.sleeperCount == 0)
        see(2, in: notices)
        try #require(log.posted.count == 1)
        await clock.waitForSleepers()
        await advance(60, until: 2)
        #expect(clock.sleeperCount == 0, "quiet again")
        see(3, in: notices)
        #expect(log.posted.count == 2, "not a minute since the count")
        await clock.waitForSleepers()
        await advance(60, until: 3)
        #expect(log.posted.count == 3)
        await advance(60, until: 4)
        see(1, in: notices)
        #expect(log.posted.count == 4, "after a quiet minute the next one is said at once")
    }

    @Test("each app and each rule has notices of its own, and one rule's are stacked")
    func eachAppAndEachRuleHasNoticesOfItsOwn() {
        let notices = makeNotices()
        see(5, in: notices)
        see(5, in: notices, process: "wget")
        see(5, in: notices, rule: "r2")
        #expect(log.posted.count == 3)
        #expect(Set(log.posted.map(\.slot.identifier)).count == 3)
        #expect(log.posted.map(\.slot.thread) == ["r1", "r1", "r2"])
    }

    @Test("a rule that no longer notifies keeps its count to itself")
    func aRuleThatNoLongerNotifiesStaysSilent() async {
        let notices = makeNotices()
        see(3, in: notices)
        await clock.waitForSleepers()
        log.isWanted = false
        await advance(60, until: 2)
        #expect(log.posted.count == 1)
        log.isWanted = true
        see(1, in: notices)
        #expect(log.posted.count == 2, "and starts afresh")
    }

    @Test("the notice is in one language", .shippedCatalogue("de"), arguments: [("denied", "blockiert"), ("allowed", "erlaubt")])
    func theNoticeIsInOneLanguage(outcome: String, word: String) {
        makeNotices().connectionSeen(ruleID: "r1", process: "curl", host: "a.example.com", outcome: outcome)
        #expect(log.posted.map(\.body) == ["curl → a.example.com wurde \(word)."])
    }

    @Test("a connection that came in is not said to go out", .shippedCatalogue())
    func aConnectionThatCameInIsNotSaidToGoOut() async {
        let notices = makeNotices()
        for host in ["a.example.com", "b.example.com"] {
            notices.connectionSeen(ruleID: "r1", process: "sshd", host: host, outcome: "allowed", isIncoming: true)
        }
        await clock.waitForSleepers()
        await advance(60, until: 2)
        #expect(log.posted.map(\.body) == ["sshd ← a.example.com was allowed.", "1 more connection by sshd, from b.example.com."])
    }
}
