@testable import OpenConnectionKit
import Foundation
import Testing

/// How a page of Control Center widgets falls into rows of two, and which widgets Add Widget still offers.
extension DashboardLayoutTests {
    private func kinds(_ rows: [[DashboardWidget]]) -> [[WidgetKind]] { rows.map { $0.map(\.kind) } }

    @Test("small tiles pair up and a left-over one stands alone")
    func smallTilesPairUpAndALeftOverOneStandsAlone() {
        let five = [WidgetKind.sent, .received, .denied, .blocked, .trafficRate].map { DashboardWidget($0) }
        #expect(kinds(DashboardLayout.rows(five)) == [[.sent, .received], [.denied, .blocked], [.trafficRate]])
        #expect(DashboardLayout.rows([]).count == 0)
    }

    @Test("a large tile fills a row and ends the row of small ones before it")
    func largeTileFillsARowAndEndsTheRowOfSmallOnesBeforeIt() {
        let items = [DashboardWidget(.sent), DashboardWidget(.trafficVolume, .large), DashboardWidget(.received), DashboardWidget(.denied)]
        #expect(kinds(DashboardLayout.rows(items)) == [[.sent], [.trafficVolume], [.received, .denied]])
        #expect(kinds(DashboardLayout.rows(DashboardWidget.defaultArrangement)) == [[.trafficVolume], [.denied, .blocked], [.trafficRate, .dnsEncryption]])
    }

    @Test("Add Widget offers the kinds not shown, in the order of all kinds")
    func addWidgetOffersTheKindsNotShownInTheOrderOfAllKinds() {
        #expect(DashboardLayout.missing(from: []) == WidgetKind.allCases)
        #expect(DashboardLayout.missing(from: DashboardWidget.defaultArrangement) == [.sent, .received, .dnsLookups])
        let all = WidgetKind.allCases.map { DashboardWidget($0) }
        #expect(DashboardLayout.missing(from: all) == [])
        #expect(DashboardLayout.missing(from: [DashboardWidget(.sent, .large)]).contains(.sent) == false, "the size does not matter")
    }
}
