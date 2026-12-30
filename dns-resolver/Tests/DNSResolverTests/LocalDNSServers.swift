import Foundation
import Network
import Security

@testable import DNSResolver

/// Real DoT and DoQ servers on loopback that answer every question and count the connections it takes to ask them.
final class LocalDNSServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.openconnection.dns.test-encrypted-server")
    private let listener: NWListener
    private let isQUIC: Bool
    private var connections: [NWConnection] = [], groups: [NWConnectionGroup] = []
    private var handshakes = 0, questions = 0
    private(set) var port: UInt16 = 0

    /// `idleTimeout` in milliseconds is how long a DoQ connection may be idle before this server ends it.
    init(_ kind: ResolverProtocol, identity: SecIdentity, idleTimeout: Int = 30_000) throws {
        isQUIC = kind == .quic
        let parameters: NWParameters
        if isQUIC {
            let options = NWProtocolQUIC.Options(alpn: ["doq"])
            options.idleTimeout = idleTimeout
            options.initialMaxStreamsBidirectional = 100
            sec_protocol_options_set_local_identity(options.securityProtocolOptions, sec_identity_create(identity)!)
            parameters = NWParameters(quic: options)
        } else {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, sec_identity_create(identity)!)
            parameters = NWParameters(tls: tls)
        }
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }
    var handshakeCount: Int { queue.sync { handshakes } }
    var questionCount: Int { queue.sync { questions } }

    func start() async throws {
        if isQUIC {
            listener.newConnectionGroupHandler = { [weak self] in self?.serve($0) }
        } else {
            listener.newConnectionHandler = { [weak self] in self?.serve($0) }
        }
        port = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }
    /// Ends every connection, as a server does with idle ones. New ones are still accepted.
    func hangUp() {
        queue.sync {
            for connection in connections { connection.cancel() }
            for group in groups { group.cancel() }
            connections = []
            groups = []
        }
    }
    func stop() {
        listener.cancel()
        hangUp()
    }

    private func serve(_ group: NWConnectionGroup) {
        groups.append(group)
        group.stateUpdateHandler = { [weak self] state in if case .ready = state { self?.handshakes += 1 } }
        group.newConnectionHandler = { [weak self] stream in
            guard let self else { return }
            self.connections.append(stream)
            stream.start(queue: self.queue)
            self.receive(stream, DNSStreamDecoder())
        }
        group.start(queue: queue)
    }
    private func serve(_ connection: NWConnection) {
        connections.append(connection)
        connection.stateUpdateHandler = { [weak self] state in if case .ready = state { self?.handshakes += 1 } }
        connection.start(queue: queue)
        receive(connection, DNSStreamDecoder())
    }
    private func receive(_ connection: NWConnection, _ decoder: DNSStreamDecoder) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_537) { [weak self] data, _, complete, error in
            guard let self, error == nil else { return }
            var decoder = decoder
            // Last question first: the answers of one connection may come in any order.
            for query in ((try? decoder.append(data ?? Data())) ?? []).reversed() {
                self.questions += 1
                var answer = query
                answer[2] = 0x81
                answer[3] = 0x80
                connection.send(
                    content: try? DNSFrameDecoder.encode(answer), contentContext: self.isQUIC ? .finalMessage : .defaultMessage, isComplete: self.isQUIC,
                    completion: .contentProcessed { _ in })
            }
            if !complete { self.receive(connection, decoder) }
        }
    }
}
