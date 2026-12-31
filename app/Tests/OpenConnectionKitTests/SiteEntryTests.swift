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

    @Test("www.site.com is how people write site.com", .publicSuffixList)
    func wwwIsLeftOutWhenBlocking() {
        #expect(SiteEntry.severalToBlock(in: "https://www.yelp.com/biz, yelp.com m.yelp.com nonsense").hosts == ["yelp.com", "m.yelp.com"])
        #expect(SiteEntry.toBlock("www.gov.uk") == "www.gov.uk", "gov.uk would block every office")
        #expect(SiteEntry.toBlock("www.com") == "www.com")
        #expect(SiteEntry.host(in: "www.yelp.com") == "www.yelp.com", "allowing means exactly the name")
    }

    @Test("without the list of public suffixes nothing is guessed", .noPublicSuffixList)
    func wwwStaysWithoutTheList() { #expect(SiteEntry.toBlock("www.yelp.com") == "www.yelp.com") }

    @Test(
        "a range of addresses is no site, and the field says so instead of blocking its first address",
        arguments: ["10.0.0.0/8", "2001:db8::/32", "10.0.0.0/255.0.0.0", "[2001:db8::]/32", "10.0.0.1-10.0.0.9"])
    func rangeIsNoSite(typed: String) {
        #expect(SiteEntry.host(in: typed) == nil)
        #expect(SiteEntry.several(in: typed).others == [typed])
        #expect(SiteEntry.problem(in: typed) { _ in nil }?.hasPrefix("\(typed) is a range of addresses") == true)
        #expect(SiteEntry.problem(in: "ads.example.com \(typed)") { _ in nil } == "Not a site: \(typed)")
    }

    @Test("a web address with a number for its page still names its site", arguments: ["http://192.0.2.7/8", "192.0.2.7/index.html", "192.0.2.7/"])
    func pageOfAnAddressIsASite(typed: String) { #expect(SiteEntry.host(in: typed) == "192.0.2.7") }

    @Test("a single address in brackets and a name with a hyphen are no range")
    func bracketsAndHyphensAreNoRange() {
        #expect(SiteEntry.host(in: "[2001:db8::7]") == "2001:db8::7")
        #expect(SiteEntry.host(in: "10-0-0-1.example.com") == "10-0-0-1.example.com")
    }
}
