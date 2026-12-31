import Clocks
import Foundation
import PortsTestSupport
import Testing

@testable import DNSResolver

/// Connections that lead nowhere any more: the Mac slept, or it is on another network now.
extension DoHConnectionPoolTests {
    /// The idle timer counts uptime, which stands still during sleep, so only the wall clock tells that the server has long hung up.
    /// A clock that was set back in the meantime tells nothing about the time that passed.
    @Test("after a sleep an idle connection is not used again", arguments: ["h2", "http/1.1"], [3600.0, -3600])
    func afterASleepAnIdleConnectionIsNotUsedAgain(applicationProtocol: String, clockMovedBy change: TimeInterval) async throws {
        let network = ScriptedNetwork(applicationProtocol: applicationProtocol)
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        await clock.waitForSleepers(1)
        clock.setWallClock(to: clock.now().addingTimeInterval(change))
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

    /// The usual end of a slow query: the backup server answered first. Without this, a server whose handshake takes longer than the wait
    /// for the backup would never get a connection.
    @Test("a cancelled query lets the handshake finish, and the next query finds the connection ready", arguments: ["h2", "http/1.1"])
    func aCancelledQueryLetsTheHandshakeFinish(applicationProtocol: String) async throws {
        let network = ScriptedNetwork(applicationProtocol: applicationProtocol)
        network.holdHandshake = true
        let transport = transport(network)
        defer { transport.closeConnections() }
        let query = Task { try await self.ask(transport, id: 1) }
        await until("the handshake") { network.linkCount == 1 }
        query.cancel()
        await #expect(throws: CancellationError.self) { try await query.value }
        #expect(!network.links[0].closedByClient)
        network.links[0].finishHandshake()
        #expect(try await ask(transport, id: 2) == queryPacket(id: 2, response: true))
        #expect(network.linkCount == 1)
        #expect(network.seen.count == 1, "the cancelled query is not sent")
    }

    @Test("a handshake nobody waits for is given up after five seconds")
    func aHandshakeNobodyWaitsForIsGivenUp() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.holdHandshake = true
        let transport = transport(network)
        defer { transport.closeConnections() }
        let query = Task { try await self.ask(transport, id: 1, timeout: 60) }
        await until("the handshake") { network.linkCount == 1 }
        await clock.waitForSleepers(2)
        query.cancel()
        _ = try? await query.value
        await until("the handshake limit alone") { clock.sleeperCount == 1 }
        clock.advance(by: 5)
        await until("the close") { network.links[0].closedByClient }
        #expect(network.linkCount == 1)
    }

    /// Queries that overlap: at every moment one waits whose own deadline has not come, and only a deadline with nobody left ended the
    /// connection. After the server came back every lookup still failed, for as long as programs kept asking.
    @Test("a handshake that leads nowhere is started again although queries keep coming", arguments: ["h2", "http/1.1"])
    func aStalledHandshakeIsStartedAgain(applicationProtocol: String) async throws {
        let network = ScriptedNetwork(applicationProtocol: applicationProtocol)
        network.holdHandshake = true
        let transport = transport(network)
        defer { transport.closeConnections() }
        let first = Task { try await self.ask(transport, id: 1) }
        await clock.waitForSleepers(2)
        clock.advance(by: 3)
        let second = Task { try await self.ask(transport, id: 2) }
        await clock.waitForSleepers(3)
        network.holdHandshake = false  // the server is back; the packets of the first handshake are lost
        clock.advance(by: 2)
        _ = try? await first.value
        #expect(try await second.value == queryPacket(id: 2, response: true))
        #expect(network.links[0].closedByClient)
        #expect(network.linkCount == 2)
    }

    @Test("after three seconds of silence the next query gets a new connection and the waiting one moves along")
    func aSilentConnectionIsReplaced() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.react = { link, n in link == 0 && n > 1 ? .silence : .answer }
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        let waiting = Task { try await self.ask(transport, id: 2) }
        await until("the query to reach the server") { network.seen.count == 2 }
        clock.advance(by: 3)
        #expect(try await ask(transport, id: 3) == queryPacket(id: 3, response: true))
        #expect(try await waiting.value == queryPacket(id: 2, response: true))
        #expect(network.links[0].closedByClient)
        #expect(network.linkCount == 2)
    }

    /// A server owes no answer to a cancelled query, so its silence about it must not cost the connection.
    @Test("a cancelled query costs the connection only if the server has gone quiet", arguments: [true, false])
    func aCancelledQueryCostsOnlyADeadConnection(alive: Bool) async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.answersPing = alive
        network.react = { link, n in link == 0 && n == 2 ? .silence : .answer }
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        let query = Task { try await self.ask(transport, id: 2) }
        await until("the query to reach the server") { network.seen.count == 2 }
        query.cancel()
        _ = try? await query.value
        await until("the reset") { network.resetStreams.count == 1 }
        _ = transport.pool.connectionCount  // what the server said to the PING has been handled
        clock.advance(by: 3)
        #expect(try await ask(transport, id: 3) == queryPacket(id: 3, response: true))
        #expect(network.linkCount == (alive ? 1 : 2))
    }
}
