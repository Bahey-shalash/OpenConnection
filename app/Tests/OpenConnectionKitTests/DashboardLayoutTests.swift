import PortsTestSupport
@testable import OpenConnectionKit
import Foundation
import Testing

/// The Control Center's widget layout: paging, editing, and the rows of tiles.
struct DashboardLayoutTests {
    @Test("paging follows the tile sizes")
    func pagingFollowsTileSizes() {
        let small = (0..<4).map { _ in DashboardWidget(.denied) }
        #expect(DashboardLayout.pages([]).count == 1)
        #expect(DashboardLayout.pages([]).first?.isEmpty == true)
        #expect(DashboardLayout.pages(small).map(\.count) == [4])
        #expect(DashboardLayout.pages(small + [DashboardWidget(.sent)]).map(\.count) == [4, 1])
        #expect(
            DashboardLayout.pages([DashboardWidget(.trafficVolume, .large), DashboardWidget(.sent, .large), DashboardWidget(.received)]).map(\.count) == [2, 1],
            "two large tiles fill a page")
        #expect(
            DashboardLayout.pages([DashboardWidget(.sent), DashboardWidget(.trafficVolume, .large), DashboardWidget(.received)]).map(\.count) == [2, 1],
            "a large tile starts a new row")
    }

    @Test("editing adds, removes, resizes and moves widgets")
    func editingAddsRemovesResizesAndMovesWidgets() {
        var w = DashboardWidget.defaultArrangement
        w = DashboardLayout.remove(.blocked, from: w)
        #expect(!w.contains { $0.kind == .blocked })
        w = DashboardLayout.add(.blocked, to: w)
        #expect(w.last?.kind == .blocked)
        #expect(DashboardLayout.add(.blocked, to: w) == w, "no duplicates")
        w = DashboardLayout.resize(.blocked, to: .large, in: w)
        #expect(w.last?.size == .large)
        w = DashboardLayout.move(.blocked, by: -2, in: w)
        #expect(w.firstIndex { $0.kind == .blocked } == w.count - 3)
        #expect(DashboardLayout.move(.blocked, by: -99, in: w).first?.kind == .blocked)
        #expect(DashboardLayout.move(.sent, by: 1, in: w) == w, "unknown widget")
        #expect(Set(WidgetKind.allCases).count == 8)
    }
}
