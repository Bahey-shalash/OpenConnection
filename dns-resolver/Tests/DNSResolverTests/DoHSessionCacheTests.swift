import Clocks
import Foundation
import PortsTestSupport
import Testing

@testable import DNSResolver

// Connection reuse on the URLSession path of the DoH transport: sessions are counted by the configuration factory, requests by a URL
// protocol of the test's own. The protocol's counters are static, so the suite is serialized.

private final class CountingURLProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var handler: ((Int) throws -> Data)?
    nonisolated(unsafe) static var requests = 0
    nonisolated(unsafe) static var urls: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.requests += 1
        let number = Self.requests
        Self.urls.append(request.url?.absoluteString ?? "")
        let handler = Self.handler
        Self.lock.unlock()
        do {
            let reply = try handler!(number)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/dns-message", "Content-Length": String(reply.count)])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
    static func reset(_ handler: @escaping (Int) throws -> Data) {
        lock.lock()
        self.handler = handler
        requests = 0
        urls = []
        lock.unlock()
    }
}

private final class SessionCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

@Suite(.serialized)
struct DoHSessionCacheTests {
    private let clock = ManualClock()
    private func endpoint(_ name: String = "resolver.test") throws -> ResolverEndpoint {
        try ResolverEndpoint(kind: .https, host: name, url: URL(string: "https://\(name)/dns-query"))
    }
    private func transport(sessions: SessionCounter, idle: TimeInterval = 30) -> HTTPSDNSTransport {
        HTTPSDNSTransport(
            configurationForTesting: {
                _ = sessions.next()
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [CountingURLProtocol.self]
                return config
            }, idleTimeout: idle, clock: clock)
    }
    private let answer: (Int) throws -> Data = { _ in queryPacket(id: 0, response: true) }

    @Test("sequential and concurrent queries share one session")
    func sequentialAndConcurrentQueriesShareOneSession() async throws {
        CountingURLProtocol.reset(answer)
        let sessions = SessionCounter()
        let transport = transport(sessions: sessions)
        defer { transport.closeConnections() }
        for n in 0..<5 {
            #expect(
                try await transport.exchange(queryPacket(id: UInt16(n)), endpoint: try endpoint(), timeout: 5) == queryPacket(id: UInt16(n), response: true))
        }
        let shared = try endpoint()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<6 { group.addTask { _ = try await transport.exchange(queryPacket(id: UInt16(n)), endpoint: shared, timeout: 5) } }
            try await group.waitForAll()
        }
        #expect(sessions.count == 1, "one URLSession (so one connection pool) for eleven queries")
        #expect(CountingURLProtocol.requests == 11)
    }

    @Test("each resolver endpoint gets its own session")
    func eachResolverEndpointGetsItsOwnSession() async throws {
        CountingURLProtocol.reset(answer)
        let sessions = SessionCounter()
        let transport = transport(sessions: sessions)
        defer { transport.closeConnections() }
        _ = try await transport.exchange(queryPacket(), endpoint: try endpoint("one.test"), timeout: 5)
        _ = try await transport.exchange(queryPacket(), endpoint: try endpoint("two.test"), timeout: 5)
        _ = try await transport.exchange(queryPacket(), endpoint: try endpoint("one.test"), timeout: 5)
        #expect(sessions.count == 2)
    }

    @Test("a lost connection on a reused session is repeated once on a new session")
    func lostConnectionOnAReusedSessionIsRepeatedOnceOnANewSession() async throws {
        CountingURLProtocol.reset { number in
            if number == 2 { throw URLError(.networkConnectionLost) }
            return queryPacket(id: 0, response: true)
        }
        let sessions = SessionCounter()
        let transport = transport(sessions: sessions)
        defer { transport.closeConnections() }
        _ = try await transport.exchange(queryPacket(id: 1), endpoint: try endpoint(), timeout: 5)
        #expect(try await transport.exchange(queryPacket(id: 2), endpoint: try endpoint(), timeout: 5) == queryPacket(id: 2, response: true))
        #expect(sessions.count == 2, "the stale session was replaced")
        #expect(CountingURLProtocol.requests == 3)
        _ = try await transport.exchange(queryPacket(id: 3), endpoint: try endpoint(), timeout: 5)
        #expect(sessions.count == 2)
    }

    @Test("the retry is limited to one and never happens on a brand new session")
    func retryIsLimitedToOneAndNeverHappensOnABrandNewSession() async throws {
        CountingURLProtocol.reset { _ in throw URLError(.networkConnectionLost) }
        let sessions = SessionCounter()
        let transport = transport(sessions: sessions)
        defer { transport.closeConnections() }
        let first = await #expect(throws: ResolverError.self, "answered") {
            try await transport.exchange(queryPacket(), endpoint: try endpoint(), timeout: 5)
        }
        guard case .transport? = first else {
            Issue.record("\(String(describing: first))")
            return
        }
        #expect(CountingURLProtocol.requests == 1, "a new connection that fails is a real failure")
        CountingURLProtocol.reset { number in
            if number == 1 { return queryPacket(id: 0, response: true) }
            throw URLError(.networkConnectionLost)
        }
        _ = try await transport.exchange(queryPacket(), endpoint: try endpoint("other.test"), timeout: 5)
        let second = await #expect(throws: ResolverError.self, "answered") {
            try await transport.exchange(queryPacket(), endpoint: try endpoint("other.test"), timeout: 5)
        }
        guard case .transport? = second else {
            Issue.record("\(String(describing: second))")
            return
        }
        #expect(CountingURLProtocol.requests == 3, "first query, the failed reuse, and exactly one repeat")
    }

    @Test("an idle session is closed and replaced")
    func idleSessionIsClosedAndReplaced() async throws {
        CountingURLProtocol.reset(answer)
        let sessions = SessionCounter()
        let transport = transport(sessions: sessions, idle: 0.3)
        defer { transport.closeConnections() }
        _ = try await transport.exchange(queryPacket(), endpoint: try endpoint(), timeout: 5)
        _ = try await transport.exchange(queryPacket(), endpoint: try endpoint(), timeout: 5)
        #expect(sessions.count == 1)
        await clock.waitForSleepers(1)  // the session's idle timer
        clock.advance(by: 0.8)
        await until("the idle session to be dropped") { transport.openSessionCount == 0 }
        _ = try await transport.exchange(queryPacket(), endpoint: try endpoint(), timeout: 5)
        #expect(sessions.count == 2, "the idle session was invalidated, so its connection is closed")
    }

    @Test("a session that slept and one from before a network change are replaced", arguments: ["sleep", "sleep, then the clock set back", "network change"])
    func anOutdatedSessionIsReplaced(event: String) async throws {
        CountingURLProtocol.reset(answer)
        let sessions = SessionCounter()
        let transport = transport(sessions: sessions)
        defer { transport.closeConnections() }
        _ = try await transport.exchange(queryPacket(), endpoint: try endpoint(), timeout: 5)
        await clock.waitForSleepers(1)  // the session's idle timer
        switch event {
        case "network change": transport.networkChanged()
        case "sleep": clock.setWallClock(to: clock.now().addingTimeInterval(3600))
        default: clock.setWallClock(to: clock.now().addingTimeInterval(-3600))
        }
        _ = try await transport.exchange(queryPacket(), endpoint: try endpoint(), timeout: 5)
        #expect(sessions.count == 2)
    }

    /// URLSession keeps its delegate, so a session outlives a transport that is dropped. Its idle timer used to crash the process then.
    @Test("a transport may be dropped while a session is idle, and both go at the idle timeout")
    func aTransportMayBeDroppedWhileASessionIsIdle() async throws {
        CountingURLProtocol.reset { _ in queryPacket(id: 0, response: true) }
        var transport: HTTPSDNSTransport? = transport(sessions: SessionCounter())
        weak let cache = transport?.sessions
        _ = try await transport?.exchange(queryPacket(id: 1), endpoint: endpoint(), timeout: 5)
        await until("the idle timer alone") { clock.sleeperCount == 1 }
        transport = nil
        clock.advance(by: 30)
        await until("the session to close and let go of the cache") { cache == nil && clock.sleeperCount == 0 }
    }

    @Test("the timeout of one query does not disturb the session")
    func timeoutOfOneQueryDoesNotDisturbTheSession() async throws {
        // The first request is held by the server until the test lets it go (the limit only ends a regression's hang).
        let held = DispatchSemaphore(value: 0)
        CountingURLProtocol.reset { number in
            if number == 1 { _ = held.wait(timeout: .now() + 10) }
            return queryPacket(id: 0, response: true)
        }
        let sessions = SessionCounter()
        let transport = transport(sessions: sessions)
        defer { transport.closeConnections() }
        let shared = try endpoint()
        let first = Task { try await transport.exchange(queryPacket(id: 1), endpoint: shared, timeout: 0.4) }
        await until("the first query to reach the server") { CountingURLProtocol.requests == 1 }
        clock.advance(by: 0.4)
        await #expect(throws: ResolverError.timeout, "answered") { try await first.value }
        held.signal()
        #expect(try await transport.exchange(queryPacket(id: 2), endpoint: try endpoint(), timeout: 5) == queryPacket(id: 2, response: true))
        #expect(sessions.count == 1)
    }

    /// Until TCP gave the dead connection up, every lookup failed after its full time.
    @Test("a session on which nothing came back for a whole query is replaced, one that is only slow is not", arguments: [5, 2])
    func aSilentSessionIsReplaced(wait: TimeInterval) async throws {
        let held = DispatchSemaphore(value: 0)
        CountingURLProtocol.reset { number in
            if number == 2 { _ = held.wait(timeout: .now() + 10) }
            return queryPacket(id: 0, response: true)
        }
        let sessions = SessionCounter()
        let transport = transport(sessions: sessions)
        defer { transport.closeConnections() }
        let shared = try endpoint()
        _ = try await transport.exchange(queryPacket(id: 1), endpoint: shared, timeout: 5)
        let second = Task { try await transport.exchange(queryPacket(id: 2), endpoint: shared, timeout: wait) }
        await until("the second query to reach the server") { CountingURLProtocol.requests == 2 }
        clock.advance(by: wait)
        await #expect(throws: ResolverError.timeout) { try await second.value }
        held.signal()
        _ = try await transport.exchange(queryPacket(id: 3), endpoint: shared, timeout: 5)
        #expect(sessions.count == (wait == 5 ? 2 : 1))
        clock.advance(by: 5)
        _ = try await transport.exchange(queryPacket(id: 4), endpoint: shared, timeout: 5)
        #expect(sessions.count == (wait == 5 ? 2 : 1), "it answered, so time alone does not end it")
    }
}
