import Foundation
import Darwin

struct IPAddress: Equatable {
    let bytes: [UInt8]
    init?(_ value: String) {
        var v4 = in_addr()
        if value.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 {
            bytes = withUnsafeBytes(of: v4) { Array($0) }
            return
        }
        var v6 = in6_addr()
        if value.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 {
            bytes = withUnsafeBytes(of: v6) { Array($0) }
            return
        }
        return nil
    }
    func belongs(to cidr: String) -> Bool {
        let parts = cidr.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let base = IPAddress(String(parts[0])), let prefix = Int(parts[1]), base.bytes.count == bytes.count, prefix >= 0,
            prefix <= bytes.count * 8
        else { return false }
        for bit in 0..<prefix {
            let mask: UInt8 = 1 << (7 - bit % 8)
            if bytes[bit / 8] & mask != base.bytes[bit / 8] & mask { return false }
        }
        return true
    }
    var isMulticast: Bool { bytes.count == 4 ? (224...239).contains(bytes[0]) : bytes[0] == 255 }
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
