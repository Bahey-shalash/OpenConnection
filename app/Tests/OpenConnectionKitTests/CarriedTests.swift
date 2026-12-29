import CoreTransferable
import Foundation
import Testing

@testable import OpenConnectionKit

/// What the app makes of something that is dragged into it.
struct CarriedTests {
    @Test("a web address from a browser is its site")
    func webAddressIsItsSite() throws {
        #expect(Carried(try #require(URL(string: "https://ads.example.com/banner?id=1"))) == .site("ads.example.com"))
    }
    @Test("an app from the Finder is an app, another file a file")
    func filesFromTheFinder() {
        let app = URL(fileURLWithPath: "/Applications/Safari.app")
        let list = URL(fileURLWithPath: "/tmp/hosts.txt")
        #expect(Carried(app) == .app("/Applications/Safari.app"))
        #expect(Carried(list) == .file(list))
    }
    @Test("text is taken when it names a site", arguments: [("ads.example.com", "ads.example.com"), (" https://Ads.example.com/x ", "ads.example.com")])
    func textThatNamesASite(text: String, site: String) { #expect(Carried(text)?.site == site) }
    @Test("other text is not taken", arguments: ["", "com", "two words.com"])
    func otherTextIsNotTaken(text: String) { #expect(Carried(text) == nil) }

    @Test("another app receives the text, never the app's own IDs")
    func anotherAppReceivesTheText() {
        #expect(Carried.rules(["id-1"], text: "Block ads.example.com").text == "Block ads.example.com")
        #expect(Carried.site("ads.example.com").text == "ads.example.com")
    }

    @Test("what one window hands to another arrives unchanged", arguments: [Carried.site("a.example"), .app("/bin/ls"), .rules(["1", "2"], text: "two")])
    func itemSurvivesTheWay(item: Carried) async throws {
        let provider = NSItemProvider()
        provider.register(item)
        let back = try await withCheckedThrowingContinuation { (answer: CheckedContinuation<Carried, any Error>) in
            _ = provider.loadTransferable(type: Carried.self) { answer.resume(with: $0) }
        }
        #expect(back == item)
    }
}
