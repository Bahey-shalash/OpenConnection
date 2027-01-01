import Testing
@testable import OpenConnectionKit

/// The connection list's open, selected and limited rows, moved out of the monitor view.
@MainActor struct MonitorListStateTests {
    private func row(_ id: String, children: [MonitorRow]? = nil) -> MonitorRow {
        var r = MonitorRow(id: id, level: .process, title: "title-" + id)
        r.children = children
        return r
    }
    private func ids(_ items: [MonitorListState.Item]) -> [String] { items.map(\.id) }

    @Test("closed parents show only themselves")
    func closedParentsShowOnlyThemselves() {
        let state = MonitorListState()
        #expect(ids(state.items([row("a", children: [row("a1")]), row("b")], hasHidden: false)) == ["a", "b"])
    }

    @Test("an open parent shows its first children, then a more line until asked")
    func openParentShowsItsFirstChildrenThenAMoreLineUntilAsked() {
        var state = MonitorListState()
        let kids = (1...6).map { row("k\($0)") }
        state.toggle("a")
        let lines = state.items([row("a", children: kids)], hasHidden: false)
        #expect(ids(lines) == ["a", "k1", "k2", "k3", "k4", "more:a"])
        if case .more(_, let count, let depth) = lines[5] {
            #expect(count == 2)
            #expect(depth == 1)
        } else {
            Issue.record("no more line")
        }
        state.showAllChildren(of: "a")
        #expect(state.items([row("a", children: kids)], hasHidden: false).count == 7)
    }

    @Test("the top level is limited and the empty id opens it")
    func topLevelIsLimitedAndTheEmptyIdOpensIt() {
        var state = MonitorListState()
        let rows = (0..<205).map { row("r\($0)") }
        let lines = state.items(rows, hasHidden: false)
        #expect(lines.count == 201)
        #expect(lines.last?.id == "more:")
        state.showAllChildren(of: "")
        #expect(state.items(rows, hasHidden: false).count == 205)
    }

    @Test("hidden traffic is the last line")
    func hiddenTrafficIsTheLastLine() {
        #expect(ids(MonitorListState().items([row("a")], hasHidden: true)) == ["a", "hidden-connections"])
    }

    @Test("depth grows with the tree")
    func depthGrowsWithTheTree() {
        var state = MonitorListState()
        state.toggle("a")
        state.toggle("b")
        let lines = state.items([row("a", children: [row("b", children: [row("c")])])], hasHidden: false)
        let depths: [Int] = lines.compactMap { if case .row(_, let depth) = $0 { depth } else { nil } }
        #expect(depths == [0, 1, 2])
    }

    @Test("toggle opens and closes")
    func toggleOpensAndCloses() {
        var state = MonitorListState()
        state.toggle("a")
        #expect(state.expanded.contains("a"))
        state.toggle("a")
        #expect(!state.expanded.contains("a"))
    }

    @Test("the selected row is found anywhere in the tree")
    func selectedRowIsFoundAnywhereInTheTree() {
        var state = MonitorListState()
        let rows = [row("a", children: [row("b", children: [row("c")])])]
        #expect(state.selectedRow(in: rows) == nil)
        state.selection = "c"
        #expect(state.selectedRow(in: rows)?.id == "c")
        state.selection = "gone"
        #expect(state.selectedRow(in: rows) == nil)
    }

    @Test("only the first row that arrives starts open")
    func onlyTheFirstRowThatArrivesStartsOpen() {
        var state = MonitorListState()
        state.seedFirstRow(nil)
        #expect(state.expanded.isEmpty, "no rows yet: still waiting")
        state.seedFirstRow("a")
        state.seedFirstRow("b")
        #expect(state.expanded == ["a"])
    }

    @Test("picking a place drops the selection and opens three levels")
    func pickingAPlaceDropsTheSelectionAndOpensThreeLevels() {
        var state = MonitorListState()
        state.selection = "a"
        let rows = [row("a", children: [row("b", children: [row("c", children: [row("d", children: [row("e")])])])])]
        state.placesPicked(["berlin"], rows: rows)
        #expect(state.selection == nil)
        #expect(state.expanded == ["a", "b", "c"], "the fourth level stays closed")
    }

    @Test("clearing the places changes nothing")
    func clearingThePlacesChangesNothing() {
        var state = MonitorListState()
        state.selection = "a"
        state.placesPicked([], rows: [row("a", children: [row("b")])])
        #expect(state.selection == "a")
        #expect(state.expanded.isEmpty)
    }

    @Test("a long list stays closed when a place is picked")
    func longListStaysClosedWhenAPlaceIsPicked() {
        var state = MonitorListState()
        state.placesPicked(["berlin"], rows: (0..<41).map { row("r\($0)", children: [row("k\($0)")]) })
        #expect(state.expanded.isEmpty)
        state.placesPicked(["berlin"], rows: (0..<40).map { row("r\($0)", children: [row("k\($0)")]) })
        #expect(state.expanded.count == 40)
    }

    @Test("the path finds the first row of that title")
    func pathFindsTheFirstRowOfThatTitle() {
        let rows = [row("a", children: [row("b")]), row("c")]
        #expect(MonitorListState.path(to: "title-b", in: rows) == ["a", "b"])
        #expect(MonitorListState.path(to: "title-c", in: rows) == ["c"])
        #expect(MonitorListState.path(to: "nobody", in: rows) == nil)
    }

    @Test("a pending selection waits for its row, then opens its parents once")
    func pendingSelectionWaitsForItsRowThenOpensItsParentsOnce() {
        var state = MonitorListState(pendingSelect: "title-b")
        state.selectPending(in: [row("x")])
        #expect(state.selection == nil)
        let rows = [row("a", children: [row("b")])]
        state.selectPending(in: rows)
        #expect(state.selection == "b")
        #expect(state.expanded == ["a"])
        state.selection = nil
        state.selectPending(in: rows)
        #expect(state.selection == nil, "it applies once")
    }

    @Test("the row a link asked for does not take the place of what was picked while it was not there")
    func lateRowLeavesTheSelectionAlone() {
        let here = [row("x")]
        let later = [row("x"), row("a", children: [row("b")])]
        var state = MonitorListState()
        state.selectWhenThere(["title-a", "title-b"])
        state.selectPending(in: here)
        state.selection = "x"
        state.selectPending(in: later)
        #expect(state.selection == "x")
        state.selectWhenThere("title-b")
        state.selectPending(in: here)
        state.placesPicked(["place"], rows: here)
        state.selectPending(in: later)
        #expect(state.selection == nil, "the inspector shows the place")
    }

    @Test("of two apps with the same name, the one that was asked for is selected")
    func appsOfTheSameNameAreToldApart() {
        let rows = MonitorAggregator.rows(
            [
                MonitorFakes.connection("1", process: "/usr/bin/tool", host: "a.example.com"),
                MonitorFakes.connection("2", process: "/opt/bin/tool", host: "a.example.com")
            ], hierarchy: .process)
        #expect(Set(rows.map(\.title)) == ["tool"] && rows.count == 2)
        for row in rows {
            var state = MonitorListState()
            state.selectWhenThere([row.title], program: row.program)
            state.selectPending(in: rows)
            #expect(state.selection == row.id)
            state.show(row.title, of: row.program, in: rows)
            #expect(state.selection == row.id)
        }
        var state = MonitorListState()
        state.selectWhenThere(["tool"], program: "/sbin/tool")
        state.selectPending(in: rows)
        #expect(state.selection == nil, "a third one is not there")
    }

    @Test("showing a name opens its parents and selects it, also past the first few")
    func showingANameOpensItsParents() {
        var state = MonitorListState()
        let rows = [row("a"), row("b", children: (1...6).map { row("k\($0)") })]
        let isFound = state.show("title-k6", in: rows)
        #expect(isFound)
        #expect(state.selection == "k6")
        #expect(ids(state.items(rows, hasHidden: false)).contains("k6"))
        let isMissingFound = state.show("title-nowhere", in: rows)
        #expect(!isMissingFound)
        #expect(state.selection == "k6", "nothing found changes nothing")
    }

    @Test("the arrow keys open, go in, go out and close")
    func arrowKeysOpenAndClose() {
        var state = MonitorListState()
        let rows = [row("a", children: [row("a1", children: [row("a11")]), row("a2")])]
        state.selection = "a"
        state.stepIn(rows)
        #expect(state.expanded == ["a"])
        #expect(state.selection == "a")
        state.stepIn(rows)
        #expect(state.selection == "a1")
        state.stepOut(rows)
        #expect(state.selection == "a", "a closed row goes out to its parent")
        state.stepOut(rows)
        #expect(state.expanded.isEmpty)
        state.stepOut(rows)
        #expect(state.selection == "a", "the top level has no parent")
    }
}
