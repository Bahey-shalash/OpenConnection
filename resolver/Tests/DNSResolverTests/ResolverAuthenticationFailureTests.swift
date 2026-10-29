import Clocks
import PortsTestSupport
import XCTest
import Network
import Security
@testable import DNSResolver

/// What a resolver that fails authentication looks like to the caller (N29, N31, K22): a typed failure that tells it apart
/// from an unreachable resolver (BUG-RES-01).
final class ResolverAuthenticationFailureTests: XCTestCase, @unchecked Sendable {
    private let dohName = "resolver.test"
    private func server() async throws -> LocalDoHServer {
        let server = try LocalDoHServer(
            identity: try TestPKI.identity(), alpn: ["h2", "http/1.1"],
            respond: { _ in .dns(queryPacket(id: 0x5151, response: true), huffman: false) })
        try await server.start()
        return server
    }
    private func dohEndpoint(port: UInt16, host: String? = nil, pin: Data? = nil) throws -> ResolverEndpoint {
        let host = host ?? dohName
        return try ResolverEndpoint(
            kind: .https, host: host, port: port, url: URL(string: "https://\(host):\(port)/dns-query"), spkiSHA256: pin, bootstrapAddress: "127.0.0.1")
    }
    private func failure(_ attempt: () async throws -> Data) async -> ResolverError? {
        do {
            _ = try await attempt()
            return nil
        } catch { return error as? ResolverError }
    }
    private var doh: HTTPSDNSTransport { HTTPSDNSTransport(testTrustAnchors: [try! TestPKI.rootDER()], testVerifyDate: TestPKI.verifyDate) }

    /// Pins invariants.md N31 and K22: a failed trust, name or pin check fails the exchange and reports it as a typed failure.
    func testAuthenticationFailuresAreTypedAndNothingIsSent() async throws {
        let server = try await server()
        defer { server.stop() }
        let wrongName = await failure {
            try await doh.exchange(queryPacket(id: 0x5151), endpoint: try dohEndpoint(port: server.port, host: "other.test"), timeout: 5)
        }
        let untrusted = await failure {
            try await HTTPSDNSTransport().exchange(queryPacket(id: 0x5151), endpoint: try dohEndpoint(port: server.port), timeout: 5)
        }
        let wrongPin = await failure {
            try await doh.exchange(queryPacket(id: 0x5151), endpoint: try dohEndpoint(port: server.port, pin: Data(repeating: 0x42, count: 32)), timeout: 5)
        }
        XCTAssertNotNil(wrongName)
        XCTAssertNotNil(untrusted)
        XCTAssertNotNil(wrongPin)
        XCTAssertTrue(server.requests.isEmpty, "no DNS bytes cross an unauthenticated connection")
        XCTAssertEqual(wrongName, .invalidCertificate)
        XCTAssertEqual(untrusted, .trustFailure)
        XCTAssertEqual(wrongPin, .pinMismatch)
    }

    /// Pins invariants.md K22 on the URLSession path (a DoH URL without a bootstrap address): a wrong pin and an untrusted root
    /// are typed there too, and nothing is sent.
    func testAuthenticationFailuresAreTypedWithoutABootstrapAddress() async throws {
        let server = try await server()
        defer { server.stop() }
        func endpoint(pin: Data?) throws -> ResolverEndpoint {
            try ResolverEndpoint(
                kind: .https, host: "localhost", port: server.port, url: URL(string: "https://localhost:\(server.port)/dns-query"), spkiSHA256: pin)
        }
        let wrongPin = await failure {
            try await doh.exchange(queryPacket(id: 0x5151), endpoint: try endpoint(pin: Data(repeating: 0x42, count: 32)), timeout: 5)
        }
        let untrusted = await failure { try await HTTPSDNSTransport().exchange(queryPacket(id: 0x5151), endpoint: try endpoint(pin: nil), timeout: 5) }
        XCTAssertEqual(wrongPin, .pinMismatch)
        XCTAssertEqual(untrusted, .trustFailure)
        XCTAssertTrue(server.requests.isEmpty, "no DNS bytes cross an unauthenticated connection")
    }

    /// Pins invariants.md N29 and N31: a DoT resolver whose key does not match its pin never completes the handshake, so no DNS
    /// byte is sent; with the right pin the handshake completes. (A DoQ case needs a QUIC server, which no fixture provides.)
    func testDoTPinMismatchNeverCompletesTheHandshake() async throws {
        let server = try await server()
        defer { server.stop() }
        let clock = ManualClock()
        let transport = NetworkDNSTransport(testTrustAnchors: [try TestPKI.rootDER()], testVerifyDate: TestPKI.verifyDate, clock: clock)
        func endpoint(pin: Data) throws -> ResolverEndpoint {
            try ResolverEndpoint(kind: .tls, host: "127.0.0.1", port: server.port, serverName: dohName, spkiSHA256: pin)
        }
        let wrong = await failure {
            try await transport.exchange(queryPacket(id: 0x5151), endpoint: try endpoint(pin: Data(repeating: 0x42, count: 32)), timeout: 1)
        }
        XCTAssertNotNil(wrong)
        XCTAssertEqual(server.handshakeCount, 0, "the client refused the server's key")
        XCTAssertTrue(server.requests.isEmpty)
        // Control: the right pin completes the handshake (the server then cannot read DNS framing, so the exchange itself fails).
        let rightPin = try endpoint(pin: try TestPKI.leafSPKIHash())
        let attempt = Task { await self.failure { try await transport.exchange(queryPacket(id: 0x5151), endpoint: rightPin, timeout: 1) } }
        await until("the handshake with the right pin") { server.handshakeCount == 1 }
        clock.advance(by: 1)  // the server never answers in DNS framing, so only the deadline ends the exchange
        let right = await attempt.value
        XCTAssertNotNil(right)
        XCTAssertEqual(server.handshakeCount, 1, "the same server completes a handshake when the pin matches")
        XCTAssertEqual(wrong, .pinMismatch)
    }
}
