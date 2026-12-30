import Clocks
import Foundation
import PortsTestSupport
import Testing

@testable import DNSResolver

// The DoT and DoQ connection pool over scripted connections (`DNSConnectionPoolFakes.swift`) and a manual clock.

struct DNSConnectionPoolTests {
    let clock = ManualClock()
    func pool(_ server: ScriptedDNSServer) -> DNSConnectionPool { DNSConnectionPool(factory: server, clock: clock) }
    func ask(_ pool: DNSConnectionPool, id: UInt16, name: String = "resolver.test", pin: Data? = nil, timeout: TimeInterval = 5) async throws -> Data {
        let endpoint = try ResolverEndpoint(kind: .tls, host: "192.0.2.7", serverName: name, spkiSHA256: pin)
        return try await pool.exchange(queryPacket(id: id), endpoint: endpoint, timeout: timeout)
    }
    func answer(_ id: UInt16) -> Data { queryPacket(id: id, response: true) }

    @Test("questions one after another use one connection")
    func sequentialQuestionsUseOneConnection() async throws {
        let server = ScriptedDNSServer()
        let pool = pool(server)
        for id in 1...6 as ClosedRange<UInt16> { #expect(try await ask(pool, id: id) == answer(id)) }
        #expect(server.links.count == 1)
        #expect(server.links[0].asked.count == 6)
    }

    @Test("questions at the same time share one handshake and may be answered in any order")
    func concurrentQuestionsShareOneConnection() async throws {
        let server = ScriptedDNSServer(connects: false, answers: false)
        let pool = pool(server)
        async let first = ask(pool, id: 1)
        async let second = ask(pool, id: 2)
        async let third = ask(pool, id: 3)
        await clock.waitForSleepers(4)  // three deadlines and the handshake limit
        #expect(server.links.count == 1)
        #expect(server.links[0].asked.isEmpty, "nothing is asked before the server is authenticated")
        server.links[0].send(.ready)
        await until("the three questions") { server.links[0].asked.count == 3 }
        for position in [2, 0, 1] { server.links[0].answer(position) }
        #expect(try await [first, second, third] == [answer(1), answer(2), answer(3)])
        #expect(server.links.count == 1)
    }

    @Test("a connection is shared only between questions that authenticate the same server")
    func connectionsAreSharedOnlyBetweenEqualServers() async throws {
        let server = ScriptedDNSServer()
        let pool = pool(server)
        _ = try await ask(pool, id: 1)
        _ = try await ask(pool, id: 2, name: "other.test")
        _ = try await ask(pool, id: 3, pin: Data(repeating: 1, count: 32))
        #expect(server.links.map(\.asked.count) == [1, 1, 1])
    }

    @Test("a connection nobody uses is closed after the idle time, and nothing is left running")
    func anIdleConnectionIsClosed() async throws {
        let server = ScriptedDNSServer()
        let pool = pool(server)
        _ = try await ask(pool, id: 1)
        await until("the idle timer alone") { clock.sleeperCount == 1 }
        clock.advance(by: DNSConnectionPool.defaultIdleTimeout)
        await until("the idle close") { server.links[0].isClosed }
        #expect(pool.connectionCount == 0)
        await until("no timer") { clock.sleeperCount == 0 }
        #expect(try await ask(pool, id: 2) == answer(2))
        #expect(server.links.count == 2)
    }

    @Test("a server that closes an idle connection is asked again on a new one, and only when there is a question")
    func aServerMayCloseAnIdleConnection() async throws {
        let server = ScriptedDNSServer()
        let pool = pool(server)
        _ = try await ask(pool, id: 1)
        server.links[0].send(.failed(ResolverError.transport("closed")))
        await until("the connection to be dropped") { server.links[0].isClosed }
        #expect(pool.connectionCount == 0)
        #expect(server.links.count == 1)
        #expect(try await ask(pool, id: 2) == answer(2))
        #expect(server.links.count == 2)
    }

    @Test("a question that meets the server's close is asked again on a new connection")
    func aQuestionThatMeetsTheCloseIsAskedAgain() async throws {
        let server = ScriptedDNSServer(answers: false)
        let pool = pool(server)
        async let first = ask(pool, id: 1)
        async let second = ask(pool, id: 2)
        await until("both questions") { server.links.first?.asked.count == 2 }
        server.links[0].send(.failed(ResolverError.transport("closed")))
        await until("both questions again") { server.links.count == 2 && server.links[1].asked.count == 2 }
        #expect(server.links[1].asked.map { $0[1] } == server.links[0].asked.map { $0[1] })
        server.links[1].answer(0)
        server.links[1].answer(1)
        #expect(try await [first, second] == [answer(1), answer(2)])
    }

    @Test("a server that never answers and always hangs up is not asked for ever")
    func aServerThatAlwaysHangsUpIsGivenUp() async throws {
        let server = ScriptedDNSServer(answers: false)
        let pool = pool(server)
        let question = Task { try await ask(pool, id: 1) }
        for link in 0..<2 {
            await until("question on connection \(link)") { server.links.count > link && server.links[link].asked.count == 1 }
            server.links[link].send(.failed(ResolverError.transport("closed")))
        }
        await #expect(throws: ResolverError.transport("closed")) { try await question.value }
        #expect(server.links.count == 2)
        #expect(pool.connectionCount == 0)
    }

    @Test("a server that hangs up after every answer still answers questions asked together")
    func aServerThatHangsUpAfterEveryAnswerStillAnswers() async throws {
        let server = ScriptedDNSServer(answers: false)
        let pool = pool(server)
        async let first = ask(pool, id: 1)
        async let second = ask(pool, id: 2)
        async let third = ask(pool, id: 3)
        async let fourth = ask(pool, id: 4)
        for link in 0..<4 {
            await until("the questions on connection \(link)") { server.links.count > link && !server.links[link].asked.isEmpty }
            if link == 0 { await until("all four") { server.links[0].asked.count == 4 } }
            server.links[link].answer(0)
            server.links[link].send(.failed(ResolverError.transport("closed")))
        }
        #expect(try await [first, second, third, fourth] == [answer(1), answer(2), answer(3), answer(4)])
    }

    @Test("a refused server fails its questions at once with the reason, without another try")
    func aRefusedServerFailsAtOnce() async throws {
        let server = ScriptedDNSServer(connects: false)
        let pool = pool(server)
        let question = Task { try await ask(pool, id: 1) }
        await until("the handshake") { server.links.count == 1 }
        await clock.waitForSleepers(2)
        server.links[0].send(.failed(ResolverError.pinMismatch))
        await #expect(throws: ResolverError.pinMismatch) { try await question.value }
        #expect(server.links.count == 1)
        #expect(pool.connectionCount == 0)
    }
}
