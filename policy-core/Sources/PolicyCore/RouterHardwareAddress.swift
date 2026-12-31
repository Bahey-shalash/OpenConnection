import Foundation

/// Which hardware addresses of a router do not tell it from others. The service leaves them out of what it reports, and an entry that a version
/// before it stored with one is read as if it had none (`NetworkMatch`).
public enum RouterHardwareAddress {
    /// The bytes of `aa:bb:cc:dd:ee:ff`; empty for a text that is no such address.
    public static func bytes(_ text: String) -> [UInt8] {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { $0.count <= 2 ? UInt8($0, radix: 16) : nil }
        return parts.count == 6 && !parts.contains(nil) ? parts.compactMap { $0 } : []
    }

    /// Whether unrelated networks have a router with this address: then it would make two of them look like one.
    public static func isShared(_ bytes: [UInt8]) -> Bool { shared.contains { bytes.starts(with: $0) } || isNumberedGroup(bytes) }

    private static let shared: [[UInt8]] = [
        [0, 0, 0, 0, 0, 0],
        // What the kernel shows instead of the real one to a program that may not see it.
        [0x02, 0, 0, 0, 0, 0],
        // Virtual routers (VRRP for IPv4 and IPv6, HSRP, GLBP): the last bytes are group numbers, so unrelated companies have the same address.
        [0, 0, 0x5e, 0, 0x01], [0, 0, 0x5e, 0, 0x02], [0, 0, 0x0c, 0x07, 0xac], [0, 0x07, 0xb4, 0]
    ]
    /// HSRP version 2 keeps the group in the last twelve bits, above 0000.0c9f.f000 for IPv4 and 0005.73a0.0000 for IPv6.
    private static func isNumberedGroup(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 6 else { return false }
        return (bytes.starts(with: [0, 0, 0x0c, 0x9f]) && bytes[4] & 0xf0 == 0xf0) || (bytes.starts(with: [0, 0x05, 0x73, 0xa0]) && bytes[4] & 0xf0 == 0)
    }
}
