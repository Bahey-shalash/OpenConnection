import Clocks
import Foundation
import PortsTestSupport
import Testing

@testable import DNSResolver

/// Connections that lead nowhere any more: the Mac slept, or it is on another network now.
extension DoHConnectionPoolTests {
    /// The idle timer counts uptime, which stands still during sleep, so only the wall clock tells that the server has long hung up.
    @Test("after a sleep an idle connection is not used again", arguments: ["h2", "http/1.1"])
    func afterASleepAnIdleConnectionIsNotUsedAgain(applicationProtocol: String) async throws {
        let network = ScriptedNetwork(applicationProtocol: applicationProtocol)
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        await clock.waitForSleepers(1)
        clock.setWallClock(to: clock.now().addingTimeInterval(3600))
        #expect(!network.links[0].closedByClient, "nothing happens while nobody asks")
        #expect(try await ask(transport, id: 2) == queryPacket(id: 2, response: true))
        #expect(network.links[0].closedByClient)
        #expect(network.seen.map(\.link) == [0, 1], "the query went out once, on a new connection")
    }

    @Test("a network change moves the queries in flight to a new connection", arguments: ["h2", "http/1.1"])
    func aNetworkChangeMovesTheQueriesInFlight(applicationProtocol: String) async throws {
        let network = ScriptedNetwork(applicationProtocol: applicationProtocol)
        network.react = { link, _ in link == 0 ? .silence : .answer }
        let transport = transport(network)
        defer { transport.closeConnections() }
        let waiting = Task { try await self.ask(transport, id: 1) }
        await until("the query to reach the server") { network.seen.count == 1 }
        transport.networkChanged()
        #expect(try await waiting.value == queryPacket(id: 1, response: true), "answered without waiting for the deadline")
        #expect(network.links[0].closedByClient)
        #expect(try await ask(transport, id: 2) == queryPacket(id: 2, response: true))
        #expect(network.linkCount == 2, "the new connection is kept")
    }

    @Test("a network change closes an idle connection and opens none")
    func aNetworkChangeClosesAnIdleConnection() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        transport.networkChanged()
        await until("the idle connection to be closed") { network.links[0].closedByClient }
        #expect(network.linkCount == 1)
    }
}
