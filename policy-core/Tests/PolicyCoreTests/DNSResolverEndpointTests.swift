import Foundation
import Testing
@testable import PolicyCore

/// `DNSResolverEndpoint`: resolvers configured by address or by host name.
struct DNSResolverEndpointTests {
    @Test("a resolver endpoint keeps its server name and bootstrap address")
    func aResolverEndpointKeepsItsServerNameAndBootstrapAddress() throws {
        let numeric = try DNSResolverEndpoint(address: "2001:0db8::53")
        #expect(numeric.serverName == nil)
        #expect(numeric.address == "2001:db8::53")
        let named = try DNSResolverEndpoint(serverName: "DoT.Example.", port: 853, transport: .tls)
        #expect(named.serverName == "dot.example")
        #expect(named.bootstrapAddress == nil)
        #expect(named.address == DNSResolverEndpoint.unspecifiedAddress)
        let bootstrapped = try DNSResolverEndpoint(serverName: "dot.example", bootstrapAddress: "192.0.2.53", port: 853, transport: .tls)
        #expect(bootstrapped.address == "192.0.2.53")
        #expect(bootstrapped != named)
        #expect(try DNSResolverEndpoint(hostOrAddress: "DOT.example", bootstrapAddress: "192.0.2.53", port: 853, transport: .tls) == bootstrapped)
        #expect(try DNSResolverEndpoint(hostOrAddress: "192.0.2.53") == DNSResolverEndpoint(address: "192.0.2.53"))
        #expect(try DNSResolverEndpoint(hostOrAddress: "192.0.2.53", bootstrapAddress: "192.0.2.53").serverName == nil)
        #expect(try DNSResolverEndpoint(serverName: "other.example", port: 853, transport: .tls) != named)
        #expect(try DNSResolverEndpoint(address: "0.0.0.0", port: 853, transport: .tls) != named, "a named resolver is not the 0.0.0.0 placeholder")
        #expect(try DNSResolverEndpoint(serverName: "bücher.example").serverName == "xn--bcher-kva.example")
        #expect(throws: (any Error).self) { try DNSResolverEndpoint(hostOrAddress: "192.0.2.53", bootstrapAddress: "192.0.2.54") }
        #expect(throws: (any Error).self) { try DNSResolverEndpoint(serverName: "dot.example", bootstrapAddress: "not-an-ip") }
        #expect(throws: (any Error).self) { try DNSResolverEndpoint(serverName: "192.0.2.53") }
        #expect(throws: (any Error).self) { try DNSResolverEndpoint(serverName: "", port: 853) }
        #expect(throws: (any Error).self) { try DNSResolverEndpoint(serverName: "dot.example", port: 0) }
        #expect(throws: (any Error).self) { try DNSResolverEndpoint(address: "dot.example") }
    }
}
