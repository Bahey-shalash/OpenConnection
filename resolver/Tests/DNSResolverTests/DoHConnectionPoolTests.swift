import Clocks
import Foundation
import PortsTestSupport
import Testing

@testable import DNSResolver

// The DoH connection pool over a scripted network that counts the connections it is asked for (`ScriptedNetwork`, in
// `DoHConnectionPoolFakes.swift`). The client's time is a manual clock and so is the scripted server's.

struct DoHConnectionPoolTests {
    /// The client's time: request deadlines and idle timeouts.
    private let clock = ManualClock()
    private func endpoint(_ name: String = "resolver.test", pin: Data? = nil) throws -> ResolverEndpoint {
        try ResolverEndpoint(kind: .https, host: name, url: URL(string: "https://\(name)/dns-query"), spkiSHA256: pin, bootstrapAddress: "192.0.2.7")
    }
    private func transport(_ network: ScriptedNetwork, idle: TimeInterval = 30) -> HTTPSDNSTransport {
        HTTPSDNSTransport(linkFactory: network, idleTimeout: idle, clock: clock)
    }
    private func ask(_ transport: HTTPSDNSTransport, id: UInt16, endpoint: ResolverEndpoint? = nil, timeout: TimeInterval = 5) async throws -> Data {
        try await transport.exchange(queryPacket(id: id), endpoint: try endpoint ?? self.endpoint(), timeout: timeout)
    }
    private func askAll(_ transport: HTTPSDNSTransport, count: Int, timeout: TimeInterval = 5) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<count {
                group.addTask {
                    let id = UInt16(0x100 + n)
                    let response = try await self.ask(transport, id: id, timeout: timeout)
                    #expect(response == queryPacket(id: id, response: true))
                }
            }
            try await group.waitForAll()
        }
    }

    // MARK: HTTP/2

    @Test("sequential queries over HTTP/2 use one connection")
    func sequentialQueriesOverHTTP2UseOneConnection() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        let transport = transport(network)
        defer { transport.closeConnections() }
        for n in 0..<6 {
            let response = try await ask(transport, id: UInt16(n))
            #expect(response == queryPacket(id: UInt16(n), response: true), "the app-facing transaction ID is still restored per query")
        }
        #expect(network.linkCount == 1)
        #expect(network.seen.map(\.stream) == [1, 3, 5, 7, 9, 11], "six streams on one connection")
        #expect(network.seen.allSatisfy { $0.query.prefix(2) == Data([0, 0]) }, "wire ID zero on every reused exchange")
    }

    @Test("concurrent queries over HTTP/2 are multiplexed on one connection")
    func concurrentQueriesOverHTTP2AreMultiplexedOnOneConnection() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.react = { _, n in n <= 8 ? .answerAfter(0.15) : .answer }
        let transport = transport(network)
        defer { transport.closeConnections() }
        let eight = Task { try await self.askAll(transport, count: 8) }
        await network.serverClock.waitForSleepers(8)  // all eight are on the wire and the server is holding every answer
        network.serverClock.advance(by: 0.15)
        try await eight.value
        #expect(network.linkCount == 1)
        #expect(network.maximumInFlight == 8, "all eight were outstanding together")
        #expect(Set(network.seen.compactMap(\.stream)).count == 8)
        // And the same connection serves a later query.
        _ = try await ask(transport, id: 1)
        #expect(network.linkCount == 1)
    }

    @Test("a closed connection triggers one reconnect and the query succeeds")
    func closedConnectionTriggersOneReconnectAndTheQuerySucceeds() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.react = { link, n in link == 0 && n == 2 ? .closeConnection : .answer }
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        let response = try await ask(transport, id: 2)  // reaches a connection the server has dropped
        #expect(response == queryPacket(id: 2, response: true))
        #expect(network.linkCount == 2, "exactly one reconnect")
        #expect(network.seen.map(\.link) == [0, 0, 1])
        #expect(network.links[0].closedByClient)
        _ = try await ask(transport, id: 3)
        #expect(network.linkCount == 2, "the new connection is reused")
    }

    @Test("a GOAWAY moves the unprocessed query to a new connection")
    func goAwayMovesTheUnprocessedQueryToANewConnection() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.react = { link, n in link == 0 && n == 2 ? .goAway(lastStream: 1) : .answer }  // stream 3 was not processed
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        #expect(try await ask(transport, id: 2) == queryPacket(id: 2, response: true))
        #expect(network.linkCount == 2)
        #expect(network.links[0].closedByClient, "a drained GOAWAY connection is closed, not kept")
    }

    @Test("a refused stream is repeated once")
    func refusedStreamIsRepeatedOnce() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.react = { _, n in n == 1 ? .refuseStream : .answer }
        let transport = transport(network)
        defer { transport.closeConnections() }
        #expect(try await ask(transport, id: 4) == queryPacket(id: 4, response: true))
        #expect(network.seen.count == 2)
    }

    @Test("the retry is limited to one and a fresh connection that fails is not retried")
    func retryIsLimitedToOneAndAFreshConnectionThatFailsIsNotRetried() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.react = { link, n in link == 0 && n == 1 ? .answer : .closeConnection }
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        let retried = await #expect(throws: ResolverError.self, "answered") { try await ask(transport, id: 2) }
        guard case .transport? = retried else {
            Issue.record("a lost connection is a transport failure")
            return
        }
        #expect(network.linkCount == 2, "one retry, then the error is reported")
        #expect(network.seen.count == 3)
        // A connection that never delivered anything is not retried at all.
        let broken = ScriptedNetwork(applicationProtocol: "h2")
        broken.react = { _, _ in .closeConnection }
        let second = self.transport(broken)
        defer { second.closeConnections() }
        let unretried = await #expect(throws: ResolverError.self, "answered") { try await ask(second, id: 1) }
        guard case .transport? = unretried else {
            Issue.record("a lost connection is a transport failure")
            return
        }
        #expect(broken.linkCount == 1)
    }

    @Test("an idle connection is closed after the timeout and an active one is not")
    func idleConnectionIsClosedAfterTheTimeoutAndAnActiveOneIsNot() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        let transport = transport(network, idle: 0.5)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        await clock.waitForSleepers(1)  // the idle timer
        clock.advance(by: 0.3)
        #expect(!network.links[0].closedByClient, "still inside the idle window")
        _ = try await ask(transport, id: 2)  // restarts the idle clock
        await clock.waitForSleepers(1)
        clock.advance(by: 0.3)
        #expect(!network.links[0].closedByClient, "the second query restarted the clock")
        #expect(network.linkCount == 1)
        clock.advance(by: 0.6)
        await until("the idle connection to be closed") { network.links[0].closedByClient }
        _ = try await ask(transport, id: 3)
        #expect(network.linkCount == 2)
    }

    @Test("a server closing an idle connection is noticed before the next query")
    func serverClosingAnIdleConnectionIsNoticedBeforeTheNextQuery() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        network.links[0].serverHangsUp()
        await until("the client to drop the connection the server closed") { network.links[0].closedByClient }
        #expect(try await ask(transport, id: 2) == queryPacket(id: 2, response: true))
        #expect(network.linkCount == 2)
        #expect(network.seen.count == 2, "no request was lost on the dead connection, so nothing was repeated")
    }

    @Test("one query timing out leaves the shared connection in use")
    func oneQueryTimingOutLeavesTheSharedConnectionInUse() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.react = { _, n in n == 1 ? .silence : .answer }
        let transport = transport(network)
        defer { transport.closeConnections() }
        let first = Task { try await self.ask(transport, id: 1, timeout: 0.4) }
        await until("the query to reach the server") { network.seen.count == 1 }
        clock.advance(by: 0.4)
        await #expect(throws: ResolverError.timeout, "answered") { try await first.value }
        #expect(try await ask(transport, id: 2) == queryPacket(id: 2, response: true))
        #expect(network.linkCount == 1, "the other streams' connection survives one query's deadline")
        #expect(network.resetStreams == [1], "the server was told to stop working on the abandoned stream")
    }

    @Test("cancelling a query resets only its stream")
    func cancellationResetsOnlyThatStream() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.react = { _, n in n == 1 ? .silence : .answer }
        let transport = transport(network)
        defer { transport.closeConnections() }
        let task = Task { try await self.ask(transport, id: 1, timeout: 30) }
        await until("the query to reach the server") { network.seen.count == 1 }
        task.cancel()
        await #expect(throws: CancellationError.self, "answered") { try await task.value }
        #expect(try await ask(transport, id: 2) == queryPacket(id: 2, response: true))
        #expect(network.linkCount == 1)
        #expect(network.resetStreams == [1])
    }

    @Test("endpoints are never shared across names or pins")
    func endpointsAreNeverSharedAcrossNamesOrPins() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1, endpoint: try endpoint("one.test"))
        _ = try await ask(transport, id: 2, endpoint: try endpoint("one.test"))
        #expect(network.linkCount == 1)
        _ = try await ask(transport, id: 3, endpoint: try endpoint("two.test"))
        #expect(network.linkCount == 2, "another name needs its own authenticated connection")
        _ = try await ask(transport, id: 4, endpoint: try endpoint("one.test", pin: Data(repeating: 7, count: 32)))
        #expect(network.linkCount == 3, "a different pin is a different connection: a connection authenticated for one pin is never reused for another")
        _ = try await ask(transport, id: 5, endpoint: try endpoint("one.test", pin: Data(repeating: 7, count: 32)))
        #expect(network.linkCount == 3)
    }

    @Test("a failure to connect fails every waiting query without reconnecting")
    func failureToConnectFailsEveryWaitingQueryWithoutReconnecting() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.failToConnect = true
        let transport = transport(network)
        defer { transport.closeConnections() }
        var failures = 0
        await withTaskGroup(of: Bool.self) { group in
            for n in 0..<4 {
                group.addTask {
                    do {
                        _ = try await self.ask(transport, id: UInt16(n))
                        return false
                    } catch {
                        if case ResolverError.transport = error { return true }
                        return false
                    }
                }
            }
            for await failed in group where failed { failures += 1 }
        }
        #expect(failures == 4, "every waiting query learns the connect error")
        #expect(network.linkCount <= 4, "no reconnect loop")
    }

    @Test("a link factory error reaches the caller")
    func linkFactoryErrorReachesTheCaller() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.refuseLinks = true
        let transport = transport(network)
        await #expect(throws: ResolverError.invalidEndpoint, "answered") { try await ask(transport, id: 1) }
    }

    // MARK: HTTP/1.1

    @Test("sequential queries over HTTP/1.1 use one keep-alive connection")
    func sequentialQueriesOverHTTP11UseOneKeepAliveConnection() async throws {
        let network = ScriptedNetwork(applicationProtocol: "http/1.1")
        let transport = transport(network)
        defer { transport.closeConnections() }
        for n in 0..<5 { #expect(try await ask(transport, id: UInt16(n)) == queryPacket(id: UInt16(n), response: true)) }
        #expect(network.linkCount == 1)
        #expect(network.seen.count == 5)
        #expect(network.seen.allSatisfy { !$0.head.lowercased().contains("connection:") }, "keep-alive requests do not ask the server to close")
    }

    @Test("HTTP/1.1 opens a second connection only while the first is busy and caps at four")
    func http11OpensASecondConnectionOnlyWhileTheFirstIsBusyAndCapsAtFour() async throws {
        let network = ScriptedNetwork(applicationProtocol: "http/1.1")
        network.react = { _, _ in .answerAfter(0.1) }
        let transport = transport(network)
        defer { transport.closeConnections() }
        let pair = Task { try await self.askAll(transport, count: 2) }
        await network.serverClock.waitForSleepers(2)  // both queries are held by the server, so they overlap
        network.serverClock.advance(by: 0.1)
        try await pair.value
        #expect(network.linkCount == 2, "two overlapping queries need two connections")
        network.react = { _, _ in .answer }
        for n in 0..<3 { _ = try await ask(transport, id: UInt16(n)) }
        #expect(network.linkCount == 2, "sequential queries reuse them")
        network.react = { _, _ in .answerAfter(0.1) }
        let nine = Task { try await self.askAll(transport, count: 9) }
        for inFlight in [4, 4, 1] {  // four connections serve nine queries in three rounds
            await network.serverClock.waitForSleepers(inFlight)
            network.serverClock.advance(by: 0.1)
        }
        try await nine.value
        #expect(network.linkCount == 4, "never more than four")
        #expect(network.maximumInFlight == 4)
        #expect(network.seen.count == 2 + 3 + 9)
    }

    @Test("an HTTP/1.1 server closing after each answer gets a new connection per query")
    func http11ServerClosingAfterEachAnswerGetsANewConnectionPerQuery() async throws {
        let network = ScriptedNetwork(applicationProtocol: "http/1.1")
        network.closeAfterAnswer = true
        let transport = transport(network)
        defer { transport.closeConnections() }
        for n in 0..<4 { #expect(try await ask(transport, id: UInt16(n)) == queryPacket(id: UInt16(n), response: true)) }
        #expect(network.linkCount == 4, "`Connection: close` is honoured")
        #expect(network.seen.count == 4, "and nothing is repeated")
    }

    @Test("a stale HTTP/1.1 connection is retried once on a fresh one")
    func http11StaleConnectionIsRetriedOnceOnAFreshOne() async throws {
        let network = ScriptedNetwork(applicationProtocol: "http/1.1")
        network.react = { link, n in link == 0 && n == 2 ? .closeConnection : .answer }
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        #expect(try await ask(transport, id: 2) == queryPacket(id: 2, response: true))
        #expect(network.linkCount == 2)
        #expect(network.seen.map(\.link) == [0, 0, 1])
    }

    @Test("an HTTP/1.1 idle timeout and a cancellation close the connection")
    func http11IdleTimeoutAndCancellationCloseTheConnection() async throws {
        let network = ScriptedNetwork(applicationProtocol: "http/1.1")
        let transport = transport(network, idle: 0.3)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        await clock.waitForSleepers(1)  // the idle timer
        clock.advance(by: 0.8)
        await until("the idle connection to be closed") { network.links[0].closedByClient }
        network.react = { _, _ in .silence }
        let task = Task { try await self.ask(transport, id: 2, timeout: 30) }
        await until("the query to reach the server") { network.seen.count == 2 }
        task.cancel()
        await #expect(throws: CancellationError.self, "answered") { try await task.value }
        await until("the abandoned HTTP/1.1 connection to be closed") { network.links[1].closedByClient }
        #expect(network.links[1].closedByClient, "an HTTP/1.1 connection with an abandoned request cannot be reused")
    }

    @Test("no ALPN result means HTTP/1.1")
    func noALPNResultMeansHTTP11() async throws {
        let network = ScriptedNetwork(applicationProtocol: nil)
        let transport = transport(network)
        defer { transport.closeConnections() }
        for n in 0..<3 { _ = try await ask(transport, id: UInt16(n)) }
        #expect(network.linkCount == 1)
        #expect(network.seen.allSatisfy { $0.stream == nil })
    }
}
