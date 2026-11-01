import PortsTestSupport
import XCTest
@testable import OpenConnectionKit

/// The menu bar item as in the reference: per-second rates from the newest bucket, and level cells on a log scale.
@MainActor final class MenuBarRatesTests: XCTestCase {
    func testRatesAreBytesPerSecondOfTheNewestBucket() {
        let t = Date(timeIntervalSince1970: 0)
        let points = [ChartPoint(date: t, sent: 0, received: 0), ChartPoint(date: t.addingTimeInterval(10), sent: 1_000, received: 50_000)]
        let r = MenuBarRates.current(points, now: t.addingTimeInterval(25))
        XCTAssertEqual(r.sent, 100)
        XCTAssertEqual(r.received, 5_000)
        XCTAssertEqual(MenuBarRates.current(points, now: t.addingTimeInterval(12)).sent, 0, "while the last bucket fills, the one before is shown")
        XCTAssertEqual(MenuBarRates.current([], now: t).sent, 0)
    }
    func testLevelsRiseLogarithmicallyAndStayInRange() {
        XCTAssertEqual(MenuBarRates.level(0), 0)
        XCTAssertEqual(MenuBarRates.level(99), 0)
        XCTAssertEqual(MenuBarRates.level(100), 1)
        XCTAssertEqual(MenuBarRates.level(10_000_000), 6)
        XCTAssertEqual(MenuBarRates.level(UInt64.max), 6)
        XCTAssertLessThan(MenuBarRates.level(10_000), MenuBarRates.level(1_000_000))
    }
    func testOldSettingsGetTheRatesStyle() throws {
        let decoded = try JSONDecoder().decode(AppSettings.ControlCenter.self, from: Data(#"{"numericRates":false}"#.utf8))
        XCTAssertEqual(decoded.menuBarStyle, .rates)
    }
}

/// DNS blocking (Pi-hole on the Mac) is on unless switched off, and travels to the service as `settings.dns.dnsBlocking`.
final class DNSBlockingSettingTests: XCTestCase {
    func testDNSBlockingDefaultsOnAndIsEncodedUnderDNS() throws {
        XCTAssertTrue(try JSONDecoder().decode(DNSSettings.self, from: Data("{}".utf8)).dnsBlocking)
        var dns = DNSSettings()
        dns.dnsBlocking = false
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(dns)) as? [String: Any]
        XCTAssertEqual(object?["dnsBlocking"] as? Bool, false)
        XCTAssertFalse(try JSONDecoder().decode(DNSSettings.self, from: JSONEncoder().encode(dns)).dnsBlocking)
    }
}

/// 24/7 cost: the background poll fetches connections only every 30 s while no view shows them, and at full rate while one does.
@MainActor final class LightPollingTests: XCTestCase {
    func testBackgroundPollsStayLightUntilAViewWatches() async {
        let traffic = FakeTraffic()
        let m = MonitorScreenModel()
        m.feed.trafficSource = traffic
        let clock = ManualClock(now: Date(timeIntervalSince1970: 1_000_000))
        m.feed.clock = clock
        await m.refresh(background: true)
        XCTAssertNotNil(traffic.lastQuery, "the first poll is full")
        traffic.lastQuery = nil
        clock.advance(by: 5)
        await m.refresh(background: true)
        XCTAssertNil(traffic.lastQuery, "while nothing watches, a poll inside 30 s skips the connection list")
        clock.advance(by: 30)
        await m.refresh(background: true)
        XCTAssertNotNil(traffic.lastQuery, "after 30 s the list is fetched again (destinations log, denied counts)")
        traffic.lastQuery = nil
        m.feed.watch()
        clock.advance(by: 1)
        await m.refresh(background: true)
        XCTAssertNotNil(traffic.lastQuery, "a watching view gets every poll")
        m.feed.unwatch()
        traffic.lastQuery = nil
        clock.advance(by: 1)
        await m.refresh()
        XCTAssertNotNil(traffic.lastQuery, "an explicit refresh is always full")
    }
}
