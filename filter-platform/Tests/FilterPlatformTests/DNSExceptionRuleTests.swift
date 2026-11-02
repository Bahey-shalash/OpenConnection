import Foundation
import Testing

@testable import DNSProxyCore

/// `DNSExceptionRule`: what a rule accepts for its domain, server and profile.
struct DNSExceptionRuleTests {
    @Test("a rule with an invalid domain is refused")
    func invalidDomainIsRefused() {
        #expect(throws: DNSExceptionRule.RuleError.invalidDomain) { try DNSExceptionRule(domain: "bad domain") }
    }

    @Test("a rule with a server that is not an IP address is refused", arguments: ["dns.example", "300.1.1.1", "", "1.2.3.4:53"])
    func invalidServerIsRefused(server: String) {
        #expect(throws: DNSExceptionRule.RuleError.invalidServer, "\(server)") { try DNSExceptionRule(domain: "a.example", server: server) }
    }

    @Test("a rule with an empty profile is refused")
    func emptyProfileIsRefused() {
        #expect(throws: DNSExceptionRule.RuleError.invalidProfile) { try DNSExceptionRule(domain: "a.example", profile: "") }
    }

    @Test("an IPv6 server is a plain UDP resolver")
    func ipv6ServerIsAPlainUDPResolver() throws {
        #expect(try DNSExceptionRule(domain: "a.example", server: "2001:db8::53").server?.kind == .udp)
    }
}
