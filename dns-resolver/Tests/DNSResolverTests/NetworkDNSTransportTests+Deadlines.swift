import Clocks
import Foundation
import PortsTestSupport
import Synchronization
import Testing

@testable import DNSResolver

// SRP-RES-03: the deadline and the cancel of a Network.framework exchange. A query ends exactly once, with `timeout` when the clock
// passes its budget and with the task's cancellation when the task is cancelled.

extension NetworkDNSTransportTests {
    private func udpEndpoint(_ port: UInt16) throws -> ResolverEndpoint { try ResolverEndpoint(kind: .udp, host: "127.0.0.1", port: port) }

    @Test("a network query ends with a timeout when the clock passes its budget")
    func networkQueryEndsWithTimeoutWhenTheClockPassesItsBudget() async throws {
        let silent = try SilentUDPPort()
        let clock = ManualClock()
        let transport = NetworkDNSTransport(clock: clock)
        let endpoint = try udpEndpoint(silent.port)
        let query = Task { try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 3) }
        await clock.waitForSleepers(2)  // the deadline and the retransmit timer, set once the first copy is sent
        clock.advance(by: 3)
        await #expect(throws: ResolverError.timeout, "a silent server answered") { try await query.value }
        await until("the exchange to drop its timers") { clock.sleeperCount == 0 }
    }

    @Test("cancelling a network query ends it with a cancellation and stops its timers")
    func cancellingANetworkQueryEndsItWithCancellationAndStopsItsTimers() async throws {
        let silent = try SilentUDPPort()
        let clock = ManualClock()
        let transport = NetworkDNSTransport(clock: clock)
        let endpoint = try udpEndpoint(silent.port)
        let query = Task { try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 3) }
        await clock.waitForSleepers(2)
        query.cancel()
        await #expect(throws: CancellationError.self, "a cancelled query answered") { try await query.value }
        await until("the exchange to drop its timers") { clock.sleeperCount == 0 }
    }
}

extension NetworkDNSTransportTests {
    @Test("a server that refuses the connection is given up at once, not at the deadline", arguments: [ResolverProtocol.tcp, .tls])
    func aRefusedConnectionEndsTheQueryAtOnce(kind: ResolverProtocol) async throws {
        let port = try refusingTCPPort()
        let clock = ManualClock()
        let transport = NetworkDNSTransport(clock: clock)
        let endpoint = try ResolverEndpoint(kind: kind, host: "127.0.0.1", port: port)
        let outcome = Mutex<ResolverError?>(nil)
        let query = Task {
            do { _ = try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 3) } catch { outcome.withLock { $0 = error as? ResolverError } }
        }
        await until("the refused query to end", limit: 5) { outcome.withLock { $0 } != nil }
        clock.advance(by: 3)  // ends a query that is still waiting
        await query.value
        #expect(outcome.withLock { $0 } != .timeout)
    }
}
