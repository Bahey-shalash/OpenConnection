import XCTest
import PolicyCore
@testable import OpenConnectionKit

@MainActor final class SpecAlertTests: XCTestCase {
    private func make(_ requests: [AlertRequest], clock: ManualClock = ManualClock(), store: RuleStore? = nil) async -> (
        AlertCoordinator, FakeSource, RuleStore, ManualClock, RecordingNotifier
    ) {
        let store = store ?? makeStore(clock)
        let source = FakeSource(requests)
        let c = AlertCoordinator()
        let n = RecordingNotifier()
        c.source = source
        c.authoring = store
        c.clock = { clock.now }
        c.settings = { store.settings.alert }
        c.activeProfileID = { store.activeProfileID }
        c.notifier = n
        await c.refresh()
        return (c, source, store, clock, n)
    }

    func testScopeTokensCoverHostPortDomainLocalAndAny() {
        let r = sampleRequest(host: "www.example.org", port: 80)
        let all = AlertRuleBuilder.tokens(for: r)
        XCTAssertEqual(
            all.map(\.title),
            [
                "Only www.example.org", "Only www.example.org and port 80 TCP", "Only domain example.org", "Only domain example.org and port 80 TCP",
                "Only port 80 TCP", "Any connection"
            ])
        XCTAssertEqual(all.filter { !$0.advanced }.count, 5, "five rows show before D is pressed")
        XCTAssertEqual(all.last?.scope, .anyServer)
        let local = AlertRuleBuilder.tokens(for: sampleRequest(host: nil, port: 5353, local: true))
        XCTAssertTrue(local.contains { $0.title == "Only local network" })
        XCTAssertTrue(local.contains { $0.title == "Only 203.0.113.7" })
        var incoming = sampleRequest()
        incoming = AlertRequest(flowID: "i", processPath: "/usr/bin/x", remoteAddress: "198.51.100.1", remotePort: 22, direction: .incoming)
        XCTAssertEqual(AlertRuleBuilder.tokens(for: incoming).first?.title, "Only from 198.51.100.1")
        XCTAssertEqual(AlertRuleBuilder.summary(for: incoming), "x wants to accept an incoming connection from 198.51.100.1 on port 22")
    }
    func testSelectingATokenBuildsTheMatchingRule() async throws {
        let (c, _, store, _, _) = await make([sampleRequest(host: "www.example.org", port: 80)])
        let token = try XCTUnwrap(AlertRuleBuilder.tokens(for: c.current!).first { $0.title == "Only www.example.org and port 80 TCP" })
        c.select(token)
        c.choice.lifetime = .forever
        await c.submit(.allow)
        let r = try XCTUnwrap(store.rules.first)
        XCTAssertEqual(r.destination?.value, "www.example.org")
        XCTAssertEqual(RuleDraft.formatPorts(r.ports), "80")
        XCTAssertEqual(r.transport, .tcp)
        XCTAssertEqual(c.selectedTokenID, token.id)
    }
    func testNotesAreStoredOnTheRule() async throws {
        let (c, _, store, _, _) = await make([sampleRequest()])
        c.choice.notes = "for the nightly job"
        c.choice.lifetime = .forever
        await c.submit(.allow)
        XCTAssertTrue(store.rules.first?.notes?.hasSuffix("for the nightly job") == true)
    }
    func testKeyboardAnswersAreIgnoredDuringTheFirstSecond() async {
        let clock = ManualClock()
        let (c, source, _, _, _) = await make([sampleRequest()], clock: clock)
        await c.keyboardConfirm(.allow)
        var n = await source.answers.count
        XCTAssertEqual(n, 0, "too early")
        clock.advance(0.9)
        await c.keyboardConfirm(.allow)
        n = await source.answers.count
        XCTAssertEqual(n, 0)
        clock.advance(0.2)
        c.choice.lifetime = .once
        await c.keyboardConfirm(.deny)
        n = await source.answers.count
        XCTAssertEqual(n, 1)
    }
    func testMinimizeBadgeAndKeepMinimized() async {
        let (c, _, _, _, _) = await make([sampleRequest(host: "a.example.com"), sampleRequest(host: "b.example.com")])
        XCTAssertFalse(c.isMinimized)
        c.minimize()
        XCTAssertTrue(c.isMinimized)
        c.choice.lifetime = .once
        await c.submit(.allow)
        XCTAssertFalse(c.isMinimized, "a new alert opens expanded unless Keep Minimized is on")
        c.keepMinimized = true
        c.minimize()
        c.choice.lifetime = .once
        c.enqueue(sampleRequest(host: "c.example.com"))
        await c.submit(.deny)
        XCTAssertTrue(c.isMinimized, "Keep Minimized survives the next alert")
        c.restore()
        XCTAssertFalse(c.isMinimized)
    }
    func testTimeoutCountsDownNotifiesAndCanBeCancelled() async {
        let store = makeStore()
        store.settings.alert.timeoutEnabled = true
        store.settings.alert.timeoutSeconds = 2
        store.settings.alert.timeoutAction = .allow
        let (c, _, _, _, n) = await make([sampleRequest()], store: store)
        XCTAssertEqual(c.remainingSeconds, 2)
        XCTAssertEqual(c.totalSeconds, 2)
        await c.tick()
        XCTAssertEqual(c.remainingSeconds, 1)
        await c.tick()
        XCTAssertTrue(c.pending.isEmpty)
        XCTAssertEqual(c.autoDecisions.first?.action, .allow)
        XCTAssertEqual(n.posted.last?.title, "Connection allowed automatically")
        c.enqueue(sampleRequest())
        c.cancelAutomaticConfirmation()
        await c.tick()
        await c.tick()
        XCTAssertEqual(c.pending.count, 1, "Cancel Automatic Confirmation stops the timer")
    }
    func testNotificationsOnlyWhenTheAppIsNotActiveAndEnabled() async {
        let clock = ManualClock()
        let store = makeStore(clock)
        let c = AlertCoordinator()
        let n = RecordingNotifier()
        c.notifier = n
        c.clock = { clock.now }
        c.settings = { store.settings.alert }
        c.appIsActive = { true }
        c.enqueue(sampleRequest(host: "a.example.com"))
        XCTAssertTrue(n.posted.isEmpty)
        c.appIsActive = { false }
        c.enqueue(sampleRequest(host: "b.example.com"))
        XCTAssertEqual(n.posted.count, 1)
        XCTAssertEqual(n.posted[0].title, "Connection alert")
        XCTAssertTrue(n.posted[0].body.contains("b.example.com"))
        c.notificationsEnabled = { _ in false }
        c.enqueue(sampleRequest(host: "c.example.com"))
        XCTAssertEqual(n.posted.count, 1)
    }
    func testTerminatedProcessCancelsSiblingAttempts() async {
        func req(_ host: String, _ instance: String) -> AlertRequest {
            AlertRequest(
                flowID: UUID().uuidString, processPath: "/usr/bin/curl", remoteAddress: "203.0.113.1", remotePort: 443, verifiedHostnames: [host],
                processInstanceID: instance)
        }
        let (c, _, _, _, _) = await make([req("a.example.com", "p1"), req("b.example.com", "p1"), req("c.example.com", "p2")])
        XCTAssertFalse(c.isTerminated(c.current!))
        c.processDidTerminate("p1")
        XCTAssertTrue(c.isTerminated(c.current!))
        XCTAssertEqual(c.siblings(of: c.current!).count, 1)
        c.cancelCurrent(all: true)
        XCTAssertEqual(c.pending.count, 1)
        XCTAssertEqual(c.current?.processInstanceID, "p2")
        XCTAssertTrue(c.status.contains("Cancelled 2"))
        c.enqueue(req("d.example.com", "p3"))
        c.processDidTerminate("p2")
        c.cancelCurrent()
        XCTAssertEqual(c.pending.count, 1, "single cancel leaves other processes")
    }
    func testSignatureIssueReplacesTheReplyButtonsAndDeniesByTheTimer() async throws {
        let issue = SignatureIssue(kind: .suspicious, detail: "not trusted")
        let r = AlertRequest(
            flowID: "f", processPath: "/tmp/evil", remoteAddress: "203.0.113.9", remotePort: 443, verifiedHostnames: ["x.example.net"], processInstanceID: "i",
            signatureIssue: issue)
        let (c, source, store, _, _) = await make([r])
        XCTAssertTrue(c.identityPanelVisible(c.current!))
        XCTAssertEqual(issue.headline, "The program's signature is not trusted.")
        XCTAssertNotNil(c.remainingSeconds, "a timer runs even though automatic confirmation is off")
        c.disableIdentityCheck()
        XCTAssertFalse(c.identityPanelVisible(c.current!))
        c.choice.lifetime = .forever
        await c.submit(.allow)
        XCTAssertNil(store.rules.first?.process?.codeIdentifier)
        XCTAssertEqual(store.rules.first?.process?.path, "/tmp/evil", "an unchecked program matches by path only")
        let n = await source.answers.count
        XCTAssertEqual(n, 1)
        // The timer denies an unresolved identity problem.
        let r2 = AlertRequest(
            flowID: "g", processPath: "/tmp/evil2", remoteAddress: "203.0.113.9", remotePort: 443, processInstanceID: "i2", signatureIssue: issue)
        c.enqueue(r2)
        store.settings.alert.timeoutSeconds = 1
        for _ in 0..<40 where !c.pending.isEmpty { await c.tick() }
        XCTAssertEqual(c.autoDecisions.last?.action, .deny)
    }
    func testDenyAnyConnectionMakesAnExtraHighPriorityRule() async throws {
        let r = AlertRequest(
            flowID: "f", processPath: "/tmp/evil", processCodeID: "com.example.evil", remoteAddress: "203.0.113.9", remotePort: 443, processInstanceID: "i",
            signatureIssue: SignatureIssue(kind: .modified, detail: "changed"))
        let (c, source, store, _, _) = await make([r])
        await c.denyAnyConnection()
        let rule = try XCTUnwrap(store.rules.first)
        XCTAssertEqual(rule.action, .deny)
        XCTAssertEqual(rule.priority, 2)
        XCTAssertNil(rule.destination)
        XCTAssertNil(rule.lifetime)
        let answers = await source.answers
        XCTAssertEqual(answers.map(\.1), [.deny])
    }
    func testAlertPriorityConnectionThenGeneralThenNewNetwork() async {
        let (c, _, _, _, _) = await make([])
        var network = true
        c.newNetworkPending = { network }
        XCTAssertEqual(c.nextKind, .newNetwork)
        let g = GeneralAlert(title: "Daemon", message: "Cannot connect")
        c.postGeneral(g)
        XCTAssertEqual(c.nextKind, .general)
        c.enqueue(sampleRequest())
        XCTAssertEqual(c.nextKind, .connection, "connection alerts come first")
        c.choice.lifetime = .once
        await c.submit(.allow)
        XCTAssertEqual(c.nextKind, .general)
        c.dismissGeneral(g.id)
        XCTAssertEqual(c.nextKind, .newNetwork)
        network = false
        XCTAssertNil(c.nextKind)
    }
    func testInactiveDefaultsAndLifetimeKeys() async {
        let store = makeStore()
        store.settings.alert.defaultScope = .domain
        store.settings.alert.defaultLifetime = .forever
        let (c, _, _, _, _) = await make([sampleRequest(host: "www.example.org")], store: store)
        XCTAssertEqual(c.choice.scope, .domain)
        XCTAssertEqual(c.choice.lifetime, .forever)
        XCTAssertEqual(
            Set(AlertRuleBuilder.lifetimes(for: c.current!)), Set(LifetimeOption.alertOptions), "the whole lifetime set is offered when tokens are known")
    }
}

@MainActor final class TemporaryVerdictTests: XCTestCase {
    func connection(host: String? = "tracker.example.net") -> MonitorConnection {
        MonitorConnection(
            id: "c1", processPath: "/usr/bin/curl", host: host, remoteAddress: "203.0.113.4", outcome: .denied,
            firstSeen: Date(timeIntervalSince1970: 1_800_000_000))
    }
    func testAllowForFiveMinutesIsAnOrdinaryTimedRuleWithOrigin() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        let v = TemporaryVerdicts(store: store)
        XCTAssertTrue(v.allowTemporarily(connection: connection()))
        let r = try XCTUnwrap(store.rules.first)
        XCTAssertTrue(r.id.hasPrefix(TemporaryVerdicts.originPrefix))
        XCTAssertEqual(r.action, .allow)
        XCTAssertEqual(r.lifetime?.kind, .untilDate)
        XCTAssertEqual(r.lifetime?.deadline, clock.now.addingTimeInterval(300))
        XCTAssertEqual(r.destination?.kind, .host)
        XCTAssertEqual(r.destination?.value, "tracker.example.net")
        XCTAssertEqual(r.process?.path, "/usr/bin/curl")
        XCTAssertEqual(r.priority, 1, "a timed verdict beats ordinary rules and blocklist entries")
        XCTAssertNoThrow(try store.configuration.validate())
        XCTAssertEqual(v.active.count, 1)
        XCTAssertEqual(v.active[0].action, .allow)
        XCTAssertEqual(v.active[0].remaining(at: clock.now), 300)
        clock.advance(120)
        XCTAssertEqual(v.active[0].remaining(at: clock.now), 180)
        clock.advance(181)
        XCTAssertTrue(v.active.isEmpty, "an expired verdict leaves the list")
    }
    func testDenyForFiveMinutesOnAnApplicationAndCancelTimer() throws {
        let store = makeStore()
        let v = TemporaryVerdicts(store: store)
        XCTAssertTrue(v.denyTemporarily(processPath: "/Applications/A.app/Contents/MacOS/A"))
        let r = try XCTUnwrap(store.rules.first)
        XCTAssertEqual(r.action, .deny)
        XCTAssertNil(r.destination)
        XCTAssertEqual(r.process?.path, "/Applications/A.app/Contents/MacOS/A")
        XCTAssertEqual(v.active.first?.title, "A")
        v.cancel(r.id)
        XCTAssertTrue(store.rules.isEmpty)
        XCTAssertTrue(v.active.isEmpty)
    }
    func testAddressWhenNoVerifiedNameAndRowLevels() throws {
        let store = makeStore()
        let v = TemporaryVerdicts(store: store)
        XCTAssertTrue(v.allowTemporarily(connection: connection(host: nil)))
        XCTAssertEqual(store.rules.last?.destination?.kind, .ip)
        XCTAssertEqual(store.rules.last?.destination?.value, "203.0.113.4")
        let c = connection()
        let domainRule = try v.rule(action: .deny, connections: [c], level: .domain, title: "example.net", duration: .fiveMinutes)
        XCTAssertEqual(domainRule.destination?.kind, .domain)
        XCTAssertEqual(domainRule.process?.path, "/usr/bin/curl")
        let two = [c, MonitorConnection(id: "c2", processPath: "/usr/bin/ssh", remoteAddress: "203.0.113.4", firstSeen: Date())]
        XCTAssertNil(
            try v.rule(action: .deny, connections: two, level: .domain, title: "example.net", duration: .fiveMinutes).process,
            "several processes: the verdict is about the domain")
    }
    func testUntilLogoutNeedsTheSessionAndPermanentIsAnOrdinaryRule() throws {
        let store = makeStore()
        let v = TemporaryVerdicts(store: store)
        XCTAssertThrowsError(try v.rule(action: .allow, connections: [connection()], level: .host, title: "x.example.com", duration: .untilLogout))
        v.loginSessionID = { "audit-session:9" }
        let r = try v.rule(action: .allow, connections: [connection()], level: .host, title: "x.example.com", duration: .untilLogout)
        XCTAssertEqual(r.lifetime?.kind, .untilLogout)
        XCTAssertEqual(r.lifetime?.token, "audit-session:9")
        let p = try v.rule(action: .deny, connections: [connection()], level: .host, title: "x.example.com", duration: .permanent)
        XCTAssertNil(p.lifetime)
        XCTAssertFalse(p.id.hasPrefix(TemporaryVerdicts.originPrefix))
        XCTAssertEqual(p.priority, 0)
    }
    func testLockedEditingReportsInsteadOfFailingSilently() {
        let store = makeStore()
        store.settings.security.allowRuleEditing = false
        let v = TemporaryVerdicts(store: store)
        XCTAssertFalse(v.denyTemporarily(processPath: "/usr/bin/curl"))
        XCTAssertNotNil(v.lastError)
        XCTAssertTrue(store.rules.isEmpty)
    }
    func testMonitorRowAppliesAVerdictToItsConnections() throws {
        let store = makeStore()
        let v = TemporaryVerdicts(store: store)
        let m = MonitorModel()
        var prefs = AppSettings.Monitor()
        prefs.range = .all
        m.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        let ts = Date(timeIntervalSince1970: 1_800_000_000)
        m.clock = { ts }
        let t = FakeTraffic()
        m.trafficSource = t
        t.rows = [try FakeTraffic.row("1", process: "/usr/bin/curl", host: "a.example.org", domain: "example.org", lastSeen: Int64(ts.timeIntervalSince1970))]
        let exp = expectation(description: "refresh")
        Task {
            await m.refresh()
            exp.fulfill()
        }
        wait(for: [exp], timeout: 3)
        let row = try XCTUnwrap(m.rows.first)
        XCTAssertTrue(v.apply(action: .deny, row: row, in: m, duration: .fiveMinutes))
        XCTAssertEqual(store.rules.first?.process?.path, "/usr/bin/curl")
    }
}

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
        try store.setEnabled(false, ruleIDs: ["r1"])
        d.connectionSeen(id: "5", ruleID: "r1", process: "p", host: "h", outcome: "allowed")
        XCTAssertTrue(n.posted.isEmpty, "a disabled rule shows nothing")
    }
    func testSimulationDecisionsAndMonitorConnectionsReachTheDispatcher() async throws {
        let n = RecordingNotifier()
        let model = AppModel(notifier: n)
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
        model.monitor.trafficSource = t
        await model.monitor.refresh()
        XCTAssertEqual(n.posted.count, 2)
    }
}

@MainActor final class SpecMonitorTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func model(_ conns: [MonitorConnection]) async -> MonitorModel {
        let t = FakeTraffic()
        let m = MonitorModel()
        m.trafficSource = t
        m.clock = { [now] in now }
        var prefs = AppSettings.Monitor()
        prefs.range = .all
        m.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        t.rows = conns.map { c in
            (try? FakeTraffic.row(
                c.id, process: c.processPath, host: c.host, domain: c.domain, outcome: c.outcome.rawValue, rule: c.ruleID,
                lastSeen: Int64(c.lastSeen.timeIntervalSince1970), bytesIn: c.received, bytesOut: c.sent))!
        }
        await m.refresh()
        return m
    }
    func conn(_ id: String, _ path: String, host: String, age: TimeInterval, sent: UInt64 = 0, received: UInt64 = 0, outcome: MonitorOutcome = .allowed)
        -> MonitorConnection
    {
        MonitorConnection(
            id: id, processPath: path, host: host, remoteAddress: "203.0.113.1", outcome: outcome, firstSeen: now.addingTimeInterval(-age - 5),
            lastSeen: now.addingTimeInterval(-age), sent: sent, received: received)
    }
    func testSortByMenuOrdersRowsAndChildren() async {
        let m = await model([
            conn("1", "/bin/zeta", host: "a.example.com", age: 10, received: 100), conn("2", "/bin/alpha", host: "b.example.com", age: 200, received: 900),
            conn("3", "/bin/alpha", host: "c.example.org", age: 100, received: 50, outcome: .denied),
            conn("4", "/bin/mid", host: "d.example.com", age: 5, received: 500, outcome: .denied)
        ])
        XCTAssertEqual(m.rows.map(\.title), ["alpha", "mid", "zeta"], "traffic by default")
        m.sort = .name
        XCTAssertEqual(m.rows.map(\.title), ["alpha", "mid", "zeta"])
        m.sort = .lastActivity
        XCTAssertEqual(m.rows.map(\.title), ["mid", "zeta", "alpha"])
        m.sort = .connections
        XCTAssertEqual(m.rows.first?.title, "alpha")
        m.sort = .denied
        XCTAssertEqual(Set(m.rows.prefix(2).map(\.title)), ["alpha", "mid"])
        m.sort = .traffic
        XCTAssertEqual(m.rows.first?.children?.map(\.title), ["example.com", "example.org"])
    }
    func testConnectionLogIsNewestFirstAndLimitedToTheSelection() async {
        let m = await model([
            conn("1", "/bin/a", host: "a.example.com", age: 300), conn("2", "/bin/b", host: "b.example.com", age: 10),
            conn("3", "/bin/a", host: "c.example.com", age: 100)
        ])
        XCTAssertEqual(m.logEntries().map(\.id), ["2", "3", "1"])
        XCTAssertEqual(m.logEntries(limitTo: ["1", "3"]).map(\.id), ["3", "1"])
        XCTAssertEqual(m.logEntries(limit: 1).map(\.id), ["2"])
    }
    func testTopAppsRecentChartAndTimeRangeMenu() async {
        let m = await model([
            conn("1", "/bin/a", host: "a.example.com", age: 30, received: 50), conn("2", "/bin/b", host: "b.example.com", age: 60, received: 500),
            conn("3", "/bin/c", host: "c.example.com", age: 4000, received: 99_999)
        ])
        XCTAssertEqual(m.topApps(now: now).map(\.title), ["b", "a"], "only the last five minutes, by traffic")
        XCTAssertFalse(m.recent.isEmpty, "five-minute series for the Control Center chart")
        m.range = .hour
        XCTAssertEqual(m.records.count, 2, "the 4000 second old connection is outside the last hour")
    }
    func testSortAndLogSettingsPersistAndOldFilesStillLoad() throws {
        var s = AppSettings()
        s.monitor.sort = .denied
        s.monitor.showLog = false
        let e = JSONEncoder()
        let d = JSONDecoder()
        XCTAssertEqual(try d.decode(AppSettings.self, from: e.encode(s)).monitor.sort, .denied)
        // A file written before sort and showLog existed.
        var json = try JSONSerialization.jsonObject(with: e.encode(AppSettings())) as! [String: Any]
        var monitor = json["monitor"] as! [String: Any]
        monitor.removeValue(forKey: "sort")
        monitor.removeValue(forKey: "showLog")
        json["monitor"] = monitor
        let old = try d.decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(old.monitor.sort, .traffic)
        XCTAssertTrue(old.monitor.showLog)
    }
}

@MainActor final class ControlCenterTests: XCTestCase {
    func testTilesDriveTheSameStateAsSettings() throws {
        let model = AppModel()
        let c = ProfileController(store: model.store)
        let p = try c.create(name: "Home", mode: .silentAllow)
        model.activateProfile(p.id)
        XCTAssertEqual(model.activeProfileName, "Home")
        XCTAssertEqual(model.operationMode, .silentAllow)
        model.operationMode = .silentDeny
        XCTAssertEqual(model.store.mode, .silentDeny)
        model.filterEnabled = false
        XCTAssertFalse(model.store.settings.general.filterEnabled)
        model.store.settings.security.allowProfileSwitching = false
        model.activateProfile(nil)
        XCTAssertNotNil(model.notice, "a locked profile switch is reported, not ignored")
        XCTAssertEqual(model.store.activeProfileID, p.id)
    }
    func testProfileSwitchNotificationFollowsTheSetting() throws {
        let n = RecordingNotifier()
        let model = AppModel(notifier: n)
        let p = try model.profiles.create(name: "Café", networks: [NetworkMatch(wifiSSID: "CafeNet")])
        model.store.settings.profiles.automaticSwitching = true
        model.profiles.networkChanged(NetworkContext(wifiSSID: "CafeNet"))
        XCTAssertEqual(n.posted.first?.kind, .profileSwitch)
        XCTAssertTrue(n.posted.first?.body.contains("Café") == true)
        model.store.settings.notifications.profileSwitching = false
        try model.profiles.activate(nil)
        model.profiles.networkChanged(NetworkContext(wifiSSID: "CafeNet"))
        XCTAssertEqual(n.posted.count, 1)
        _ = p
    }
    func testNewNetworkDecideLaterAndInlineProfileValidation() throws {
        let model = AppModel()
        model.store.settings.profiles.automaticSwitching = true
        model.profiles.networkChanged(NetworkContext(wifiSSID: "Library"))
        XCTAssertEqual(model.alerts.nextKind, .newNetwork)
        model.profiles.decideLater()
        XCTAssertNil(model.alerts.nextKind)
        XCTAssertThrowsError(try model.profiles.create(name: "  ")) { XCTAssertEqual($0 as? ProfileError, .emptyName) }
        _ = try model.profiles.create(name: "Work")
        XCTAssertThrowsError(try model.profiles.create(name: "work")) { XCTAssertEqual($0 as? ProfileError, .duplicateName) }
    }
}
