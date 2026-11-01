import Clocks
import Foundation
import Testing

@testable import DNSResolver

// What a resolver that fails authentication looks like to the caller (N29, N31, K22): a typed failure that tells it apart from an
// unreachable resolver (BUG-RES-01).

extension HTTPSDNSTransportIntegrationTests {
    private func failure(_ attempt: () async throws -> Data) async -> ResolverError? {
        do {
            _ = try await attempt()
            return nil
        } catch { return error as? ResolverError }
    }
    /// A transport that trusts only the system store, so the test root is untrusted. It has a pool of its own: the default one is
    /// shared by the process, and another suite closing the shared pool would cancel a query waiting in it.
    private var untrustedTransport: HTTPSDNSTransport { HTTPSDNSTransport(clock: SystemClock()) }
    private var doh: HTTPSDNSTransport { HTTPSDNSTransport(testTrustAnchors: [try! TestPKI.rootDER()], testVerifyDate: TestPKI.verifyDate) }

    // MARK: Name authenticated at a numeric address

    @Test("a certificate for another name is rejected even at the same address")
    func certificateForAnotherNameIsRejectedEvenAtTheSameAddress() async throws {
        let server = try await server()
        defer { server.stop() }
        // The fixture certificate covers resolver.test, localhost and loopback IPs, not other.test.
        let endpoint = try endpoint(port: server.port, host: "other.test")
        let transport = try transport()
        await #expect(throws: ResolverError.invalidCertificate, "accepted a certificate that does not cover the name") {
            try await transport.exchange(query(), endpoint: endpoint, timeout: 5)
        }
        #expect(server.requests.isEmpty, "no DNS bytes were sent over the unauthenticated connection")
    }

    @Test("a certificate outside the trust store is rejected")
    func certificateOutsideTheTrustStoreIsRejected() async throws {
        let server = try await server()
        defer { server.stop() }
        let endpoint = try endpoint(port: server.port)
        await #expect(throws: ResolverError.trustFailure, "accepted an untrusted root") {
            try await untrustedTransport.exchange(query(), endpoint: endpoint, timeout: 5)
        }
        #expect(server.requests.isEmpty)
    }

    @Test("the SPKI pin is enforced on the bootstrap path")
    func spkiPinIsEnforcedOnTheBootstrapPath() async throws {
        let server = try await server()
        defer { server.stop() }
        let good = try await transport().exchange(query(), endpoint: try endpoint(port: server.port, pin: try TestPKI.leafSPKIHash()), timeout: 5)
        #expect(good == queryPacket(id: 0x5151, response: true))
        let before = server.requests.count
        let wrongPin = try endpoint(port: server.port, pin: Data(repeating: 0x42, count: 32))
        let transport = try transport()
        await #expect(throws: ResolverError.pinMismatch, "wrong pin accepted") { try await transport.exchange(query(), endpoint: wrongPin, timeout: 5) }
        #expect(server.requests.count == before, "a pin mismatch sends nothing")
    }

    // MARK: Typed failures

    /// Pins invariants.md N31 and K22: a failed trust, name or pin check fails the exchange and reports it as a typed failure.
    @Test("authentication failures are typed and nothing is sent")
    func authenticationFailuresAreTypedAndNothingIsSent() async throws {
        let server = try await server()
        defer { server.stop() }
        let wrongName = await failure {
            try await doh.exchange(query(), endpoint: try endpoint(port: server.port, host: "other.test"), timeout: 5)
        }
        let untrusted = await failure {
            try await untrustedTransport.exchange(query(), endpoint: try endpoint(port: server.port), timeout: 5)
        }
        let wrongPin = await failure {
            try await doh.exchange(query(), endpoint: try endpoint(port: server.port, pin: Data(repeating: 0x42, count: 32)), timeout: 5)
        }
        #expect(wrongName != nil)
        #expect(untrusted != nil)
        #expect(wrongPin != nil)
        #expect(server.requests.isEmpty, "no DNS bytes cross an unauthenticated connection")
        #expect(wrongName == .invalidCertificate)
        #expect(untrusted == .trustFailure)
        #expect(wrongPin == .pinMismatch)
    }

    /// Pins invariants.md K22 on the URLSession path (a DoH URL without a bootstrap address): a wrong pin and an untrusted root
    /// are typed there too, and nothing is sent.
    @Test("authentication failures are typed without a bootstrap address")
    func authenticationFailuresAreTypedWithoutABootstrapAddress() async throws {
        let server = try await server()
        defer { server.stop() }
        func endpoint(pin: Data?) throws -> ResolverEndpoint {
            try ResolverEndpoint(
                kind: .https, host: "localhost", port: server.port, url: URL(string: "https://localhost:\(server.port)/dns-query"), spkiSHA256: pin)
        }
        let wrongPin = await failure {
            try await doh.exchange(query(), endpoint: try endpoint(pin: Data(repeating: 0x42, count: 32)), timeout: 5)
        }
        let untrusted = await failure { try await untrustedTransport.exchange(query(), endpoint: try endpoint(pin: nil), timeout: 5) }
        #expect(wrongPin == .pinMismatch)
        #expect(untrusted == .trustFailure)
        #expect(server.requests.isEmpty, "no DNS bytes cross an unauthenticated connection")
    }
}
