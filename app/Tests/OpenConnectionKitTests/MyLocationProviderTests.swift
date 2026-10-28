import XCTest
import GeoLookup
@testable import OpenConnectionKit

/// My Location as in the reference: where the internet sees this Mac (the network's public address in the built-in
/// database), else the time zone; a place set by hand wins. Location Services is never asked.
@MainActor final class MyLocationProviderTests: XCTestCase {
    func testTheTraceReplyGivesThePublicAddress() {
        XCTAssertEqual(MyLocationProvider.publicAddress(fromTrace: "fl=123\nh=1.1.1.1\nip=203.0.113.9\nts=1\n"), "203.0.113.9")
        XCTAssertEqual(MyLocationProvider.publicAddress(fromTrace: "ip=2001:db8::5\n"), "2001:db8::5")
        XCTAssertNil(MyLocationProvider.publicAddress(fromTrace: "ip=<script>\n"))
        XCTAssertNil(MyLocationProvider.publicAddress(fromTrace: "nothing here"))
    }
    func testANetworkAddressIsPlacedWithTheDatabase() async {
        let p = MyLocationProvider()
        p.fetchPublicAddress = { "203.0.113.9" }
        p.locate = { _ in GeoLocation(countryCode: "CH", continentCode: "EU", region: "Vaud", city: "Lausanne", latitude: 46.52, longitude: 6.63) }
        await p.refresh()
        XCTAssertEqual(p.fix, .init(latitude: 46.52, longitude: 6.63, name: "Lausanne", source: .network))
        XCTAssertEqual(p.publicAddress, "203.0.113.9")
    }
    func testWithoutAnAnswerTheTimeZoneIsUsedAndAPlaceSetByHandWins() async {
        let p = MyLocationProvider()
        p.fetchPublicAddress = { nil }
        await p.refresh()
        XCTAssertEqual(p.fix.source, .timeZone); XCTAssertNil(p.publicAddress)
        p.manual = { AppSettings.ManualLocation(latitude: 1, longitude: 2, name: "Here") }
        await p.refresh()
        XCTAssertEqual(p.fix, .init(latitude: 1, longitude: 2, name: "Here", source: .manual))
    }
    func testAnAddressWithoutCoordinatesFallsBack() async {
        let p = MyLocationProvider()
        p.fetchPublicAddress = { "203.0.113.9" }
        p.locate = { _ in GeoLocation(countryCode: "CH", continentCode: "EU") }
        await p.refresh()
        XCTAssertEqual(p.fix.source, .timeZone)
    }
}

@MainActor final class MyLocationKeepsTests: XCTestCase {
    /// A failed lookup after a good one keeps the network answer instead of falling back to the time zone.
    func testAFailedLookupKeepsTheLastNetworkAnswer() async {
        let p = MyLocationProvider()
        p.fetchPublicAddress = { "203.0.113.9" }
        p.locate = { _ in GeoLocation(countryCode: "CH", continentCode: "EU", city: "Example District", latitude: 46.52, longitude: 6.63) }
        await p.refresh()
        p.fetchPublicAddress = { nil }
        await p.refresh()
        XCTAssertEqual(p.fix.source, .network); XCTAssertEqual(p.fix.name, "Example District")
    }
}
