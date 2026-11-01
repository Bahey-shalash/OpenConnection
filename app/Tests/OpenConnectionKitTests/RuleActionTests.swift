import XCTest
@testable import OpenConnectionKit

@MainActor final class RuleActionTests: XCTestCase {
    func testNotificationAndSoundFireOncePerConnectionWhenEnabled() throws {
        let store = makeStore()
        let n = RecordingNotifier()
        let d = RuleActionDispatcher(store: store, notifier: n)
        var r = domainRule(.deny, "tracker.example.net", id: "r1")
        r.notify = true
        r.playSound = true
        try store.add(r)
        d.connectionSeen(id: "c1", ruleID: "r1", process: "curl", host: "tracker.example.net", outcome: "denied")
        d.connectionSeen(id: "c1", ruleID: "r1", process: "curl", host: "tracker.example.net", outcome: "denied")
        XCTAssertEqual(n.posted.count, 1)
        XCTAssertEqual(n.sounds, ["Default"])
        XCTAssertEqual(n.posted[0].kind, .ruleNotification)
        store.settings.notifications.soundName = "Pop"
        d.connectionSeen(id: "c2", ruleID: "r1", process: "curl", host: "x", outcome: "denied")
        XCTAssertEqual(n.sounds.last, "Pop")
        XCTAssertEqual(n.posted.count, 2)
    }
    func testMasterSwitchesInactiveRulesAndPlainRulesStaySilent() throws {
        let store = makeStore()
        let n = RecordingNotifier()
        let d = RuleActionDispatcher(store: store, notifier: n)
        var r = domainRule(.allow, "a.example.com", id: "r1")
        r.notify = true
        r.playSound = true
        try store.add(r)
        try store.add(domainRule(.allow, "b.example.com", id: "plain"))
        store.settings.notifications.enableShowNotificationRules = false
        store.settings.notifications.enablePlaySoundRules = false
        d.connectionSeen(id: "1", ruleID: "r1", process: "p", host: "h", outcome: "allowed")
        XCTAssertTrue(n.posted.isEmpty && n.sounds.isEmpty)
        store.settings.notifications.enableShowNotificationRules = true
        store.settings.notifications.enablePlaySoundRules = true
        d.connectionSeen(id: "2", ruleID: "plain", process: "p", host: "h", outcome: "allowed")
        d.connectionSeen(id: "3", ruleID: nil, process: "p", host: "h", outcome: "allowed")
        d.connectionSeen(id: "4", ruleID: "missing", process: "p", host: "h", outcome: "allowed")
        XCTAssertTrue(n.posted.isEmpty)
        try store.repository.setEnabled(false, ruleIDs: ["r1"])
        d.connectionSeen(id: "5", ruleID: "r1", process: "p", host: "h", outcome: "allowed")
        XCTAssertTrue(n.posted.isEmpty, "a disabled rule shows nothing")
    }
    func testSimulationDecisionsAndMonitorConnectionsReachTheDispatcher() async throws {
        let n = RecordingNotifier()
        let model = AppGraph.testing(notifier: n)
        var r = domainRule(.deny, "example.com", id: "r1")
        r.notify = true
        try model.store.add(r)
        model.simulation.hostname = "example.com"
        model.simulation.simulate()
        XCTAssertEqual(n.posted.count, 1, "the simulated connection matched the notifying rule once")
        model.simulation.refresh()
        XCTAssertEqual(n.posted.count, 1, "re-evaluating the same flow does not notify again")
        let t = FakeTraffic()
        let ts = Int64(model.store.now.timeIntervalSince1970)
        t.rows = [try FakeTraffic.row("svc-1", process: "/usr/bin/curl", host: "example.com", domain: "example.com", rule: "r1", lastSeen: ts)]
        model.monitor.feed.trafficSource = t
        await model.monitor.refresh()
        XCTAssertEqual(n.posted.count, 2)
    }
}
