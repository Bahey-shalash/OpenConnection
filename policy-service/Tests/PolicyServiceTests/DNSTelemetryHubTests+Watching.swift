import Foundation
import PolicyWire
import PolicyWireTestSupport
import PortsTestSupport
import Testing

@testable import PolicyService

/// Who looks at the statistics (`DNSTelemetryHub`): the proxy reports only while somebody does, and is called when somebody begins to.
extension DNSTelemetryHubTests {
    private func watch(_ hub: DNSTelemetryHub, _ interest: DNSSubscription) -> UUID {
        hub.subscribe(principal: AgentPrincipal(userID: 501, sessionID: "s"), interest: interest, othersAllowed: false) { _ in }
    }

    /// Pins R-30: the proxy sent its statistics every two seconds whether or not anybody looked.
    @Test("the proxy is told whether anybody looks, and called once when somebody begins to")
    func watching() async throws {
        let clock = ManualClock()
        let hub = DNSTelemetryHub(clock: clock)
        #expect(await hub.ingestMetrics(WireGoldenFixtures.metricsReport).isWatched == nil, "it cannot call the proxy yet")
        #expect(hub.watchCount == nil)
        hub.follow(ServiceChangeHub())
        #expect(await hub.ingestMetrics(WireGoldenFixtures.metricsReport).isWatched == false)

        let calls = hub.proxyNews.count
        let page = watch(hub, DNSSubscription(metrics: true, log: false))
        #expect(hub.watchCount == 1)
        #expect(hub.proxyNews.count == calls + 1)
        let other = watch(hub, DNSSubscription(metrics: true, log: true))
        #expect(hub.watchCount == 1, "somebody looked already")
        hub.unsubscribe(page)
        #expect(await hub.ingestMetrics(WireGoldenFixtures.metricsReport).isWatched == true)
        hub.unsubscribe(other)
        #expect(await hub.ingestMetrics(WireGoldenFixtures.metricsReport).isWatched == false)

        // A single question counts for a while: 120 s for the log and 30 s for the statistics.
        _ = try hub.query(DNSLogFilter(), limit: 1, viewer: 501, includeOthers: false)
        #expect(hub.watchCount == 2)
        clock.advance(by: 120)
        #expect(await hub.ingestMetrics(WireGoldenFixtures.metricsReport).isWatched == false)
        _ = await hub.freshMetrics()
        #expect(hub.watchCount == 3)
        clock.advance(by: 29)
        #expect(await hub.ingestMetrics(WireGoldenFixtures.metricsReport).isWatched == true)
        clock.advance(by: 1)
        #expect(await hub.ingestMetrics(WireGoldenFixtures.metricsReport).isWatched == false)
    }

    /// The command line asks once. After an hour without anybody looking the last report would be an hour old, and stale.
    @Test("a question after a quiet time waits for the report it calls for, and no longer than a second", .timeLimit(.minutes(1)))
    func aQuestionGetsAFreshReport() async {
        let clock = ManualClock()
        let hub = DNSTelemetryHub(clock: clock)
        hub.follow(ServiceChangeHub())
        #expect(await hub.freshMetrics().report == nil, "no proxy runs, so there is nothing to wait for")

        let proxy = UUID()
        let call = Task { [news = hub.proxyNews, count = hub.proxyNews.count] in await news.wait(past: count, for: proxy) { true } }
        while !hub.proxyNews.isFollowed, !Task.isCancelled { await Task.yield() }
        clock.advance(by: 3_600)
        let question = Task { await hub.freshMetrics() }
        #expect(await call.value, "the proxy is called")
        await clock.waitForSleepers(1)
        _ = await hub.ingestMetrics(WireGoldenFixtures.metricsReport)
        let answer = await question.value
        #expect(answer.receivedAt == clock.now())
        #expect(!answer.stale)

        // A fresh report answers at once. A proxy that does not send one costs a second.
        #expect(await hub.freshMetrics() == answer)
        clock.advance(by: 60)
        let late = Task { await hub.freshMetrics() }
        await clock.waitForNextWake(in: 1)
        clock.advance(by: 1)
        #expect(await late.value.stale)
    }

    @Test("a change of the rules, the settings or the profile is news for the proxy, and nothing else is")
    func news() {
        for kind in ChangeKind.allCases {
            let changes = ServiceChangeHub()
            let hub = DNSTelemetryHub()
            hub.follow(changes)
            changes.publish(kind)
            #expect((hub.proxyNews.count == 1) == [.configuration, .settings, .activeProfile].contains(kind), "\(kind)")
        }
    }
}
