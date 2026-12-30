/// Names a Mac looks up only to find out whether it may use another DNS server than the one it was given. Forwarded, the answer comes from the
/// chosen server's company, and from then on macOS or the browser may ask that server directly, past the site blocking and the DNS log.
/// The proxy answers them itself, with no records.
enum DNSDetourNames {
    static func contains(_ name: String) -> Bool {
        let name = name.lowercased()
        // macOS asks `_dns.resolver.arpa` for encrypted servers that belong to its DNS server. RFC 9462 section 6.1 tells a forwarder to answer
        // for `resolver.arpa` itself. Firefox looks up the other name before it turns its own encrypted lookups on by default.
        return name == "resolver.arpa" || name.hasSuffix(".resolver.arpa") || name == "use-application-dns.net"
    }
    /// An onion address means something only to Tor. RFC 7686 section 2 wants DNS software to say there is no such name instead of passing on
    /// which hidden site somebody tried to open.
    static func mustNotLeave(_ name: String) -> Bool {
        let name = name.lowercased()
        return name == "onion" || name.hasSuffix(".onion")
    }
}
