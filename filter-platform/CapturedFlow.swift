import Foundation
import Network
import NetworkExtension
import Darwin

/// Original platform boundary. Hostnames asserted by apps are never promoted to DNS-verified names.
struct CapturedEndpoint: Codable, Sendable {
    let host: String
    let port: UInt16
}
/// The facts the OS reports about one new socket flow, copied out of the `NEFilterSocketFlow` for the bridge.
struct CapturedFlow: Codable, Sendable {
    enum Direction: String, Codable, Sendable { case incoming, outgoing, unknown }
    enum Transport: String, Codable, Sendable { case tcp, udp, icmp, other }
    let id: UUID
    let sourceAppAuditToken: Data?
    let sourceProcessAuditToken: Data?
    let direction: Direction
    let transport: Transport
    let socketFamily: Int32
    let socketType: Int32
    let socketProtocol: Int32
    let local: CapturedEndpoint?
    let remote: CapturedEndpoint?
    let assertedHostname: String?
    let observedAt: Date

    init(
        id: UUID, sourceAppAuditToken: Data?, sourceProcessAuditToken: Data?, direction: Direction, transport: Transport, socketFamily: Int32,
        socketType: Int32, socketProtocol: Int32, local: CapturedEndpoint? = nil, remote: CapturedEndpoint?, assertedHostname: String? = nil,
        observedAt: Date
    ) {
        self.id = id
        self.sourceAppAuditToken = sourceAppAuditToken
        self.sourceProcessAuditToken = sourceProcessAuditToken
        self.direction = direction
        self.transport = transport
        self.socketFamily = socketFamily
        self.socketType = socketType
        self.socketProtocol = socketProtocol
        self.local = local
        self.remote = remote
        self.assertedHostname = assertedHostname
        self.observedAt = observedAt
    }

    @available(macOS 15.4, *)
    init(_ flow: NEFilterSocketFlow, id: UUID, observedAt: Date) {
        self.id = id
        sourceAppAuditToken = flow.sourceAppAuditToken
        sourceProcessAuditToken = flow.sourceProcessAuditToken
        switch flow.direction {
        case .inbound: direction = .incoming
        case .outbound: direction = .outgoing
        default: direction = .unknown
        }
        switch flow.socketProtocol {
        case IPPROTO_TCP: transport = .tcp
        case IPPROTO_UDP: transport = .udp
        case IPPROTO_ICMP, IPPROTO_ICMPV6: transport = .icmp
        default: transport = .other
        }
        socketFamily = flow.socketFamily
        socketType = flow.socketType
        socketProtocol = flow.socketProtocol
        local = Self.endpoint(flow.localFlowEndpoint, socketFamily: flow.socketFamily)
        remote = Self.endpoint(flow.remoteFlowEndpoint, socketFamily: flow.socketFamily)
        assertedHostname = flow.remoteHostname
        self.observedAt = observedAt
    }

    /// A dual-stack IPv6 socket holds an IPv4 peer as IPv4-mapped (`::ffff:a.b.c.d`), but Network reports it as IPv4. Restore
    /// the socket's form so the envelope's family check passes; the envelope hands the policy the IPv4 address (BUG-PLAT-03).
    @available(macOS 15.4, *)
    static func endpoint(_ endpoint: Network.NWEndpoint?, socketFamily: Int32) -> CapturedEndpoint? {
        guard let endpoint, case let .hostPort(host, port) = endpoint else { return nil }
        guard socketFamily == AF_INET6, case let .ipv4(address) = host else { return CapturedEndpoint(host: String(describing: host), port: port.rawValue) }
        return CapturedEndpoint(host: "::ffff:" + String(describing: IPv4Address(address.rawValue) ?? address), port: port.rawValue)
    }
}
