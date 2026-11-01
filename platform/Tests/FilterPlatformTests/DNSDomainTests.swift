import Foundation
import Testing

@testable import DNSProxyCore

/// `DNSDomain`: the normal form of a name and the label-boundary matching of the exception rules.
struct DNSDomainTests {
    @Test("a name is normalised and a single-label private suffix is allowed")
    func nameIsNormalised() {
        #expect(DNSDomain("Example.COM.")?.description == "example.com")
        #expect(DNSDomain("lan")?.labels == ["lan"], "single-label private suffixes are allowed")
        #expect(
            DNSDomain(wireLabels: [Data("WwW".utf8), Data("EXAMPLE".utf8), Data("com".utf8)]).description == "www.example.com", "0x20 casing is folded")
    }

    @Test(
        "an invalid name is refused",
        arguments: ["", ".", "a..b", "-a.com", "a-.com", "bad host.com", "ünï.example", String(repeating: "a", count: 64) + ".com", "*.example.com"])
    func invalidNameIsRefused(bad: String) {
        #expect(DNSDomain(bad) == nil, "\(bad)")
    }

    @Test("a zone covers itself and its subdomains, on label boundaries")
    func zoneCoversItselfAndItsSubdomains() {
        let zone = dom("example.com")
        #expect(zone.covers(dom("example.com")))
        #expect(zone.covers(dom("a.b.example.com")))
        #expect(!zone.covers(dom("notexample.com")), "matching is on label boundaries")
        #expect(!zone.covers(dom("com")))
        #expect(!zone.covers(dom("example.com.evil.test")))
    }
}
