import Clocks
import DNSResolver
import Foundation
import PolicyWire
import PortsTestSupport
import Testing

@testable import DNSProxyCore

/// The events the handler hands to its telemetry recorder: what each outcome carries, and how a route and a failure are classified.
extension DNSQueryHandlerTests {
    private func handler(_ upstream: any DNSUpstream, _ log: EventLog, clock: any WallClock = SystemClock()) -> DNSQueryHandler {
        DNSQueryHandler(upstream: upstream, telemetry: log, clock: clock)
    }

    @Test("an answered query carries its name, type, resolver, answer and timing")
    func answeredQueryCarriesNameTypeResolverAnswerAndTiming() async throws {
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
        #expect(reply != nil)
        let event = try #require(log.events.first)
        #expect(log.began == 1)
        #expect(event.name == "www.example.com", "the wire parser folds case")
        #expect(event.queryType == "A")
        #expect(event.outcome == .answered)
        #expect(event.token == token)
        #expect(event.channel == .datagram)
        #expect(event.endpoint == testResolver)
        #expect(event.responseCode == 0)
        #expect(event.answerSummary == "CNAME cdn.example.net, A 192.0.2.1, A 192.0.2.2")
        #expect(event.message == "NOERROR, 3 answers")
        #expect(abs(event.duration - 0.02) <= 1e-9, "the time the resolver took on the handler's clock")
        #expect(event.time == started, "stamped with the handler's clock")
    }

    @Test("an NXDOMAIN answer and each record type are recorded by name")
    func nxdomainAndEachRecordTypeAreRecordedByName() async throws {
        let log = EventLog()
        let upstream = ScriptedUpstream { query in DNS.response(to: query, answers: [], rcode: 3) }
        let h = handler(upstream, log)
        _ = await h.handle(DNS.query("nothing.example", type: 28), channel: .stream, appAuditToken: nil)
        _ = await h.handle(DNS.query("svc.example", type: 65), channel: .stream, appAuditToken: nil)
        _ = await h.handle(DNS.query("odd.example", type: 999), channel: .stream, appAuditToken: nil)
        #expect(log.events.map(\.queryType) == ["AAAA", "HTTPS", "TYPE999"])
        #expect(log.events[0].outcome == .answered)
        #expect(log.events[0].responseCode == 3)
        #expect(log.events[0].message == "NXDOMAIN")
        #expect(log.events[0].answerSummary == nil)
        #expect(log.events[0].channel == .stream)
    }

    @Test("failures are classified without system error text")
    func failuresAreClassifiedWithoutSystemErrorText() async throws {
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
        #expect(log.events.map(\.outcome) == [.timeout, .serverFailure, .serverFailure, .serverFailure, .serverFailure, .noResolver, .serverFailure])
        #expect(
            log.events.map { $0.message ?? "" } == [
                "resolver timed out", "resolver unreachable", "invalid answer from the resolver", "resolver authentication failed", "HTTP status 503",
                "no system resolver available", "resolver failure"
            ])
        for event in log.events {
            #expect(event.responseCode == 2, "the client got SERVFAIL")
            #expect(!(event.message ?? "").contains("secret"))
            #expect(!(event.message ?? "").contains("bob"))
        }
    }

    @Test("malformed, unsupported and dropped queries are all recorded")
    func malformedUnsupportedAndDroppedQueriesAreAllRecorded() async throws {
        let log = EventLog()
        let h = handler(ScriptedUpstream.answering(), log)
        _ = await h.handle(Data([1, 2, 3]), channel: .datagram, appAuditToken: nil)  // too short
        _ = await h.handle(DNS.response(to: DNS.query("r.example"), answers: []), channel: .datagram, appAuditToken: nil)  // a response, not a query
        _ = await h.handle(DNS.query("axfr.example", type: 252), channel: .stream, appAuditToken: nil)  // refused
        _ = await h.handle(DNS.query("op.example", flags: 0x2800), channel: .stream, appAuditToken: nil)  // opcode 5
        _ = await h.handle(Data(DNS.query("garbage.example").prefix(20)), channel: .datagram, appAuditToken: nil)  // cut inside the question
        #expect(log.events.map(\.outcome) == [.dropped, .dropped, .refused, .notImplemented, .formatError])
        #expect(log.events[2].name == "axfr.example")
        #expect(log.events[2].queryType == "TYPE252")
        #expect(log.events[3].responseCode == 4)
        #expect(log.events[0].name == "(unparsed)")
        #expect(log.began == 5)
        #expect(log.events.map { DNSTelemetryCollector.role(of: $0) } == [DNSResolverRole](repeating: .none, count: 5), "no resolver was involved")
    }

    @Test("a truncation stub is recorded as truncated")
    func truncationStubIsOutcomeTruncated() async throws {
        let log = EventLog()
        let big = ScriptedUpstream { query in DNS.response(to: query, answers: (0..<60).map { DNS.a("big.example", UInt8($0)) }) }
        let reply = await handler(big, log).handle(DNS.query("big.example"), channel: .datagram, appAuditToken: nil)
        #expect(reply != nil)
        #expect(log.events.first?.outcome == .truncated)
        #expect(log.events.first?.message?.hasPrefix("truncated") ?? false)
    }

    @Test("a cancellation is recorded as aborted and does not count as a failure")
    func cancellationIsRecordedAsAbortedAndDoesNotCountAsAFailure() async throws {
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
        #expect(reply == nil)
        #expect(log.events.first?.outcome == .cancelled)
        #expect(log.began == 1)
    }

    @Test("names cannot forge log lines")
    func namesCannotForgeLogLines() async throws {
        let log = EventLog()
        let query = Data(
            DNS.u16(1) + DNS.u16(0x0100) + DNS.u16(1) + DNS.u16(0) + DNS.u16(0) + DNS.u16(0) + [5] + Array("a\nb\u{1b}c".utf8.prefix(5)) + [0] + DNS.u16(1)
                + DNS.u16(1))
        _ = await handler(ScriptedUpstream.answering(), log).handle(query, channel: .datagram, appAuditToken: nil)
        let name = try #require(log.events.first?.name)
        #expect(!name.contains("\n"))
        #expect(!name.unicodeScalars.contains { $0.value < 32 })
        #expect(name.contains("\\010"), "\(name)")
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

    @Test("routes decide the card and failures keep their route")
    func routesDecideTheCardAndFailuresKeepTheirRoute() async throws {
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
        #expect(events.map { DNSTelemetryCollector.role(of: $0) } == [.primary, .secondary, .exception, .exception, .exception])
        #expect(events.map(\.outcome) == [.answered, .answered, .answered, .noResolver, .answered])
        #expect(events[1].usedSecondary == true)
        #expect(events.map { DNSTelemetryCollector.route($0.route?.reason) } == [.base, .base, .exception, .exception, .profile])
        #expect(events[0].route?.primary == dot)
        #expect(events[0].route?.unencrypted == false)
        #expect(events[2].endpoint?.host == "192.0.2.53")
        #expect(events[3].route?.primary == nil, "the system resolver was missing")
        #expect(events[3].route?.unencrypted == true)
        #expect(events[4].route?.primary == plainServer)
    }

    @Test("a failure through the router records the configured resolver")
    func failureThroughTheRouterRecordsTheConfiguredResolver() async throws {
        let log = EventLog()
        let router = DNSRoutedUpstream(table: DNSRoutingTable(base: .encrypted(primary: doh, secondary: nil)), activeProfile: nil, systemResolvers: nil) {
            primary, secondary in
            AnsweringFactoryUpstream(primary: primary, secondary: secondary, failover: nil, fail: ResolverError.timeout)
        }
        _ = await DNSQueryHandler(upstream: router, telemetry: log).handle(DNS.query("slow.example"), channel: .datagram, appAuditToken: nil)
        let event = try #require(log.events.first)
        #expect(event.outcome == .timeout)
        #expect(event.endpoint == doh)
        #expect(DNSTelemetryCollector.role(of: event) == .primary)
    }
}
