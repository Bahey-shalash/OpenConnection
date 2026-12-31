import Foundation
import Network
import Security

/// The real connections of the DoT and DoQ pool. Each keeps the default trust evaluation and the authenticated name.
struct NWDNSLinkFactory: DNSLinkFactory {
    let verification: TLSVerificationContext
    func makeLink(endpoint: ResolverEndpoint) throws -> any DNSLink {
        switch endpoint.kind {
        case .tls: NWTLSLink(endpoint: endpoint, verification: verification)
        case .quic: NWQUICLink(endpoint: endpoint, verification: verification)
        default: throw ResolverError.invalidEndpoint
        }
    }
}

extension TLSVerificationContext {
    /// Sets the server name to authenticate, and the verify block when there is a pin (or a test anchor) to check besides.
    fileprivate func configure(_ options: sec_protocol_options_t, for endpoint: ResolverEndpoint, refusal: TLSRefusal) {
        let name = endpoint.serverName ?? endpoint.host
        name.withCString { sec_protocol_options_set_tls_server_name(options, $0) }
        guard endpoint.spkiSHA256 != nil || usesTestAnchors else { return }
        sec_protocol_options_set_verify_block(
            options, refusal.verify(self, serverName: name, spkiSHA256: endpoint.spkiSHA256),
            DispatchQueue(label: "local.openconnection.dns.trust"))
    }
}

extension NWError {
    /// Nothing listens there. Network.framework keeps such a connection waiting for the network to change instead of failing it.
    var isConnectionRefused: Bool { self == .posix(.ECONNREFUSED) }
}

/// Splits the bytes of a DoT connection into DNS messages, each behind a two-byte length (RFC 1035 section 4.2.2).
struct DNSStreamDecoder {
    private var storage = Data()
    mutating func append(_ data: Data) throws -> [Data] {
        storage.append(data)
        var messages: [Data] = []
        while storage.count >= 2 {
            let count = Int(storage[0]) << 8 | Int(storage[1])
            guard count >= 12 else { throw ResolverError.invalidFrame }
            guard storage.count >= count + 2 else { break }
            messages.append(Data(storage[2..<count + 2]))
            storage = Data(storage.dropFirst(count + 2))
        }
        return messages
    }
}

/// The transaction IDs in use on one DoT connection. Answers may come in any order and carry only the ID, so two questions that are out at
/// the same time need different ones. A question keeps its own ID unless that is taken.
struct DNSTransactionIDs {
    private var asked: [UInt16: (tag: Int, own: UInt16)] = [:]
    /// The query as it goes on the wire; nil when every ID is taken.
    mutating func assign(_ query: Data, tag: Int) -> Data? {
        guard query.count >= 2, asked.count <= Int(UInt16.max) else { return nil }
        let own = UInt16(query[query.startIndex]) << 8 | UInt16(query[query.startIndex + 1])
        var id = own
        while asked[id] != nil { id &+= 1 }
        asked[id] = (tag, own)
        return Self.replaceID(of: query, with: id)
    }
    /// The question this message answers and the answer with that question's own ID; nil when it answers none.
    mutating func resolve(_ message: Data) -> (tag: Int, answer: Data)? {
        guard message.count >= 2 else { return nil }
        let id = UInt16(message[message.startIndex]) << 8 | UInt16(message[message.startIndex + 1])
        guard let (tag, own) = asked.removeValue(forKey: id) else { return nil }
        return (tag, Self.replaceID(of: message, with: own))
    }
    private static func replaceID(of message: Data, with id: UInt16) -> Data { Data([UInt8(id >> 8), UInt8(id & 255)]) + message.dropFirst(2) }
}

/// One DoT connection that carries several questions at a time (RFC 7858 section 3.4).
final class NWTLSLink: DNSLink {
    private let connection: NWConnection
    /// Why the verify block refused the handshake, reported in place of the TLS failure it causes.
    private let refusal = TLSRefusal()
    private var handler: (@Sendable (DNSLinkEvent) -> Void)?
    private var asked = DNSTransactionIDs()
    private var isReceiving = false
    private var decoder = DNSStreamDecoder()

    init(endpoint: ResolverEndpoint, verification: TLSVerificationContext) {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        verification.configure(tls.securityProtocolOptions, for: endpoint, refusal: refusal)
        let parameters = NWParameters(tls: tls)
        parameters.includePeerToPeer = false
        connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: NWEndpoint.Port(rawValue: endpoint.port)!, using: parameters)
    }

    func start(queue: DispatchQueue, handler: @escaping @Sendable (DNSLinkEvent) -> Void) {
        self.handler = handler
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                guard !self.isReceiving else { return }
                self.isReceiving = true
                self.handler?(.ready)
                self.receive()
            case .failed(let error): self.fail(error)
            // A refused handshake or connection can leave it waiting to try again; it would be refused again.
            case .waiting(let error):
                if let refused = self.refusal.recorded { self.handler?(.failed(refused)) } else if error.isConnectionRefused { self.fail(error) }
            default: break
            }
        }
        connection.start(queue: queue)
    }

    func ask(_ query: Data, tag: Int) {
        // With every ID taken the question stays without an answer here, and the pool takes the connection for dead.
        guard let wire = asked.assign(query, tag: tag), let framed = try? DNSFrameDecoder.encode(wire) else { return }
        connection.send(content: framed, completion: .contentProcessed { [weak self] error in if let error { self?.fail(error) } })
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_537) { [weak self] data, _, complete, error in
            guard let self, self.handler != nil else { return }
            do {
                for message in try self.decoder.append(data ?? Data()) {
                    if let (tag, answer) = self.asked.resolve(message) { self.handler?(.answer(tag: tag, answer)) }
                }
            } catch {
                self.handler?(.failed(error))
                return
            }
            if let error {
                self.fail(error)
            } else if complete {
                self.handler?(.failed(ResolverError.transport("closed by the server")))
            } else {
                self.receive()
            }
        }
    }

    private func fail(_ error: NWError) { handler?(.failed(refusal.error(or: ResolverError.transport(String(describing: error))))) }

    func close() {
        handler = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
    }
}

/// One DoQ connection. Each question has a stream of its own (RFC 9250 section 4.2).
final class NWQUICLink: DNSLink {
    private let group: NWConnectionGroup
    /// Why the verify block refused the handshake. The group's own state does not show a refusal.
    private let refusal = TLSRefusal()
    private var queue: DispatchQueue?
    private var handler: (@Sendable (DNSLinkEvent) -> Void)?
    private var streams: [Int: NWConnection] = [:]
    /// The longest idle time offered to the server, in milliseconds; the shorter of both sides' counts. The pool closes long before.
    private static let idleTimeout = 60_000

    init(endpoint: ResolverEndpoint, verification: TLSVerificationContext) {
        let options = NWProtocolQUIC.Options(alpn: ["doq"])
        options.direction = .bidirectional
        options.isDatagram = false
        options.idleTimeout = Self.idleTimeout
        verification.configure(options.securityProtocolOptions, for: endpoint, refusal: refusal)
        let parameters = NWParameters(quic: options)
        parameters.includePeerToPeer = false
        let server = NWEndpoint.hostPort(host: NWEndpoint.Host(endpoint.host), port: NWEndpoint.Port(rawValue: endpoint.port)!)
        group = NWConnectionGroup(with: NWMultiplexGroup(to: server), using: parameters)
    }

    func start(queue: DispatchQueue, handler: @escaping @Sendable (DNSLinkEvent) -> Void) {
        self.queue = queue
        self.handler = handler
        refusal.whenRefused { [weak self] refused in queue.async { [weak self] in self?.handler?(.failed(refused)) } }
        group.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.handler?(.ready)
            case .failed(let error): self?.fail(String(describing: error))
            default: break
            }
        }
        // A DNS server opens no streams (RFC 9250 section 4.2). Network.framework also shows one, and nothing else, when the server closes
        // the connection.
        group.newConnectionHandler = { [weak self] stream in
            stream.cancel()
            self?.fail("closed by the server")
        }
        group.start(queue: queue)
    }

    func ask(_ query: Data, tag: Int) {
        guard let queue else { return }
        // There is no stream to be had from a connection that has ended.
        guard let framed = try? DNSFrameDecoder.encode(query), let stream = NWConnection(from: group) else {
            queue.async { [weak self] in self?.fail("no new stream") }
            return
        }
        streams[tag] = stream
        stream.stateUpdateHandler = { [weak self] state in if case .failed(let error) = state { self?.fail(String(describing: error)) } }
        stream.start(queue: queue)
        stream.send(
            content: framed, contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { [weak self] error in if let error { self?.fail(String(describing: error)) } })
        receive(stream, tag: tag, decoder: DNSFrameDecoder())
    }

    private func receive(_ stream: NWConnection, tag: Int, decoder: DNSFrameDecoder) {
        stream.receive(minimumIncompleteLength: 1, maximumLength: 65_537) { [weak self] data, _, complete, error in
            guard let self, self.handler != nil else { return }
            if let error {
                self.fail(String(describing: error))
                return
            }
            var decoder = decoder
            do {
                if let answer = try decoder.append(data ?? Data(), complete: complete, requireFIN: true) {
                    self.streams.removeValue(forKey: tag)?.cancel()
                    self.handler?(.answer(tag: tag, answer))
                } else {
                    self.receive(stream, tag: tag, decoder: decoder)
                }
            } catch { self.handler?(.failed(error)) }
        }
    }

    private func fail(_ reason: String) { handler?(.failed(refusal.error(or: ResolverError.transport(reason)))) }

    func close() {
        handler = nil
        group.stateUpdateHandler = nil
        group.newConnectionHandler = nil
        for stream in streams.values {
            stream.stateUpdateHandler = nil
            stream.cancel()
        }
        streams = [:]
        group.cancel()
    }
}
