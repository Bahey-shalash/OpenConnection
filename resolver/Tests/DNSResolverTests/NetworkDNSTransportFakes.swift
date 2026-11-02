import Clocks
import Darwin
import Foundation
import Network

@testable import DNSResolver

/// A UDP socket on the loopback address that is bound and never answers, so only a deadline or a cancel can end a query sent to it.
final class SilentUDPPort: @unchecked Sendable {
    private let descriptor: Int32
    let port: UInt16
    init() throws {
        let handle = socket(AF_INET, SOCK_DGRAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(handle, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(handle, $0, &length) }
        }
        guard bound == 0, named == 0 else {
            close(handle)
            throw ResolverError.invalidEndpoint
        }
        descriptor = handle
        port = UInt16(bigEndian: address.sin_port)
    }
    deinit { close(descriptor) }
}

/// Plain-DNS servers on loopback: TCP that answers in two pieces, and UDP that truncates, drops the first copy or sends a stray datagram first.

final class LoopbackFixture: @unchecked Sendable {
    let queue = DispatchQueue(label: "local.openconnection.dns.test-server")
    let tcp: NWListener
    var udp: NWListener?
    var connections: [NWConnection] = []
    var receivedUDP = 0, receivedTCP = 0
    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        tcp = try NWListener(using: parameters)
    }
    /// Plain UDP server that ignores the first copy of each query and answers the next, like a lossy NAT resolver.
    var dropFirstUDP = false
    /// Plain UDP server that sends a datagram that is not the answer (another transaction ID) before the real answer.
    var strayFirstUDP = false
    func start(udpTruncation: Bool = false, lossyUDP: Bool = false, strayUDP: Bool = false) async throws -> UInt16 {
        tcp.newConnectionHandler = { [weak self] connection in self?.serveTCP(connection) }
        let port = try await ready(tcp)
        dropFirstUDP = lossyUDP
        strayFirstUDP = strayUDP
        if udpTruncation || lossyUDP || strayUDP {
            let parameters = NWParameters.udp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
            let listener = try NWListener(using: parameters)
            udp = listener
            listener.newConnectionHandler = { [weak self] connection in self?.serveUDP(connection) }
            _ = try await ready(listener)
        }
        return port
    }
    func ready(_ listener: NWListener) async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    if let port = listener.port {
                        continuation.resume(returning: port.rawValue)
                    } else {
                        continuation.resume(throwing: ResolverError.invalidEndpoint)
                    }
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }
    func serveTCP(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        var decoder = DNSFrameDecoder()
        func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_537) { [weak self] data, _, complete, error in
                guard let self, error == nil else {
                    connection.cancel()
                    return
                }
                do {
                    if let query = try decoder.append(data ?? Data(), complete: complete) {
                        self.receivedTCP += 1
                        var response = query
                        response[2] = 0x81
                        response[3] = 0x80
                        let framed = try DNSFrameDecoder.encode(response)
                        connection.send(
                            content: framed.prefix(1),
                            completion: .contentProcessed { _ in
                                self.queue.asyncAfter(deadline: .now() + 0.005) {
                                    connection.send(content: framed.dropFirst(), completion: .contentProcessed { _ in })
                                }
                            })
                    } else if !complete {
                        receive()
                    }
                } catch { connection.cancel() }
            }
        }
        receive()
    }
    func serveUDP(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        func receive() {
            connection.receiveMessage { [weak self] data, _, _, error in
                guard let self, let data, error == nil else { return }
                self.receivedUDP += 1
                if self.dropFirstUDP && self.receivedUDP == 1 {
                    receive()
                    return
                }
                var response = data
                response[2] = self.dropFirstUDP || self.strayFirstUDP ? 0x81 : 0x83
                response[3] = 0x80
                if self.strayFirstUDP {
                    var stray = response
                    stray[0] ^= 0xff
                    connection.send(content: stray, completion: .contentProcessed { _ in })
                }
                connection.send(content: response, completion: .contentProcessed { _ in })
            }
        }
        receive()
    }
    func counts() -> (Int, Int) { queue.sync { (receivedUDP, receivedTCP) } }
    func stop() {
        queue.sync {
            tcp.cancel()
            udp?.cancel()
            for connection in connections { connection.cancel() }
            connections.removeAll()
        }
    }
}

extension NetworkDNSTransport {
    /// A transport that trusts only the given roots, for the whole path, DoH included.
    init(testTrustAnchors: [Data], testVerifyDate: Date? = nil, clock: any WallClock = SystemClock()) {
        self.init(
            verification: TLSVerificationContext(testAnchorsDER: testTrustAnchors, testVerifyDate: testVerifyDate),
            https: HTTPSDNSTransport(testTrustAnchors: testTrustAnchors, testVerifyDate: testVerifyDate, clock: clock), clock: clock)
    }
}
