import DNSResolver
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import ProcessIdentityBoundary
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
    private func hubRig() throws -> HubRig {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(#require(identity.codeDirectoryHash))
        let hub = DNSTelemetryHub()
        let listener = AuthenticatedProviderListener(
            listener: .anonymous(), pin: pin, coordinator: try PolicyCoordinator(policy: Policy(rules: [])),
            dns: DNSAttributionService(cache: try DNSHostnameCache(), networkID: "t"), dnsTelemetry: hub)
        listener.activate()
        return HubRig(token: token, pin: pin, hub: hub, listener: listener, path: identity.executablePath ?? "")
    }

    @Test("the collector, the reporter and the sink feed the service's hub")
    func collectorReporterAndSinkFeedTheServiceHub() async throws {
        let rig = try hubRig()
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

    @Test("a wrong pin or a dead service returns nil without hanging the proxy")
    func wrongPinOrDeadServiceReturnsNilWithoutHangingTheProxy() async throws {
        let rig = try hubRig()
        let wrong = try PeerCodePin.codeDirectoryHash(Data(repeating: 0x42, count: 20))
        let bad = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: wrong, requestTimeout: 1)
        defer { bad.invalidate() }
        let ack = await bad.sendMetrics(DNSMetricsReport(summaryMetrics: DNSSummaryMetrics(creationDate: testObservedAt)))
        #expect(ack == nil)
        #expect(rig.hub.metricsSnapshot().report == nil)
        let endpoint = rig.listener.listener.endpoint
        rig.listener.invalidate()
        let dead = XPCDNSObservationSink(endpoint: endpoint, daemonPin: rig.pin, requestTimeout: 0.3, retryInterval: 30)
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
