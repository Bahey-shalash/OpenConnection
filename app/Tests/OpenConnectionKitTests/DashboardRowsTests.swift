import XCTest
@testable import OpenConnectionKit

/// How a page of Control Center widgets falls into rows of two, and which widgets Add Widget still offers.
final class DashboardRowsTests: XCTestCase {
    private func kinds(_ rows: [[DashboardWidget]]) -> [[WidgetKind]] { rows.map { $0.map(\.kind) } }

    func testSmallTilesPairUpAndALeftOverOneStandsAlone() {
        let five = [WidgetKind.sent, .received, .denied, .blocked, .trafficRate].map { DashboardWidget($0) }
        XCTAssertEqual(kinds(DashboardLayout.rows(five)), [[.sent, .received], [.denied, .blocked], [.trafficRate]])
        XCTAssertEqual(DashboardLayout.rows([]).count, 0)
    }
    func testALargeTileFillsARowAndEndsTheRowOfSmallOnesBeforeIt() {
        let items = [DashboardWidget(.sent), DashboardWidget(.trafficVolume, .large), DashboardWidget(.received), DashboardWidget(.denied)]
        XCTAssertEqual(kinds(DashboardLayout.rows(items)), [[.sent], [.trafficVolume], [.received, .denied]])
        XCTAssertEqual(kinds(DashboardLayout.rows(DashboardWidget.defaultArrangement)), [[.trafficVolume], [.denied, .blocked], [.trafficRate, .dnsEncryption]])
    }
    func testAddWidgetOffersTheKindsNotShownInTheOrderOfAllKinds() {
        XCTAssertEqual(DashboardLayout.missing(from: []), WidgetKind.allCases)
        XCTAssertEqual(DashboardLayout.missing(from: DashboardWidget.defaultArrangement), [.sent, .received, .dnsLookups])
        let all = WidgetKind.allCases.map { DashboardWidget($0) }
        XCTAssertEqual(DashboardLayout.missing(from: all), [])
        XCTAssertEqual(DashboardLayout.missing(from: [DashboardWidget(.sent, .large)]).contains(.sent), false, "the size does not matter")
    }
}
