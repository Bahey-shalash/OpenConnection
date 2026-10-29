import Foundation
import NetworkExtension
import SystemConfiguration
import DNSResolver

/// Maps the OS-reported system DNS settings to our resolver endpoints. Only addresses and
/// authenticated names present in those settings are used; nothing is invented.
enum DNSProxySystemResolvers {
    static func endpoints(from settings: [NEDNSSettings]?) throws -> (primary: ResolverEndpoint, secondary: ResolverEndpoint?) {
        var found: [ResolverEndpoint] = []
        for entry in settings ?? [] {
            for server in entry.servers {
                let endpoint: ResolverEndpoint?
                switch entry.dnsProtocol {
                case .cleartext:
                    endpoint = try? ResolverEndpoint(kind: .udp, host: server)
                case .TLS:
                    endpoint = try? ResolverEndpoint(kind: .tls, host: server, serverName: (entry as? NEDNSOverTLSSettings)?.serverName)
                case .HTTPS:
                    if let url = (entry as? NEDNSOverHTTPSSettings)?.serverURL, let host = url.host {
                        endpoint = try? ResolverEndpoint(kind: .https, host: host, port: UInt16(url.port ?? 443), url: url)
                    } else {
                        endpoint = nil
                    }
                @unknown default: endpoint = nil
                }
                if let endpoint, !found.contains(endpoint) { found.append(endpoint) }
            }
        }
        guard let primary = found.first else { throw DNSProxyError.noUsableSystemResolver }
        return (primary, found.dropFirst().first)
    }
    /// The resolvers macOS itself uses (`State:/Network/Global/DNS`, plain DNS). `systemDNSSettings` stayed empty for the whole
    /// life of the proxy in the test VM, while mDNSResponder kept sending its queries to these servers.
    static func endpoints(fromServers servers: [String]) throws -> (primary: ResolverEndpoint, secondary: ResolverEndpoint?) {
        var found: [ResolverEndpoint] = []
        // Routable addresses first: a scoped link-local resolver (fe80::…%en0) answered slowly in the test VM.
        let ordered = servers.filter { !$0.contains("%") } + servers.filter { $0.contains("%") }
        for server in ordered { if let endpoint = try? ResolverEndpoint(kind: .udp, host: server), !found.contains(endpoint) { found.append(endpoint) } }
        guard let primary = found.first else { throw DNSProxyError.noUsableSystemResolver }
        return (primary, found.dropFirst().first)
    }
    static func globalServers() -> [String] {
        let value = SCDynamicStoreCopyValue(nil, "State:/Network/Global/DNS" as CFString) as? [String: Any]
        return value?[kSCPropNetDNSServerAddresses as String] as? [String] ?? []
    }
    /// What the provider uses: the NetworkExtension view when it has one, otherwise the global configuration.
    static func current(_ settings: [NEDNSSettings]?) -> (primary: ResolverEndpoint, secondary: ResolverEndpoint?)? {
        (try? endpoints(from: settings)) ?? (try? endpoints(fromServers: globalServers()))
    }
}
