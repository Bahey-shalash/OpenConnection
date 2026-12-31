import Foundation
import PolicyCore
import SharedTestSupport
import Testing
@testable import OpenConnectionKit

/// What the shared menu for a site does to the rules.
@MainActor @Suite(.publicSuffixList)
struct SiteActionsTests {
    private let graph = AppGraph.testing(notifier: RecordingNotifier())
    private var actions: SiteActions { SiteActions(repository: graph.store.repository, verdicts: graph.verdicts, history: graph.history) }

    @Test("\"Block for Every App\" blocks exactly the named site, never the domain above it, and can be taken back")
    func blockForEveryAppBlocksExactlyTheNamedSite() {
        actions.blockEveryApp([SiteTarget(host: "ads.example.com", app: "/bin/app")])
        #expect(graph.store.rules.compactMap { $0.destination?.value } == ["ads.example.com"])
        #expect(graph.history.said?.offersUndo == true)
        graph.history.undo()
        #expect(graph.store.rules.isEmpty)
    }

    @Test("\"Block for This App\" names the app, and \"Always\" allow takes that block away")
    func blockForThisAppAndAllowAgain() {
        let target = SiteTarget(host: "api.example.com", app: "/bin/app")
        actions.blockForApp([target])
        #expect(graph.store.rules.map(\.action) == [.deny])
        #expect(graph.store.rules.first?.process?.path == "/bin/app")
        actions.allow([target], for: .permanent)
        #expect(graph.store.rules.map(\.action) == [.allow])
    }

    @Test("a site taken as a domain is blocked with everything under it")
    func aDomainIsBlockedWithWhatIsUnderIt() {
        actions.blockForApp([SiteTarget(host: "example.com", app: "/bin/app", level: .domain)])
        #expect(graph.store.rules.first?.destination == Destination(.domain, "example.com"))
    }

    @Test("\"For 5 Minutes\" makes a rule that ends")
    func forFiveMinutesEnds() {
        actions.allow([SiteTarget(host: "api.example.com", app: "/bin/app")], for: .fiveMinutes)
        #expect(graph.verdicts.active.map(\.action) == [.allow])
    }

    @Test("without an app, \"Allow\" leaves the site out of the lists, and cannot undo a rule of one's own")
    func withoutAnAppAllowIsAnExceptionFromTheLists() throws {
        try graph.store.repository.blockSite("ads.example.com")
        actions.allow([SiteTarget(host: "ads.example.com")], for: .permanent)
        #expect(graph.store.repository.siteAccess(of: "ads.example.com") == .allowed)

        let own = try graph.store.repository.add(
            Rule(id: "own", action: .deny, priority: 0, destination: Destination(.host, "own.example.com")), approved: true)
        let target = SiteTarget(host: "own.example.com", ruleID: own.id)
        #expect(!actions.canAllow([target]))
        #expect(actions.ownRule(target))
    }
}
