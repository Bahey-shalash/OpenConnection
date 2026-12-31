import Darwin
import Foundation
import SystemConfiguration

/// Which device a network's router is. Homes and cafés share a handful of router addresses, and the hardware address tells them apart.
public protocol RouterIdentifying: Sendable {
    /// The hardware address (`aa:bb:cc:dd:ee:ff`) of the router with this numeric address on this interface; nil while nobody knows it, which
    /// is normal right after joining, or when it would not tell the router from others.
    func hardwareAddress(ofRouter address: String, onInterface interface: String?) -> String?
}

/// Reads the kernel's neighbour table, and after it what macOS noted when it checked the router of a service itself. The kernel shows a program
/// without root the same made-up hardware address for every IPv6 neighbour, and no IPv4 neighbour at all; the note is readable for everybody.
/// Neither sends anything, and no address is logged.
public struct SystemRouterIdentity: RouterIdentifying {
    public init() {}

    public func hardwareAddress(ofRouter address: String, onInterface interface: String?) -> String? {
        guard let router = NumericAddress(address) else { return nil }
        let index = interface.map { UInt32(if_nametoindex($0)) } ?? 0
        let neighbour = NeighbourTable.hardwareAddress(of: router, interfaceIndex: index, in: Self.neighbours(family: router.family))
        return (neighbour ?? Self.confirmedRouter(address, onInterface: interface))?.text
    }

    private static func neighbours(family: Int32) -> [UInt8] {
        var query: [Int32] = [CTL_NET, PF_ROUTE, 0, family, NET_RT_FLAGS, RTF_LLINFO]
        // The table can grow between asking for its size and reading it, hence some room and a few tries.
        for _ in 0..<3 {
            var size = 0
            guard sysctl(&query, UInt32(query.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
            size += size / 4
            var bytes = [UInt8](repeating: 0, count: size)
            if sysctl(&query, UInt32(query.count), &bytes, &size, nil, 0) == 0 { return Array(bytes.prefix(size)) }
            guard errno == ENOMEM else { return [] }
        }
        return []
    }

    private static func confirmedRouter(_ address: String, onInterface interface: String?) -> HardwareAddress? {
        let services = SCDynamicStoreCopyMultiple(nil, nil, ["State:/Network/Service/[^/]+/IPv4"] as CFArray) as? [String: Any] ?? [:]
        return confirmedRouter(address, onInterface: interface, in: services)
    }
    /// The hardware address macOS wrote beside the router of the service on that interface. nil when two services disagree.
    static func confirmedRouter(_ address: String, onInterface interface: String?, in services: [String: Any]) -> HardwareAddress? {
        let found = services.values.compactMap { value -> HardwareAddress? in
            guard let service = value as? [String: Any], service["ARPResolvedIPAddress"] as? String == address,
                interface == nil || service[kSCPropInterfaceName as String] as? String == interface
            else { return nil }
            return (service["ARPResolvedHardwareAddress"] as? String).flatMap(HardwareAddress.init(text:))
        }
        return Set(found).count == 1 ? found[0] : nil
    }
}

/// A numeric address as its bytes in network order.
struct NumericAddress: Equatable {
    let family: Int32
    let bytes: [UInt8]

    init?(_ text: String) {
        // `fe80::1%en0`: the interface is compared on its own.
        let plain = String(text.prefix { $0 != "%" })
        var four = in_addr()
        var six = in6_addr()
        if inet_pton(AF_INET, plain, &four) == 1 {
            family = AF_INET
            bytes = withUnsafeBytes(of: four) { Array($0) }
        } else if inet_pton(AF_INET6, plain, &six) == 1 {
            family = AF_INET6
            bytes = withUnsafeBytes(of: six) { Array($0) }
        } else {
            return nil
        }
    }
}

/// Six bytes that tell one network device from every other.
struct HardwareAddress: Hashable {
    let text: String

    /// Nil for bytes that are no such address, or that many routers share: then they would make two networks look like one, which is
    /// the very mistake the address is read for.
    init?(_ bytes: [UInt8]) {
        guard bytes.count == 6, bytes[0] & 1 == 0, !Self.shared.contains(where: { bytes.starts(with: $0) }), !Self.isNumberedGroup(bytes)
        else { return nil }
        text = bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
    }
    init?(text: String) {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { $0.count <= 2 ? UInt8($0, radix: 16) : nil }
        self.init(parts.compactMap { $0 })
    }

    private static let shared: [[UInt8]] = [
        [0, 0, 0, 0, 0, 0],
        // What the kernel shows instead of the real one to a program that may not see it.
        [0x02, 0, 0, 0, 0, 0],
        // Virtual routers (VRRP for IPv4 and IPv6, HSRP, GLBP): the last bytes are group numbers, so unrelated companies have the same address.
        [0, 0, 0x5e, 0, 0x01], [0, 0, 0x5e, 0, 0x02], [0, 0, 0x0c, 0x07, 0xac], [0, 0x07, 0xb4, 0]
    ]
    /// HSRP version 2 keeps the group in the last twelve bits, above 0000.0c9f.f000 for IPv4 and 0005.73a0.0000 for IPv6.
    private static func isNumberedGroup(_ bytes: [UInt8]) -> Bool {
        (bytes.starts(with: [0, 0, 0x0c, 0x9f]) && bytes[4] & 0xf0 == 0xf0) || (bytes.starts(with: [0, 0x05, 0x73, 0xa0]) && bytes[4] & 0xf0 == 0)
    }
}

/// The kernel's neighbour table (ARP for IPv4, NDP for IPv6) as `sysctl` returns it: one `rt_msghdr` after another, each followed by the socket
/// addresses its bit mask names. Every length in it is checked before it is used, and what does not fit ends the reading.
enum NeighbourTable {
    /// nil when no entry is complete, or when two differ: a doubt is no identity. Interface index 0 takes any interface.
    static func hardwareAddress(of router: NumericAddress, interfaceIndex: UInt32, in table: [UInt8]) -> HardwareAddress? {
        var found = Set<[UInt8]>()
        table.withUnsafeBytes { table in
            let headerSize = MemoryLayout<rt_msghdr>.size
            var start = 0
            while table.count - start >= headerSize {
                let header = table.loadUnaligned(fromByteOffset: start, as: rt_msghdr.self)
                let length = Int(header.rtm_msglen)
                guard length >= headerSize, length <= table.count - start, Int32(header.rtm_version) == RTM_VERSION else { return }
                defer { start += length }
                guard interfaceIndex == 0 || UInt32(header.rtm_index) == interfaceIndex, header.rtm_flags & RTF_LLINFO != 0,
                    header.rtm_flags & (RTF_REJECT | RTF_DEAD) == 0, header.rtm_addrs & (RTA_DST | RTA_GATEWAY) == RTA_DST | RTA_GATEWAY
                else { continue }
                // The addresses come in the order of their bits: first the neighbour, then the "gateway", which is its link-layer address.
                let addresses = UnsafeRawBufferPointer(rebasing: table[(start + headerSize)..<(start + length)])
                guard let neighbour = socketAddress(in: addresses, at: 0), let link = socketAddress(in: addresses, at: neighbour.next),
                    protocolAddress(neighbour.bytes) == router.bytes, let hardware = linkLayerAddress(link.bytes)
                else { continue }
                found.insert(hardware)
            }
        }
        return found.count == 1 ? found.first.flatMap(HardwareAddress.init) : nil
    }

    /// The socket address at `offset` and where the next one starts. Each says its own length; the kernel pads it to four bytes.
    private static func socketAddress(in bytes: UnsafeRawBufferPointer, at offset: Int) -> (bytes: [UInt8], next: Int)? {
        guard offset < bytes.count else { return nil }
        let length = Int(bytes[offset])
        guard length >= 2, length <= bytes.count - offset else { return nil }
        return (Array(bytes[offset..<(offset + length)]), offset + (length + 3) / 4 * 4)
    }
    /// The IPv4 or IPv6 address inside a `sockaddr_in` or `sockaddr_in6`.
    private static func protocolAddress(_ socket: [UInt8]) -> [UInt8]? {
        switch Int32(socket[1]) {
        case AF_INET where socket.count >= 8: return Array(socket[4..<8])
        case AF_INET6 where socket.count >= 24:
            var address = Array(socket[8..<24])
            // The kernel keeps the interface number inside a link-local address.
            if address[0] == 0xfe, address[1] & 0xc0 == 0x80 { (address[2], address[3]) = (0, 0) }
            return address
        default: return nil
        }
    }
    /// The address inside a `sockaddr_dl`: after eight fixed bytes the interface's name, then the address, both with a length of their own. An
    /// entry that waits for an answer has none.
    private static func linkLayerAddress(_ socket: [UInt8]) -> [UInt8]? {
        guard Int32(socket[1]) == AF_LINK, socket.count >= 8 else { return nil }
        let start = 8 + Int(socket[5])
        let length = Int(socket[6])
        guard length == 6, start + length <= socket.count else { return nil }
        return Array(socket[start..<(start + length)])
    }
}
