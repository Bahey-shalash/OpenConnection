import Foundation
import HTTPTransport
import Testing

struct TransportLimitsTests {
    @Test("host limits ignore case, require HTTPS, and permit every host when the list is empty")
    func hostLimitsAreCaseInsensitiveAndRequireHTTPS() throws {
        let limits = TransportLimits.hosts(["Updates.Example.test"], maximumBodyBytes: 1)
        #expect(limits.permits(try #require(URL(string: "https://updates.example.test/feed"))))
        #expect(!limits.permits(try #require(URL(string: "http://updates.example.test/feed"))))
        #expect(!limits.permits(try #require(URL(string: "https://other.example.test/feed"))))
        #expect(TransportLimits.hosts([], maximumBodyBytes: 1).permits(try #require(URL(string: "https://any.example.test/"))))
    }
}
