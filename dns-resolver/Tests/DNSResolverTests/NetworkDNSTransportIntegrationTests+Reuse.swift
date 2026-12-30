import Foundation
import Testing

@testable import DNSResolver

/// DoT and DoQ against real servers on loopback: how many handshakes a series of questions takes (invariants.md N29 for the pins).
extension NetworkDNSTransportIntegrationTests {
    private func transport() throws -> NetworkDNSTransport {
        NetworkDNSTransport(testTrustAnchors: [try TestPKI.rootDER()], testVerifyDate: TestPKI.verifyDate)
    }
    private func endpoint(_ kind: ResolverProtocol, _ server: LocalDNSServer, pin: Data? = nil) throws -> ResolverEndpoint {
        try ResolverEndpoint(kind: kind, host: "127.0.0.1", port: server.port, serverName: "resolver.test", spkiSHA256: pin)
    }
    private func ask(_ transport: NetworkDNSTransport, _ endpoint: ResolverEndpoint, ids: ClosedRange<UInt16>) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids {
                group.addTask {
                    let answer = try await transport.exchange(queryPacket(id: id), endpoint: endpoint, timeout: 10)
                    #expect(answer == queryPacket(id: id, response: true))
                }
            }
            try await group.waitForAll()
        }
    }

    @Test("questions one after another and at the same time take one handshake", arguments: [ResolverProtocol.tls, .quic])
    func questionsTakeOneHandshake(kind: ResolverProtocol) async throws {
        let server = try LocalDNSServer(kind, identity: try TestPKI.identity())
        try await server.start()
        defer { server.stop() }
        let transport = try transport()
        let endpoint = try endpoint(kind, server, pin: try TestPKI.leafSPKIHash())
        for id in 1...4 as ClosedRange<UInt16> { try await ask(transport, endpoint, ids: id...id) }
        try await ask(transport, endpoint, ids: 5...24)
        #expect(server.questionCount == 24)
        #expect(server.handshakeCount == 1)
        transport.networkChanged()
        try await ask(transport, endpoint, ids: 25...26)
        #expect(server.handshakeCount == 2, "a network change takes a new connection")
    }

    @Test("a question after the server closed the connection is answered on a new one", arguments: [ResolverProtocol.tls, .quic])
    func aQuestionAfterTheServerClosedIsAnswered(kind: ResolverProtocol) async throws {
        let server = try LocalDNSServer(kind, identity: try TestPKI.identity())
        try await server.start()
        defer { server.stop() }
        let transport = try transport()
        let endpoint = try endpoint(kind, server)
        for round in 1...3 as ClosedRange<UInt16> {
            try await ask(transport, endpoint, ids: round...round + 4)
            #expect(server.handshakeCount == Int(round))
            server.hangUp()
        }
        #expect(server.questionCount == 15)
    }

    @Test("a DoQ connection that the server let run out while idle is replaced")
    func aDoQConnectionThatRanOutIsReplaced() async throws {
        let server = try LocalDNSServer(.quic, identity: try TestPKI.identity(), idleTimeout: 300)
        try await server.start()
        defer { server.stop() }
        let transport = try transport()
        let endpoint = try endpoint(.quic, server)
        try await ask(transport, endpoint, ids: 1...1)
        try await Task.sleep(for: .milliseconds(800))  // the server's own idle time, which runs in the system's QUIC stack
        try await ask(transport, endpoint, ids: 2...2)
        #expect(server.handshakeCount == 2)
    }

    @Test("a DoQ pin mismatch fails with the reason and no question is sent")
    func aDoQPinMismatchFailsWithTheReason() async throws {
        let server = try LocalDNSServer(.quic, identity: try TestPKI.identity())
        try await server.start()
        defer { server.stop() }
        let wrong = try endpoint(.quic, server, pin: Data(repeating: 0x42, count: 32))
        let transport = try transport()
        await #expect(throws: ResolverError.pinMismatch) { try await transport.exchange(queryPacket(), endpoint: wrong, timeout: 10) }
        #expect(server.questionCount == 0)
    }
}
