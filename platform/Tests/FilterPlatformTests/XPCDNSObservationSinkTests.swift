import DNSResolver
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import Testing

@testable import DNSProxyCore
@testable import FilterPlatform

/// `XPCDNSObservationSink` on its own: what it builds and its defaults, with an endpoint nobody listens on. The sink against a real or
/// scripted service is in `XPCDNSObservationSinkIntegrationTests`.
struct XPCDNSObservationSinkTests {
    /// Any 32 bytes make an audit token for an envelope: building one reads nothing from the system.
    let token = Data(repeating: 7, count: 32)
    /// A pin no peer has, for a sink that never connects.
    let pin: PeerCodePin

    init() throws { pin = try PeerCodePin.codeDirectoryHash(Data(repeating: 0x11, count: 20)) }

    private func observation(host: String = "sink.example", resolver: ResolverEndpoint = testResolver) -> DNSExchangeObservation {
        let query = DNS.query(host)
        return DNSExchangeObservation(appAuditToken: token, query: query, response: DNS.response(to: query, answers: [DNS.a(host, 77)]), resolver: resolver)
    }

    @Test("a hostname resolver is sent without a fabricated address")
    func hostnameResolverIsSentWithoutAFabricatedAddress() throws {

        let dot = try ResolverEndpoint(kind: .tls, host: "dot.example", serverName: "dot.example")
        let envelope = try #require(XPCDNSObservationSink.envelope(observation(resolver: dot)))
        #expect(envelope.resolverAddress == nil)
        #expect(envelope.resolverHost == "dot.example")
        #expect(envelope.resolverTransport == .tls)
        #expect(envelope.resolverPort == 853)
        let numeric = try #require(XPCDNSObservationSink.envelope(observation()))
        #expect(numeric.resolverAddress == "192.0.2.53")
        var short = observation()
        short = DNSExchangeObservation(appAuditToken: Data([1, 2]), query: short.query, response: short.response, resolver: short.resolver)
        #expect(XPCDNSObservationSink.envelope(short) == nil)
    }

    /// Pins invariants.md X40: the defaults are a 0.2 s call deadline, a 2 s reconnect pause and a 1 s floor for the profile poll.
    @Test("the defaults are a 0.2 second call deadline, a 2 second reconnect pause and a 1 second profile floor")
    func defaultsAreACallDeadlineAReconnectPauseAndAProfileFloor() throws {
        let listener = NSXPCListener.anonymous()
        let sink = XPCDNSObservationSink(endpoint: listener.endpoint, daemonPin: pin)
        defer { sink.invalidate() }
        let values = Dictionary(uniqueKeysWithValues: Mirror(reflecting: sink).children.compactMap { child in child.label.map { ($0, child.value) } })
        #expect(values["requestTimeout"] as? TimeInterval == 0.2)
        #expect(values["retryInterval"] as? TimeInterval == 2)
        #expect(sink.profileTimeout == 1, "at least one second for the profile and settings calls")
        #expect(DNSLogBatch.maximumEntries == 256)
    }
}
