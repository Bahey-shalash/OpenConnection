import Clocks
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import DNSProxyCore

/// The query handler's attribution through the service's real attribution cache. It is an integration suite because it resolves the
/// process's own audit token with Security, as the service does.
@Suite(.tags(.integration))
struct DNSQueryHandlerIntegrationTests {
    private func handler(_ upstream: ScriptedUpstream, sink: RecordingSink) -> DNSQueryHandler {
        DNSQueryHandler(upstream: upstream, sink: sink, maximumUDPPayload: 1232, sinkTimeout: 0.25, clock: SystemClock())
    }

    @Test("observations reach the service's attribution cache with their TTL and CNAME chain")
    func observationsReachTheServiceAttributionCacheWithTTLAndCNAMEChain() async throws {
        let me = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(me)
        let serviceClock = ManualClock()
        let service = DNSAttributionService(cache: try DNSHostnameCache(), networkID: "test", selection: .fullChain, clock: serviceClock)
        let sink = RecordingSink { observation in
            let envelope = DNSObservationEnvelope(
                appAuditToken: observation.appAuditToken, query: observation.query, response: observation.response,
                resolverHost: observation.resolver.host, resolverAddress: observation.resolver.host, resolverPort: observation.resolver.port,
                resolverTransport: DNSResolverTransport(rawValue: observation.resolver.kind.rawValue))
            return (try? await service.record(envelope)) != nil
        }
        let upstream = ScriptedUpstream { query in
            DNS.response(to: query, answers: [DNS.cname("www.shop.example", "edge.cdn.example", ttl: 120), DNS.a("edge.cdn.example", 44, ttl: 30)])
        }
        let h = handler(upstream, sink: sink)
        _ = await h.handle(DNS.query("www.shop.example"), channel: .stream, appAuditToken: me)
        #expect(h.statistics.snapshot.observationsRecorded == 1)
        let names = await service.verifiedHostnames(
            forAddress: "192.0.2.44", processInstanceID: identity.subject.instanceID, userID: identity.subject.effectiveUserID)
        #expect(names == ["edge.cdn.example", "www.shop.example"])
        serviceClock.advance(by: 31)
        let later = await service.verifiedHostnames(
            forAddress: "192.0.2.44", processInstanceID: identity.subject.instanceID, userID: identity.subject.effectiveUserID)
        #expect(later == nil, "attribution must expire with the minimum TTL")
    }
}
