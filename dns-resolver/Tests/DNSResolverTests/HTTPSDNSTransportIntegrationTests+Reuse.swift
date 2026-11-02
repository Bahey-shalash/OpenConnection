import Clocks
import Foundation
import PortsTestSupport
import Testing

@testable import DNSResolver

// Connection reuse over real TLS sockets on loopback: the server counts handshakes.

extension HTTPSDNSTransportIntegrationTests {
    private func burst(_ transport: HTTPSDNSTransport, _ endpoint: ResolverEndpoint, count: Int) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<count {
                group.addTask {
                    let response = try await transport.exchange(queryPacket(id: UInt16(n)), endpoint: endpoint, timeout: 5)
                    #expect(response == queryPacket(id: UInt16(n), response: true))
                }
            }
            try await group.waitForAll()
        }
    }

    @Test("sequential and concurrent HTTP/2 queries use one TLS handshake")
    func sequentialAndConcurrentHTTP2QueriesUseOneTLSHandshake() async throws {
        let server = try await server()
        defer { server.stop() }
        let transport = try transport()
        defer { transport.closeConnections() }
        let endpoint = try endpoint(port: server.port)
        for n in 0..<5 {
            #expect(try await transport.exchange(queryPacket(id: UInt16(n)), endpoint: endpoint, timeout: 5) == queryPacket(id: UInt16(n), response: true))
        }
        try await burst(transport, endpoint, count: 6)
        #expect(server.requests.count == 11)
        #expect(server.handshakeCount == 1, "eleven queries, one connection")
        #expect(server.requests.first?.applicationProtocol == "h2")
    }

    @Test("an HTTP/1.1 keep-alive server sees one handshake for sequential queries")
    func http11KeepAliveServerSeesOneHandshakeForSequentialQueries() async throws {
        let server = try await server(alpn: ["http/1.1"], keepAlive: true)
        defer { server.stop() }
        let transport = try transport()
        defer { transport.closeConnections() }
        let endpoint = try endpoint(port: server.port)
        for n in 0..<5 {
            #expect(try await transport.exchange(queryPacket(id: UInt16(n)), endpoint: endpoint, timeout: 5) == queryPacket(id: UInt16(n), response: true))
        }
        #expect(server.handshakeCount == 1)
        try await burst(transport, endpoint, count: 8)
        #expect(server.handshakeCount <= 4, "the pool never opens more than four")
        // A fourth connection opened for the burst may still be finishing its handshake when the burst ends.
        await until("every pooled connection to finish its handshake") { server.handshakeCount == transport.openConnectionCount }
        let afterBurst = server.handshakeCount
        for n in 0..<3 { _ = try await transport.exchange(queryPacket(id: UInt16(n)), endpoint: endpoint, timeout: 5) }
        #expect(server.handshakeCount == afterBurst, "later queries reuse the pooled connections")
    }

    @Test("an HTTP/1.1 server that closes after each answer still works")
    func http11ServerThatClosesAfterEachAnswerStillWorks() async throws {
        let server = try await server(alpn: ["http/1.1"])
        defer { server.stop() }
        let transport = try transport()
        defer { transport.closeConnections() }
        let endpoint = try endpoint(port: server.port)
        for n in 0..<3 {
            #expect(try await transport.exchange(queryPacket(id: UInt16(n)), endpoint: endpoint, timeout: 5) == queryPacket(id: UInt16(n), response: true))
        }
        #expect(server.handshakeCount == 3)
    }

    @Test("the idle timeout closes the real connection")
    func idleTimeoutClosesTheRealConnection() async throws {
        let server = try await server()
        defer { server.stop() }
        let clock = ManualClock()
        let transport = try transport(idle: 0.4, clock: clock)
        defer { transport.closeConnections() }
        let endpoint = try endpoint(port: server.port)
        _ = try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 5)
        _ = try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 5)
        #expect(server.handshakeCount == 1)
        await clock.waitForSleepers(1)  // the idle timer
        clock.advance(by: 0.4)
        await until("the idle connection to be closed") { transport.openConnectionCount == 0 }
        _ = try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 5)
        #expect(server.handshakeCount == 2)
    }

    @Test("authentication stays strict on every new connection")
    func authenticationStaysStrictOnEveryNewConnection() async throws {
        let server = try await server()
        defer { server.stop() }
        let transport = try transport()
        defer { transport.closeConnections() }
        let good = try endpoint(port: server.port, pin: try TestPKI.leafSPKIHash())
        _ = try await transport.exchange(queryPacket(), endpoint: good, timeout: 5)
        _ = try await transport.exchange(queryPacket(), endpoint: good, timeout: 5)
        let before = server.requests.count
        // Same server, same name, but a pin the certificate does not match: the pinned connection above is not reused for it.
        let wrong = try endpoint(port: server.port, pin: Data(repeating: 0x42, count: 32))
        await #expect(throws: ResolverError.pinMismatch, "wrong pin accepted") { try await transport.exchange(queryPacket(), endpoint: wrong, timeout: 5) }
        #expect(server.requests.count == before, "no DNS bytes went over a connection that failed the pin")
        // And a name the certificate does not cover is rejected on its own connection too.
        let other = try ResolverEndpoint(
            kind: .https, host: "other.test", port: server.port, url: URL(string: "https://other.test:\(server.port)/dns-query"), bootstrapAddress: "127.0.0.1")
        await #expect(throws: ResolverError.invalidCertificate, "accepted a certificate for another name") {
            try await transport.exchange(queryPacket(), endpoint: other, timeout: 5)
        }
        #expect(server.requests.count == before)
    }
}
