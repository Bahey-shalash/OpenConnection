import Clocks
import Foundation

// Connection reuse for DNS over TLS (RFC 7858 section 3.4) and DNS over QUIC (RFC 9250 section 5.5). Each server has one connection, and
// every question to it goes over that one, several at a time. It is opened when a question needs it and closed after `idleTimeout` without
// one; nothing is ever sent to keep it open. A server may close it at any moment, so a question that was on it then is asked again on a new
// one within its own deadline. After a network change every question in flight moves to a new connection (`renew`).
//
// Everything below is confined to `DNSConnectionPool.queue`; ReviewedSendables.swift says why that makes the classes safe to share.

enum DNSLinkEvent {
    /// The handshake finished, and so the server is authenticated.
    case ready
    /// The answer to the question asked with this tag, with the question's own transaction ID.
    case answer(tag: Int, Data)
    /// The connection is unusable. `ResolverError.transport` when it was lost, anything else when the server is refused.
    case failed(Error)
}
/// One authenticated connection to a server. All events arrive on the queue given to `start`, never from inside `ask` or `close`.
protocol DNSLink: AnyObject, Sendable {
    func start(queue: DispatchQueue, handler: @escaping @Sendable (DNSLinkEvent) -> Void)
    func ask(_ query: Data, tag: Int)
    func close()
}
protocol DNSLinkFactory: Sendable {
    func makeLink(endpoint: ResolverEndpoint) throws -> any DNSLink
}

final class DNSConnectionPool {
    static let defaultIdleTimeout: TimeInterval = 30
    /// How long a handshake may take before it is started again, or given up when nobody waits for it any more.
    static let handshakeLimit: TimeInterval = 5
    /// A connection on which nothing came back for this long after a question is taken for dead, and the next question gets a new one.
    static let silenceLimit: TimeInterval = 3
    private let queue = DispatchQueue(label: "local.openconnection.dns.pool")
    private let factory: any DNSLinkFactory
    private let idleTimeout: TimeInterval
    private let clock: any WallClock
    private var servers: [String: DNSPooledServer] = [:]
    private var nextTag = 0

    init(factory: any DNSLinkFactory, idleTimeout: TimeInterval = DNSConnectionPool.defaultIdleTimeout, clock: any WallClock = SystemClock()) {
        self.factory = factory
        self.idleTimeout = idleTimeout
        self.clock = clock
    }

    /// Asks one question. `timeout` bounds the whole call, a new connection and a repeat included.
    func exchange(_ query: Data, endpoint: ResolverEndpoint, timeout: TimeInterval) async throws -> Data {
        let question = DNSPooledQuestion(query: query, queue: queue, clock: clock)
        return try await question.exchange.run(
            timeout: timeout,
            start: { self.begin(question, endpoint: endpoint) },
            expire: { self.leave(question, ResolverError.timeout, timedOut: true) },
            cancel: { self.leave(question, CancellationError(), timedOut: false) })
    }

    /// Connections that are open or being made. Lets a test see an idle close.
    var connectionCount: Int { queue.sync { servers.values.count { $0.link != nil } } }

    /// The network changed, so every connection may lead nowhere: closes them all and asks what was in flight again on new ones.
    func renew() {
        queue.async { [self] in for server in servers.values { reconnect(server) } }
    }

    // MARK: Questions

    private func begin(_ question: DNSPooledQuestion, endpoint: ResolverEndpoint) {
        question.tag = nextTag
        nextTag += 1
        let key = endpoint.connectionKey
        let server = servers[key] ?? DNSPooledServer(key: key, endpoint: endpoint)
        servers[key] = server
        question.server = server
        let unusable = server.link == nil || isStale(server) || isSilent(server)
        server.questions[question.tag] = question
        if unusable { reconnect(server) } else if server.isReady { ask(question, server) }
    }

    /// Ends a question early (deadline or cancellation). The connection stays: the answer may still come, and the next question uses it.
    private func leave(_ question: DNSPooledQuestion, _ error: Error, timedOut: Bool) {
        guard question.exchange.finish(.failure(error)), let server = question.server else { return }
        server.questions[question.tag] = nil
        guard server.questions.isEmpty else { return }
        // A cancelled question was answered by another server first. The handshake goes on, so that the next question finds this one ready.
        if timedOut && !server.isReady { reconnect(server) } else { rest(server) }
    }

    private func ask(_ question: DNSPooledQuestion, _ server: DNSPooledServer) {
        stopTimer(server)
        server.silentSince = server.silentSince ?? clock.uptime()
        server.link?.ask(question.query, tag: question.tag)
    }

    // MARK: Connections

    /// Closes the connection to `server` and, if questions wait, opens another one and asks them all on it.
    private func reconnect(_ server: DNSPooledServer) {
        stopTimer(server)
        server.link?.close()
        server.link = nil
        server.isReady = false
        server.answered = 0
        server.silentSince = nil
        guard !server.questions.isEmpty else {
            servers[server.key] = nil
            return
        }
        do {
            let link = try factory.makeLink(endpoint: server.endpoint)
            server.link = link
            server.timer = ClockTimer(after: Self.handshakeLimit, clock: clock, queue: queue) { self.reconnect(server) }
            link.start(queue: queue) { [weak link] event in
                // An event of a connection that has been replaced says nothing about the present one.
                guard let link, server.link === link else { return }
                self.handle(event, server)
            }
        } catch {
            for question in server.questions.values { question.exchange.finish(.failure(error)) }
            server.questions = [:]
            servers[server.key] = nil
        }
    }

    private func handle(_ event: DNSLinkEvent, _ server: DNSPooledServer) {
        switch event {
        case .ready:
            guard !server.isReady else { return }
            server.isReady = true
            stopTimer(server)
            for question in server.questions.values.sorted(by: { $0.tag < $1.tag }) { ask(question, server) }
            rest(server)
        case .answer(let tag, let answer):
            server.answered += 1
            server.silentSince = nil
            server.questions.removeValue(forKey: tag)?.exchange.finish(.success(answer))
            rest(server)
        case .failed(let error): lost(server, error)
        }
    }

    /// The connection is gone. Questions that were on a working one are repeated; if it never worked, they learn why.
    private func lost(_ server: DNSPooledServer, _ error: Error) {
        var repeatable = 0
        // Some servers close after each answer, so a connection that did answer earns its questions more tries.
        if server.isReady, case ResolverError.transport = error { repeatable = server.answered > 0 ? 3 : 1 }
        for (tag, question) in server.questions {
            question.repeats += 1
            guard question.repeats > repeatable else { continue }
            server.questions[tag] = nil
            question.exchange.finish(.failure(error))
        }
        reconnect(server)
    }

    // MARK: Idle

    /// Starts the idle time of a connection nobody waits on.
    private func rest(_ server: DNSPooledServer) {
        guard server.isReady, server.questions.isEmpty, server.timer == nil else { return }
        server.idleSince = clock.now()
        server.timer = ClockTimer(after: idleTimeout, clock: clock, queue: queue) { self.reconnect(server) }
    }
    private func stopTimer(_ server: DNSPooledServer) {
        server.timer?.cancel()
        server.timer = nil
        server.idleSince = nil
    }
    /// Idle for longer than the idle timeout, although its timer has not fired: the Mac slept, and the server did not wait.
    private func isStale(_ server: DNSPooledServer) -> Bool {
        server.idleSince.map { clock.now().timeIntervalSince($0) > idleTimeout } ?? false
    }
    private func isSilent(_ server: DNSPooledServer) -> Bool { server.silentSince.map { clock.uptime() - $0 >= Self.silenceLimit } ?? false }
}

/// One server, its questions without an answer yet, and the connection to it.
final class DNSPooledServer {
    let key: String, endpoint: ResolverEndpoint
    /// By tag. They are asked as soon as the connection is ready.
    var questions: [Int: DNSPooledQuestion] = [:]
    var link: (any DNSLink)?
    var isReady = false
    /// Answers the present connection has delivered.
    var answered = 0
    /// Uptime of the first question after the last answer; nil when nothing was asked since.
    var silentSince: TimeInterval?
    /// The handshake limit of a connection being made, or the idle time of one nobody waits on.
    var timer: ClockTimer?
    /// Wall time. The idle timer stands still while the Mac sleeps.
    var idleSince: Date?
    init(key: String, endpoint: ResolverEndpoint) {
        self.key = key
        self.endpoint = endpoint
    }
}

final class DNSPooledQuestion {
    let query: Data
    /// The completion lifecycle: the caller's continuation, the deadline and the exactly-once outcome.
    let exchange: DeadlineExchange<Data>
    var tag = 0
    /// How many connections were lost under this question.
    var repeats = 0
    var server: DNSPooledServer?
    init(query: Data, queue: DispatchQueue, clock: any WallClock) {
        self.query = query
        exchange = DeadlineExchange(queue: queue, clock: clock)
    }
}
