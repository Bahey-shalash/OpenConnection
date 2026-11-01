import AppKit
import PortsTestSupport
import PolicyCore
@testable import OpenConnectionKit
import Foundation
import Testing
import SharedTestSupport

/// The composition root: what it wires from the settings and which of its placeholders are still in place.
@MainActor struct AppGraphTests {
    /// A folder for the tests that read or write files, made when asked and removed when the test ends.
    let scratch = ScratchFolder("app-graph")
    private struct WorkingTester: DNSLookupTesting {
        func test(domain: String, settings: DNSSettings) async -> DNSTestResult {
            DNSTestResult(domain: domain, ipv4: true, ipv6: true, encrypted: true, message: "ok")
        }
    }

    private struct WorkingFetcher: SubscriptionFetching {
        func fetch(url: URL) async throws -> Data { Data() }
    }

    /// BUG-MDL-09: the shipped build has placeholders for the local DNS test and the local list download. The model says so.
    @Test("the placeholders for the local DNS test and list download are reported")
    func placeholdersAreReported() {
        let placeholders = AppGraph.testing(notifier: RecordingNotifier())
        #expect(!placeholders.dnsTest.canRun)
        #expect(!placeholders.lists.canDownloadLocally)
        let real = AppGraph.testing(dnsTester: WorkingTester(), fetcher: WorkingFetcher(), notifier: RecordingNotifier())
        #expect(real.dnsTest.canRun)
        #expect(real.lists.canDownloadLocally)
    }

    /// DIP-ARCH-03: the clock the composition root hands to the model is the one every model reads.
    @Test("one clock reaches every model")
    func oneClockReachesEveryModel() {
        let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_123))
        let model = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        let expected = clock.now()
        #expect(model.clock.now() == expected)
        #expect(model.store.now == expected)
        #expect(model.alerts.context.clock.now() == expected)
        #expect(model.monitor.feed.clock.now() == expected)
        #expect(model.monitor.geo.clock.now() == expected)
        #expect(model.dns.clock.now() == expected)
        clock.advance(by: 5)
        #expect(model.store.now == expected.addingTimeInterval(5))
    }

    /// BUG-MDL-10: the Monitor refreshes at the interval of Settings > Monitor, not on every two-second poll.
    @Test("the monitor refreshes at the configured interval")
    func monitorRefreshesAtTheConfiguredInterval() async throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        let clock = ManualClock()
        model.monitor.feed.clock = clock
        let traffic = FakeTraffic()
        model.monitor.feed.trafficSource = traffic
        model.monitor.feed.watch()  // a watched monitor refreshes in full, which is what the call count sees
        model.store.settings.monitor.refreshSeconds = 6
        func refreshes() -> Int { traffic.connectionCalls }
        await model.service.onPoll?()
        #expect(refreshes() == 1, "the first poll refreshes")
        for _ in 0..<2 {
            clock.advance(by: 2)
            await model.service.onPoll?()
        }
        #expect(refreshes() == 1, "polls at 2 and 4 seconds are too early for 6 seconds")
        clock.advance(by: 2)
        await model.service.onPoll?()
        #expect(refreshes() == 2)
        model.store.settings.monitor.refreshSeconds = 1
        clock.advance(by: 2)
        await model.service.onPoll?()
        clock.advance(by: 2)
        await model.service.onPoll?()
        #expect(refreshes() == 4, "a short interval refreshes on every poll")
    }
}
