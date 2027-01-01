import Clocks
import DNSResolver
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import Synchronization
import Testing

@testable import DNSProxyCore
@testable import FilterPlatform

/// The real code-pinned XPC path from the proxy's sink into the service's telemetry hub.
extension XPCDNSObservationSinkIntegrationTests {
    struct HubRig {
        let token: Data
        let pin: PeerCodePin
        let hub: DNSTelemetryHub
        let listener: AuthenticatedProviderListener
        let path: String
    }
    private struct NoProfile: ActiveProfileProviding {
        func activeProfileState() async -> ActiveProfileState { ActiveProfileState(profileID: nil, source: .startup) }
    }
    private func hubRig(following changes: ServiceChangeHub? = nil) async throws -> HubRig {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(#require(identity.codeDirectoryHash))
        let hub = DNSTelemetryHub()
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        if let changes {
            hub.follow(changes)
            await coordinator.setActiveProfileProvider(NoProfile())
        }
        let listener = AuthenticatedProviderListener(
            listener: .anonymous(), pin: pin, coordinator: coordinator,
            dns: DNSAttributionService(cache: try DNSHostnameCache(), networkID: "t"), dnsTelemetry: hub)
        listener.activate()
        return HubRig(token: token, pin: pin, hub: hub, listener: listener, path: identity.executablePath ?? "")
    }

    @Test("the collector, the reporter and the sink feed the service's hub")
    func collectorReporterAndSinkFeedTheServiceHub() async throws {
        let rig = try await hubRig()
        defer { rig.listener.invalidate() }
        let sink = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: rig.pin, clock: ManualClock())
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
        #expect(snapshot.report?.summaryMetrics.queryCount == 1)
        #expect(snapshot.report?.primaryResolverMetrics?.endpoint == "9.9.9.9:853")
        #expect(rig.hub.entryCount == 0)
        #expect(!collector.loggingActive)

        // A client asks for the log: the next tick learns about it, later queries are logged and reach the hub with the process resolved by the service.
        _ = try rig.hub.query(DNSLogFilter(), limit: 1, viewer: geteuid(), includeOthers: false)
        _ = await reporter.tick()
        #expect(collector.loggingActive)
        _ = await handler.handle(DNS.query("during.example", type: 28), channel: .stream, appAuditToken: rig.token)
        let sent = await reporter.tick()
        #expect(sent == 1)
        let result = try rig.hub.query(DNSLogFilter(), limit: 10, viewer: geteuid(), includeOthers: false)
        let entry = try #require(result.entries.first)
        #expect(result.entries.count == 1)
        #expect(entry.name == "during.example")
        #expect(entry.queryType == "AAAA")
        #expect(entry.outcome == .answered)
        #expect(entry.resolver == "9.9.9.9:853")
        #expect(entry.process == rig.path)
        #expect(entry.userID == geteuid())
        #expect(entry.channel == .tcp)
        #expect(entry.route == .base)
        #expect(entry.answerSummary == "A 192.0.2.5")
    }

    /// A program can ask for long names of odd bytes on purpose. The whole batch was dropped, with the lookups of other programs in it.
    @Test("long names do not keep other lookups out of the log")
    func longNamesDoNotKeepOtherLookupsOutOfTheLog() async throws {
        let rig = try await hubRig()
        defer { rig.listener.invalidate() }
        let sink = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: rig.pin, clock: ManualClock())
        defer { sink.invalidate() }
        _ = try rig.hub.query(DNSLogFilter(), limit: 1, viewer: geteuid(), includeOthers: false)
        let odd = String(repeating: "\\001", count: 250)
        func record(_ name: String, _ answer: String? = nil) -> DNSLogRecord {
            DNSLogRecord(time: Date(), appAuditToken: rig.token, name: name, queryType: "A", outcome: .answered, answerSummary: answer)
        }
        let batch = DNSLogBatch(entries: [record("hidden.example")] + (1..<DNSLogBatch.maximumEntries).map { _ in record(odd, "CNAME " + odd) })
        #expect(try WireCoding.encoder.encode(batch).count > 524_288, "the batch is larger than one call takes")
        #expect(await sink.sendLogEntries(batch)?.accepted == DNSLogBatch.maximumEntries)
        let kept = try rig.hub.query(DNSLogFilter(), limit: 500, viewer: geteuid(), includeOthers: false)
        #expect(kept.entries.contains { $0.name == "hidden.example" })
    }

    /// The whole way with nobody looking: one report, then silence until somebody asks, and that report comes at once.
    @Test("a question for the statistics calls the running proxy for a report", .timeLimit(.minutes(1)))
    func aQuestionCallsTheRunningProxy() async throws {
        let rig = try await hubRig(following: ServiceChangeHub())
        defer { rig.listener.invalidate() }
        // Nothing here moves the clock, so the report was called for and did not come by itself.
        let clock = ManualClock()
        let sink = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: rig.pin, clock: clock)
        defer { sink.invalidate() }
        let settings = DNSProxySettings(source: .system)
        let graph = DNSProxyComposition.make(settings: settings, channel: sink, systemResolvers: nil, clock: clock)
        graph.watcher?.start()
        graph.reporter?.start()
        defer {
            graph.watcher?.stop()
            graph.reporter?.stop()
        }
        await until("the proxy follows the service") { rig.hub.isFollowed }
        await until("its first report is in") { rig.hub.metricsSnapshot().report != nil }
        _ = await graph.engine.handler.handle(DNS.query("one.example"), channel: .datagram, appAuditToken: rig.token)
        #expect(rig.hub.metricsSnapshot().report?.summaryMetrics.queryCount == 0, "nobody looks, so nothing is sent")
        // The subscription is what the DNS page makes; the answer it gets has the lookup of a moment ago.
        let received = Mutex(0)
        rig.hub.subscribe(
            principal: AgentPrincipal(userID: geteuid(), sessionID: "s"), interest: DNSSubscription(metrics: true, log: false), othersAllowed: false
        ) { data in
            let push = try? WireCoding.decoder.decode(DNSPush.self, from: data)
            received.withLock { $0 = max($0, push?.metrics?.report?.summaryMetrics.queryCount ?? 0) }
        }
        await until("the report arrives") { received.withLock { $0 } == 1 }
    }

    @Test("a wrong pin or a dead service returns nil without hanging the proxy")
    func wrongPinOrDeadServiceReturnsNilWithoutHangingTheProxy() async throws {
        let rig = try await hubRig()
        let wrong = try PeerCodePin.codeDirectoryHash(Data(repeating: 0x42, count: 20))
        let bad = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: wrong, requestTimeout: 1)
        defer { bad.invalidate() }
        let ack = await bad.sendMetrics(DNSMetricsReport(summaryMetrics: DNSSummaryMetrics(creationDate: testObservedAt)))
        #expect(ack == nil)
        #expect(rig.hub.metricsSnapshot().report == nil)
        let endpoint = rig.listener.listener.endpoint
        rig.listener.invalidate()
        let dead = XPCDNSObservationSink(endpoint: endpoint, daemonPin: rig.pin, requestTimeout: 0.3)
        defer { dead.invalidate() }
        let started = Date()
        let none = await dead.sendLogEntries(DNSLogBatch(entries: []))
        #expect(none == nil)
        #expect(Date().timeIntervalSince(started) < 2)
    }
}

private struct AnsweringUpstream: DNSUpstream {
    let primary: ResolverEndpoint
    func resolve(_ query: Data) async throws -> DNSUpstreamAnswer {
        DNSUpstreamAnswer(response: DNS.response(to: query, answers: [DNS.a(DNSNameFixture.firstQuestionName(query), 5)]), endpoint: primary)
    }
}
