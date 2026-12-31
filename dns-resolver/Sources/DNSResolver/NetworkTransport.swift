import Clocks
import Foundation
import Network

/// Real Network.framework transport. TLS/QUIC retain default trust evaluation and authenticated names.
public struct NetworkDNSTransport: DNSExchangeTransport {
    /// DoT and DoQ go through one pool, so their connections are reused across queries.
    private let pool: DNSConnectionPool
    /// DoH goes through one long-lived transport for the same reason.
    private let https: HTTPSDNSTransport
    /// The time of the exchange deadline and the UDP retransmit; tests pass a `ManualClock`.
    private let clock: any WallClock
    init(verification: TLSVerificationContext, https: HTTPSDNSTransport, clock: any WallClock) {
        pool = DNSConnectionPool(factory: NWDNSLinkFactory(verification: verification), clock: clock)
        self.https = https
        self.clock = clock
    }
    public init() {
        self.init(verification: TLSVerificationContext(), https: HTTPSDNSTransport(), clock: SystemClock())
    }
    /// A transport whose timers (and its connections' timers) run on `clock`. DoH then uses its own pool, not the shared one.
    public init(clock: any WallClock) {
        self.init(verification: TLSVerificationContext(), https: HTTPSDNSTransport(clock: clock), clock: clock)
    }
    /// The network changed: DoH, DoT and DoQ move to new connections. UDP and TCP make one for each query.
    public func networkChanged() {
        https.networkChanged()
        pool.renew()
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
        if endpoint.kind == .https { return try await https.exchangeWithEvidence(query, endpoint: endpoint, timeout: timeout) }
        let started = clock.uptime()
        var wire = query
        if endpoint.kind == .quic {
            wire[0] = 0
            wire[1] = 0
        }
        let response =
            switch endpoint.kind {
            case .tls, .quic: try await pool.exchange(wire, endpoint: endpoint, timeout: timeout)
            default: try await NetworkExchange(query: wire, endpoint: endpoint, timeout: timeout, clock: clock).run()
            }
        let isTruncated = endpoint.kind == .udp && DNSValidation.isTruncatedAnswer(response, for: wire)
        if !isTruncated { try DNSValidation.response(response, for: wire) }
        if isTruncated {
            let tcp = try ResolverEndpoint(kind: .tcp, host: endpoint.host, port: endpoint.port)
            let remaining = timeout - (clock.uptime() - started)
            let fallback = try await exchangeWithEvidence(query, endpoint: tcp, timeout: remaining)
            return DNSExchangeEvidence(
                response: fallback.response, attempts: [DNSWireExchange(endpoint: endpoint, query: wire, response: response)] + fallback.attempts)
        }
        var result = response
        if endpoint.kind == .quic {
            result[0] = query[0]
            result[1] = query[1]
        }
        return DNSExchangeEvidence(response: result, attempts: [DNSWireExchange(endpoint: endpoint, query: wire, response: response)])
    }
}
/// One UDP or TCP query on its own connection. Its mutable state is confined to its `queue`.
final class NetworkExchange {
    let queue = DispatchQueue(label: "local.openconnection.dns.exchange")
    let connection: NWConnection
    let query: Data
    let kind: ResolverProtocol
    let timeout: TimeInterval
    /// The completion lifecycle: the caller's continuation, the deadline and the exactly-once outcome.
    let exchange: DeadlineExchange<Data>
    var decoder = DNSFrameDecoder()
    let clock: any WallClock
    var retransmitTimer: ClockTimer?
    init(query: Data, endpoint: ResolverEndpoint, timeout: TimeInterval, clock: any WallClock) {
        self.query = query
        self.kind = endpoint.kind
        self.timeout = timeout
        self.clock = clock
        exchange = DeadlineExchange(queue: queue, clock: clock)
        let parameters: NWParameters = endpoint.kind == .udp ? .udp : .tcp
        parameters.includePeerToPeer = false
        connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: NWEndpoint.Port(rawValue: endpoint.port)!, using: parameters)
    }
    func run() async throws -> Data {
        try await exchange.run(
            timeout: timeout,
            start: { self.connect() },
            expire: { self.finish(.failure(ResolverError.timeout)) },
            cancel: { self.finish(.failure(CancellationError())) })
    }
    private func connect() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready: self.send()
            case .failed(let error): self.finish(.failure(ResolverError.transport(String(describing: error))))
            case .waiting(let error) where error.isConnectionRefused: self.finish(.failure(ResolverError.transport(String(describing: error))))
            case .cancelled: self.finish(.failure(ResolverError.cancelled))
            default: break
            }
        }
        connection.start(queue: queue)
    }
    func send() {
        guard exchange.outcome == nil else { return }
        do {
            let payload = kind == .udp ? query : try DNSFrameDecoder.encode(query)
            connection.send(
                content: payload,
                completion: .contentProcessed { [weak self] error in
                    guard let self else { return }
                    if let error {
                        self.finish(.failure(ResolverError.transport(String(describing: error))))
                    } else {
                        self.receive()
                        if self.kind == .udp { self.scheduleRetransmit() }
                    }
                })
        } catch { finish(.failure(error)) }
    }
    /// Plain UDP has no delivery guarantee: send the same query again every second until an answer arrives or the deadline
    /// passes, as system resolvers do. The one pending receive takes whichever answer comes first. Without this, one lost packet
    /// (frequent through a virtual machine's NAT resolver) cost the whole query budget.
    static let udpRetransmitInterval: TimeInterval = 1
    private func scheduleRetransmit() {
        retransmitTimer = ClockTimer(after: Self.udpRetransmitInterval, clock: clock, queue: queue) { [weak self] in
            guard let self, self.exchange.outcome == nil else { return }
            self.connection.send(
                content: self.query,
                completion: .contentProcessed { [weak self] error in
                    guard let self, self.exchange.outcome == nil else { return }
                    if error == nil { self.scheduleRetransmit() }
                })
        }
    }
    func receive() {
        guard exchange.outcome == nil else { return }
        if kind == .udp {
            connection.receiveMessage { [weak self] data, _, _, error in
                guard let self else { return }
                if let error {
                    self.finish(.failure(ResolverError.transport(String(describing: error))))
                    return
                }
                guard let data, data.count <= 65_535 else {
                    self.finish(.failure(ResolverError.oversizedMessage))
                    return
                }
                // A datagram that is not the answer to this query (wrong ID or question, not a response) is dropped and the
                // exchange keeps waiting until its deadline, as stub resolvers do (BUG-RES-02).
                guard DNSValidation.isTruncatedAnswer(data, for: self.query) || (try? DNSValidation.response(data, for: self.query)) != nil else {
                    self.receive()
                    return
                }
                self.finish(.success(data))
            }
        } else {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_537) { [weak self] data, _, complete, error in
                guard let self else { return }
                if let error {
                    self.finish(.failure(ResolverError.transport(String(describing: error))))
                    return
                }
                do {
                    if let message = try self.decoder.append(data ?? Data(), complete: complete) {
                        self.finish(.success(message))
                    } else if complete {
                        self.finish(.failure(ResolverError.invalidFrame))
                    } else {
                        self.receive()
                    }
                } catch { self.finish(.failure(error)) }
            }
        }
    }
    func finish(_ result: Result<Data, Error>) {
        exchange.finish(result) {
            retransmitTimer?.cancel()
            retransmitTimer = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
    }
}
