import Foundation
import Testing

@testable import DNSResolver

struct DoHRequestTargetTests {
    private let target = try! DoHRequestTarget(url: URL(string: "https://resolver.test:8443/dns-query?x=1")!)

    @Test("a request target uses the name, keeps the query and omits the default port")
    func requestTargetUsesTheNameAndOmitsTheDefaultPort() throws {
        #expect(target.authority == "resolver.test:8443")
        #expect(target.pathAndQuery == "/dns-query?x=1")
        let plain = try DoHRequestTarget(url: URL(string: "https://Resolver.Test")!)
        #expect(plain.authority == "resolver.test")
        #expect(plain.pathAndQuery == "/")
        #expect(try DoHRequestTarget(url: URL(string: "https://resolver.test:443/q")!).authority == "resolver.test")
        #expect(throws: (any Error).self) { try DoHRequestTarget(url: URL(string: "http://resolver.test/q")!) }
    }
}

extension DoHRequestTargetTests {
    /// Resolvers are published as RFC 8484 URI templates, `{?dns}` and all. A POST has no `dns` variable, so nothing of it is sent.
    @Test("the {?dns} of a published DoH template is not part of the request")
    func templateVariableIsNotRequested() throws {
        let plain = try #require(URL(string: "https://resolver.test/dns-query{?dns}"))
        #expect(try DoHRequestTarget(url: plain).pathAndQuery == "/dns-query")
        let further = try #require(URL(string: "https://resolver.test/dns-query?id=abc{&dns}"))
        #expect(try DoHRequestTarget(url: further).pathAndQuery == "/dns-query?id=abc")
        #expect(plain.withoutDNSTemplate.absoluteString == "https://resolver.test/dns-query")
    }
}
