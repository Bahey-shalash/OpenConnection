import XCTest
import Clocks
import Foundation
import PolicyCore
import PortsTestSupport
import PolicyService
import ProcessIdentityBoundary
import DNSResolver
@testable import DNSProxyCore
@testable import FilterPlatform
import PolicyWire

private let dot = try! ResolverEndpoint(kind: .tls, host: "9.9.9.9", serverName: "dns.quad9.net")
private let dot2 = try! ResolverEndpoint(kind: .tls, host: "149.112.112.112", serverName: "dns.quad9.net")
private let doh = try! ResolverEndpoint(kind: .https, host: "dns.example", url: URL(string: "https://dns.example/dns-query")!)
private let plainServer = try! ResolverEndpoint(kind: .udp, host: "192.168.1.1")

/// Captures every event the handler produces.
private final class EventLog: DNSTelemetryRecording, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [DNSQueryEvent] = []
    private(set) var began = 0
    func queryBegan() { lock.withLock { began += 1 } }
    func queryEnded(_ event: DNSQueryEvent) { lock.withLock { items.append(event) } }
    var events: [DNSQueryEvent] { lock.withLock { items } }
}

final class DNSHandlerTelemetryTests: XCTestCase {
    private func handler(_ upstream: any DNSUpstream, _ log: EventLog, clock: any WallClock = SystemClock()) -> DNSQueryHandler {
        DNSQueryHandler(upstream: upstream, telemetry: log, clock: clock)
    }
    private let token = Data(repeating: 7, count: 32)

    func testAnsweredQueryCarriesNameTypeResolverAnswerAndTiming() async throws {
        let log = EventLog()
        let clock = ManualClock()
        let upstream = ScriptedUpstream { query in
            try await clock.sleep(for: 0.02)
            return DNS.response(to: query, answers: [DNS.cname("www.example.com", "cdn.example.net"), DNS.a("cdn.example.net", 1), DNS.a("cdn.example.net", 2)])
        }
        let h = handler(upstream, log, clock: clock)
        let started = clock.now()
        let query = Task { await h.handle(DNS.query("WWW.Example.com", type: 1), channel: .datagram, appAuditToken: self.token) }
        await clock.waitForSleepers(1)
        clock.advance(by: 0.02)
        let reply = await query.value
        XCTAssertNotNil(reply)
        let event = try XCTUnwrap(log.events.first)
        XCTAssertEqual(log.began, 1)
        XCTAssertEqual(event.name, "www.example.com", "the wire parser folds case")
        XCTAssertEqual(event.queryType, "A")
        XCTAssertEqual(event.outcome, .answered)
        XCTAssertEqual(event.token, token)
        XCTAssertEqual(event.channel, .datagram)
        XCTAssertEqual(event.endpoint, testResolver)
        XCTAssertEqual(event.responseCode, 0)
        XCTAssertEqual(event.answerSummary, "CNAME cdn.example.net, A 192.0.2.1, A 192.0.2.2")
        XCTAssertEqual(event.message, "NOERROR, 3 answers")
        XCTAssertEqual(event.duration, 0.02, accuracy: 1e-9, "the time the resolver took on the handler's clock")
        XCTAssertEqual(event.time, started, "stamped with the handler's clock")
    }

    func testNXDOMAINAndRecordTypes() async throws {
        let log = EventLog()
        let upstream = ScriptedUpstream { query in DNS.response(to: query, answers: [], rcode: 3) }
        let h = handler(upstream, log)
        _ = await h.handle(DNS.query("nothing.example", type: 28), channel: .stream, appAuditToken: nil)
        _ = await h.handle(DNS.query("svc.example", type: 65), channel: .stream, appAuditToken: nil)
        _ = await h.handle(DNS.query("odd.example", type: 999), channel: .stream, appAuditToken: nil)
        XCTAssertEqual(log.events.map(\.queryType), ["AAAA", "HTTPS", "TYPE999"])
        XCTAssertEqual(log.events[0].outcome, .answered)
        XCTAssertEqual(log.events[0].responseCode, 3)
        XCTAssertEqual(log.events[0].message, "NXDOMAIN")
        XCTAssertNil(log.events[0].answerSummary)
        XCTAssertEqual(log.events[0].channel, .stream)
    }

    func testFailuresAreClassifiedWithoutSystemErrorText() async throws {
        let log = EventLog()
        func run(_ error: any Error) async {
            _ = await handler(ScriptedUpstream { _ in throw error }, log).handle(DNS.query("x.example"), channel: .datagram, appAuditToken: nil)
        }
        await run(ResolverError.timeout)
        await run(ResolverError.transport("connection refused to 10.1.2.3 by user bob"))
        await run(ResolverError.responseMismatch)
        await run(ResolverError.pinMismatch)
        await run(ResolverError.httpStatus(503))
        await run(DNSRoutingError.noSystemResolver)
        await run(NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "secret details"]))
        XCTAssertEqual(log.events.map(\.outcome), [.timeout, .serverFailure, .serverFailure, .serverFailure, .serverFailure, .noResolver, .serverFailure])
        XCTAssertEqual(
            log.events.map { $0.message ?? "" },
            [
                "resolver timed out", "resolver unreachable", "invalid answer from the resolver", "resolver authentication failed", "HTTP status 503",
                "no system resolver available", "resolver failure"
            ])
        for event in log.events {
            XCTAssertEqual(event.responseCode, 2, "the client got SERVFAIL")
            XCTAssertFalse((event.message ?? "").contains("secret"))
            XCTAssertFalse((event.message ?? "").contains("bob"))
        }
    }

    func testMalformedUnsupportedAndDroppedQueriesAreAllRecorded() async throws {
        let log = EventLog()
        let h = handler(ScriptedUpstream.answering(), log)
        _ = await h.handle(Data([1, 2, 3]), channel: .datagram, appAuditToken: nil)  // too short
        _ = await h.handle(DNS.response(to: DNS.query("r.example"), answers: []), channel: .datagram, appAuditToken: nil)  // a response, not a query
        _ = await h.handle(DNS.query("axfr.example", type: 252), channel: .stream, appAuditToken: nil)  // refused
        _ = await h.handle(DNS.query("op.example", flags: 0x2800), channel: .stream, appAuditToken: nil)  // opcode 5
        _ = await h.handle(Data(DNS.query("garbage.example").prefix(20)), channel: .datagram, appAuditToken: nil)  // cut inside the question
        XCTAssertEqual(log.events.map(\.outcome), [.dropped, .dropped, .refused, .notImplemented, .formatError])
        XCTAssertEqual(log.events[2].name, "axfr.example")
        XCTAssertEqual(log.events[2].queryType, "TYPE252")
        XCTAssertEqual(log.events[3].responseCode, 4)
        XCTAssertEqual(log.events[0].name, "(unparsed)")
        XCTAssertEqual(log.began, 5)
        XCTAssertEqual(log.events.map { DNSTelemetryCollector.role(of: $0) }, [DNSResolverRole](repeating: .none, count: 5), "no resolver was involved")
    }

    func testTruncationStubIsOutcomeTruncated() async throws {
        let log = EventLog()
        let big = ScriptedUpstream { query in DNS.response(to: query, answers: (0..<60).map { DNS.a("big.example", UInt8($0)) }) }
        let reply = await handler(big, log).handle(DNS.query("big.example"), channel: .datagram, appAuditToken: nil)
        XCTAssertNotNil(reply)
        XCTAssertEqual(log.events.first?.outcome, .truncated)
        XCTAssertTrue(log.events.first?.message?.hasPrefix("truncated") ?? false)
    }

    func testCancellationIsRecordedAsAbortedAndDoesNotCountAsAFailure() async throws {
        let log = EventLog()
        let clock = ManualClock()
        let slow = ScriptedUpstream { _ in
            try await clock.sleep(for: 5)
            return Data()
        }
        let h = handler(slow, log, clock: clock)
        let task = Task { await h.handle(DNS.query("slow.example"), channel: .datagram, appAuditToken: nil) }
        await clock.waitForSleepers(1)
        task.cancel()
        let reply = await task.value
        XCTAssertNil(reply)
        XCTAssertEqual(log.events.first?.outcome, .cancelled)
        XCTAssertEqual(log.began, 1)
    }

    func testNamesCannotForgeLogLines() async throws {
        let log = EventLog()
        let query = Data(
            DNS.u16(1) + DNS.u16(0x0100) + DNS.u16(1) + DNS.u16(0) + DNS.u16(0) + DNS.u16(0) + [5] + Array("a\nb\u{1b}c".utf8.prefix(5)) + [0] + DNS.u16(1)
                + DNS.u16(1))
        _ = await handler(ScriptedUpstream.answering(), log).handle(query, channel: .datagram, appAuditToken: nil)
        let name = try XCTUnwrap(log.events.first?.name)
        XCTAssertFalse(name.contains("\n"))
        XCTAssertFalse(name.unicodeScalars.contains { $0.value < 32 })
        XCTAssertTrue(name.contains("\\010"), name)
    }

    // MARK: routes

    private struct FailingUpstream: DNSUpstream {
        let error: any Error
        func resolve(_ query: Data) async throws -> DNSUpstreamAnswer { throw error }
    }
    private struct AnsweringFactoryUpstream: DNSUpstream {
        let primary: ResolverEndpoint, secondary: ResolverEndpoint?, failover: Flag?, fail: (any Error)?
        var viaSecondary: Bool { failover?.value ?? false }
        func resolve(_ query: Data) async throws -> DNSUpstreamAnswer {
            if let fail { throw fail }
            return DNSUpstreamAnswer(
                response: DNS.response(to: query, answers: [DNS.a(DNSNameFixture.firstQuestionName(query), 5)]),
                endpoint: viaSecondary ? (secondary ?? primary) : primary, usedSecondary: viaSecondary)
        }
    }

    func testRoutesDecideTheCardAndFailuresKeepTheirRoute() async throws {
        let log = EventLog()
        let table = DNSRoutingTable(
            base: .encrypted(primary: dot, secondary: dot2),
            exceptions: [try DNSExceptionRule(domain: "corp.example"), try DNSExceptionRule(domain: "lab.example", server: "192.0.2.53")],
            profiles: ["travel": .encryptionOff])
        let failover = Flag()
        let router = DNSRoutedUpstream(table: table, activeProfile: nil, systemResolvers: nil) { primary, secondary in
            AnsweringFactoryUpstream(primary: primary, secondary: secondary, failover: primary == dot ? failover : nil, fail: nil)
        }
        let h = DNSQueryHandler(upstream: router, telemetry: log)
        _ = await h.handle(DNS.query("www.example.com"), channel: .datagram, appAuditToken: nil)  // base
        failover.value = true
        _ = await h.handle(DNS.query("www.example.org"), channel: .datagram, appAuditToken: nil)  // base, secondary answered
        failover.value = false
        _ = await h.handle(DNS.query("box.lab.example"), channel: .datagram, appAuditToken: nil)  // exception server
        _ = await h.handle(DNS.query("intranet.corp.example"), channel: .datagram, appAuditToken: nil)  // exception, system resolvers missing
        router.setActiveProfile("travel")
        router.setSystemResolvers((plainServer, nil))
        _ = await h.handle(DNS.query("anything.example"), channel: .datagram, appAuditToken: nil)  // profile, encryption off
        let events = log.events
        XCTAssertEqual(events.map { DNSTelemetryCollector.role(of: $0) }, [.primary, .secondary, .exception, .exception, .exception])
        XCTAssertEqual(events.map(\.outcome), [.answered, .answered, .answered, .noResolver, .answered])
        XCTAssertEqual(events[1].usedSecondary, true)
        XCTAssertEqual(events.map { DNSTelemetryCollector.route($0.route?.reason) }, [.base, .base, .exception, .exception, .profile])
        XCTAssertEqual(events[0].route?.primary, dot)
        XCTAssertEqual(events[0].route?.unencrypted, false)
        XCTAssertEqual(events[2].endpoint?.host, "192.0.2.53")
        XCTAssertNil(events[3].route?.primary, "the system resolver was missing")
        XCTAssertEqual(events[3].route?.unencrypted, true)
        XCTAssertEqual(events[4].route?.primary, plainServer)
    }

    func testFailureThroughTheRouterRecordsTheConfiguredResolver() async throws {
        let log = EventLog()
        let router = DNSRoutedUpstream(table: DNSRoutingTable(base: .encrypted(primary: doh, secondary: nil)), activeProfile: nil, systemResolvers: nil) {
            primary, secondary in
            AnsweringFactoryUpstream(primary: primary, secondary: secondary, failover: nil, fail: ResolverError.timeout)
        }
        _ = await DNSQueryHandler(upstream: router, telemetry: log).handle(DNS.query("slow.example"), channel: .datagram, appAuditToken: nil)
        let event = try XCTUnwrap(log.events.first)
        XCTAssertEqual(event.outcome, .timeout)
        XCTAssertEqual(event.endpoint, doh)
        XCTAssertEqual(DNSTelemetryCollector.role(of: event), .primary)
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var state = false
    var value: Bool {
        get { lock.withLock { state } }
        set { lock.withLock { state = newValue } }
    }
}

final class DNSCollectorTests: XCTestCase {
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

    func testSummaryAndPrimaryCardOverTheWindow() {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        for _ in 0..<8 { feed(c, event(clock, duration: 0.04)) }
        feed(c, event(clock, outcome: .timeout, message: "resolver timed out"))
        feed(c, event(clock, outcome: .formatError, endpoint: nil, noRoute: true))
        c.queryBegan()
        let report = c.report()
        let s = report.summaryMetrics
        XCTAssertEqual(s.queryCount, 10)
        XCTAssertEqual(s.answeredCount, 8)
        XCTAssertEqual(s.failureCount, 1)
        XCTAssertEqual(s.formatErrorCount, 1)
        XCTAssertEqual(s.runningCount, 1)
        XCTAssertEqual(s.windowSeconds, 120)
        XCTAssertEqual(s.baseRouteCount, 9)
        XCTAssertEqual(s.queriesByProtocol, ["tls": 8])
        XCTAssertEqual(try XCTUnwrap(s.averageResponseTime), 0.04, accuracy: 1e-9)
        let p = try! XCTUnwrap(report.primaryResolverMetrics)
        XCTAssertEqual(p.completionCount, 9)
        XCTAssertEqual(p.successCount, 8)
        XCTAssertEqual(p.failureCount, 1)
        XCTAssertEqual(p.dnsProtocol, .tls)
        XCTAssertEqual(p.serverName, "dns.quad9.net")
        XCTAssertEqual(p.endpoint, "9.9.9.9:853")
        XCTAssertEqual(p.lastError, "resolver timed out")
        XCTAssertEqual(p.lastOutcomeSucceeded, false)
        XCTAssertEqual(p.consecutiveOutcomeCount, 1)
        XCTAssertEqual(try XCTUnwrap(p.averageResponseTime), 0.04, accuracy: 1e-9)
        XCTAssertEqual(p.maximumResponseTime ?? 0, 0.04, accuracy: 1e-9)
        XCTAssertNil(report.secondaryResolverMetrics, "no secondary known or used")
        XCTAssertNil(report.exceptionResolverMetrics)
    }

    func testFailoverShowsOnBothCardsAndStreaksCount() {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        for _ in 0..<3 { feed(c, event(clock)) }
        for _ in 0..<2 { feed(c, event(clock, endpoint: dot2, secondary: true)) }
        let r = c.report()
        XCTAssertEqual(r.primaryResolverMetrics?.completionCount, 3)
        XCTAssertEqual(r.primaryResolverMetrics?.secondaryUsageCount, 2, "the primary was passed over twice")
        XCTAssertEqual(r.secondaryResolverMetrics?.completionCount, 2)
        XCTAssertEqual(r.secondaryResolverMetrics?.endpoint, "149.112.112.112:853")
        XCTAssertEqual(r.secondaryResolverMetrics?.secondaryUsageCount, 2)
        XCTAssertEqual(r.primaryResolverMetrics?.consecutiveOutcomeCount, 3)
        XCTAssertEqual(r.secondaryResolverMetrics?.consecutiveOutcomeCount, 2)
        XCTAssertEqual(r.primaryResolverMetrics?.lastOutcomeSucceeded, true)
    }

    func testExceptionCardAndDoHTransportDescription() {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        let route = DNSRouteInfo(reason: .exception(domain: "corp.example", profile: nil), unencrypted: true, primary: plainServer, secondary: nil)
        feed(c, event(clock, endpoint: plainServer, route: route))
        feed(c, event(clock, endpoint: doh, route: DNSRouteInfo(reason: .profile("work"), unencrypted: false, primary: doh, secondary: nil)))
        let r = c.report()
        XCTAssertEqual(r.exceptionResolverMetrics?.completionCount, 1)
        XCTAssertEqual(r.exceptionResolverMetrics?.dnsProtocol, .udp)
        XCTAssertEqual(r.exceptionResolverMetrics?.endpoint, "192.168.1.1:53")
        XCTAssertEqual(r.summaryMetrics.exceptionRouteCount, 1)
        XCTAssertEqual(r.summaryMetrics.profileRouteCount, 1)
        XCTAssertEqual(r.primaryResolverMetrics?.transportMetrics?.httpVersion, "HTTP/2")
        XCTAssertEqual(r.primaryResolverMetrics?.endpoint, "https://dns.example/dns-query")
        XCTAssertNil(r.exceptionResolverMetrics?.transportMetrics?.httpVersion)
    }

    func testWindowSlidesButTheLastErrorOutlivesIt() {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        feed(c, event(clock, outcome: .serverFailure, message: "all resolvers failed"))
        feed(c, event(clock))
        clock.advance(by: 100)
        feed(c, event(clock))
        XCTAssertEqual(c.report().summaryMetrics.queryCount, 3)
        clock.advance(by: 30)
        let later = c.report()
        XCTAssertEqual(later.summaryMetrics.queryCount, 1, "the first two are older than two minutes")
        XCTAssertEqual(later.primaryResolverMetrics?.failureCount, 0)
        XCTAssertEqual(later.primaryResolverMetrics?.lastError, "all resolvers failed")
        XCTAssertNotNil(later.primaryResolverMetrics?.lastErrorDate)
        clock.advance(by: 500)
        let empty = c.report()
        XCTAssertEqual(empty.summaryMetrics.queryCount, 0)
        XCTAssertNil(empty.summaryMetrics.averageResponseTime)
        XCTAssertEqual(empty.primaryResolverMetrics?.completionCount, 0, "the card stays while the endpoint is known")
    }

    func testConfiguredEndpointsShowBeforeTheFirstQueryAndAbortsAreNotFailures() {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        XCTAssertNil(c.report().primaryResolverMetrics)
        c.setConfigured(primary: dot, secondary: dot2)
        var r = c.report()
        XCTAssertEqual(r.primaryResolverMetrics?.endpoint, "9.9.9.9:853")
        XCTAssertEqual(r.secondaryResolverMetrics?.endpoint, "149.112.112.112:853")
        XCTAssertEqual(r.primaryResolverMetrics?.completionCount, 0)
        feed(c, event(clock, outcome: .cancelled, message: "cancelled"))
        r = c.report()
        XCTAssertEqual(r.summaryMetrics.abortionCount, 1)
        XCTAssertEqual(r.primaryResolverMetrics?.abortionCount, 1)
        XCTAssertEqual(r.primaryResolverMetrics?.failureCount, 0)
        XCTAssertNil(r.primaryResolverMetrics?.lastError)
    }

    func testStorageIsBounded() {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        c.setLoggingActive(true)
        for i in 0..<(DNSTelemetryCollector.recordLimit + 500) { feed(c, event(clock, name: "h\(i).example")) }
        XCTAssertEqual(c.report().summaryMetrics.queryCount, DNSTelemetryCollector.recordLimit)
        XCTAssertEqual(c.pendingCount, DNSTelemetryCollector.pendingLimit)
        XCTAssertGreaterThan(c.droppedLogRecords, 0)
        let first = c.takeLogRecords(limit: 3)
        XCTAssertEqual(first.count, 3)
        XCTAssertEqual(
            first.last?.name, "h\(DNSTelemetryCollector.recordLimit + 500 - DNSTelemetryCollector.pendingLimit + 2).example",
            "the oldest were dropped, the newest kept")
    }

    func testLogRecordsAreKeptOnlyWhileLoggingIsActive() {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        feed(c, event(clock))
        XCTAssertEqual(c.pendingCount, 0)
        c.setLoggingActive(true)
        feed(c, event(clock, outcome: .timeout, name: "t.example", message: "resolver timed out"))
        let record = c.takeLogRecords().first
        XCTAssertEqual(record?.name, "t.example")
        XCTAssertEqual(record?.outcome, .timeout)
        XCTAssertEqual(record?.resolver, "9.9.9.9:853")
        XCTAssertEqual(record?.dnsProtocol, .tls)
        XCTAssertEqual(record?.resolverRole, .primary)
        XCTAssertEqual(record?.route, .base)
        XCTAssertEqual(record?.channel, .udp)
        XCTAssertEqual(record?.appAuditToken, Data(repeating: 1, count: 32))
        XCTAssertEqual(record?.latencyMilliseconds ?? 0, 50, accuracy: 1e-6)
        feed(c, event(clock))
        c.setLoggingActive(false)
        XCTAssertEqual(c.pendingCount, 0, "switching logging off discards what was buffered")
    }
}

final class DNSReporterTests: XCTestCase {
    private final class FakeSink: DNSTelemetrySink, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var metrics: [DNSMetricsReport] = []
        private(set) var batches: [DNSLogBatch] = []
        var loggingActive = true
        var reachable = true
        /// How many metric reports have arrived; safe to read while the reporter's loop is running.
        var metricsCount: Int { lock.withLock { metrics.count } }
        func sendMetrics(_ report: DNSMetricsReport) async -> DNSTelemetryAck? {
            lock.withLock {
                metrics.append(report)
                return reachable ? DNSTelemetryAck(loggingActive: loggingActive, accepted: 0) : nil
            }
        }
        func sendLogEntries(_ batch: DNSLogBatch) async -> DNSTelemetryAck? {
            lock.withLock {
                batches.append(batch)
                return reachable ? DNSTelemetryAck(loggingActive: loggingActive, accepted: batch.entries.count) : nil
            }
        }
    }
    private func feed(_ c: DNSTelemetryCollector, count: Int) {
        for i in 0..<count {
            c.queryBegan()
            c.queryEnded(
                DNSQueryEvent(
                    time: testObservedAt, duration: 0.01, token: nil, name: "n\(i).example", queryType: "A", channel: .datagram, outcome: .answered,
                    route: DNSRouteInfo(reason: .base, unencrypted: false, primary: dot, secondary: nil), endpoint: dot))
        }
    }

    func testTickSendsMetricsAndAdoptsTheServicesLoggingSwitch() async {
        let c = DNSTelemetryCollector()
        let sink = FakeSink()
        let r = DNSTelemetryReporter(collector: c, sink: sink)
        sink.loggingActive = false
        feed(c, count: 3)
        var sent = await r.tick()
        XCTAssertEqual(sent, 0)
        XCTAssertEqual(sink.metrics.count, 1)
        XCTAssertEqual(sink.metrics[0].summaryMetrics.queryCount, 3)
        XCTAssertFalse(c.loggingActive)
        XCTAssertTrue(sink.batches.isEmpty)
        sink.loggingActive = true
        sent = await r.tick()
        XCTAssertTrue(c.loggingActive, "the service said somebody is watching")
        feed(c, count: 5)
        sent = await r.tick()
        XCTAssertEqual(sent, 5)
        XCTAssertEqual(sink.batches.count, 1)
        XCTAssertEqual(sink.batches[0].entries.map(\.name), (0..<5).map { "n\($0).example" })
        sink.loggingActive = false
        feed(c, count: 2)
        sent = await r.tick()
        XCTAssertEqual(sent, 0)
        XCTAssertFalse(c.loggingActive)
        XCTAssertEqual(c.pendingCount, 0)
    }

    func testLargeBacklogIsSplitAndAnUnreachableServiceDropsInsteadOfReplaying() async {
        let c = DNSTelemetryCollector()
        let sink = FakeSink()
        let r = DNSTelemetryReporter(collector: c, sink: sink)
        _ = await r.tick()
        c.setLoggingActive(true)
        feed(c, count: 400)
        let sent = await r.tick()
        XCTAssertEqual(sent, 400)
        XCTAssertEqual(sink.batches.map(\.entries.count), [256, 144])
        sink.reachable = false
        feed(c, count: 10)
        let none = await r.tick()
        XCTAssertEqual(none, 0)
        XCTAssertTrue(c.loggingActive, "an unreachable service leaves the last switch as it was")
        XCTAssertEqual(c.pendingCount, 0, "the failed batch is dropped, not replayed later")
        sink.reachable = true
        let again = await r.tick()
        XCTAssertEqual(again, 0)
    }

    func testPeriodicReportingStartsAndStops() async throws {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        let sink = FakeSink()
        let r = DNSTelemetryReporter(collector: c, sink: sink, interval: 0.05, clock: clock)
        r.start()
        r.start()
        // One report at the start and one for each interval that passes; a second `start` adds no second loop.
        for round in 1...5 {
            await until("report \(round)") { sink.metricsCount == round }
            await clock.waitForSleepers(1)
            XCTAssertEqual(clock.sleeperCount, 1)
            clock.advance(by: 0.05)
        }
        await until("report 6") { sink.metricsCount == 6 }
        r.stop()
        await until("the loop ends") { clock.sleeperCount == 0 }
        clock.advance(by: 1)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(sink.metricsCount, 6, "no report after stop")
    }
}

/// The real code-pinned XPC path from the proxy's sink into the service's telemetry hub.
final class DNSTelemetryXPCTests: XCTestCase {
    private struct Rig {
        let token: Data
        let pin: PeerCodePin
        let hub: DNSTelemetryHub
        let listener: AuthenticatedProviderListener
        let path: String
    }
    private func rig() throws -> Rig {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(identity.codeDirectoryHash))
        let hub = DNSTelemetryHub()
        let listener = AuthenticatedProviderListener(
            listener: .anonymous(), pin: pin, coordinator: try PolicyCoordinator(policy: Policy(rules: [])),
            dns: DNSAttributionService(cache: try DNSHostnameCache(), networkID: "t"), dnsTelemetry: hub)
        listener.activate()
        return Rig(token: token, pin: pin, hub: hub, listener: listener, path: identity.executablePath ?? "")
    }

    func testCollectorReporterAndSinkFeedTheServiceHub() async throws {
        let rig = try rig()
        defer { rig.listener.invalidate() }
        let sink = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: rig.pin, requestTimeout: 2)
        defer { sink.invalidate() }
        let collector = DNSTelemetryCollector()
        collector.setConfigured(primary: dot, secondary: dot2)
        let router = DNSRoutedUpstream(table: DNSRoutingTable(base: .encrypted(primary: dot, secondary: dot2)), activeProfile: nil, systemResolvers: nil) {
            primary, secondary in
            AnsweringUpstream(primary: primary)
        }
        let handler = DNSQueryHandler(upstream: router, telemetry: collector)
        let reporter = DNSTelemetryReporter(collector: collector, sink: sink)

        // Nobody watches yet: metrics arrive, log records are not produced.
        _ = await handler.handle(DNS.query("before.example"), channel: .datagram, appAuditToken: rig.token)
        _ = await reporter.tick()
        let snapshot = rig.hub.metricsSnapshot()
        XCTAssertEqual(snapshot.report?.summaryMetrics.queryCount, 1)
        XCTAssertEqual(snapshot.report?.primaryResolverMetrics?.endpoint, "9.9.9.9:853")
        XCTAssertEqual(rig.hub.entryCount, 0)
        XCTAssertFalse(collector.loggingActive)

        // A client asks for the log: the next tick learns about it, later queries are logged and reach the hub with the process resolved by the service.
        _ = try rig.hub.query(DNSLogFilter(), limit: 1, viewer: geteuid(), includeOthers: false)
        _ = await reporter.tick()
        XCTAssertTrue(collector.loggingActive)
        _ = await handler.handle(DNS.query("during.example", type: 28), channel: .stream, appAuditToken: rig.token)
        let sent = await reporter.tick()
        XCTAssertEqual(sent, 1)
        let result = try rig.hub.query(DNSLogFilter(), limit: 10, viewer: geteuid(), includeOthers: false)
        let entry = try XCTUnwrap(result.entries.first)
        XCTAssertEqual(result.entries.count, 1)
        XCTAssertEqual(entry.name, "during.example")
        XCTAssertEqual(entry.queryType, "AAAA")
        XCTAssertEqual(entry.outcome, .answered)
        XCTAssertEqual(entry.resolver, "9.9.9.9:853")
        XCTAssertEqual(entry.process, rig.path)
        XCTAssertEqual(entry.userID, geteuid())
        XCTAssertEqual(entry.channel, .tcp)
        XCTAssertEqual(entry.route, .base)
        XCTAssertEqual(entry.answerSummary, "A 192.0.2.5")
    }

    func testWrongPinOrDeadServiceReturnsNilWithoutHangingTheProxy() async throws {
        let rig = try rig()
        let wrong = try PeerCodePin.codeDirectoryHash(Data(repeating: 0x42, count: 20))
        let bad = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: wrong, requestTimeout: 1)
        defer { bad.invalidate() }
        let ack = await bad.sendMetrics(DNSMetricsReport(summaryMetrics: DNSSummaryMetrics(creationDate: testObservedAt)))
        XCTAssertNil(ack)
        XCTAssertNil(rig.hub.metricsSnapshot().report)
        let endpoint = rig.listener.listener.endpoint
        rig.listener.invalidate()
        let dead = XPCDNSObservationSink(endpoint: endpoint, daemonPin: rig.pin, requestTimeout: 0.3, retryInterval: 30)
        defer { dead.invalidate() }
        let started = Date()
        let none = await dead.sendLogEntries(DNSLogBatch(entries: []))
        XCTAssertNil(none)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }
}

private struct AnsweringUpstream: DNSUpstream {
    let primary: ResolverEndpoint
    func resolve(_ query: Data) async throws -> DNSUpstreamAnswer {
        DNSUpstreamAnswer(response: DNS.response(to: query, answers: [DNS.a(DNSNameFixture.firstQuestionName(query), 5)]), endpoint: primary)
    }
}
