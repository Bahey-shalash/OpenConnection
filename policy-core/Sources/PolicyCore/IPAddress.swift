import Foundation
import Darwin

struct IPAddress: Equatable {
    let bytes: [UInt8]
    /// An IPv4-mapped IPv6 address (`::ffff:a.b.c.d`) is read as the IPv4 address it carries (BUG-CORE-05), so every caller sees one form.
    init?(_ value: String) {
        guard let raw = Self.rawBytes(value) else { return nil }
        bytes = Self.isMapped(raw) ? Array(raw[12...]) : raw
    }
    private static func rawBytes(_ value: String) -> [UInt8]? {
        var v4 = in_addr()
        if value.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 { return withUnsafeBytes(of: v4) { Array($0) } }
        var v6 = in6_addr()
        if value.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 { return withUnsafeBytes(of: v6) { Array($0) } }
        return nil
    }
    private static func isMapped(_ raw: [UInt8]) -> Bool { raw.count == 16 && raw[..<10].allSatisfy { $0 == 0 } && raw[10] == 0xff && raw[11] == 0xff }
    /// The base address and prefix length of a CIDR block. A mapped base with a prefix of 96 or more is the IPv4 block it names
    /// (`::ffff:10.0.0.0/104` is `10.0.0.0/8`); a shorter prefix spans more than IPv4 and stays a 16-byte IPv6 block.
    static func network(_ base: String, prefix: Int) -> (address: IPAddress, prefix: Int)? {
        guard let address = IPAddress(base) else { return nil }
        guard let raw = rawBytes(base), isMapped(raw) else { return (address, prefix) }
        return prefix >= 96 ? (address, prefix - 96) : (IPAddress(bytes: raw), prefix)
    }
    private init(bytes: [UInt8]) { self.bytes = bytes }
    func belongs(to cidr: String) -> Bool {
        let parts = cidr.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let declared = Int(parts[1]), let (base, prefix) = Self.network(String(parts[0]), prefix: declared),
            base.bytes.count == bytes.count, prefix >= 0, prefix <= bytes.count * 8
        else { return false }
        for bit in 0..<prefix {
            let mask: UInt8 = 1 << (7 - bit % 8)
            if bytes[bit / 8] & mask != base.bytes[bit / 8] & mask { return false }
        }
        return true
    }
    var isMulticast: Bool { bytes.count == 4 ? (224...239).contains(bytes[0]) : bytes[0] == 255 }
    /// 127.0.0.0/8 and ::1.
    var isLoopback: Bool { bytes.count == 4 ? bytes[0] == 127 : bytes == [UInt8](repeating: 0, count: 15) + [1] }
    var isLimitedBroadcast: Bool { bytes == [255, 255, 255, 255] }
    /// Bonjour address set (parity spec row 15, High): 169.254.0.0/16 and fe80::/10.
    var isBonjourAddress: Bool {
        bytes.count == 4 ? (bytes[0] == 169 && bytes[1] == 254) : (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80)
    }
    /// Built-in local-network set (spec row 25, High): 224.0.0.0/24, IPv6 multicast scopes ff01::/16, ff02::/15 and
    /// ff05::/16 (the site scope is the Medium part), RFC 1918, fd00::/8 and the Bonjour link-local ranges.
    var isBuiltInLocalNetwork: Bool {
        if isBonjourAddress { return true }
        if bytes.count == 4 {
            return (bytes[0] == 224 && bytes[1] == 0 && bytes[2] == 0) || bytes[0] == 10 || (bytes[0] == 172 && bytes[1] & 0xf0 == 16)
                || (bytes[0] == 192 && bytes[1] == 168)
        }
        return (bytes[0] == 0xff && [1, 2, 3, 5].contains(bytes[1])) || bytes[0] == 0xfd
    }
    /// 255.255.255.255 and 127.255.255.255 (spec row 25).
    var isBuiltInBroadcast: Bool { bytes == [255, 255, 255, 255] || bytes == [127, 255, 255, 255] }
}
