import PolicyCore
import Testing
@testable import OpenConnectionKit

/// Rule notifications and sounds fire once per connection, keep firing on a machine that stays up, and respect the switches.
@MainActor struct RuleActionDispatcherTests {
    private func rig() throws -> (RuleActionDispatcher, RecordingNotifier) {
        let store = makeStore()
        var rule = domainRule(.deny, "ads.example.net", id: "r1")
        rule.notify = true
        try store.add(rule)
        let notifier = RecordingNotifier()
        return (RuleActionDispatcher(store: store, notifier: notifier), notifier)
    }

    @Test("a connection notifies once")
    func connectionNotifiesOnce() throws {
        let (dispatcher, notifier) = try rig()
        for _ in 0..<3 { dispatcher.connectionSeen(id: "c1", ruleID: "r1", process: "curl", host: "ads.example.net", outcome: "denied") }
        #expect(notifier.posted.count == 1)
    }

    /// BUG-MDL-07: once the remembered IDs reach the cap the oldest half is forgotten, so later connections still notify.
    @Test("notifications continue after the remembered IDs fill up")
    func notificationsContinueAfterTheRememberedIDsFillUp() throws {
        let (dispatcher, notifier) = try rig()
        dispatcher.maximumSeen = 10
        for n in 0..<35 { dispatcher.connectionSeen(id: "c\(n)", ruleID: "r1", process: "curl", host: "ads.example.net", outcome: "denied") }
        #expect(notifier.posted.count == 35, "every distinct connection notified, also after the cap")
        dispatcher.connectionSeen(id: "c34", ruleID: "r1", process: "curl", host: "ads.example.net", outcome: "denied")
        #expect(notifier.posted.count == 35, "a recent connection is still remembered")
    }

    @Test("a notification and a sound fire once per connection when enabled")
    func notificationAndSoundFireOncePerConnectionWhenEnabled() throws {
        let store = makeStore()
        let n = RecordingNotifier()
        let d = RuleActionDispatcher(store: store, notifier: n)
        var r = domainRule(.deny, "tracker.example.net", id: "r1")
        r.notify = true
        r.playSound = true
        try store.add(r)
        d.connectionSeen(id: "c1", ruleID: "r1", process: "curl", host: "tracker.example.net", outcome: "denied")
        d.connectionSeen(id: "c1", ruleID: "r1", process: "curl", host: "tracker.example.net", outcome: "denied")
        #expect(n.posted.count == 1)
        #expect(n.sounds == ["Default"])
        #expect(n.posted[0].kind == .ruleNotification)
        store.settings.notifications.soundName = "Pop"
        d.connectionSeen(id: "c2", ruleID: "r1", process: "curl", host: "x", outcome: "denied")
        #expect(n.sounds.last == "Pop")
        #expect(n.posted.count == 2)
    }

    @Test("the master switches, inactive rules and plain rules stay silent")
    func masterSwitchesInactiveRulesAndPlainRulesStaySilent() throws {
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
        #expect(n.posted.isEmpty && n.sounds.isEmpty)
        store.settings.notifications.enableShowNotificationRules = true
        store.settings.notifications.enablePlaySoundRules = true
        d.connectionSeen(id: "2", ruleID: "plain", process: "p", host: "h", outcome: "allowed")
        d.connectionSeen(id: "3", ruleID: nil, process: "p", host: "h", outcome: "allowed")
        d.connectionSeen(id: "4", ruleID: "missing", process: "p", host: "h", outcome: "allowed")
        #expect(n.posted.isEmpty)
        try store.repository.setEnabled(false, ruleIDs: ["r1"])
        d.connectionSeen(id: "5", ruleID: "r1", process: "p", host: "h", outcome: "allowed")
        #expect(n.posted.isEmpty, "a disabled rule shows nothing")
    }

    @Test("simulation decisions and monitor connections reach the dispatcher")
    func simulationDecisionsAndMonitorConnectionsReachTheDispatcher() async throws {
        let n = RecordingNotifier()
        let model = AppGraph.testing(notifier: n)
        var r = domainRule(.deny, "example.com", id: "r1")
        r.notify = true
        try model.store.add(r)
        model.simulation.hostname = "example.com"
        model.simulation.simulate()
        #expect(n.posted.count == 1, "the simulated connection matched the notifying rule once")
        model.simulation.refresh()
        #expect(n.posted.count == 1, "re-evaluating the same flow does not notify again")
        let t = FakeTraffic()
        let ts = Int64(model.store.now.timeIntervalSince1970)
        t.rows = [try FakeTraffic.row("svc-1", process: "/usr/bin/curl", host: "example.com", domain: "example.com", rule: "r1", lastSeen: ts)]
        model.monitor.feed.trafficSource = t
        await model.monitor.refresh()
        #expect(n.posted.count == 2)
    }
}
