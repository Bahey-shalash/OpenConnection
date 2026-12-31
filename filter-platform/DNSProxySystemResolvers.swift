import Foundation
import Network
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
    /// An encrypted resolver may come without an address. It is then reached by its name.
    private static func endpoints(_ entry: NEDNSSettings) -> [ResolverEndpoint] {
        switch entry.dnsProtocol {
        case .cleartext:
            return entry.servers.compactMap { try? ResolverEndpoint(kind: .udp, host: $0) }
        case .TLS:
            let name = (entry as? NEDNSOverTLSSettings)?.serverName
            let hosts = entry.servers.isEmpty ? [name].compactMap { $0 } : entry.servers
            return hosts.compactMap { try? ResolverEndpoint(kind: .tls, host: $0, serverName: name) }
        case .HTTPS:
            // The address comes from a configuration profile, and Foundation takes any number for a port.
            guard let url = (entry as? NEDNSOverHTTPSSettings)?.serverURL, let host = url.host, let port = UInt16(exactly: url.port ?? 443),
                let endpoint = try? ResolverEndpoint(kind: .https, host: host, port: port, url: url)
            else { return [] }
            return [endpoint]
        @unknown default: return []
        }
    }
    /// The first two different ones.
    private static func pair(_ endpoints: [ResolverEndpoint]) throws -> DNSRoutedUpstream.SystemResolvers {
        guard let primary = endpoints.first else { throw DNSProxyError.noUsableSystemResolver }
        return (primary, endpoints.first { $0 != primary })
    }
    /// An empty name among them stands for all names. Names that cannot be read do not.
    private static func isForAllNames(_ names: [String]?) -> Bool { names.map { $0.isEmpty || $0.contains("") } ?? true }
    /// The names an entry is for; none when it is for all of them. Apple lets a name begin with `*.`, which changes nothing: `*.corp.example`
    /// is `corp.example`. A `*` alone has no meaning there, and is not taken for all names: that would hand every lookup to one company.
    private static func domains(_ names: [String]?) -> [DNSDomain] {
        isForAllNames(names) ? [] : (names ?? []).compactMap { DNSDomain($0.hasPrefix("*.") ? String($0.dropFirst(2)) : $0) }
    }
    /// The resolvers macOS itself uses (`State:/Network/Global/DNS`, plain DNS). `systemDNSSettings` stayed empty for the whole
    /// life of the proxy in the test VM, while mDNSResponder kept sending its queries to these servers.
    /// - Parameter port: where they listen, when that is not the usual port. A local resolver or a VPN's may have one of its own.
    static func endpoints(fromServers servers: [String], port: UInt16? = nil) throws -> DNSRoutedUpstream.SystemResolvers {
        // Routable addresses first: a scoped link-local resolver (fe80::…%en0) answered slowly in the test VM.
        let ordered = servers.filter { !$0.contains("%") } + servers.filter { $0.contains("%") }
        return try pair(ordered.compactMap { try? ResolverEndpoint(kind: .udp, host: $0, port: port) })
    }
    /// The same from a DNS configuration as macOS keeps it.
    static func endpoints(fromConfiguration dns: [String: Any]) throws -> DNSRoutedUpstream.SystemResolvers {
        let port = (dns[kSCPropNetDNSServerPort as String] as? Int).flatMap(UInt16.init(exactly:))
        return try endpoints(fromServers: dns[kSCPropNetDNSServerAddresses as String] as? [String] ?? [], port: port == 0 ? nil : port)
    }
    static func globalConfiguration() -> [String: Any] { value("State:/Network/Global/DNS") }
    private static func value(_ key: String) -> [String: Any] { SCDynamicStoreCopyValue(nil, key as CFString) as? [String: Any] ?? [:] }
    /// The servers the network itself named, unencrypted, whatever macOS uses instead: those of the service the Mac reaches the network
    /// through, else the global ones. Looked up only when `system`, what macOS uses, is encrypted.
    static func ofNetwork(besides system: DNSRoutedUpstream.SystemResolvers?) -> DNSRoutedUpstream.SystemResolvers? {
        guard let system, system.primary.kind != .udp || system.secondary.map({ $0.kind != .udp }) == true else { return nil }
        let service = ["IPv4", "IPv6"].compactMap { value("State:/Network/Global/" + $0)[kSCDynamicStorePropNetPrimaryService as String] as? String }.first
        let own = service.map { value("State:/Network/Service/\($0)/DNS") } ?? [:]
        return (try? endpoints(fromConfiguration: own)) ?? (try? endpoints(fromConfiguration: globalConfiguration()))
    }
    /// What the provider uses: the NetworkExtension view when it has one, otherwise the global configuration.
    static func current(_ settings: [NEDNSSettings]?) -> DNSRoutedUpstream.SystemResolvers? {
        (try? endpoints(from: settings)) ?? (try? endpoints(fromConfiguration: globalConfiguration()))
    }

    /// The resolvers for the names of one network only, such as a company's behind a VPN: from the NetworkExtension view, then from the
    /// services macOS has a DNS configuration for (`SupplementalMatchDomains`). A search domain is not one: any network can send those.
    /// Last come the files an administrator or a program put into `/etc/resolver`.
    static func scoped(_ settings: [NEDNSSettings]?, files: URL = resolverFiles) -> [DNSScopedResolvers] {
        let entries = (settings ?? []).flatMap { entry in
            domains(entry.matchDomains).compactMap { domain in (try? pair(endpoints(entry))).map { DNSScopedResolvers(domain: domain, resolvers: $0) } }
        }
        return entries + scoped(fromServices: serviceConfigurations()) + scoped(fromFiles: files)
    }
    /// macOS reads these files itself and asks the servers in them (`man 5 resolver`), but keeps them out of the configuration it publishes.
    static let resolverFiles = URL(fileURLWithPath: "/etc/resolver")
    private static func scoped(fromFiles folder: URL) -> [DNSScopedResolvers] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().compactMap { name in
            (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)).flatMap { scoped(fromFile: $0, named: name) }
        }
    }
    /// The file's name is the domain, unless a line in it says otherwise.
    private static func scoped(fromFile text: String, named name: String) -> DNSScopedResolvers? {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }.filter { $0.count > 1 }
        func values(_ key: String) -> [String] { lines.filter { $0[0].lowercased() == key }.map { $0[1] } }
        let port = values("port").first.flatMap { UInt16($0) }.flatMap { $0 == 0 ? nil : $0 }
        guard let domain = DNSDomain(values("domain").first ?? name),
            let resolvers = try? pair(values("nameserver").compactMap { server($0, port: port) })
        else { return nil }
        return DNSScopedResolvers(domain: domain, resolvers: resolvers)
    }
    /// An address, which may end in a dot and its own port: `127.0.0.1.5353`.
    private static func server(_ text: String, port: UInt16?) -> ResolverEndpoint? {
        func isAddress(_ text: String) -> Bool { IPv4Address(text) != nil || IPv6Address(text) != nil }
        if isAddress(text) { return try? ResolverEndpoint(kind: .udp, host: text, port: port) }
        guard let dot = text.lastIndex(of: "."), let own = UInt16(text[text.index(after: dot)...]), isAddress(String(text[..<dot])) else { return nil }
        return try? ResolverEndpoint(kind: .udp, host: String(text[..<dot]), port: own == 0 ? port : own)
    }
    static func scoped(fromServices services: [String: [String: Any]]) -> [DNSScopedResolvers] {
        services.sorted { $0.key < $1.key }.flatMap { _, service -> [DNSScopedResolvers] in
            guard let resolvers = try? endpoints(fromConfiguration: service) else { return [] }
            return domains(service[kSCPropNetDNSSupplementalMatchDomains as String] as? [String]).map { DNSScopedResolvers(domain: $0, resolvers: resolvers) }
        }
    }
    static func serviceConfigurations() -> [String: [String: Any]] {
        let pattern = "State:/Network/Service/[^/]+/DNS"
        return SCDynamicStoreCopyMultiple(nil, nil, [pattern] as CFArray) as? [String: [String: Any]] ?? [:]
    }
}
