import Foundation
import Testing
import TrafficStats
@testable import OpenConnectionKit

/// The registrable domain: with the public suffix list loaded it is the name a site owns, and without it nothing is guessed.
struct RegistrableDomainTests {
    @Test("without the public suffix list no registrable domain is guessed", .noPublicSuffixList)
    func withoutThePublicSuffixListNoRegistrableDomainIsGuessed() {
        #expect(RegistrableDomain.of("www.bbc.co.uk") == nil, "without the list nothing is guessed: the last two labels would be co.uk")
        #expect(RegistrableDomain.of("203.0.113.5") == nil)
        #expect(RegistrableDomain.of("localhost") == nil)
    }

    @MainActor
    @Test("with the list the registrable domain is the one the site owns", .publicSuffixList)
    func withTheListTheRegistrableDomainIsTheOneTheSiteOwns() throws {
        _ = try #require(PublicSuffixList.bundled, "the pinned list loads in tests")
        #expect(RegistrableDomain.of("www.bbc.co.uk") == "bbc.co.uk")
        #expect(RegistrableDomain.of("a.b.example.com") == "example.com")
        #expect(RegistrableDomain.of("co.uk") == nil)
        #expect(RegistrableDomain.usesPublicSuffixList)
        #expect(AlertRuleBuilder.registrableDomain("api.shop.example.co.uk") == "example.co.uk")
        let request = AlertRequest(flowID: "f", processPath: "/bin/x", remoteAddress: "203.0.113.1", remotePort: 443, verifiedHostnames: ["www.bbc.co.uk"])
        #expect(AlertRuleBuilder.tokens(for: request).contains { $0.title == "Only domain bbc.co.uk" })
        let c = MonitorConnection(id: "1", processPath: "/bin/x", host: "news.bbc.co.uk", remoteAddress: "203.0.113.1", firstSeen: Date())
        #expect(c.domain == "bbc.co.uk")
        #expect(MonitorAggregator.rows([c], hierarchy: .domain).first?.title == "bbc.co.uk")
    }
}
