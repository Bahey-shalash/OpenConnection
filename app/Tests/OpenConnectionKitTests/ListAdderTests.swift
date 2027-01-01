import AppKit
import Clocks
import Foundation
import PortsTestSupport
import PolicyCore
import PolicyWire
import Testing
import UniformTypeIdentifiers

@testable import OpenConnectionKit

/// A download that waits until it is told to answer.
private actor HeldFetcher: SubscriptionFetching {
    private var waiting: CheckedContinuation<Void, Never>?
    var isHolding: Bool { waiting != nil }
    func deliver() { waiting?.resume() }
    func fetch(url: URL) async throws -> Data {
        await withCheckedContinuation { waiting = $0 }
        return Data("ads.example.net\n".utf8)
    }
}

/// Adding a list from the web, and taking it back with Cancel.
@MainActor struct ListAdderTests {
    private let address = "https://lists.example.org/ads.txt"

    private func adder(_ store: RuleStore, fetcher: any SubscriptionFetching = UnavailableSubscriptionFetcher()) -> ListAdder {
        ListAdder(
            mirror: store.mirror, repository: store.repository, history: ChangeHistory(repository: store.repository, clock: ManualClock()),
            lists: ListDownloader(fetcher: fetcher))
    }

    @Test("a list added from the web is renewed every week unless another schedule is picked")
    func addsWeekly() async throws {
        let store = makeStore()
        await store.attach(FakeBackend())
        let group = try await adder(store).add(url: address, name: "Ads")
        #expect(store.groupName(try #require(group).id) == "Ads")
        #expect(store.mirror.status.subscriptions.first?.descriptor.updateIntervalSeconds == 604_800)
    }

    @Test("a cancel while the service adds the list takes it away again")
    func cancelTakesTheListAway() async throws {
        let backend = FakeBackend()
        let store = makeStore()
        await store.attach(backend)
        await backend.holdNext(.subscribe)
        let subject = adder(store)
        let adding = Task { try await subject.add(url: address, name: "Ads") }
        let deadline = DispatchTime.now() + 60
        while await !backend.isHolding(.subscribe), DispatchTime.now() < deadline { try await Task.sleep(for: .milliseconds(1)) }
        adding.cancel()
        await backend.deliver(.subscribe)
        await #expect(throws: CancellationError.self) { try await adding.value }
        #expect(await backend.subs.isEmpty)
        #expect(await backend.subscriptionCalls.contains { $0.hasPrefix("remove:") && $0.hasSuffix(":true") })
        #expect(store.blocklists.isEmpty)
        #expect(!store.repository.groupMetadata.values.contains { $0.name == "Ads" })
    }

    @Test("a cancel during the download here adds nothing")
    func cancelDuringTheDownloadAddsNothing() async throws {
        let fetcher = HeldFetcher()
        let store = makeStore()
        let subject = adder(store, fetcher: fetcher)
        let adding = Task { try await subject.add(url: address, name: "Ads") }
        let deadline = DispatchTime.now() + 60
        while await !fetcher.isHolding, DispatchTime.now() < deadline { try await Task.sleep(for: .milliseconds(1)) }
        adding.cancel()
        await fetcher.deliver()
        await #expect(throws: CancellationError.self) { try await adding.value }
        #expect(store.blocklists.isEmpty)
    }

    @Test("a name that is taken gets a number")
    func takenNameGetsANumber() throws {
        let store = makeStore()
        _ = try store.addGroup(name: "Ads")
        #expect(adder(store).freeName("ads") == "ads 2")
        #expect(adder(store).freeName("Other") == "Other")
    }
}

@MainActor struct ListAddressTests {
    @Test(
        "a file of names is told from a site and from a page",
        arguments: [
            ("https://example.com/list.txt", true), ("https://small.oisd.nl/domainswild2", true), ("https://example.com/hosts", true),
            ("https://raw.githubusercontent.com/a/b/master/x", true), ("https://pgl.yoyo.org/adservers/serverlist.php?hostformat=nohtml", true),
            ("https://example.com/", false), ("https://example.com", false), ("https://example.com/news/today.html", false), ("ftp://example.com/a.txt", false)
        ])
    func tellsListsFromSites(address: String, isList: Bool) throws {
        #expect(ListAddress.isList(try #require(URL(string: address))) == isList)
    }

    @Test("an address in the search field is taken as one, and words are not")
    func typedAddresses() {
        #expect(ListAddress.typed("https://example.com/list.txt") == "https://example.com/list.txt")
        #expect(ListAddress.typed("example.com/list.txt") == "https://example.com/list.txt")
        #expect(ListAddress.typed("malware") == nil)
        #expect(ListAddress.typed("ads and trackers") == nil)
        #expect(ListAddress.typed("example.com") == nil)
    }

    @Test("a list without a given name is called after what it is")
    func names() {
        #expect(ListAddress.name(for: BuiltInBlocklists.adList.url) == BuiltInBlocklists.adList.name)
        #expect(ListAddress.name(for: "https://lists.example.org/tracking.txt") == "tracking")
        #expect(ListAddress.name(for: "https://lists.example.org/hosts") == "lists.example.org")
        #expect(ListAddress.name(for: "nonsense") == "")
    }

    @Test("the search narrows the offers by name, what they block and kind")
    func offersAreSearched() {
        #expect(ListOffers.suggestions(for: .dangers, matching: "phishing army").map(\.id) == ["phishing-army"])
        #expect(ListOffers.suggestions(for: .dangers, matching: "malware").count == BuiltInBlocklists.suggestions(for: .dangers).count)
        #expect(ListOffers.builtIn(matching: "crashlytics").map(\.id) == ["google"])
        #expect(ListOffers.builtIn(matching: "").count == BuiltInBlocklists.catalogue.count)
    }
}

@MainActor struct AddressDropTests {
    @Test("a web address from another app is read whole, and the app's own items are not")
    func webAddressOnThePasteboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("openconnection-test-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("https://example.com/list.txt", forType: .string)
        #expect(Carried.webAddress(on: pasteboard)?.absoluteString == "https://example.com/list.txt")
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType(UTType.openConnectionSite.identifier))
        #expect(Carried.webAddress(on: pasteboard) == nil)
        pasteboard.clearContents()
        pasteboard.setString("ads.example.com", forType: .string)
        #expect(Carried.webAddress(on: pasteboard) == nil)
    }

    @Test("the address of a list is offered as a list, and that of a site is left to be blocked")
    func addressOfAListIsOffered() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("openconnection-test-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        var offered: [String] = []
        let drop = AddressDrop.list { offered.append($0) }
        pasteboard.clearContents()
        pasteboard.setString("https://lists.example.org/ads.txt", forType: .string)
        #expect(Carried.items(on: pasteboard) == [.site("lists.example.org")], "read as a site, it would block where the list comes from")
        drop.take(try #require(drop.wanted(on: pasteboard)))
        #expect(offered == ["https://lists.example.org/ads.txt"])
        pasteboard.clearContents()
        pasteboard.setString("https://ads.example.org/", forType: .string)
        #expect(drop.wanted(on: pasteboard) == nil)
        #expect(Carried.items(on: pasteboard) == [.site("ads.example.org")])
    }
}
