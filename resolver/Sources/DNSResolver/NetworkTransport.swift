import Clocks
import Foundation
import Network
import Security

/// Real Network.framework transport. TLS/QUIC retain default trust evaluation and authenticated names.
public struct NetworkDNSTransport: DNSExchangeTransport {
    private let verification: TLSVerificationContext
    /// DoH goes through one long-lived transport so its connections are reused across queries.
    private let https: HTTPSDNSTransport
    /// The time of the exchange deadline and the UDP retransmit; tests pass a `ManualClock`.
    private let clock: any WallClock
    public init() {
        verification = TLSVerificationContext()
        https = HTTPSDNSTransport()
        clock = SystemClock()
    }
    /// A transport whose timers (and its DoH connections' timers) run on `clock`. DoH then uses its own pool, not the shared one.
    public init(clock: any WallClock) {
        verification = TLSVerificationContext()
        https = HTTPSDNSTransport(clock: clock)
        self.clock = clock
    }
    init(testTrustAnchors: [Data], testVerifyDate: Date? = nil, clock: any WallClock = SystemClock()) {
        verification = TLSVerificationContext(testAnchorsDER: testTrustAnchors, testVerifyDate: testVerifyDate)
        https = HTTPSDNSTransport(testTrustAnchors: testTrustAnchors, testVerifyDate: testVerifyDate, clock: clock)
        self.clock = clock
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
        let operation = try NetworkExchange(query: wire, endpoint: endpoint, timeout: timeout, verification: verification, clock: clock)
        let response = try await withTaskCancellationHandler {
            try await operation.run()
        } onCancel: {
            operation.cancel()
        }
        let parsed = try DNSValidation.response(response, for: wire, permitTruncated: endpoint.kind == .udp)
        if parsed.isTruncated {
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
private final class NetworkExchange: @unchecked Sendable {
    let queue = DispatchQueue(label: "local.openconnection.dns.exchange")
    let connection: NWConnection
    let query: Data
    let kind: ResolverProtocol
    let timeout: TimeInterval
    var continuation: CheckedContinuation<Data, Error>?
    var outcome: Result<Data, Error>?
    var decoder = DNSFrameDecoder()
    let clock: any WallClock
    var timer: ClockTimer?
    var retransmitTimer: ClockTimer?
    /// Why the verify block refused the handshake, reported in place of the TLS failure it causes.
    let refusal: TLSRefusal
    init(query: Data, endpoint: ResolverEndpoint, timeout: TimeInterval, verification: TLSVerificationContext, clock: any WallClock) throws {
        let refusal = TLSRefusal()
        self.refusal = refusal
        self.query = query
        self.kind = endpoint.kind
        self.timeout = timeout
        self.clock = clock
        let parameters: NWParameters
        switch endpoint.kind {
        case .udp: parameters = .udp
        case .tcp: parameters = .tcp
        case .tls:
            let tls = NWProtocolTLS.Options()
            (endpoint.serverName ?? endpoint.host).withCString { sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, $0) }
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
            if endpoint.spkiSHA256 != nil || verification.usesTestAnchors {
                Self.configureVerification(tls.securityProtocolOptions, endpoint: endpoint, context: verification, refusal: refusal)
            }
            parameters = NWParameters(tls: tls)
        case .quic:
            let options = NWProtocolQUIC.Options(alpn: ["doq"])
            options.direction = .bidirectional
            options.isDatagram = false
            (endpoint.serverName ?? endpoint.host).withCString { sec_protocol_options_set_tls_server_name(options.securityProtocolOptions, $0) }
            if endpoint.spkiSHA256 != nil || verification.usesTestAnchors {
                Self.configureVerification(options.securityProtocolOptions, endpoint: endpoint, context: verification, refusal: refusal)
            }
            parameters = NWParameters(quic: options)
        case .https: throw ResolverError.invalidEndpoint
        }
        parameters.includePeerToPeer = false
        connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: NWEndpoint.Port(rawValue: endpoint.port)!, using: parameters)
    }
    static func configureVerification(
        _ options: sec_protocol_options_t, endpoint: ResolverEndpoint, context: TLSVerificationContext, refusal: TLSRefusal
    ) {
        sec_protocol_options_set_verify_block(
            options, refusal.verify(context, serverName: endpoint.serverName ?? endpoint.host, spkiSHA256: endpoint.spkiSHA256),
            DispatchQueue(label: "local.openconnection.dns.trust"))
    }
    func run() async throws -> Data {
        try await withCheckedThrowingContinuation { next in
            queue.async { [self] in
                if let outcome = self.outcome {
                    next.resume(with: outcome)
                    return
                }
                self.continuation = next
                self.timer = ClockTimer(after: self.timeout, clock: self.clock, queue: self.queue) {
                    self.finish(.failure(self.refusal.error(or: ResolverError.timeout)))
                }
                self.connection.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready: self.send()
                    case .failed(let error): self.finish(.failure(self.refusal.error(or: ResolverError.transport(String(describing: error)))))
                    // A refused handshake can leave the connection waiting to try again; it would be refused again.
                    case .waiting: if let refused = self.refusal.recorded { self.finish(.failure(refused)) }
                    case .cancelled: self.finish(.failure(ResolverError.cancelled))
                    default: break
                    }
                }
                self.connection.start(queue: self.queue)
            }
        }
    }
    func cancel() { queue.async { self.finish(.failure(CancellationError())) } }
    func send() {
        guard outcome == nil else { return }
        do {
            let payload = kind == .udp ? query : try DNSFrameDecoder.encode(query)
            connection.send(
                content: payload, contentContext: kind == .quic ? .finalMessage : .defaultMessage, isComplete: true,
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
            guard let self, self.outcome == nil else { return }
            self.connection.send(
                content: self.query,
                completion: .contentProcessed { [weak self] error in
                    guard let self, self.outcome == nil else { return }
                    if error == nil { self.scheduleRetransmit() }
                })
        }
    }
    func receive() {
        guard outcome == nil else { return }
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
                guard (try? DNSValidation.response(data, for: self.query, permitTruncated: true)) != nil else {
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
                    if let message = try self.decoder.append(data ?? Data(), complete: complete, requireFIN: self.kind == .quic) {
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
        guard outcome == nil else { return }
        outcome = result
        timer?.cancel()
        timer = nil
        retransmitTimer?.cancel()
        retransmitTimer = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation?.resume(with: result)
        continuation = nil
    }
}
