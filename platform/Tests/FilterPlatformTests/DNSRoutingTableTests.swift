import DNSResolver
import Foundation
import Testing

@testable import DNSProxyCore

/// `DNSRoutingTable.decide`: which route a name takes for the active profile.
struct DNSRoutingTableTests {
    private let base = DNSRouteTarget.encrypted(primary: encryptedPrimary, secondary: encryptedSecondary)

    @Test("the base route applies when nothing matches")
    func baseRouteWhenNothingMatches() {
        let table = DNSRoutingTable(base: base, exceptions: [rule("corp.example")])
        #expect(table.decide(name: dom("www.example.com"), activeProfile: nil) == DNSRouteDecision(target: base, reason: .base))
    }

    @Test("an exception without a server goes to the system and one with a server to that server")
    func exceptionWithoutServerGoesToSystemAndWithServerToThatServer() {
        let table = DNSRoutingTable(base: base, exceptions: [rule("corp.example"), rule("lab.example", server: "192.0.2.53")])
        #expect(
            table.decide(name: dom("intranet.corp.example"), activeProfile: nil)
                == DNSRouteDecision(target: .system, reason: .exception(domain: "corp.example", profile: nil)))
        #expect(table.decide(name: dom("host.lab.example"), activeProfile: nil).target == .plain(endpoint(.udp, "192.0.2.53")))
    }

    @Test("the longest matching domain wins, then a profile-specific rule beats an all-profiles one")
    func longestMatchingDomainWinsThenProfileSpecificBeatsAllProfiles() {
        let table = DNSRoutingTable(
            base: base,
            exceptions: [
                rule("example.com"), rule("deep.example.com", server: "192.0.2.1"), rule("example.com", server: "192.0.2.2", profile: "work")
            ])
        #expect(
            table.decide(name: dom("a.deep.example.com"), activeProfile: "work").target == .plain(endpoint(.udp, "192.0.2.1")),
            "more specific domain wins even over a profile-specific one")
        #expect(
            table.decide(name: dom("x.example.com"), activeProfile: "work").target == .plain(endpoint(.udp, "192.0.2.2")), "same domain: profile-specific wins")
        #expect(table.decide(name: dom("x.example.com"), activeProfile: "home").target == .system)
        #expect(table.decide(name: dom("x.example.com"), activeProfile: nil).target == .system)
    }

    @Test("a profile-scoped exception is ignored while another profile is active")
    func profileScopedExceptionIsIgnoredWhileAnotherProfileIsActive() {
        let table = DNSRoutingTable(base: base, exceptions: [rule("corp.example", profile: "work")])
        #expect(table.decide(name: dom("a.corp.example"), activeProfile: "work").target == .system)
        #expect(table.decide(name: dom("a.corp.example"), activeProfile: "home").reason == .base)
        #expect(table.decide(name: dom("a.corp.example"), activeProfile: nil).reason == .base)
    }

    @Test("profile overrides apply only to the active profile and exceptions beat them")
    func profileOverridesApplyOnlyToTheActiveProfileAndExceptionsBeatThem() {
        let table = DNSRoutingTable(
            base: base, exceptions: [rule("vpn.example", server: "192.0.2.9")],
            profiles: ["travel": .encryptionOff, "work": .resolver(primary: workPrimary, secondary: nil)])
        #expect(table.decide(name: dom("www.example.com"), activeProfile: "travel") == DNSRouteDecision(target: .system, reason: .profile("travel")))
        #expect(
            table.decide(name: dom("www.example.com"), activeProfile: "work")
                == DNSRouteDecision(target: .encrypted(primary: workPrimary, secondary: nil), reason: .profile("work")))
        #expect(table.decide(name: dom("www.example.com"), activeProfile: "home").reason == .base)
        #expect(table.decide(name: dom("www.example.com"), activeProfile: nil).reason == .base)
        #expect(
            table.decide(name: dom("a.vpn.example"), activeProfile: "travel").target == .plain(endpoint(.udp, "192.0.2.9")),
            "an exception still applies while encryption is off")
    }
}
