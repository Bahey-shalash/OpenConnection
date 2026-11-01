import DNSResolver
import Foundation

// The resolvers the telemetry tests report on.
let dot = try! ResolverEndpoint(kind: .tls, host: "9.9.9.9", serverName: "dns.quad9.net")
let dot2 = try! ResolverEndpoint(kind: .tls, host: "149.112.112.112", serverName: "dns.quad9.net")
let doh = try! ResolverEndpoint(kind: .https, host: "dns.example", url: URL(string: "https://dns.example/dns-query")!)
let plainServer = try! ResolverEndpoint(kind: .udp, host: "192.168.1.1")
