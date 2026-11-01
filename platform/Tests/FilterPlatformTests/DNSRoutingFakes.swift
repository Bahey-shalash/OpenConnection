import DNSResolver
import Foundation

@testable import DNSProxyCore

// The resolvers, system resolvers and exception rules of the routing tests, so every suite of the routing model builds the same ones.

func endpoint(_ kind: ResolverProtocol, _ host: String, name: String? = nil) -> ResolverEndpoint {
    try! ResolverEndpoint(kind: kind, host: host, serverName: name)
}
let encryptedPrimary = try! ResolverEndpoint(kind: .tls, host: "192.0.2.10", serverName: "dot.example")
let encryptedSecondary = try! ResolverEndpoint(kind: .tls, host: "192.0.2.11", serverName: "dot2.example")
let workPrimary = try! ResolverEndpoint(
    kind: .https, host: "doh.work.example", url: URL(string: "https://doh.work.example/dns-query")!, bootstrapAddress: "192.0.2.77")
let systemA = endpoint(.udp, "198.51.100.1")
let systemB = endpoint(.udp, "198.51.100.2")

func rule(_ domain: String, server: String? = nil, profile: String? = nil) -> DNSExceptionRule {
    try! DNSExceptionRule(domain: domain, server: server, profile: profile)
}
func dom(_ text: String) -> DNSDomain { DNSDomain(text)! }
