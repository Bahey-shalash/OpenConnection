import Testing
@testable import OpenConnectionKit

/// Rows that hold still under the pointer, and the one step up.
@MainActor struct MonitorListSteadyTests {
    private func row(_ id: String, connections: Int = 0, children: [MonitorRow]? = nil) -> MonitorRow {
        var r = MonitorRow(id: id, level: .process, title: "title-" + id)
        r.connections = connections
        r.children = children
        return r
    }

    @Test("held rows keep their places and show the new figures, and new rows wait and are counted")
    func heldRowsKeepTheirPlaces() {
        let held = [row("a", children: [row("a1"), row("a2")]), row("b")]
        let fresh = [row("c"), row("b", connections: 3), row("a", children: [row("a2", connections: 2), row("a3"), row("a1")])]
        let shown = MonitorListState.steady(fresh, held: held)
        #expect(shown.map(\.id) == ["a", "b"])
        #expect(shown[1].connections == 3)
        #expect(shown[0].children?.map(\.id) == ["a1", "a2"])
        #expect(shown[0].children?[1].connections == 2)
        var state = MonitorListState()
        #expect(state.waiting(fresh, behind: shown) == 1, "a closed row's new children do not show, so only the new row waits")
        state.toggle("a")
        #expect(state.waiting(fresh, behind: shown) == 2)
        #expect(MonitorListState.steady(fresh, held: nil) == fresh)
        #expect(MonitorListState.steady(fresh, held: []) == fresh)
    }

    @Test("one step up goes from a site to its app, then to nothing")
    func oneStepUp() {
        let rows = [row("app", children: [row("site", children: [row("server")])])]
        var state = MonitorListState()
        state.selection = "server"
        var steps: [String?] = []
        while state.goUp(rows) { steps.append(state.selection) }
        #expect(steps == ["site", "app", nil])
    }

    @Test("a row asked for under its app is picked there, not under another one")
    func aRowAskedForUnderItsApp() {
        let rows = [row("x", children: [row("site")]), MonitorRow(id: "y", level: .process, title: "title-y")]
        var other = rows[1]
        other.children = [MonitorRow(id: "y/site", level: .host, title: "title-site")]
        var state = MonitorListState()
        state.selectWhenThere(["title-y", "title-site"])
        state.selectPending(in: [rows[0], other])
        #expect(state.selection == "y/site")
        #expect(state.pendingSelect == nil)
    }
}
