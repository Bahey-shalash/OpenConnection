import XCTest
@testable import OpenConnectionKit

/// The connection list's open, selected and limited rows, moved out of the monitor view.
final class MonitorListStateTests: XCTestCase {
    private func row(_ id: String, children: [MonitorRow]? = nil) -> MonitorRow {
        var r = MonitorRow(id: id, level: .process, title: "title-" + id)
        r.children = children
        return r
    }
    private func ids(_ items: [MonitorListState.Item]) -> [String] { items.map(\.id) }

    func testClosedParentsShowOnlyThemselves() {
        let state = MonitorListState()
        XCTAssertEqual(ids(state.items([row("a", children: [row("a1")]), row("b")], hasHidden: false)), ["a", "b"])
    }
    func testAnOpenParentShowsItsFirstChildrenThenAMoreLineUntilAsked() {
        var state = MonitorListState()
        let kids = (1...6).map { row("k\($0)") }
        state.toggle("a")
        let lines = state.items([row("a", children: kids)], hasHidden: false)
        XCTAssertEqual(ids(lines), ["a", "k1", "k2", "k3", "k4", "more:a"])
        if case .more(_, let count, let depth) = lines[5] {
            XCTAssertEqual(count, 2)
            XCTAssertEqual(depth, 1)
        } else {
            XCTFail("no more line")
        }
        state.showAllChildren(of: "a")
        XCTAssertEqual(state.items([row("a", children: kids)], hasHidden: false).count, 7)
    }
    func testTheTopLevelIsLimitedAndTheEmptyIdOpensIt() {
        var state = MonitorListState()
        let rows = (0..<205).map { row("r\($0)") }
        let lines = state.items(rows, hasHidden: false)
        XCTAssertEqual(lines.count, 201)
        XCTAssertEqual(lines.last?.id, "more:")
        state.showAllChildren(of: "")
        XCTAssertEqual(state.items(rows, hasHidden: false).count, 205)
    }
    func testHiddenTrafficIsTheLastLine() {
        XCTAssertEqual(ids(MonitorListState().items([row("a")], hasHidden: true)), ["a", "hidden-connections"])
    }
    func testDepthGrowsWithTheTree() {
        var state = MonitorListState()
        state.toggle("a")
        state.toggle("b")
        let lines = state.items([row("a", children: [row("b", children: [row("c")])])], hasHidden: false)
        let depths: [Int] = lines.compactMap { if case .row(_, let depth) = $0 { depth } else { nil } }
        XCTAssertEqual(depths, [0, 1, 2])
    }
    func testToggleOpensAndCloses() {
        var state = MonitorListState()
        state.toggle("a")
        XCTAssertTrue(state.expanded.contains("a"))
        state.toggle("a")
        XCTAssertFalse(state.expanded.contains("a"))
    }
    func testTheSelectedRowIsFoundAnywhereInTheTree() {
        var state = MonitorListState()
        let rows = [row("a", children: [row("b", children: [row("c")])])]
        XCTAssertNil(state.selectedRow(in: rows))
        state.selection = "c"
        XCTAssertEqual(state.selectedRow(in: rows)?.id, "c")
        state.selection = "gone"
        XCTAssertNil(state.selectedRow(in: rows))
    }
    func testOnlyTheFirstRowThatArrivesStartsOpen() {
        var state = MonitorListState()
        state.seedFirstRow(nil)
        XCTAssertTrue(state.expanded.isEmpty, "no rows yet: still waiting")
        state.seedFirstRow("a")
        state.seedFirstRow("b")
        XCTAssertEqual(state.expanded, ["a"])
    }
    func testPickingAPlaceDropsTheSelectionAndOpensThreeLevels() {
        var state = MonitorListState()
        state.selection = "a"
        let rows = [row("a", children: [row("b", children: [row("c", children: [row("d", children: [row("e")])])])])]
        state.placesPicked(["berlin"], rows: rows)
        XCTAssertNil(state.selection)
        XCTAssertEqual(state.expanded, ["a", "b", "c"], "the fourth level stays closed")
    }
    func testClearingThePlacesChangesNothing() {
        var state = MonitorListState()
        state.selection = "a"
        state.placesPicked([], rows: [row("a", children: [row("b")])])
        XCTAssertEqual(state.selection, "a")
        XCTAssertTrue(state.expanded.isEmpty)
    }
    func testALongListStaysClosedWhenAPlaceIsPicked() {
        var state = MonitorListState()
        state.placesPicked(["berlin"], rows: (0..<41).map { row("r\($0)", children: [row("k\($0)")]) })
        XCTAssertTrue(state.expanded.isEmpty)
        state.placesPicked(["berlin"], rows: (0..<40).map { row("r\($0)", children: [row("k\($0)")]) })
        XCTAssertEqual(state.expanded.count, 40)
    }
    func testThePathFindsTheFirstRowOfThatTitle() {
        let rows = [row("a", children: [row("b")]), row("c")]
        XCTAssertEqual(MonitorListState.path(to: "title-b", in: rows), ["a", "b"])
        XCTAssertEqual(MonitorListState.path(to: "title-c", in: rows), ["c"])
        XCTAssertNil(MonitorListState.path(to: "nobody", in: rows))
    }
    func testAPendingSelectionWaitsForItsRowThenOpensItsParentsOnce() {
        var state = MonitorListState(pendingSelect: "title-b")
        state.selectPending(in: [row("x")])
        XCTAssertNil(state.selection)
        let rows = [row("a", children: [row("b")])]
        state.selectPending(in: rows)
        XCTAssertEqual(state.selection, "b")
        XCTAssertEqual(state.expanded, ["a"])
        state.selection = nil
        state.selectPending(in: rows)
        XCTAssertNil(state.selection, "it applies once")
    }
}
