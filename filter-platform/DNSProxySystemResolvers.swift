import Foundation
import NetworkExtension
import SystemConfiguration
import DNSProxyCore
import DNSResolver

/// Maps the OS-reported system DNS settings to our resolver endpoints. Only addresses and
/// authenticated names present in those settings are used; nothing is invented.
enum DNSProxySystemResolvers {
    static func endpoints(from settings: [NEDNSSettings]?) throws -> DNSRoutedUpstream.SystemResolvers {
        // An entry for some names only is no resolver for the others (see `scoped`).
        try pair((settings ?? []).filter { isForAllNames($0.matchDomains) }.flatMap(endpoints))
    }
    private static func endpoints(_ entry: NEDNSSettings) -> [ResolverEndpoint] {
        entry.servers.compactMap { server in
            switch entry.dnsProtocol {
            case .cleartext:
                return try? ResolverEndpoint(kind: .udp, host: server)
            case .TLS:
                return try? ResolverEndpoint(kind: .tls, host: server, serverName: (entry as? NEDNSOverTLSSettings)?.serverName)
            case .HTTPS:
                // The address comes from a configuration profile, and Foundation takes any number for a port.
                guard let url = (entry as? NEDNSOverHTTPSSettings)?.serverURL, let host = url.host, let port = UInt16(exactly: url.port ?? 443) else {
                    return nil
                }
                return try? ResolverEndpoint(kind: .https, host: host, port: port, url: url)
            @unknown default: return nil
            }
        }
    }
    /// The first two different ones.
    private static func pair(_ endpoints: [ResolverEndpoint]) throws -> DNSRoutedUpstream.SystemResolvers {
        guard let primary = endpoints.first else { throw DNSProxyError.noUsableSystemResolver }
        return (primary, endpoints.first { $0 != primary })
    }
    /// An empty name among them stands for all names. Names that cannot be read do not.
    private static func isForAllNames(_ names: [String]?) -> Bool { names.map { $0.isEmpty || $0.contains("") } ?? true }
    /// The names an entry is for; none when it is for all of them.
    private static func domains(_ names: [String]?) -> [DNSDomain] {
        isForAllNames(names) ? [] : (names ?? []).compactMap(DNSDomain.init)
    }
    /// The resolvers macOS itself uses (`State:/Network/Global/DNS`, plain DNS). `systemDNSSettings` stayed empty for the whole
    /// life of the proxy in the test VM, while mDNSResponder kept sending its queries to these servers.
    static func endpoints(fromServers servers: [String]) throws -> DNSRoutedUpstream.SystemResolvers {
        // Routable addresses first: a scoped link-local resolver (fe80::…%en0) answered slowly in the test VM.
        let ordered = servers.filter { !$0.contains("%") } + servers.filter { $0.contains("%") }
        return try pair(ordered.compactMap { try? ResolverEndpoint(kind: .udp, host: $0) })
    }
    static func globalServers() -> [String] {
        let value = SCDynamicStoreCopyValue(nil, "State:/Network/Global/DNS" as CFString) as? [String: Any]
        return value?[kSCPropNetDNSServerAddresses as String] as? [String] ?? []
    }
    /// What the provider uses: the NetworkExtension view when it has one, otherwise the global configuration.
    static func current(_ settings: [NEDNSSettings]?) -> DNSRoutedUpstream.SystemResolvers? {
        (try? endpoints(from: settings)) ?? (try? endpoints(fromServers: globalServers()))
    }

    /// The resolvers for the names of one network only, such as a company's behind a VPN: from the NetworkExtension view, then from the
    /// services macOS has a DNS configuration for (`SupplementalMatchDomains`). A search domain is not one: any network can send those.
    static func scoped(_ settings: [NEDNSSettings]?) -> [DNSScopedResolvers] {
        let entries = (settings ?? []).flatMap { entry in
            domains(entry.matchDomains).compactMap { domain in (try? pair(endpoints(entry))).map { DNSScopedResolvers(domain: domain, resolvers: $0) } }
        }
        return entries + scoped(fromServices: serviceConfigurations())
    }
    static func scoped(fromServices services: [String: [String: Any]]) -> [DNSScopedResolvers] {
        services.sorted { $0.key < $1.key }.flatMap { _, service -> [DNSScopedResolvers] in
            let servers = service[kSCPropNetDNSServerAddresses as String] as? [String] ?? []
            guard let resolvers = try? endpoints(fromServers: servers) else { return [] }
            return domains(service[kSCPropNetDNSSupplementalMatchDomains as String] as? [String]).map { DNSScopedResolvers(domain: $0, resolvers: resolvers) }
        }
    }
    static func serviceConfigurations() -> [String: [String: Any]] {
        let pattern = "State:/Network/Service/[^/]+/DNS"
        return SCDynamicStoreCopyMultiple(nil, nil, [pattern] as CFArray) as? [String: [String: Any]] ?? [:]
    }
}
