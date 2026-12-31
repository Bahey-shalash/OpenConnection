import Darwin
import Foundation

/// Textual IP parsing for lookups.
enum GeoAddress {
    case v4(UInt32), v6(UInt64)
    static func parse(_ text: String) -> GeoAddress? {
        guard !text.isEmpty, text.utf8.count <= 64 else { return nil }
        var v4 = in_addr()
        var v6 = in6_addr()
        if text.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 { return .v4(UInt32(bigEndian: v4.s_addr)) }
        if text.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 {
            let bytes = withUnsafeBytes(of: &v6) { Array($0) }
            // NAT64 (RFC 6052): on a network with only IPv6 an IPv4 server appears behind 64:ff9b::/96.
            let mapped = bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff
            let translated = bytes[0..<4].elementsEqual([0, 0x64, 0xff, 0x9b]) && bytes[4..<12].allSatisfy({ $0 == 0 })
            if mapped || translated {
                return .v4(UInt32(bytes[12]) << 24 | UInt32(bytes[13]) << 16 | UInt32(bytes[14]) << 8 | UInt32(bytes[15]))
            }
            var high: UInt64 = 0
            for i in 0..<8 { high = high << 8 | UInt64(bytes[i]) }
            return .v6(high)
        }
        return nil
    }
}

extension GeoAddress {
    /// The high 64 bits of an IPv6 address, which are all a range key keeps.
    struct V6 { var high: UInt64 }
    /// An address field of the CSV: IPv4 in full, IPv6 as its network prefix.
    enum Wide { case v4(UInt32), v6(V6) }
    /// Address field of the CSV; IPv6 keeps only the high 64 bits.
    static func parseBytes(_ field: ArraySlice<UInt8>) -> Wide? {
        guard !field.isEmpty, field.count <= 45 else { return nil }
        var c = Array(field.map { CChar(bitPattern: $0) })
        c.append(0)
        var v4 = in_addr()
        var v6 = in6_addr()
        if c.withUnsafeBufferPointer({ inet_pton(AF_INET, $0.baseAddress, &v4) }) == 1 { return .v4(UInt32(bigEndian: v4.s_addr)) }
        if c.withUnsafeBufferPointer({ inet_pton(AF_INET6, $0.baseAddress, &v6) }) == 1 {
            let bytes = withUnsafeBytes(of: &v6) { Array($0) }
            var high: UInt64 = 0
            for i in 0..<8 { high = high << 8 | UInt64(bytes[i]) }
            return .v6(V6(high: high))
        }
        return nil
    }
}
