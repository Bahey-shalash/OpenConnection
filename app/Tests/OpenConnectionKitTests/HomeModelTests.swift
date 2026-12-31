import AgentClient
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// What Home says at the top, and what it lists as waiting for the person.
@MainActor struct HomeModelTests {
    @Test("with the filter off, Home says that protection is off", .shippedCatalogue())
    func filterOffIsSaid() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.controls.filterEnabled = false
        #expect(graph.home.headline == "Protection is off")
    }

    @Test("Home never claims protection while a needed part is missing", .shippedCatalogue())
    func noProtectionIsClaimedWithoutTheParts() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.controls.filterEnabled = true
        #expect(graph.home.headline == "Your Mac is not protected")
        graph.controls.blockAllTraffic = true
        #expect(graph.home.headline == "Your Mac is not protected", "nothing is blocked either when nothing filters")
    }

    @Test("Show All under Blocked Lately lets go of what else narrows the Map, or blocked connections are missing there")
    func showAllBlockedLetsGoOfOtherNarrowing() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.monitor.onlyPrivateRelay = true
        graph.monitor.geo.toggle("DE||Berlin")
        graph.monitor.page.list.selection = "process:/usr/bin/curl"
        graph.monitor.search = "example"
        graph.home.narrowToBlocked()
        #expect(graph.monitor.filter == .denied && graph.monitor.range == .day && graph.monitor.search.isEmpty)
        #expect(!graph.monitor.onlyPrivateRelay)
        #expect(!graph.monitor.geo.hasSelection)
        #expect(graph.monitor.page.list.selection == nil)
    }

    @Test("Show All shows blocked local connections too, and the Local Network switch is put back afterwards")
    func showAllBlockedShowsLocalOnesForTheVisit() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.monitor.includeLocalNetwork = false
        var location = MainLocation()
        graph.navigator.open(.activity, narrowing: graph.home.narrowToBlocked)
        graph.navigator.deliverPending(to: &location)
        #expect(graph.monitor.includeLocalNetwork)
        graph.navigator.open(.page(.home))
        graph.navigator.deliverPending(to: &location)
        #expect(!graph.monitor.includeLocalNetwork)
    }

    @Test("nothing is listed when nothing waits")
    func nothingIsListedWhenNothingWaits() {
        #expect(AppGraph.testing(notifier: RecordingNotifier()).home.needs.isEmpty)
    }

    @Test("a waiting question comes first and rules to look over last", .shippedCatalogue())
    func waitingQuestionComesFirst() async throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try graph.store.repository.add(Rule(id: "new", action: .allow), approved: false)
        graph.alerts.context.source = FakeSource([sampleRequest()])
        await graph.alerts.refresh()
        let needs = graph.home.needs
        #expect(needs.map(\.id) == ["questions", "rules"])
        #expect(needs.map(\.isUrgent) == [true, false])
        #expect(needs.last?.title == "1 new rule to look over")
        #expect(needs.map(\.destination) == [.alerts, .rules(.unapproved)])
    }

    @Test("suggested rules are counted apart from rules in force", .shippedCatalogue())
    func suggestedRulesAreCountedApart() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try graph.store.repository.add(suggestedRule(), approved: false)
        let needs = graph.home.needs
        #expect(needs.map(\.title) == ["1 rule suggested by a program"])
        #expect(needs.map(\.destination) == [.rules(.proposed)])
        #expect(needs.map(\.isUrgent) == [false])
    }

    @Test("a history that is not recorded is listed until it is again, with the way to the settings that help", .shippedCatalogue())
    func stoppedHistoryIsListed() async {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let traffic = FakeTraffic()
        traffic.failure = AgentClientError.service(.invalid("statistics-unavailable"))
        graph.monitor.feed.trafficSource = traffic
        await graph.monitor.refresh()
        #expect(graph.home.needs.map(\.title) == ["Your history is not being recorded"])
        graph.navigator.open(graph.home.needs[0])
        #expect(graph.navigator.settingsPane == .monitor)
        #expect(HomeNeed.historyStopped(olderCopy: true).pane == .advanced)
        traffic.failure = nil
        await graph.monitor.refresh()
        #expect(graph.home.needs.isEmpty)
    }

    @Test("lists the service left out are listed until they block again, but not those that are switched off", .shippedCatalogue())
    func listsThatAreOffAreListed() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.store.repository.policy.groups = [
            RuleGroup(id: "ads", enabled: true, isBlocklist: true), RuleGroup(id: "old", enabled: false, isBlocklist: true)
        ]
        let status = graph.store.mirror.status
        status.repairs = StorageRepairs(rules: false, settings: false, emptiedLists: ["old"], afterCrashes: true, pausedLists: ["ads"])
        let need = try #require(graph.home.needs.first)
        #expect(need.title == "1 blocklist is off" && need.isUrgent && need.destination == .blocklists)
        #expect(need.detail.contains("restart the Mac: "))
        status.repairs = nil
        #expect(graph.home.needs.isEmpty)
    }

    /// Its window may be behind another one, and nothing else said that a question was open.
    @Test("a new network is listed until the person has decided, with the way to its question", .shippedCatalogue())
    func newNetworkIsListed() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.store.settings.profiles.automaticSwitching = true
        let cable = NetworkSnapshot(satisfied: true, interfaceName: "en0", interfaceKind: .wired, observedAt: Date(timeIntervalSince1970: 1_800_000_000))
        graph.store.mirror.status.networkStatus = NetworkStatus(snapshot: cable, outcome: .noMatch)
        let need = try #require(graph.home.needs.first)
        #expect(need.title == "You joined a new network" && !need.isUrgent)
        #expect(need.detail == "Cable network: choose what happens whenever this Mac joins it.")
        graph.navigator.open(need)
        #expect(graph.navigator.settingsPane == .profiles)
        graph.network.doNothing()
        #expect(graph.home.needs.isEmpty)
    }

    @Test("a change that may be missing is listed until the person has read about it, and again the next time", .shippedCatalogue())
    func missingChangeIsListedOnce() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let status = graph.store.mirror.status
        let wentBack = StorageRepairs(rules: true, settings: false, emptiedLists: [], afterCrashes: true)
        status.repairs = wentBack
        #expect(graph.home.needs.map(\.title) == ["Your last change may be missing"])
        #expect(graph.home.needs.map(\.destination) == [.rules(.all)])
        status.sawMissingChange = true
        status.repairs = wentBack
        #expect(graph.home.needs.isEmpty, "the service says it again with every answer")
        status.repairs = nil
        status.repairs = wentBack
        #expect(graph.home.needs.count == 1)
        status.repairs = StorageRepairs(rules: false, settings: false, emptiedLists: [], serviceFile: true)
        #expect(graph.home.needs.isEmpty, "there is nothing for the person to check")
    }

    @Test("one question names the app and the place, several are counted", .shippedCatalogue())
    func oneQuestionNamesTheAppAndThePlace() {
        #expect(HomeNeed.questions(count: 1, app: "Mail", place: "imap.example.com").title == "Mail wants to connect to imap.example.com")
        #expect(HomeNeed.questions(count: 3, app: "Mail", place: "imap.example.com").title == "3 connections are waiting for your answer")
    }

    @Test("the question on Home names the helper that connects for the app", .shippedCatalogue())
    func theQuestionOnHomeNamesTheHelper() {
        let graph = AppGraph.testing()
        graph.alerts.enqueue(
            AlertRequest(
                flowID: "f", processPath: "/Applications/Xcode.app/Contents/MacOS/Xcode", helperPath: "/usr/bin/git", remoteAddress: "203.0.113.7",
                remotePort: 443, verifiedHostnames: ["git.example.com"]))
        #expect(graph.home.needs.map(\.title) == ["Xcode via git wants to connect to git.example.com"])
    }

    @Test("only programs that seldom talk to new places count as unusual")
    func onlyNotableProgramsAreUnusual() async {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        await graph.home.readUnusual()
        #expect(graph.home.unusual.isEmpty, "without a history nothing can be compared")
        let traffic = FakeTraffic()
        traffic.activity = activity([("/bin/quiet", .notable), ("/bin/browser", .routine), ("/bin/new", .learning)])
        graph.monitor.feed.trafficSource = traffic
        await graph.home.readUnusual()
        #expect(graph.home.unusual.map(\.process) == ["/bin/quiet"])
    }
    private func activity(_ programs: [(String, ProgramActivityRow.Kind)]) -> TrafficNewActivity {
        TrafficNewActivity(
            since: 0, until: 100, historyStart: 0, recording: true,
            programs: programs.map {
                ProgramActivityRow(process: $0.0, kind: $0.1, firstSeen: 1, usualPerDay: 0, newServerCount: 1, newServers: [], updates: [])
            }, programCount: programs.count)
    }

    @Test("before the service has answered, Home gives no number of blocked connections", .shippedCatalogue())
    func blockedIsNoNumberBeforeTheServiceAnswers() async {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        #expect(!graph.home.daySummary.contains("blocked"))
        graph.monitor.feed.trafficSource = FakeTraffic()
        await graph.monitor.refresh()
        #expect(graph.home.daySummary.contains("blocked"))
    }

    @Test("what Home shows is worked out once per change, however often it is read", .shippedCatalogue())
    func workedOutOncePerChange() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let now = graph.monitor.feed.moment
        func see(_ id: String) {
            var place = DestinationsScreenFakes.record(id + ".example.com", path: "/bin/" + id)
            place.firstSeen = now
            place.lastSeen = now
            graph.destinations.show(graph.destinations.records + [place])
        }
        func read() { for _ in 0..<4 { _ = (graph.home.needs, graph.home.daySummary, graph.home.blockedLately(limit: 5), graph.home.blockedLately(limit: 3)) } }
        see("a")
        read()
        #expect(graph.home.timesWorkedOut == (1, 1))
        let calls = Calls.ofChange { _ = graph.home.lastDay }
        see("b")
        #expect(calls.count == 1)
        #expect(graph.home.lastDay == (2, 2))
        #expect(graph.home.daySummary.contains(tr("%lld sites", count: 2)), "a place is a city on the map, and this counts names")
        try graph.store.repository.add(Rule(id: "new", action: .allow), approved: false)
        #expect(graph.home.needs.map(\.id) == ["rules"])
        read()
        #expect(graph.home.timesWorkedOut == (2, 2), "a new place and a new rule each cost only what is made from them")
    }
}
