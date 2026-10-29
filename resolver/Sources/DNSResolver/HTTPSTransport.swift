import Clocks
import Foundation
import Security

/// RFC8484 POST transport. No custom trust callbacks, cookies, cached credentials or redirects.
///
/// Connections are reused. Without a bootstrap address, a URLSession per resolver endpoint stays open (URLSession keeps the
/// connection alive and multiplexes HTTP/2 queries). With one, `DoHConnectionPool` keeps an HTTP/2 connection per endpoint, or a
/// few HTTP/1.1 keep-alive connections. Idle connections close after 30 seconds, and a query that hits a dead reused
/// connection is repeated once on a new one. Every new connection is authenticated like the first (see TLSAuthentication.swift).
public struct HTTPSDNSTransport: DNSExchangeTransport {
    private let verification: TLSVerificationContext
    private let pool: DoHConnectionPool
    private let sessions: DoHSessionCache
    /// Shared by every default transport, so callers that build a transport per query still reuse connections.
    private static let sharedPool = DoHConnectionPool(
        factory: NWDoHLinkFactory(verification: TLSVerificationContext(), applicationProtocols: ["h2", "http/1.1"]))
    private static let sharedSessions = DoHSessionCache(configurationFactory: { .ephemeral }, verification: TLSVerificationContext())
    public init() {
        verification = TLSVerificationContext()
        pool = Self.sharedPool
        sessions = Self.sharedSessions
    }
    /// A transport whose timers run on `clock`. It has its own pool and sessions, not the shared ones.
    public init(clock: any WallClock) {
        let verification = TLSVerificationContext()
        self.verification = verification
        pool = DoHConnectionPool(factory: NWDoHLinkFactory(verification: verification, applicationProtocols: ["h2", "http/1.1"]), clock: clock)
        sessions = DoHSessionCache(configurationFactory: { .ephemeral }, verification: verification, clock: clock)
    }
    /// `bootstrapProtocols`: ALPN identifiers offered on the bootstrap path, most preferred first. HTTP/2 is preferred; HTTP/1.1 is the
    /// RFC 8484 baseline for servers that do not negotiate `h2`.
    init(
        testTrustAnchors: [Data], testVerifyDate: Date? = nil, bootstrapProtocols: [String] = ["h2", "http/1.1"],
        idleTimeout: TimeInterval = DoHConnectionPool.defaultIdleTimeout, clock: any WallClock = SystemClock()
    ) {
        let verification = TLSVerificationContext(testAnchorsDER: testTrustAnchors, testVerifyDate: testVerifyDate)
        self.verification = verification
        pool = DoHConnectionPool(
            factory: NWDoHLinkFactory(verification: verification, applicationProtocols: bootstrapProtocols), idleTimeout: idleTimeout, clock: clock)
        sessions = DoHSessionCache(configurationFactory: { .ephemeral }, verification: verification, idleTimeout: idleTimeout, clock: clock)
    }
    init(
        configurationForTesting: @escaping @Sendable () -> URLSessionConfiguration, idleTimeout: TimeInterval = DoHConnectionPool.defaultIdleTimeout,
        clock: any WallClock = SystemClock()
    ) {
        verification = TLSVerificationContext()
        pool = Self.sharedPool
        sessions = DoHSessionCache(configurationFactory: configurationForTesting, verification: verification, idleTimeout: idleTimeout, clock: clock)
    }
    /// Bootstrap path over a scripted network instead of sockets.
    init(linkFactory: any DoHLinkFactory, idleTimeout: TimeInterval = DoHConnectionPool.defaultIdleTimeout, clock: any WallClock = SystemClock()) {
        verification = TLSVerificationContext()
        pool = DoHConnectionPool(factory: linkFactory, idleTimeout: idleTimeout, clock: clock)
        sessions = Self.sharedSessions
    }
    /// Closes every pooled connection and session now (they otherwise close when idle).
    var openConnectionCount: Int { pool.connectionCount }
    var openSessionCount: Int { sessions.sessionCount }
    func closeConnections() {
        pool.closeAll()
        sessions.closeAll()
    }

    public func exchange(_ query: Data, endpoint: ResolverEndpoint, timeout: TimeInterval = 5) async throws -> Data {
        try await exchangeWithEvidence(query, endpoint: endpoint, timeout: timeout).response
    }
    public func exchangeWithEvidence(_ query: Data, endpoint: ResolverEndpoint, timeout: TimeInterval = 5) async throws -> DNSExchangeEvidence {
        let query = Data(query)
        try endpoint.validate()
        try DNSValidation.timeout(timeout)
        try DNSValidation.query(query)
        try Task.checkCancellation()
        guard endpoint.kind == .https, let url = endpoint.url else { throw ResolverError.invalidEndpoint }
        var wire = query
        wire[0] = 0
        wire[1] = 0
        let wireResponse: Data
        if let bootstrap = endpoint.bootstrapAddress {
            // Connect to the numeric address; TLS name, certificate and HTTP authority stay the URL's host name.
            wireResponse = try await pool.exchange(
                wire, endpoint: endpoint, bootstrapAddress: bootstrap, target: try DoHRequestTarget(url: url), timeout: timeout)
        } else {
            wireResponse = try await sessions.exchange(wire, url: url, endpoint: endpoint, timeout: timeout)
        }
        try DNSValidation.response(wireResponse, for: wire)
        var response = Data(wireResponse)
        response[0] = query[0]
        response[1] = query[1]
        return DNSExchangeEvidence(response: response, attempts: [DNSWireExchange(endpoint: endpoint, query: wire, response: wireResponse)])
    }
}

/// One long-lived URLSession per resolver endpoint, so URLSession reuses (and multiplexes over) its connection. A session closes
/// after `idleTimeout` without queries, and is replaced when a query on it fails because its connection was lost.
final class DoHSessionCache: @unchecked Sendable {
    fileprivate let queue = DispatchQueue(label: "local.openconnection.doh.sessions")
    fileprivate let configurationFactory: @Sendable () -> URLSessionConfiguration
    fileprivate let verification: TLSVerificationContext
    fileprivate let idleTimeout: TimeInterval
    fileprivate let clock: any WallClock
    private var entries: [String: DoHCachedSession] = [:]
    init(
        configurationFactory: @escaping @Sendable () -> URLSessionConfiguration, verification: TLSVerificationContext,
        idleTimeout: TimeInterval = DoHConnectionPool.defaultIdleTimeout, clock: any WallClock = SystemClock()
    ) {
        self.configurationFactory = configurationFactory
        self.verification = verification
        self.idleTimeout = idleTimeout
        self.clock = clock
    }
    func exchange(_ query: Data, url: URL, endpoint: ResolverEndpoint, timeout: TimeInterval) async throws -> Data {
        let operation = DoHURLExchange(cache: self, url: url, query: query, endpoint: endpoint, timeout: timeout)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { next in queue.async { operation.start(next) } }
        } onCancel: {
            queue.async { operation.finish(.failure(CancellationError())) }
        }
    }
    var sessionCount: Int { queue.sync { entries.count } }
    func closeAll() {
        queue.sync {
            let all = entries.values
            entries.removeAll()
            for entry in all { entry.session.invalidateAndCancel() }
        }
    }
    fileprivate func entry(for endpoint: ResolverEndpoint) -> DoHCachedSession {
        let key = endpoint.connectionKey
        if let entry = entries[key] { return entry }
        let entry = DoHCachedSession(cache: self, key: key, endpoint: endpoint)
        entries[key] = entry
        return entry
    }
    /// Stops using a session; tasks still running on it finish first.
    fileprivate func discard(_ entry: DoHCachedSession) {
        if entries[entry.key] === entry { entries[entry.key] = nil }
        entry.cancelIdle()
        entry.session.finishTasksAndInvalidate()
    }
}

fileprivate final class DoHCachedSession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    unowned let cache: DoHSessionCache
    let key: String
    let endpoint: ResolverEndpoint
    private(set) var session: URLSession!
    private var active: [Int: DoHURLExchange] = [:]
    /// Queries answered on this session; zero means its connection is brand new.
    var completed = 0
    /// Why the last server-trust challenge on this session was refused (nil once one passes); its tasks report it (BUG-RES-01).
    var refusal: ResolverError?
    private var idleTimer: ClockTimer?

    init(cache: DoHSessionCache, key: String, endpoint: ResolverEndpoint) {
        self.cache = cache
        self.key = key
        self.endpoint = endpoint
        super.init()
        let configuration = cache.configurationFactory()
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Each query has its own deadline (request timeout and exchange timer); the session-wide limits only bound a stuck task.
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = cache.queue
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
    }

    func register(_ task: URLSessionTask, _ exchange: DoHURLExchange) {
        cancelIdle()
        active[task.taskIdentifier] = exchange
    }
    func unregister(_ task: URLSessionTask) {
        active[task.taskIdentifier] = nil
        if active.isEmpty, idleTimer == nil {
            idleTimer = ClockTimer(after: cache.idleTimeout, clock: cache.clock, queue: cache.queue) { [weak self] in
                guard let self else { return }
                self.idleTimer = nil
                if self.active.isEmpty { self.cache.discard(self) }
            }
        }
    }
    func cancelIdle() {
        idleTimer?.cancel()
        idleTimer = nil
    }

    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let verification = cache.verification
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
            endpoint.spkiSHA256 != nil || verification.usesTestAnchors
        else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard let trust = challenge.protectionSpace.serverTrust else {
            refusal = .trustFailure
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        refusal = verification.refusal(trust, serverName: endpoint.host, spkiSHA256: endpoint.spkiSHA256)
        guard refusal == nil else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let exchange = active[dataTask.taskIdentifier]
        guard let response = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            exchange?.finish(.failure(ResolverError.contentType))
            return
        }
        guard (200...299).contains(response.statusCode) else {
            completionHandler(.cancel)
            exchange?.finish(.failure(ResolverError.httpStatus(response.statusCode)))
            return
        }
        guard response.value(forHTTPHeaderField: "Content-Type")?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) == "application/dns-message"
        else {
            completionHandler(.cancel)
            exchange?.finish(.failure(ResolverError.contentType))
            return
        }
        guard response.expectedContentLength <= 65_535 else {
            completionHandler(.cancel)
            exchange?.finish(.failure(ResolverError.oversizedMessage))
            return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        active[dataTask.taskIdentifier]?.receive(data)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        active[task.taskIdentifier]?.completed(error: error)
    }
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
        active[task.taskIdentifier]?.finish(.failure(ResolverError.redirectDenied))
    }
}

/// One query on a cached session, with at most one repeat on a fresh session.
fileprivate final class DoHURLExchange: @unchecked Sendable {
    let cache: DoHSessionCache, url: URL, query: Data, endpoint: ResolverEndpoint, timeout: TimeInterval
    var continuation: CheckedContinuation<Data, Error>?
    var outcome: Result<Data, Error>?
    var timer: ClockTimer?
    var entry: DoHCachedSession?
    var task: URLSessionDataTask?
    var onReusedSession = false
    var retried = false
    var bytes = Data()
    init(cache: DoHSessionCache, url: URL, query: Data, endpoint: ResolverEndpoint, timeout: TimeInterval) {
        self.cache = cache
        self.url = url
        self.query = query
        self.endpoint = endpoint
        self.timeout = timeout
    }

    func start(_ next: CheckedContinuation<Data, Error>) {
        if let outcome {
            next.resume(with: outcome)
            return
        }
        continuation = next
        timer = ClockTimer(after: timeout, clock: cache.clock, queue: cache.queue) { self.finish(.failure(ResolverError.timeout)) }
        attempt()
    }
    private func attempt() {
        let entry = cache.entry(for: endpoint)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = query
        request.timeoutInterval = timeout
        request.setValue("application/dns-message", forHTTPHeaderField: "Accept")
        request.setValue("application/dns-message", forHTTPHeaderField: "Content-Type")
        let task = entry.session.dataTask(with: request)
        self.entry = entry
        self.task = task
        onReusedSession = entry.completed > 0
        bytes = Data()
        entry.register(task, self)
        task.resume()
    }
    func receive(_ data: Data) {
        guard outcome == nil else { return }
        guard bytes.count + data.count <= 65_535 else {
            finish(.failure(ResolverError.oversizedMessage))
            return
        }
        bytes.append(data)
    }
    func completed(error: Error?) {
        guard outcome == nil, let entry, let task else { return }
        guard let error else {
            entry.completed += 1
            finish(.success(bytes))
            return
        }
        if let refused = entry.refusal ?? Self.authenticationFailure(error) {
            // A later query starts on a new session, so a stale refusal never explains a later failure.
            cache.discard(entry)
            finish(.failure(refused))
            return
        }
        // A reused connection that the server dropped fails with "connection lost" (POST is not repeated by URLSession itself).
        if onReusedSession, !retried, (error as NSError).domain == NSURLErrorDomain, (error as NSError).code == NSURLErrorNetworkConnectionLost {
            retried = true
            entry.unregister(task)
            cache.discard(entry)
            attempt()
            return
        }
        finish(.failure(ResolverError.transport("URLSession error \((error as NSError).domain):\((error as NSError).code)")))
    }
    /// The typed failure for URLSession's own certificate checks (endpoints without a pin use the default evaluation).
    static func authenticationFailure(_ error: Error) -> ResolverError? {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return nil }
        switch error.code {
        // URLSession reports a name mismatch as "untrusted" too, so the name case cannot be told apart here.
        case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateHasBadDate,
            NSURLErrorServerCertificateNotYetValid:
            return .trustFailure
        default: return nil
        }
    }
    func finish(_ result: Result<Data, Error>) {
        guard outcome == nil else { return }
        outcome = result
        timer?.cancel()
        timer = nil
        if let task {
            task.cancel()
            entry?.unregister(task)
        }
        entry = nil
        task = nil
        continuation?.resume(with: result)
        continuation = nil
    }
}
