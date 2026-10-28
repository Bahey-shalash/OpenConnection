import XCTest
import GeoLookup
@testable import OpenConnectionKit

/// My Location as in the reference: set by hand, else Location Services, else the network's public address in the built-in
/// database, else the time zone.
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
        await p.refresh(askPermission: false)
        // Location Services is not authorised for a test runner, so the network answer is used.
        if p.fix.source == .network { XCTAssertEqual(p.fix.name, "Lausanne"); XCTAssertEqual(p.fix.latitude, 46.52); XCTAssertEqual(p.publicAddress, "203.0.113.9") }
        else { XCTAssertEqual(p.fix.source, .locationServices, "only Location Services may come before the network") }
    }
    func testWithoutAnAnswerTheTimeZoneIsUsedAndAPlaceSetByHandWins() async {
        let p = MyLocationProvider()
        p.fetchPublicAddress = { nil }
        await p.refresh(askPermission: false)
        XCTAssertTrue([.timeZone, .locationServices].contains(p.fix.source))
        p.manual = { AppSettings.ManualLocation(latitude: 1, longitude: 2, name: "Here") }
        await p.refresh(askPermission: false)
        XCTAssertEqual(p.fix, .init(latitude: 1, longitude: 2, name: "Here", source: .manual))
    }
    func testAnAddressWithoutCoordinatesFallsBack() async {
        let p = MyLocationProvider()
        p.fetchPublicAddress = { "203.0.113.9" }
        p.locate = { _ in GeoLocation(countryCode: "CH", continentCode: "EU") }
        await p.refresh(askPermission: false)
        XCTAssertNotEqual(p.fix.source, .network)
    }
}
