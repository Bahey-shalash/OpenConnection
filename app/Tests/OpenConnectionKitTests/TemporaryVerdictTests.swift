import PortsTestSupport
import XCTest
@testable import OpenConnectionKit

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
        XCTAssertEqual(r.lifetime?.deadline, clock.now().addingTimeInterval(300))
        XCTAssertEqual(r.destination?.kind, .host)
        XCTAssertEqual(r.destination?.value, "tracker.example.net")
        XCTAssertEqual(r.process?.path, "/usr/bin/curl")
        XCTAssertEqual(r.priority, 1, "a timed verdict beats ordinary rules and blocklist entries")
        XCTAssertNoThrow(try store.configuration.validate())
        XCTAssertEqual(v.active.count, 1)
        XCTAssertEqual(v.active[0].action, .allow)
        XCTAssertEqual(v.active[0].remaining(at: clock.now()), 300)
        clock.advance(by: 120)
        XCTAssertEqual(v.active[0].remaining(at: clock.now()), 180)
        clock.advance(by: 181)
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
        let m = MonitorScreenModel()
        var prefs = AppSettings.Monitor()
        prefs.range = .all
        m.feed.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        let ts = Date(timeIntervalSince1970: 1_800_000_000)
        m.feed.clock = ManualClock(now: ts)
        let t = FakeTraffic()
        m.feed.trafficSource = t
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
