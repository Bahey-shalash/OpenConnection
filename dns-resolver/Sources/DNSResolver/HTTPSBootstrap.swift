import Foundation
import Network
import Security
import Synchronization

/// A TLS connection to a numeric bootstrap address, for the DoH connection pool.
///
/// URLSession always resolves the URL's host with system DNS, so it cannot reach a resolver by IP while still
/// authenticating its name. This link connects to the address, sets the TLS server name (SNI) to the URL's host,
/// validates the certificate chain against that name (and the optional SPKI pin) in an explicit verify block, and offers
/// the configured ALPN identifiers (`h2` then `http/1.1`). The verify block runs on every handshake, so a connection
/// is authenticated exactly once and every new connection is authenticated again; nothing is sent before it succeeds.
/// The pool (DoHConnectionPool.swift) speaks whichever protocol was negotiated through the sans-I/O sessions in HTTPWire.swift.
final class NWDoHLink: DoHLink {
    private let connection: NWConnection
    /// Why the verify block refused the handshake, reported in place of the TLS failure it causes.
    private let refusal: TLSRefusal
    /// Whether `close` was called, and whether the first receive was started. Both are touched only on the pool's queue.
    private let phase = Mutex(Phase())
    private struct Phase {
        var closed = false
        var receiving = false
    }
    private var closed: Bool { phase.withLock { $0.closed } }

    init(endpoint: ResolverEndpoint, bootstrapAddress: String, verification: TLSVerificationContext, applicationProtocols: [String]) throws {
        guard IPv4Address(bootstrapAddress) != nil || IPv6Address(bootstrapAddress) != nil, let nwPort = NWEndpoint.Port(rawValue: endpoint.port) else {
            throw ResolverError.invalidEndpoint
        }
        let name = endpoint.host
        let tls = NWProtocolTLS.Options()
        name.withCString { sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, $0) }
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        for proto in applicationProtocols { proto.withCString { sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, $0) } }
        let pin = endpoint.spkiSHA256
        let refusal = TLSRefusal()
        self.refusal = refusal
        // Always install the verify block: the certificate must be valid for the URL's host name even though the
        // socket goes to an address, and the optional pin is checked on the same chain.
        sec_protocol_options_set_verify_block(
            tls.securityProtocolOptions, refusal.verify(verification, serverName: name, spkiSHA256: pin),
            DispatchQueue(label: "local.openconnection.doh.bootstrap.trust"))
        let parameters = NWParameters(tls: tls)
        parameters.includePeerToPeer = false
        connection = NWConnection(host: NWEndpoint.Host(bootstrapAddress), port: nwPort, using: parameters)
    }

    func start(queue: DispatchQueue, handler: @escaping @Sendable (DoHLinkEvent) -> Void) {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.closed else { return }
            switch state {
            case .ready:
                let alreadyReceiving = self.phase.withLock { state in
                    defer { state.receiving = true }
                    return state.receiving
                }
                guard !alreadyReceiving else { return }
                let metadata = self.connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
                let selected = metadata.flatMap { sec_protocol_metadata_get_negotiated_protocol($0.securityProtocolMetadata) }.map { String(cString: $0) }
                handler(.ready(applicationProtocol: selected))
                self.receive(handler)
            case .failed(let error): handler(.failed(self.refusal.error(or: ResolverError.transport(String(describing: error)))))
            case .waiting(let error): handler(.failed(self.refusal.error(or: ResolverError.transport(String(describing: error)))))
            case .cancelled: handler(.failed(ResolverError.cancelled))
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func receive(_ handler: @escaping @Sendable (DoHLinkEvent) -> Void) {
        guard !closed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384 + 9) { [weak self] data, _, complete, error in
            guard let self, !self.closed else { return }
            if let error {
                handler(.failed(ResolverError.transport(String(describing: error))))
                return
            }
            handler(.data(data ?? Data(), endOfStream: complete))
            if !complete { self.receive(handler) }
        }
    }

    func send(_ data: Data, completion: @escaping @Sendable (Error?) -> Void) {
        connection.send(content: data, completion: .contentProcessed { error in completion(error.map { ResolverError.transport(String(describing: $0)) }) })
    }

    func close() {
        phase.withLock { $0.closed = true }
        connection.stateUpdateHandler = nil
        connection.cancel()
    }
}

struct NWDoHLinkFactory: DoHLinkFactory {
    let verification: TLSVerificationContext
    /// ALPN identifiers offered, most preferred first.
    let applicationProtocols: [String]
    func makeLink(endpoint: ResolverEndpoint, bootstrapAddress: String) throws -> any DoHLink {
        try NWDoHLink(endpoint: endpoint, bootstrapAddress: bootstrapAddress, verification: verification, applicationProtocols: applicationProtocols)
    }
}
