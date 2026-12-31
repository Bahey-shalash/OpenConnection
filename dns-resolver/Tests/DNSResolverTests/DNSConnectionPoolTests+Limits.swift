import Clocks
import Foundation
import PortsTestSupport
import Testing

@testable import DNSResolver

/// Questions nobody waits for any more, and connections that lead nowhere.
extension DNSConnectionPoolTests {
    /// The usual end of a slow question: another server answered first. Without this, a server whose handshake takes longer than the wait for
    /// the backup would never get a connection.
    @Test("a cancelled question lets the handshake finish, and the next question finds the connection ready")
    func aCancelledQuestionLetsTheHandshakeFinish() async throws {
        let server = ScriptedDNSServer(connects: false)
        let pool = pool(server)
        let question = Task { try await ask(pool, id: 1) }
        await clock.waitForSleepers(2)
        question.cancel()
        await #expect(throws: CancellationError.self) { try await question.value }
        #expect(!server.links[0].isClosed)
        server.links[0].send(.ready)
        #expect(try await ask(pool, id: 2) == answer(2))
        #expect(server.links.count == 1)
        #expect(server.links[0].asked.count == 1, "the cancelled question is not asked")
    }

    @Test("a handshake nobody waits for is given up at its limit")
    func aHandshakeNobodyWaitsForIsGivenUp() async throws {
        let server = ScriptedDNSServer(connects: false)
        let pool = pool(server)
        let question = Task { try await ask(pool, id: 1, timeout: 60) }
        await clock.waitForSleepers(2)
        question.cancel()
        _ = try? await question.value
        await until("the handshake limit alone") { clock.sleeperCount == 1 }
        clock.advance(by: DNSConnectionPool.handshakeLimit)
        await until("the close") { server.links[0].isClosed }
        #expect(pool.connectionCount == 0)
        #expect(server.links.count == 1)
    }

    @Test("a handshake that takes too long is started again while a question waits")
    func aSlowHandshakeIsStartedAgain() async throws {
        let server = ScriptedDNSServer(connects: false)
        let pool = pool(server)
        let question = Task { try await ask(pool, id: 1, timeout: 60) }
        await clock.waitForSleepers(2)
        clock.advance(by: DNSConnectionPool.handshakeLimit)
        await until("a second handshake") { server.links.count == 2 }
        #expect(server.links[0].isClosed)
        server.links[0].send(.ready)  // too late: this one was replaced
        server.links[1].send(.ready)
        #expect(try await question.value == answer(1))
        #expect(server.links[0].asked.isEmpty)
    }

    @Test("a question that times out ends the handshake and leaves no timer")
    func aTimeoutEndsTheHandshake() async throws {
        let server = ScriptedDNSServer(connects: false)
        let pool = pool(server)
        let question = Task { try await ask(pool, id: 1, timeout: 1) }
        await clock.waitForSleepers(2)
        clock.advance(by: 1)
        await #expect(throws: ResolverError.timeout) { try await question.value }
        await until("the close") { server.links[0].isClosed && clock.sleeperCount == 0 }
        #expect(pool.connectionCount == 0)
    }

    @Test("the late answer to a cancelled question is dropped and proves the connection alive")
    func aLateAnswerProvesTheConnectionAlive() async throws {
        let server = ScriptedDNSServer(answers: false)
        let pool = pool(server)
        let cancelled = Task { try await ask(pool, id: 1) }
        await until("the question") { server.links.first?.asked.count == 1 }
        cancelled.cancel()
        _ = try? await cancelled.value
        server.links[0].answer(0)
        _ = pool.connectionCount  // the answer has been handled
        clock.advance(by: DNSConnectionPool.silenceLimit)
        let next = Task { try await ask(pool, id: 2) }
        await until("the next question") { server.links[0].asked.count == 2 }
        server.links[0].answer(1)
        #expect(try await next.value == answer(2))
        #expect(server.links.count == 1)
    }

    @Test("after three seconds of silence the next question gets a new connection and the waiting one moves along")
    func aSilentConnectionIsReplaced() async throws {
        let server = ScriptedDNSServer(answers: false)
        let pool = pool(server)
        async let first = ask(pool, id: 1)
        await until("the question") { server.links.first?.asked.count == 1 }
        await clock.waitForSleepers(1)
        clock.advance(by: DNSConnectionPool.silenceLimit)
        async let second = ask(pool, id: 2)
        await until("both on a new connection") { server.links.count == 2 && server.links[1].asked.count == 2 }
        #expect(server.links[0].isClosed)
        server.links[1].answer(0)
        server.links[1].answer(1)
        #expect(try await [first, second] == [answer(1), answer(2)])
    }

    @Test("a network change moves the questions in flight, closes idle connections and opens none for them")
    func aNetworkChangeMovesTheQuestionsInFlight() async throws {
        let server = ScriptedDNSServer(answers: false)
        let pool = pool(server)
        let question = Task { try await ask(pool, id: 1) }
        await until("the question") { server.links.first?.asked.count == 1 }
        pool.renew()
        await until("the question again") { server.links.count == 2 && server.links[1].asked.count == 1 }
        #expect(server.links[0].isClosed)
        server.links[1].answer(0)
        #expect(try await question.value == answer(1))
        pool.renew()
        #expect(pool.connectionCount == 0)
        #expect(server.links[1].isClosed)
        #expect(server.links.count == 2)
    }

    /// The idle timer counts uptime, which stands still during sleep, so only the wall clock tells that the server has long hung up.
    /// A clock that was set back in the meantime tells nothing about the time that passed.
    @Test("after a sleep an idle connection is not used again", arguments: [3600.0, -3600])
    func afterASleepAnIdleConnectionIsNotUsedAgain(clockMovedBy change: TimeInterval) async throws {
        let server = ScriptedDNSServer()
        let pool = pool(server)
        _ = try await ask(pool, id: 1)
        await until("the idle timer alone") { clock.sleeperCount == 1 }
        clock.setWallClock(to: clock.now().addingTimeInterval(change))
        #expect(try await ask(pool, id: 2) == answer(2))
        #expect(server.links.map(\.asked.count) == [1, 1])
        #expect(server.links[0].isClosed)
    }
}
