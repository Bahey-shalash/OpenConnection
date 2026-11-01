import Clocks
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
import Testing

@testable import PolicyService

/// The observing process is resolved through the injected identity port: one it cannot find is refused, and one it scripts is
/// the scope of the names, without the real Security API.
struct DNSAttributionTests {
    private func envelope(
        _ token: Data, host: String = "app.example", answers: [DNSPacketFixture.Record]? = nil, transport: DNSResolverTransport = .udp,
        address: String? = "192.0.2.53"
    ) -> DNSObservationEnvelope {
        let query = DNSPacketFixture.query(host)
        let records = answers ?? [DNSPacketFixture.a(host, [192, 0, 2, 9])]
        return DNSObservationEnvelope(
            appAuditToken: token, query: query, response: DNSPacketFixture.response(to: query, answers: records), resolverHost: address ?? "dns.example",
            resolverAddress: address, resolverPort: 53, resolverTransport: transport)
    }

    /// The observing process is resolved through the injected identity port: one it cannot find is refused, and one it scripts is
    /// the scope of the names, without the real Security API.
    @Test("observations are scoped by the injected resolver")
    func observationsAreScopedByTheInjectedResolver() async throws {
        let signing = FakeCodeSigning()
        let scripted = AuditTokenFixtures.synthetic(pid: 4_321, pidVersion: 7)
        signing.register(.developer(identifier: "org.example.browser", team: "TEAM123456"), auditToken: scripted)
        let dns = DNSAttributionService(
            cache: try DNSHostnameCache(), networkID: "test-net", identity: ProcessIdentityResolver(inspector: signing, clock: ManualClock()),
            clock: ManualClock())
        let unknown = AuditTokenFixtures.synthetic(pid: 4_322)
        await #expect(
            throws: IdentityResolutionError.guestLookupFailed(FakeCodeSigning.noSuchCode), "an observation from a process the port cannot find was recorded"
        ) {
            _ = try await dns.record(envelope(unknown))
        }
        _ = try await dns.record(envelope(scripted))
        let instance = "audit-token:" + scripted.base64EncodedString()
        let names = await dns.verifiedHostnames(forAddress: "192.0.2.9", processInstanceID: instance, userID: 0)
        #expect(names == ["app.example"])
    }
}
