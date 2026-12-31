import PolicyCore
import Testing

@testable import OpenConnectionKit

/// "Why?" leads to what made the decision.
@MainActor struct WhyWayTests {
    private func way(_ decider: ConnectionReason.Decider, _ graph: AppGraph) -> WhyWay? {
        WhyWay(decider, screen: graph.rulesScreen, repository: graph.store.repository, navigator: graph.navigator)
    }

    @Test("Show Rule opens all rules with that one chosen, whatever was searched for")
    func showsTheRule() throws {
        let graph = AppGraph.testing()
        try graph.store.repository.add(domainRule(.deny, "x.example", id: "mine"), approved: true)
        graph.rulesScreen.search = "something else"
        let way = try #require(way(.rule("mine"), graph))
        #expect(way.title == "Show Rule")
        way.go()
        #expect(graph.navigator.pending == .rules(.all))
        #expect(graph.rulesScreen.selection(.all, list: graph.rulesScreen.list(.all)) == ["mine"])
    }

    @Test("without a rule it leads to the setting, or to the profile that is on")
    func leadsToTheSetting() throws {
        let graph = AppGraph.testing()
        try #require(way(.noRule(profile: nil), graph)).go()
        #expect(graph.navigator.pending == .home)
        try #require(way(.noRule(profile: "p"), graph)).go()
        #expect(graph.navigator.pending == .profiles)
    }

    @Test("a rule or a list the app does not have gets no button")
    func nothingToShow() {
        let graph = AppGraph.testing()
        #expect(way(.rule("gone"), graph) == nil)
        #expect(way(.list(group: "gone", entry: "e", site: nil), graph) == nil)
    }
}
