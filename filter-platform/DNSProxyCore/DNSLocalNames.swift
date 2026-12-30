import DNSResolver
import Foundation
import Network

/// Names that exist only on the network the Mac is on. A public DNS server cannot answer them and should not hear them, so they go to the
/// network's own server even while lookups are encrypted. A name of one word is not among them: a browser looks up a word typed in the address
/// bar, and the network would read it.
enum DNSLocalNames {
    /// How a network without IPv4 tells its devices the way to IPv4 addresses. Only that network's server has the answer (RFC 8880 section 7.1).
    private static let translation = DNSDomain("ipv4only.arpa")!
    /// Zones of home and company networks (RFC 8375, and `internal`, which ICANN set aside for them), and the reverse zones of the private and
    /// link-local address ranges (RFC 6303 section 4).
    private static let zones =
        (["home.arpa", "internal", "10.in-addr.arpa", "168.192.in-addr.arpa", "254.169.in-addr.arpa"]
        + (16...31).map { "\($0).172.in-addr.arpa" }
        + ["c.f.ip6.arpa", "d.f.ip6.arpa", "8.e.f.ip6.arpa", "9.e.f.ip6.arpa", "a.e.f.ip6.arpa", "b.e.f.ip6.arpa"]).map { DNSDomain($0)! }

    /// The zone `name` belongs to and the servers of the network that may be asked, or nil when it is an ordinary name.
    static func route(
        _ name: DNSDomain, system: DNSRoutedUpstream.SystemResolvers?
    ) -> (zone: DNSDomain, resolvers: DNSRoutedUpstream.SystemResolvers)? {
        guard let system else { return nil }
        if name == translation { return (name, system) }
        guard let zone = zones.first(where: { $0.covers(name) }) else { return nil }
        // When the Mac was given a public server, these names would reach it readable. They are better off encrypted then.
        let local = [system.primary, system.secondary].compactMap { $0 }.filter(isOnLocalNetwork)
        guard let first = local.first else { return nil }
        return (zone, (first, local.dropFirst().first))
    }

    /// Whether the server has a private, link-local or loopback address.
    static func isOnLocalNetwork(_ server: ResolverEndpoint) -> Bool {
        let host = server.bootstrapAddress ?? server.host
        if let address = IPv4Address(host) {
            let bytes = [UInt8](address.rawValue)
            return switch (bytes[0], bytes[1]) {
            case (10, _), (127, _), (192, 168), (169, 254), (172, 16...31): true
            default: false
            }
        }
        guard let address = IPv6Address(host) else { return false }
        let first = address.rawValue[address.rawValue.startIndex]
        return address.isLoopback || address.isLinkLocal || first & 0xfe == 0xfc
    }
}
