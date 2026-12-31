import Clocks
import Foundation
import PortsTestSupport
import Testing

@testable import DNSResolver

/// The plain-DNS transport against servers on the loopback address (`LoopbackFixture`). They need nothing beyond this machine's
/// loopback interface, so they are unit tests. The deadline and cancel tests are in `+Deadlines`; the TLS pin test is an
/// integration test (`NetworkDNSTransportIntegrationTests`).
struct NetworkDNSTransportTests {
    @Test("a TCP answer whose length prefix arrives in two pieces is read")
    func tcpAnswerWithSplitLengthPrefixIsRead() async throws {
        let fixture = try LoopbackFixture()
        defer { fixture.stop() }
        let port = try await fixture.start()
        let response = try await NetworkDNSTransport().exchange(
            (Data([0, 0]) + queryPacket()).dropFirst(2), endpoint: ResolverEndpoint(kind: .tcp, host: "127.0.0.1", port: port), timeout: 1)
        #expect(response == queryPacket(response: true))
        #expect(fixture.counts().1 == 1)
    }

    @Test("a truncated UDP answer falls back to TCP")
    func truncatedUDPAnswerFallsBackToTCP() async throws {
        let fixture = try LoopbackFixture()
        defer { fixture.stop() }
        let port = try await fixture.start(udpTruncation: true)
        let response = try await NetworkDNSTransport().exchangeWithEvidence(
            queryPacket(), endpoint: ResolverEndpoint(kind: .udp, host: "127.0.0.1", port: port), timeout: 1)
        #expect(response.response == queryPacket(response: true))
        #expect(response.attempts.map(\.endpoint.kind) == [.udp, .tcp])
        let counts = fixture.counts()
        #expect(counts.0 == 1)
        #expect(counts.1 == 1)
    }

    @Test("a truncated UDP answer that is cut inside a record still falls back to TCP")
    func cutTruncatedUDPAnswerFallsBackToTCP() async throws {
        let fixture = try LoopbackFixture()
        defer { fixture.stop() }
        let port = try await fixture.start(cutUDP: true)
        let response = try await NetworkDNSTransport().exchangeWithEvidence(
            queryPacket(), endpoint: ResolverEndpoint(kind: .udp, host: "127.0.0.1", port: port), timeout: 2)
        #expect(response.response == queryPacket(response: true))
        #expect(response.attempts.map(\.endpoint.kind) == [.udp, .tcp])
    }

    @Test("a lost UDP query is sent again within the deadline")
    func lostUDPQueryIsSentAgainWithinTheDeadline() async throws {
        let fixture = try LoopbackFixture()
        defer { fixture.stop() }
        let port = try await fixture.start(lossyUDP: true)
        let clock = ManualClock()
        let transport = NetworkDNSTransport(clock: clock)
        let exchange = Task {
            try await transport.exchangeWithEvidence(
                queryPacket(), endpoint: ResolverEndpoint(kind: .udp, host: "127.0.0.1", port: port), timeout: 3)
        }
        await clock.waitForSleepers(2)  // the 3 s deadline and the retransmit timer, set once the first copy is sent
        await until("the server to receive and drop the first copy") { fixture.counts().0 == 1 }
        clock.advance(by: 1)  // the retransmit interval
        let response = try await exchange.value
        #expect(response.response == queryPacket(response: true))
        #expect(response.attempts.map(\.endpoint.kind) == [.udp], "answered over UDP, no TCP fallback")
        #expect(fixture.counts().0 == 2)
    }

    /// Pins BUG-RES-02: a datagram that does not answer the query (here another transaction ID) is dropped, and the real answer
    /// that follows is taken, over UDP and without a TCP fallback.
    @Test("a stray UDP datagram is ignored and the real answer is taken")
    func strayUDPDatagramIsIgnoredAndTheRealAnswerIsTaken() async throws {
        let fixture = try LoopbackFixture()
        defer { fixture.stop() }
        let port = try await fixture.start(strayUDP: true)
        let response = try await NetworkDNSTransport().exchangeWithEvidence(
            queryPacket(), endpoint: ResolverEndpoint(kind: .udp, host: "127.0.0.1", port: port), timeout: 2)
        #expect(response.response == queryPacket(response: true))
        #expect(response.attempts.map(\.endpoint.kind) == [.udp])
        #expect(fixture.counts().0 == 1, "answered by the first copy of the query, not a retransmit")
    }

    @Test("TLS does not downgrade to plaintext DNS")
    func tlsDoesNotDowngradeToPlaintextDNS() async throws {
        let fixture = try LoopbackFixture()
        defer { fixture.stop() }
        let port = try await fixture.start()
        let clock = ManualClock()
        let transport = NetworkDNSTransport(clock: clock)
        let endpoint = try ResolverEndpoint(kind: .tls, host: "127.0.0.1", port: port, serverName: "fixture.invalid")
        let query = Task { try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 0.1) }
        await clock.waitForSleepers(1)  // the deadline: the plaintext server never completes a handshake
        clock.advance(by: 0.1)
        await #expect(throws: (any Error).self, "Plaintext server accepted as TLS") { try await query.value }
        #expect(fixture.counts().1 == 0)
    }

    @Test("QUIC uses encrypted transport and honours its deadline against a plain UDP endpoint")
    func quicUsesEncryptedTransportAndHonoursItsDeadlineAgainstAPlainUDPEndpoint() async throws {
        let fixture = try LoopbackFixture()
        defer { fixture.stop() }
        let port = try await fixture.start(udpTruncation: true)
        let clock = ManualClock()
        let transport = NetworkDNSTransport(clock: clock)
        let endpoint = try ResolverEndpoint(kind: .quic, host: "127.0.0.1", port: port, serverName: "fixture.invalid")
        let query = Task { try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 0.1) }
        await clock.waitForSleepers(1)  // the deadline: a plain UDP server never completes a QUIC handshake
        clock.advance(by: 0.1)
        await #expect(throws: (any Error).self, "Plain UDP endpoint accepted as DoQ") { try await query.value }
        await until("the exchange to drop its timers") { clock.sleeperCount == 0 }
        #expect(clock.sleeperCount == 0, "the deadline ended it, with nothing left running")
        #expect(fixture.counts().1 == 0)
    }
}
