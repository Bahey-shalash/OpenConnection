import Testing

@testable import OpenConnectionKit

/// "Site to block" takes what people paste, and nothing that would block far more than they mean.
struct SiteEntryTests {
    @Test(
        "a name, a web address and an IP address name a site",
        arguments: [
            (" Ads.Example.com ", "ads.example.com"), ("https://ads.example.com/banner?id=1", "ads.example.com"), ("ads.example.com:8443", "ads.example.com"),
            ("ads.example.com.", "ads.example.com"), ("192.0.2.7", "192.0.2.7"), ("2001:db8::7", "2001:db8::7")
        ])
    func siteIsRead(typed: String, host: String) {
        #expect(SiteEntry.host(in: typed) == host)
    }

    @Test("a single word, a sentence and nothing name no site", arguments: ["", "  ", "com", "not a site", "https://"])
    func noSite(typed: String) {
        #expect(SiteEntry.host(in: typed) == nil)
    }
}
