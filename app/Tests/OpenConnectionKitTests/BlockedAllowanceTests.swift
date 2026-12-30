import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// What a blocked row shows once it was allowed, how that is ended, and what the panel knows about a blocked app.
@MainActor struct BlockedAllowanceTests {
    private let clock = ManualClock()
    private let store: RuleStore
    private let verdicts: TemporaryVerdicts

    init() {
        store = makeStore(clock)
        verdicts = TemporaryVerdicts(store: store)
    }
    private func blocked(host: String = "tracker.example.net") -> MonitorConnection {
        MonitorConnection(id: "c", processPath: "/usr/bin/curl", host: host, remoteAddress: "203.0.113.4", outcome: .denied, firstSeen: clock.now())
    }

    @Test("a row allowed for five minutes says so with the minutes left, and End takes it back")
    func allowedRowSaysSoAndCanBeEnded() throws {
        let c = blocked()
        #expect(verdicts.allowance(for: c, listed: false) == nil)
        verdicts.allowBlocked(c, duration: .fiveMinutes)
        let allowance = try #require(verdicts.allowance(for: c, listed: false))
        #expect(allowance.minutesLeft(at: clock.now()) == 5)
        #expect(allowance.untilNextMinute(at: clock.now()) == 60)
        clock.advance(by: 200)
        #expect(allowance.untilNextMinute(at: clock.now()) == 40, "when 2 min becomes 1 min")
        #expect(allowance.untilNextMinute(at: clock.now().addingTimeInterval(100)) == nil, "nothing ticks after the end")
        #expect(allowance.minutesLeft(at: clock.now()) == 2)
        verdicts.end(allowance)
        #expect(store.rules.isEmpty)
        #expect(verdicts.allowance(for: c, listed: false) == nil)
    }

    @Test("an answer for good has no end, and runs out for nobody")
    func answerForGoodHasNoEnd() throws {
        let c = blocked()
        verdicts.allowBlocked(c, duration: .permanent)
        clock.advance(by: 100_000)
        let allowance = try #require(verdicts.allowance(for: c, listed: false))
        #expect(allowance.minutesLeft(at: clock.now()) == nil)
    }

    @Test("a rule from before the block, or a run-out one, is not shown as an answer to it")
    func olderRuleIsNoAnswer() {
        verdicts.allowBlocked(blocked(), duration: .fiveMinutes)
        clock.advance(by: 60)
        #expect(verdicts.allowance(for: blocked(), listed: false) == nil, "blocked again: the answer did not help")
        #expect(verdicts.allowance(for: blocked(host: "other.example.net"), listed: false) == nil)
    }

    @Test("an app blocked for now is known as blocked until the block ends")
    func blockedAppIsKnown() throws {
        verdicts.denyTemporarily(processPath: "/usr/bin/curl")
        let block = try #require(verdicts.block(of: "/usr/bin/curl"))
        #expect(verdicts.block(of: "/usr/bin/ssh") == nil)
        verdicts.cancel(block.id)
        #expect(verdicts.block(of: "/usr/bin/curl") == nil)
    }

    @Test("Show All under Blocked Lately opens the map's list with everything blocked in the last day")
    func showAllLeadsToEverythingBlocked() {
        let graph = AppGraph.testing()
        graph.monitor.search = "safari"
        #expect(graph.home.showBlocked() == .activity)
        #expect(graph.monitor.filter == .denied)
        #expect(graph.monitor.range == .day)
        #expect(graph.monitor.search.isEmpty)
    }

    @Test("the arrows of the menu bar panel stop at the ends and start from the near end")
    func panelArrowsMoveThroughTheLines() {
        #expect(PanelSelection.moved(nil, by: 1, in: ["a", "b"]) == "a")
        #expect(PanelSelection.moved(nil, by: -1, in: ["a", "b"]) == "b")
        #expect(PanelSelection.moved("a", by: 1, in: ["a", "b"]) == "b")
        #expect(PanelSelection.moved("b", by: 1, in: ["a", "b"]) == "b")
        #expect(PanelSelection.moved("gone", by: 1, in: ["a", "b"]) == "a")
        #expect(PanelSelection.moved("a", by: 1, in: []) == nil)
    }

    @Test("the tour's arrows and swipes stop at its first and last step")
    func tourStepsStopAtTheEnds() {
        #expect(TourPage.turned(0, by: -1, count: 3) == 0)
        #expect(TourPage.turned(0, by: 1, count: 3) == 1)
        #expect(TourPage.turned(2, by: 1, count: 3) == 2)
    }

    @Test("only a drag that goes sideways turns the tour's page")
    func tourTurnsOnlySideways() {
        #expect(TourPage.step(forDrag: CGSize(width: -60, height: 10)) == 1)
        #expect(TourPage.step(forDrag: CGSize(width: 60, height: -10)) == -1)
        #expect(TourPage.step(forDrag: CGSize(width: -20, height: 60)) == 0)
    }
}
