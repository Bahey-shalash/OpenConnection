import AppKit
import PortsTestSupport
import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// What the app model wires from the settings and which of its placeholders are still in place.
@MainActor final class AppGraphWiringTests: XCTestCase {
    private struct WorkingTester: DNSLookupTesting {
        func test(domain: String, settings: DNSSettings) async -> DNSTestResult {
            DNSTestResult(domain: domain, ipv4: true, ipv6: true, encrypted: true, message: "ok")
        }
    }
    private struct WorkingFetcher: SubscriptionFetching {
        func fetch(url: URL) async throws -> Data { Data() }
    }

    /// BUG-MDL-09: the shipped build has placeholders for the local DNS test and the local list download. The model says so.
    func testThePlaceholdersAreReported() {
        let placeholders = AppGraph.testing(notifier: RecordingNotifier())
        XCTAssertFalse(placeholders.dnsTest.canRun)
        XCTAssertFalse(placeholders.lists.canDownloadLocally)
        let real = AppGraph.testing(dnsTester: WorkingTester(), fetcher: WorkingFetcher(), notifier: RecordingNotifier())
        XCTAssertTrue(real.dnsTest.canRun)
        XCTAssertTrue(real.lists.canDownloadLocally)
    }

    /// DIP-ARCH-03: the clock the composition root hands to the model is the one every model reads.
    func testOneClockReachesEveryModel() {
        let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_123))
        let model = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        let expected = clock.now()
        XCTAssertEqual(model.clock.now(), expected)
        XCTAssertEqual(model.store.now, expected)
        XCTAssertEqual(model.alerts.context.clock.now(), expected)
        XCTAssertEqual(model.monitor.feed.clock.now(), expected)
        XCTAssertEqual(model.monitor.geo.clock.now(), expected)
        XCTAssertEqual(model.dns.clock.now(), expected)
        clock.advance(by: 5)
        XCTAssertEqual(model.store.now, expected.addingTimeInterval(5))
    }

    /// BUG-MDL-10: the Monitor refreshes at the interval of Settings > Monitor, not on every two-second poll.
    func testTheMonitorRefreshesAtTheConfiguredInterval() async throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        let clock = ManualClock()
        model.monitor.feed.clock = clock
        let traffic = FakeTraffic()
        model.monitor.feed.trafficSource = traffic
        model.monitor.feed.watch()  // a watched monitor refreshes in full, which is what the call count sees
        model.store.settings.monitor.refreshSeconds = 6
        func refreshes() -> Int { traffic.connectionCalls }
        await model.service.onPoll?()
        XCTAssertEqual(refreshes(), 1, "the first poll refreshes")
        for _ in 0..<2 {
            clock.advance(by: 2)
            await model.service.onPoll?()
        }
        XCTAssertEqual(refreshes(), 1, "polls at 2 and 4 seconds are too early for 6 seconds")
        clock.advance(by: 2)
        await model.service.onPoll?()
        XCTAssertEqual(refreshes(), 2)
        model.store.settings.monitor.refreshSeconds = 1
        clock.advance(by: 2)
        await model.service.onPoll?()
        clock.advance(by: 2)
        await model.service.onPoll?()
        XCTAssertEqual(refreshes(), 4, "a short interval refreshes on every poll")
    }
}

/// BUG-MDL-10: "Keep the monitor above other windows" sets the window level of the Monitor window.
final class WindowLevelSetterTests: XCTestCase {
    func testTheSettingChoosesTheWindowLevel() {
        XCTAssertEqual(WindowLevelSetter.level(floating: true), .floating)
        XCTAssertEqual(WindowLevelSetter.level(floating: false), .normal)
    }
}
