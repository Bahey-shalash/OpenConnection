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

    @Test("a row stops offering \"Allow\", and naming a list, once the site is off the list")
    func unblockedSiteNeedsNoAllow() throws {
        store.mode = .silentAllow
        var c = blocked()
        c.ruleID = try store.repository.blockSite("tracker.example.net").id
        #expect(verdicts.standing(of: c) == .blocked(listed: true))
        try store.repository.delete(ruleIDs: [c.ruleID ?? ""])
        #expect(verdicts.standing(of: c) == .allowed(nil))
    }

    @Test("a row allowed for good from the list, or from a rule, says so")
    func rowAllowedForGoodSaysSo() throws {
        var listed = blocked()
        listed.ruleID = try store.repository.blockSite("tracker.example.net").id
        verdicts.allowBlocked(listed, duration: .permanent)
        guard case .allowed(let exception?) = verdicts.standing(of: listed) else { return #expect(Bool(false), "the exception is the answer") }
        #expect(exception.deadline == nil)
        let own = blocked(host: "api.example.com")
        verdicts.allowBlocked(own, duration: .permanent)
        guard case .allowed(let rule?) = verdicts.standing(of: own) else { return #expect(Bool(false), "the rule is the answer") }
        #expect(rule.deadline == nil)
    }

    @Test("an exception of another list does not make a row say that it is allowed")
    func exceptionOfAnotherListIsNoAnswer() throws {
        let repository = store.repository
        var c = blocked()
        c.ruleID = try repository.blockSite("tracker.example.net").id
        try repository.importBlocklist(Data("tracker.example.net\n".utf8), name: "Another")
        let other = try #require(repository.blocklists.first { $0.id != repository.ownBlocklist?.id }?.id)
        try repository.allowSite("tracker.example.net", lists: [other])
        #expect(verdicts.standing(of: c) == .blocked(listed: true))
        try repository.allowSite("tracker.example.net")
        guard case .allowed(.some) = verdicts.standing(of: c) else { return #expect(Bool(false), "every list leaves it out") }
    }

    @Test("a rule made from a blocked row does not say it was made in the menu bar or on the map")
    func noteClaimsNoPlace() {
        verdicts.allowBlocked(blocked(), duration: .permanent)
        #expect(store.rules.individual.map(\.notes) == [tr("Set with “Allow” or “Block”.")])
    }

    @Test("an app blocked for now is known as blocked until the block ends")
    func blockedAppIsKnown() throws {
        verdicts.denyTemporarily(processPath: "/usr/bin/curl")
        let block = try #require(verdicts.block(of: "/usr/bin/curl"))
        #expect(verdicts.block(of: "/usr/bin/ssh") == nil)
        verdicts.cancel(block.id)
        #expect(verdicts.block(of: "/usr/bin/curl") == nil)
    }

    @Test("a rule for now that was switched off does nothing, so it is not among what holds for now")
    func switchedOffRuleIsNotActive() throws {
        verdicts.denyTemporarily(processPath: "/usr/bin/curl")
        let id = try #require(verdicts.active.first?.id)
        try store.repository.setEnabled(false, ruleIDs: [id])
        #expect(verdicts.active.isEmpty)
        #expect(verdicts.block(of: "/usr/bin/curl") == nil)
        try store.repository.setEnabled(true, ruleIDs: [id])
        #expect(verdicts.active.map(\.id) == [id])
    }

    @Test("Show All under Blocked Lately opens the map's list with everything blocked in the last day")
    func showAllLeadsToEverythingBlocked() {
        let graph = AppGraph.testing()
        graph.monitor.search = "safari"
        graph.home.narrowToBlocked()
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
