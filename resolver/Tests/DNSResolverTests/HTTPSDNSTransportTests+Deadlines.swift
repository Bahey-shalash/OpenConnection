import Clocks
import Foundation
import PortsTestSupport
import Testing

@testable import DNSResolver

// SRP-RES-03: the deadline and the cancel of a URLSession exchange, on a URL protocol that accepts every request and never answers.

private final class SilentURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
}

extension HTTPSDNSTransportTests {
    private func dohEndpoint() throws -> ResolverEndpoint {
        try ResolverEndpoint(kind: .https, host: "silent.invalid", url: URL(string: "https://silent.invalid/dns-query"))
    }
    private func silentSessions(clock: ManualClock) -> HTTPSDNSTransport {
        HTTPSDNSTransport(
            configurationForTesting: {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.protocolClasses = [SilentURLProtocol.self]
                return configuration
            }, clock: clock)
    }

    @Test("a URLSession query ends with a timeout when the clock passes its budget")
    func urlSessionQueryEndsWithTimeoutWhenTheClockPassesItsBudget() async throws {
        let clock = ManualClock()
        let transport = silentSessions(clock: clock)
        defer { transport.closeConnections() }
        let endpoint = try dohEndpoint()
        let query = Task { try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 3) }
        await clock.waitForSleepers(1)
        clock.advance(by: 3)
        await #expect(throws: ResolverError.timeout, "a silent server answered") { try await query.value }
    }

    @Test("cancelling a URLSession query ends it with a cancellation")
    func cancellingAURLSessionQueryEndsItWithCancellation() async throws {
        let clock = ManualClock()
        let transport = silentSessions(clock: clock)
        defer { transport.closeConnections() }
        let endpoint = try dohEndpoint()
        let query = Task { try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 3) }
        await clock.waitForSleepers(1)
        query.cancel()
        await #expect(throws: CancellationError.self, "a cancelled query answered") { try await query.value }
        await until("the deadline to be dropped") { clock.sleeperCount <= 1 }  // only the idle timer of the session may remain
    }
}
