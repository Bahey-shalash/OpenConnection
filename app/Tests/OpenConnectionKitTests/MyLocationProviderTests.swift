import XCTest
@testable import OpenConnectionKit

/// My Location: a place set by hand wins, else the time zone. Nothing is looked up on the network.
@MainActor final class MyLocationProviderTests: XCTestCase {
    func testTheTimeZoneIsUsedUntilAPlaceIsSetByHand() {
        let p = MyLocationProvider()
        p.refresh()
        XCTAssertEqual(p.fix.source, .timeZone)
        p.manual = { AppSettings.ManualLocation(latitude: 1, longitude: 2, name: "Here") }
        p.refresh()
        XCTAssertEqual(p.fix, .init(latitude: 1, longitude: 2, name: "Here", source: .manual))
        p.manual = { nil }
        p.refresh()
        XCTAssertEqual(p.fix.source, .timeZone)
    }
}
