import CryptoKit
import Testing

@testable import OpenConnectionKit

/// The address a build checks for updates and what makes it trusted: HTTPS, a pinned key and a feed.
struct UpdateEndpointTests {
    @Test("the built-in endpoint is empty and reports no feed")
    func builtInEndpointIsEmptyAndReportsNoFeed() {
        #expect(UpdateEndpoint.builtIn == UpdateEndpoint(feedURL: "", publicKeyBase64: "", allowedHosts: []))
        #expect(!UpdateEndpoint.builtIn.isConfigured)
        #expect(UpdateEndpoint.builtIn.problem?.contains("No update feed is configured") == true)
    }

    @Test("an endpoint is trusted only with HTTPS and a pinned key")
    func endpointIsTrustedOnlyWithHTTPSAndAPinnedKey() {
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        #expect(UpdateEndpoint(feedURL: "http://example.org/a.json", publicKeyBase64: key).problem != nil, "HTTP is refused")
        #expect(UpdateEndpoint(feedURL: "https://example.org/a.json", publicKeyBase64: "").problem != nil, "a feed without a pinned key is not trusted")
        #expect(UpdateEndpoint(feedURL: "https://example.org/a.json", publicKeyBase64: "bm90IGEga2V5").problem != nil)
        #expect(UpdateEndpoint(feedURL: "https://example.org/a.json", publicKeyBase64: key).problem == nil)
    }
}
