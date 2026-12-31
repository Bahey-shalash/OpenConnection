import DNSResolver
import Foundation
import PolicyWire
import PortsTestSupport
import Testing

@testable import DNSProxyCore

/// `DNSTelemetryCollector`: the window of recorded queries, the cards it reports and the log records it keeps. Time is a `ManualClock`.
struct DNSTelemetryCollectorTests {
    private func event(
        _ clock: ManualClock, outcome: DNSLogOutcome = .answered, endpoint: ResolverEndpoint? = dot, route: DNSRouteInfo? = nil, noRoute: Bool = false,
        secondary: Bool = false, duration: TimeInterval = 0.05, name: String = "a.example", message: String? = nil
    ) -> DNSQueryEvent {
        DNSQueryEvent(
            time: clock.now(), duration: duration, token: Data(repeating: 1, count: 32), name: name, queryType: "A", channel: .datagram, outcome: outcome,
            route: noRoute ? nil : (route ?? DNSRouteInfo(reason: .base, unencrypted: false, primary: dot, secondary: dot2)), endpoint: endpoint,
            usedSecondary: secondary, responseCode: outcome == .answered ? 0 : 2, message: message)
    }
    private func feed(_ collector: DNSTelemetryCollector, _ e: DNSQueryEvent) {
        collector.queryBegan()
        collector.queryEnded(e)
    }

    @Test("the summary and the primary card count the queries of the window")
    func summaryAndPrimaryCardOverTheWindow() throws {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        for _ in 0..<8 { feed(c, event(clock, duration: 0.04)) }
        feed(c, event(clock, outcome: .timeout, message: "resolver timed out"))
        feed(c, event(clock, outcome: .formatError, endpoint: nil, noRoute: true))
        c.queryBegan()
        let report = c.report()
        let s = report.summaryMetrics
        #expect(s.queryCount == 10)
        #expect(s.answeredCount == 8)
        #expect(s.failureCount == 1)
        #expect(s.formatErrorCount == 1)
        #expect(s.runningCount == 1)
        #expect(s.windowSeconds == 120)
        #expect(s.baseRouteCount == 9)
        #expect(s.queriesByProtocol == ["tls": 8])
        #expect(try abs(#require(s.averageResponseTime) - 0.04) <= 1e-9)
        let p = try #require(report.primaryResolverMetrics)
        #expect(p.completionCount == 9)
        #expect(p.successCount == 8)
        #expect(p.failureCount == 1)
        #expect(p.dnsProtocol == .tls)
        #expect(p.serverName == "dns.quad9.net")
        #expect(p.endpoint == "9.9.9.9:853")
        #expect(p.lastError == "resolver timed out")
        #expect(p.lastOutcomeSucceeded == false)
        #expect(p.consecutiveOutcomeCount == 1)
        #expect(try abs(#require(p.averageResponseTime) - 0.04) <= 1e-9)
        #expect(abs((p.maximumResponseTime ?? 0) - 0.04) <= 1e-9)
        #expect(report.secondaryResolverMetrics == nil, "no secondary known or used")
        #expect(report.exceptionResolverMetrics == nil)
    }

    @Test("a failover shows on both cards and streaks count")
    func failoverShowsOnBothCardsAndStreaksCount() {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        for _ in 0..<3 { feed(c, event(clock)) }
        for _ in 0..<2 { feed(c, event(clock, endpoint: dot2, secondary: true)) }
        let r = c.report()
        #expect(r.primaryResolverMetrics?.completionCount == 3)
        #expect(r.primaryResolverMetrics?.secondaryUsageCount == 2, "the primary was passed over twice")
        #expect(r.secondaryResolverMetrics?.completionCount == 2)
        #expect(r.secondaryResolverMetrics?.endpoint == "149.112.112.112:853")
        #expect(r.secondaryResolverMetrics?.secondaryUsageCount == 2)
        #expect(r.primaryResolverMetrics?.consecutiveOutcomeCount == 3)
        #expect(r.secondaryResolverMetrics?.consecutiveOutcomeCount == 2)
        #expect(r.primaryResolverMetrics?.lastOutcomeSucceeded == true)
    }

    @Test("an exception route fills the exception card and a DoH resolver shows its HTTP version")
    func exceptionCardAndDoHTransportDescription() {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        let route = DNSRouteInfo(reason: .exception(domain: "corp.example", profile: nil), unencrypted: true, primary: plainServer, secondary: nil)
        feed(c, event(clock, endpoint: plainServer, route: route))
        feed(c, event(clock, endpoint: doh, route: DNSRouteInfo(reason: .profile("work"), unencrypted: false, primary: doh, secondary: nil)))
        let r = c.report()
        #expect(r.exceptionResolverMetrics?.completionCount == 1)
        #expect(r.exceptionResolverMetrics?.dnsProtocol == .udp)
        #expect(r.exceptionResolverMetrics?.endpoint == "192.168.1.1:53")
        #expect(r.summaryMetrics.exceptionRouteCount == 1)
        #expect(r.summaryMetrics.profileRouteCount == 1)
        #expect(r.primaryResolverMetrics?.transportMetrics?.httpVersion == "HTTP/2")
        #expect(r.primaryResolverMetrics?.endpoint == "https://dns.example/dns-query")
        #expect(r.exceptionResolverMetrics?.transportMetrics?.httpVersion == nil)
    }

    @Test("the window slides but the last error outlives it")
    func windowSlidesButTheLastErrorOutlivesIt() {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        feed(c, event(clock, outcome: .serverFailure, message: "all resolvers failed"))
        feed(c, event(clock))
        clock.advance(by: 100)
        feed(c, event(clock))
        #expect(c.report().summaryMetrics.queryCount == 3)
        clock.advance(by: 30)
        let later = c.report()
        #expect(later.summaryMetrics.queryCount == 1, "the first two are older than two minutes")
        #expect(later.primaryResolverMetrics?.failureCount == 0)
        #expect(later.primaryResolverMetrics?.lastError == "all resolvers failed")
        #expect(later.primaryResolverMetrics?.lastErrorDate != nil)
        clock.advance(by: 500)
        let empty = c.report()
        #expect(empty.summaryMetrics.queryCount == 0)
        #expect(empty.summaryMetrics.averageResponseTime == nil)
        #expect(empty.primaryResolverMetrics?.completionCount == 0, "the card stays while the endpoint is known")
    }

    @Test("configured endpoints show before the first query and aborts are not failures")
    func configuredEndpointsShowBeforeTheFirstQueryAndAbortsAreNotFailures() {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        #expect(c.report().primaryResolverMetrics == nil)
        c.setConfigured(primary: dot, secondary: dot2)
        var r = c.report()
        #expect(r.primaryResolverMetrics?.endpoint == "9.9.9.9:853")
        #expect(r.secondaryResolverMetrics?.endpoint == "149.112.112.112:853")
        #expect(r.primaryResolverMetrics?.completionCount == 0)
        feed(c, event(clock, outcome: .cancelled, message: "cancelled"))
        r = c.report()
        #expect(r.summaryMetrics.abortionCount == 1)
        #expect(r.primaryResolverMetrics?.abortionCount == 1)
        #expect(r.primaryResolverMetrics?.failureCount == 0)
        #expect(r.primaryResolverMetrics?.lastError == nil)
    }

    @Test("the storage is bounded")
    func storageIsBounded() {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        c.setLoggingActive(true)
        for i in 0..<(DNSTelemetryCollector.recordLimit + 500) { feed(c, event(clock, name: "h\(i).example")) }
        #expect(c.report().summaryMetrics.queryCount == DNSTelemetryCollector.recordLimit)
        #expect(c.pendingCount == DNSTelemetryCollector.pendingLimit)
        #expect(c.droppedLogRecords > 0)
        let first = c.takeLogRecords(limit: 3)
        #expect(first.count == 3)
        #expect(
            first.last?.name == "h\(DNSTelemetryCollector.recordLimit + 500 - DNSTelemetryCollector.pendingLimit + 2).example",
            "the oldest were dropped, the newest kept")
    }

    @Test("log records are kept only while logging is active")
    func logRecordsAreKeptOnlyWhileLoggingIsActive() {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        feed(c, event(clock))
        #expect(c.pendingCount == 0)
        c.setLoggingActive(true)
        feed(c, event(clock, outcome: .timeout, name: "t.example", message: "resolver timed out"))
        let record = c.takeLogRecords().first
        #expect(record?.name == "t.example")
        #expect(record?.outcome == .timeout)
        #expect(record?.resolver == "9.9.9.9:853")
        #expect(record?.dnsProtocol == .tls)
        #expect(record?.resolverRole == .primary)
        #expect(record?.route == .base)
        #expect(record?.channel == .udp)
        #expect(record?.appAuditToken == Data(repeating: 1, count: 32))
        #expect(abs((record?.latencyMilliseconds ?? 0) - 50) <= 1e-6)
        feed(c, event(clock))
        c.setLoggingActive(false)
        #expect(c.pendingCount == 0, "switching logging off discards what was buffered")
    }

    @Test("the summary reports zero blocked when nothing was blocked")
    func summaryReportsZeroBlockedWhenNothingWasBlocked() {
        let collector = DNSTelemetryCollector()
        #expect(collector.report().summaryMetrics.blockedCount == 0)
    }

    /// Nobody asks for a report while nobody looks, and a report was what forgot old queries.
    @Test("old queries are forgotten without a report")
    func oldQueriesAreForgottenWithoutAReport() {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        for _ in 0..<1_000 {
            feed(c, event(clock))
            clock.advance(by: 1)
        }
        #expect(c.keptCount <= 2 * DNSTelemetryCollector.windowSeconds + 1)
        #expect(c.report().summaryMetrics.queryCount == 120)
    }

    /// They ended in what is the future now, so they stayed until the clock had caught up.
    @Test("queries from before the clock was set back do not stay in the window")
    func queriesFromBeforeTheClockWasSetBackDoNotStay() {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        for _ in 0..<50 { feed(c, event(clock)) }
        clock.setWallClock(to: clock.now().addingTimeInterval(-3_600))
        for _ in 0..<1_000 {
            feed(c, event(clock))
            clock.advance(by: 1)
        }
        #expect(c.keptCount <= 2 * DNSTelemetryCollector.windowSeconds + 1)
        #expect(c.report().summaryMetrics.queryCount == 120)
    }
}
