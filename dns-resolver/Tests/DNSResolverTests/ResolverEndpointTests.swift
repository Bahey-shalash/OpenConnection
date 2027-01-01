import Foundation
import Testing

@testable import DNSResolver

struct ResolverEndpointTests {
    private let dohName = "resolver.test"

    @Test("an endpoint with a plain-HTTP URL, a credential in the URL or a NUL in the host is refused")
    func unsafeEndpointsAreRefused() {
        #expect(throws: (any Error).self) { try ResolverEndpoint(kind: .https, host: "resolver.test", url: URL(string: "http://resolver.test/dns-query")) }
        #expect(throws: (any Error).self) {
            try ResolverEndpoint(kind: .https, host: "resolver.test", url: URL(string: "https://user:secret@resolver.test/dns-query"))
        }
        #expect(throws: (any Error).self) { try ResolverEndpoint(kind: .tls, host: "bad\0host") }
    }

    @Test("a bootstrap address must be numeric and belongs to a named HTTPS host")
    func bootstrapAddressMustBeNumericAndBelongsToANamedHTTPSHost() throws {
        let url = URL(string: "https://resolver.test/dns-query")!
        #expect(throws: Never.self) { try ResolverEndpoint(kind: .https, host: dohName, url: url, bootstrapAddress: "192.0.2.7") }
        #expect(throws: Never.self) { try ResolverEndpoint(kind: .https, host: dohName, url: url, bootstrapAddress: "2001:db8::7") }
        #expect(throws: (any Error).self, "a bootstrap must be numeric") {
            try ResolverEndpoint(kind: .https, host: dohName, url: url, bootstrapAddress: "bootstrap.example")
        }
        #expect(throws: (any Error).self) { try ResolverEndpoint(kind: .https, host: dohName, url: url, bootstrapAddress: "") }
        #expect(throws: (any Error).self, "a numeric URL host needs no bootstrap") {
            try ResolverEndpoint(kind: .https, host: "192.0.2.1", url: URL(string: "https://192.0.2.1/dns-query")!, bootstrapAddress: "192.0.2.7")
        }
        #expect(throws: (any Error).self, "DoT carries the address as its host instead") {
            try ResolverEndpoint(kind: .tls, host: "192.0.2.1", serverName: dohName, bootstrapAddress: "192.0.2.7")
        }
        #expect(try ResolverEndpoint(kind: .https, host: dohName, url: url).bootstrapAddress == nil)
    }

    @Test("a bootstrap address survives encoding and decoding")
    func bootstrapAddressSurvivesCoding() throws {
        let url = URL(string: "https://resolver.test/dns-query")!
        let decoded = try JSONDecoder().decode(
            ResolverEndpoint.self, from: JSONEncoder().encode(try ResolverEndpoint(kind: .https, host: dohName, url: url, bootstrapAddress: "192.0.2.7")))
        #expect(decoded.bootstrapAddress == "192.0.2.7")
    }
}

extension ResolverEndpointTests {
    @Test("a DoH server given by an IPv6 address is accepted and addressed with brackets")
    func ipv6DoHServer() throws {
        let url = try #require(URL(string: "https://[2001:db8::1]:8443/dns-query"))
        let endpoint = try ResolverEndpoint(kind: .https, host: try #require(url.host), port: 8443, url: url)
        #expect(endpoint.host == "2001:db8::1")
        #expect(try DoHRequestTarget(url: url).authority == "[2001:db8::1]:8443")
        let plain = try #require(URL(string: "https://[2001:db8::1]/dns-query"))
        #expect(try DoHRequestTarget(url: plain).authority == "[2001:db8::1]")
    }
}

extension ResolverEndpointTests {
    @Test(
        "a DoH URL is accepted however its scheme and name are written",
        arguments: [("HTTPS://resolver.test/dns-query", "resolver.test"), ("https://bücher.example/dns-query", "xn--bcher-kva.example")])
    func writtenForms(text: String, ascii: String) throws {
        let url = try #require(URL(string: text))
        #expect(throws: Never.self) { try ResolverEndpoint(kind: .https, host: try #require(url.host), url: url) }
        #expect(try DoHRequestTarget(url: url).authority == ascii)
    }
}
