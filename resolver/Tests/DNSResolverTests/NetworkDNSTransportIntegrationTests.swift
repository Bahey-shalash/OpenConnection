import Clocks
import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import DNSResolver

/// The plain-DNS transport over TLS against a real TLS server on loopback: an integration suite, because it imports a PKCS#12
/// identity and runs the system trust evaluation (real Security).
@Suite(.tags(.integration))
struct NetworkDNSTransportIntegrationTests {
    private let dohName = "resolver.test"

    /// Pins invariants.md N29 and N31: a DoT resolver whose key does not match its pin never completes the handshake, so no DNS
    /// byte is sent; with the right pin the handshake completes. (A DoQ case needs a QUIC server, which no fixture provides.)
    @Test("a DoT pin mismatch never completes the handshake")
    func dotPinMismatchNeverCompletesTheHandshake() async throws {
        let server = try LocalDoHServer(
            identity: try TestPKI.identity(), alpn: ["h2", "http/1.1"],
            respond: { _ in .dns(queryPacket(id: 0x5151, response: true), huffman: false) })
        try await server.start()
        defer { server.stop() }
        let clock = ManualClock()
        let transport = NetworkDNSTransport(testTrustAnchors: [try TestPKI.rootDER()], testVerifyDate: TestPKI.verifyDate, clock: clock)
        func endpoint(pin: Data) throws -> ResolverEndpoint {
            try ResolverEndpoint(kind: .tls, host: "127.0.0.1", port: server.port, serverName: dohName, spkiSHA256: pin)
        }
        let wrong = await failure {
            try await transport.exchange(queryPacket(id: 0x5151), endpoint: try endpoint(pin: Data(repeating: 0x42, count: 32)), timeout: 1)
        }
        #expect(wrong != nil)
        #expect(server.handshakeCount == 0, "the client refused the server's key")
        #expect(server.requests.isEmpty)
        // Control: the right pin completes the handshake (the server then cannot read DNS framing, so the exchange itself fails).
        let rightPin = try endpoint(pin: try TestPKI.leafSPKIHash())
        let attempt = Task { await self.failure { try await transport.exchange(queryPacket(id: 0x5151), endpoint: rightPin, timeout: 1) } }
        await until("the handshake with the right pin") { server.handshakeCount == 1 }
        clock.advance(by: 1)  // the server never answers in DNS framing, so only the deadline ends the exchange
        let right = await attempt.value
        #expect(right != nil)
        #expect(server.handshakeCount == 1, "the same server completes a handshake when the pin matches")
        #expect(wrong == .pinMismatch)
    }

    private func failure(_ attempt: () async throws -> Data) async -> ResolverError? {
        do {
            _ = try await attempt()
            return nil
        } catch { return error as? ResolverError }
    }
}
