import Clocks
import Foundation

// Connection reuse for DoH over Network.framework (the bootstrap path). One pool serves every resolver endpoint of a
// transport: an HTTP/2 endpoint keeps one connection and multiplexes concurrent queries as streams on it; an HTTP/1.1
// endpoint keeps up to `maximumHTTP1Connections` keep-alive connections, using a further one only while the others are
// busy. Idle connections close after `idleTimeout`. A query whose reused connection turns out to be dead (closed by the
// server, GOAWAY, reset) is repeated once on a fresh connection within its original deadline. After a network change every query in
// flight moves to a fresh connection (`renew`), and a connection that sat idle while the Mac slept is not used again. Every connection is created
// by the `DoHLinkFactory`, which for the real network authenticates it exactly like before: SNI and certificate for the
// URL's host name plus the optional SPKI pin, in a verify block that runs on each new TLS handshake.
//
// Everything below is confined to `DoHConnectionPool.queue`; ReviewedSendables.swift says why that makes the classes safe to share.

enum DoHLinkEvent {
    /// The handshake finished (and so was authenticated) with this ALPN result.
    case ready(applicationProtocol: String?)
    case data(Data, endOfStream: Bool)
    /// The link is unusable. `ResolverError.transport` unless it was cancelled.
    case failed(Error)
}
/// One TLS connection to a resolver. All callbacks arrive on the queue given to `start`, never from inside `send` or `close`.
protocol DoHLink: AnyObject, Sendable {
    func start(queue: DispatchQueue, handler: @escaping @Sendable (DoHLinkEvent) -> Void)
    func send(_ data: Data, completion: @escaping @Sendable (Error?) -> Void)
    func close()
}
protocol DoHLinkFactory: Sendable {
    func makeLink(endpoint: ResolverEndpoint, bootstrapAddress: String) throws -> any DoHLink
}

extension ResolverEndpoint {
    /// Everything that decides how a connection is made and authenticated; connections are shared only between equal keys.
    var connectionKey: String {
        [
            kind.rawValue, host, String(port), serverName ?? "", url?.absoluteString ?? "", bootstrapAddress ?? "",
            spkiSHA256.map { $0.map { String(format: "%02x", $0) }.joined() } ?? ""
        ].joined(separator: "|")
    }
}

final class DoHConnectionPool {
    static let defaultIdleTimeout: TimeInterval = 30
    static let maximumHTTP1Connections = 4
    fileprivate let queue = DispatchQueue(label: "local.openconnection.doh.pool")
    fileprivate let idleTimeout: TimeInterval
    fileprivate let clock: any WallClock
    private let factory: any DoHLinkFactory
    private var endpoints: [String: DoHEndpointState] = [:]
    private var nextTag = 0

    init(factory: any DoHLinkFactory, idleTimeout: TimeInterval = DoHConnectionPool.defaultIdleTimeout, clock: any WallClock = SystemClock()) {
        self.factory = factory
        self.idleTimeout = idleTimeout
        self.clock = clock
    }

    /// One DoH exchange (`query` has wire ID zero). `timeout` bounds the whole call including a retry.
    func exchange(_ query: Data, endpoint: ResolverEndpoint, bootstrapAddress: String, target: DoHRequestTarget, timeout: TimeInterval) async throws -> Data {
        let request = DoHPooledRequest(query: query, queue: queue, clock: clock)
        return try await request.exchange.run(
            timeout: timeout,
            start: { self.begin(request, endpoint: endpoint, bootstrapAddress: bootstrapAddress, target: target) },
            expire: { [weak self] in self?.abort(request, ResolverError.timeout, timedOut: true) },
            cancel: { self.abort(request, CancellationError(), timedOut: false) })
    }

    /// Connections that are open now, whether idle or busy. Lets a test see an idle close.
    var connectionCount: Int { queue.sync { endpoints.values.reduce(0) { $0 + $1.connections.count } } }

    /// Closes every connection and fails everything waiting. For tests and orderly shutdown.
    func closeAll() {
        queue.sync {
            for state in endpoints.values {
                for connection in state.connections { connection.close() }
                let waiting = state.waiters
                state.waiters = []
                for request in waiting { request.finish(.failure(CancellationError())) }
            }
            endpoints.removeAll()
        }
    }

    /// The network changed, so every connection may lead nowhere: closes them all and asks what was in flight again on new ones, each query
    /// within its own deadline.
    func renew() {
        queue.async { [self] in
            for state in endpoints.values {
                for connection in state.connections { connection.handOver() }
                state.growthBlocked = false
                pump(state)
            }
        }
    }

    private func begin(_ request: DoHPooledRequest, endpoint: ResolverEndpoint, bootstrapAddress: String, target: DoHRequestTarget) {
        request.tag = nextTag
        nextTag += 1
        let key = endpoint.connectionKey
        let state = endpoints[key] ?? DoHEndpointState(key: key, endpoint: endpoint, bootstrapAddress: bootstrapAddress, target: target)
        endpoints[key] = state
        request.state = state
        state.waiters.append(request)
        pump(state)
    }

    /// Ends a request early (deadline or cancellation) and releases whatever it occupied.
    private func abort(_ request: DoHPooledRequest, _ error: Error, timedOut: Bool) {
        guard request.exchange.outcome == nil else { return }
        let connection = request.connection
        request.finish(.failure(error))
        guard let state = request.state else { return }
        if let connection {
            connection.abandon(request)
        } else {
            state.waiters.removeAll { $0 === request }
            if state.waiters.isEmpty {
                // A cancelled query was answered by another server first. The handshake goes on, so that the next query finds this one ready.
                if timedOut { for connection in state.connections where connection.isConnecting { connection.close() } }
            }
        }
        pump(state)
    }

    /// Hands waiting requests to connections that can take them and opens connections where none can.
    fileprivate func pump(_ state: DoHEndpointState) {
        if !state.waiters.isEmpty {
            for connection in state.connections where connection.isStale { connection.close() }
            for connection in state.connections where connection.isSilent { connection.handOver() }
        }
        while let request = state.waiters.first, let connection = state.connections.first(where: \.canAccept) {
            state.waiters.removeFirst()
            connection.submit(request)
        }
        if !state.waiters.isEmpty {
            func live() -> [DoHPooledConnection] { state.connections.filter(\.isUsable) }
            if live().isEmpty {
                open(state)
            } else {
                // Only HTTP/1.1 needs more connections; an HTTP/2 connection takes every request. While the protocol of a
                // connection being made is unknown, wait for its handshake.
                while !state.growthBlocked, live().contains(where: \.isHTTP1), live().count < Self.maximumHTTP1Connections,
                    live().filter(\.isConnecting).count < state.waiters.count
                { open(state) }
            }
        }
        if state.connections.isEmpty && state.waiters.isEmpty && endpoints[state.key] === state { endpoints[state.key] = nil }
    }

    private func open(_ state: DoHEndpointState) {
        do {
            let link = try factory.makeLink(endpoint: state.endpoint, bootstrapAddress: state.bootstrapAddress)
            let connection = DoHPooledConnection(pool: self, state: state, link: link)
            state.connections.append(connection)
            connection.limitHandshake()
            link.start(queue: queue) { [weak connection] event in connection?.handle(event) }
        } catch {
            let waiting = state.waiters
            state.waiters = []
            for request in waiting { request.finish(.failure(error)) }
        }
    }
    fileprivate func scheduleIdle(_ connection: DoHPooledConnection) {
        connection.idleSince = clock.now()
        connection.idleTimer = ClockTimer(after: idleTimeout, clock: clock, queue: queue) { [weak connection] in connection?.idleExpired() }
    }
}

final class DoHEndpointState {
    let key: String, endpoint: ResolverEndpoint, bootstrapAddress: String, target: DoHRequestTarget
    var connections: [DoHPooledConnection] = []
    var waiters: [DoHPooledRequest] = []
    /// An additional HTTP/1.1 connection failed to open: do not keep opening more until one succeeds.
    var growthBlocked = false
    init(key: String, endpoint: ResolverEndpoint, bootstrapAddress: String, target: DoHRequestTarget) {
        self.key = key
        self.endpoint = endpoint
        self.bootstrapAddress = bootstrapAddress
        self.target = target
    }
}

final class DoHPooledRequest {
    let query: Data
    var tag = 0
    /// The completion lifecycle: the caller's continuation, the deadline and the exactly-once outcome.
    let exchange: DeadlineExchange<Data>
    var retried = false
    weak var connection: DoHPooledConnection?
    var state: DoHEndpointState?
    init(query: Data, queue: DispatchQueue, clock: any WallClock) {
        self.query = query
        exchange = DeadlineExchange(queue: queue, clock: clock)
    }
    func finish(_ result: Result<Data, Error>) { exchange.finish(result) { connection = nil } }
}

final class DoHPooledConnection {
    enum Phase { case connecting, http1, http2, closed }
    /// Strong on purpose: a connection outlives a transport that is dropped, until it closes (idle timeout at the latest).
    let pool: DoHConnectionPool
    let state: DoHEndpointState
    let link: any DoHLink
    private(set) var phase = Phase.connecting
    /// Responses this connection has delivered; a failure after one means the connection had gone stale.
    private var served = 0
    private var h2: HTTP2DoHConnection?
    private var h2Requests: [Int: DoHPooledRequest] = [:]
    private var h1: (request: DoHPooledRequest, session: HTTP1DoHSession)?
    var idleTimer: ClockTimer?
    /// Wall time. The idle timer stands still while the Mac sleeps, and the server does not wait.
    fileprivate var idleSince: Date?
    /// Uptime of the first HTTP/2 query after anything last came back; nil when none was sent since.
    private var silentSince: TimeInterval?

    init(pool: DoHConnectionPool, state: DoHEndpointState, link: any DoHLink) {
        self.pool = pool
        self.state = state
        self.link = link
    }

    var isConnecting: Bool { phase == .connecting }
    var isHTTP1: Bool { phase == .http1 }
    /// Not closed and not winding down after a GOAWAY.
    var isUsable: Bool { phase == .connecting || phase == .http1 || (phase == .http2 && !(h2?.isDraining ?? true)) }
    var canAccept: Bool {
        switch phase {
        case .http1: return h1 == nil
        case .http2: return !(h2?.isDraining ?? true)
        default: return false
        }
    }
    /// Idle for longer than the idle timeout, although its timer has not fired: the Mac slept.
    fileprivate var isStale: Bool { isIdle && idleSince.map { pool.clock.now().timeIntervalSince($0) > pool.idleTimeout } ?? false }
    /// Nothing came back for `silenceLimit` after a query, not even a word about the connection itself: it is taken for dead. An HTTP/1.1
    /// connection needs no such check, because it is closed with the query that is given up on it.
    fileprivate var isSilent: Bool { silentSince.map { pool.clock.uptime() - $0 >= DNSConnectionPool.silenceLimit } ?? false }
    private var isIdle: Bool { (phase == .http1 && h1 == nil) || (phase == .http2 && h2Requests.isEmpty) }

    // MARK: Events from the link

    func handle(_ event: DoHLinkEvent) {
        guard phase != .closed else { return }
        switch event {
        case .ready(let applicationProtocol):
            guard phase == .connecting else { break }
            state.growthBlocked = false
            cancelIdle()
            // No ALPN result means the server ignored the extension, which leaves HTTP/1.1 (RFC 7301 section 3.1).
            if applicationProtocol == "h2" {
                phase = .http2
                let connection = HTTP2DoHConnection(target: state.target)
                h2 = connection
                write(connection.begin())
            } else {
                phase = .http1
            }
        case .data(let data, let endOfStream):
            silentSince = nil
            switch phase {
            case .http2: receiveHTTP2(data, endOfStream: endOfStream)
            case .http1: receiveHTTP1(data, endOfStream: endOfStream)
            default: fail(ResolverError.transport("data before the handshake finished"))
            }
        case .failed(let error): fail(error)
        }
        pool.pump(state)
        refreshIdle()
    }

    private func write(_ data: Data) {
        guard !data.isEmpty else { return }
        link.send(data) { [weak self] error in
            guard let self, let error, self.phase != .closed else { return }
            self.fail(error)
            self.pool.pump(self.state)
        }
    }

    // MARK: Requests

    func submit(_ request: DoHPooledRequest) {
        cancelIdle()
        request.connection = self
        switch phase {
        case .http2:
            h2Requests[request.tag] = request
            silentSince = silentSince ?? pool.clock.uptime()
            do { apply(try h2!.submit(tag: request.tag, query: request.query)) } catch {
                h2Requests[request.tag] = nil
                request.finish(.failure(error))
            }
        default:
            var session = HTTP1DoHSession(target: state.target, query: request.query, keepAlive: true)
            do {
                let bytes = try session.begin()
                h1 = (request, session)
                write(bytes)
            } catch { request.finish(.failure(error)) }
        }
    }

    /// The request ended by itself (deadline or cancellation) while on this connection.
    func abandon(_ request: DoHPooledRequest) {
        switch phase {
        case .http2:
            guard h2Requests.removeValue(forKey: request.tag) != nil else { return }
            apply(h2!.cancel(tag: request.tag))
        case .http1:
            // The response to an abandoned HTTP/1.1 request cannot be told apart from the next one: drop the connection.
            if h1?.request === request {
                h1 = nil
                close()
            }
        default: break
        }
        refreshIdle()
    }

    private func receiveHTTP2(_ data: Data, endOfStream: Bool) {
        do { apply(try h2!.receive(data, endOfStream: endOfStream)) } catch {
            fail(error)
            return
        }
        if endOfStream { close() } else if h2!.isDraining && h2!.isIdle { close() }
    }
    private func apply(_ progress: HTTP2DoHConnection.Progress) {
        write(progress.output)
        for outcome in progress.completed {
            guard let request = h2Requests.removeValue(forKey: outcome.tag) else { continue }
            switch outcome.result {
            case .success(let body):
                served += 1
                request.finish(.success(body))
            case .failure(let error): failed(request, error, unprocessed: outcome.unprocessed)
            }
        }
    }
    private func receiveHTTP1(_ data: Data, endOfStream: Bool) {
        guard var current = h1 else {
            close()
            return
        }  // nothing was asked: unsolicited bytes or the server hung up
        do {
            let progress = try current.session.receive(data, endOfStream: endOfStream)
            h1 = current
            guard let body = progress.response else { return }
            h1 = nil
            served += 1
            current.request.finish(.success(body))
            if !progress.connectionReusable { close() }
        } catch { fail(error) }
    }

    // MARK: Failure and retry

    /// A response-less end of one request: repeat it once on a fresh connection if this one had gone stale.
    private func failed(_ request: DoHPooledRequest, _ error: Error, unprocessed: Bool) {
        if case ResolverError.transport = error, !request.retried, served > 0 || unprocessed {
            request.retried = true
            request.connection = nil
            state.waiters.insert(request, at: 0)
        } else {
            request.finish(.failure(error))
        }
    }

    /// The whole connection is unusable.
    func fail(_ error: Error) {
        guard phase != .closed else { return }
        let wasConnecting = phase == .connecting
        let unsent = Set(h2?.unsentTags ?? [])
        let affected = h2Requests.values.sorted { $0.tag < $1.tag } + (h1.map { [$0.request] } ?? [])
        h2Requests.removeAll()
        h1 = nil
        close()
        for request in affected { failed(request, error, unprocessed: unsent.contains(request.tag)) }
        guard wasConnecting else { return }
        if state.connections.contains(where: \.isUsable) {
            state.growthBlocked = true
        } else {
            // Nothing else could serve the waiting requests: they learn why instead of retrying forever.
            let waiting = state.waiters
            state.waiters = []
            for request in waiting { request.finish(.failure(error)) }
        }
    }

    /// Closes the connection and puts its queries back in line for another one.
    fileprivate func handOver() {
        let moving = h2Requests.values.sorted { $0.tag < $1.tag } + (h1.map { [$0.request] } ?? [])
        h2Requests.removeAll()
        h1 = nil
        close()
        for request in moving { request.connection = nil }
        state.waiters.insert(contentsOf: moving, at: 0)
    }

    func close() {
        guard phase != .closed else { return }
        phase = .closed
        cancelIdle()
        link.close()
        state.connections.removeAll { $0 === self }
    }

    // MARK: Idle timeout

    private func cancelIdle() {
        idleTimer?.cancel()
        idleTimer = nil
        idleSince = nil
    }
    private func refreshIdle() {
        if isIdle { if idleTimer == nil { pool.scheduleIdle(self) } } else { cancelIdle() }
    }
    /// Gives the handshake a limited time, after which the queries that wait get a new connection. Each query brings its own deadline, so a
    /// steady stream of them would otherwise keep one that leads nowhere for good. It uses the idle timer, which a connection being made
    /// does not need.
    fileprivate func limitHandshake() {
        idleTimer = ClockTimer(after: DNSConnectionPool.handshakeLimit, clock: pool.clock, queue: pool.queue) { [weak self] in
            guard let self, self.isConnecting else { return }
            self.close()
            self.pool.pump(self.state)
        }
    }
    func idleExpired() {
        idleTimer = nil
        guard isIdle else { return }
        close()
        pool.pump(state)
    }
}
