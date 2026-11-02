import Clocks
import Foundation
import PolicyCore
import PortsTestSupport
import SharedTestSupport
import Testing
@testable import OpenConnectionKit

/// What the Destinations screen shows and does: place and subtitle text, the facts, the schedule of statuses, and the block, allow, clear,
/// export and show actions.
@MainActor @Suite(.publicSuffixList)
struct DestinationsScreenModelTests {
    private let scratch = ScratchFolder("destinations")

    private func record(
        _ server: String = "api.example.com", path: String = "/bin/app", country: String? = nil, city: String? = nil
    ) -> DestinationRecord {
        DestinationsScreenFakes.record(server, path: path, country: country, city: city)
    }
    private func connection(_ id: String, _ host: String) -> MonitorConnection { DestinationsScreenFakes.connection(id, host) }

    // MARK: text

    @Test("the place names the city and country, or says it is local or unknown")
    func placeNamesTheCityAndCountryOrSaysItIsLocalOrUnknown() {
        #expect(DestinationsScreenModel.place(record()) == "–")
        #expect(DestinationsScreenModel.place(record(country: "")) == "–")
        #expect(DestinationsScreenModel.place(record(country: "local")) == tr("Local network"))
        let name = Locale.current.localizedString(forRegionCode: "DE") ?? "DE"
        #expect(DestinationsScreenModel.place(record(country: "DE", city: "Berlin")) == "Berlin, " + name)
        #expect(DestinationsScreenModel.countryName("local") == tr("Local network"))
        #expect(DestinationsScreenModel.flag("de") == "🇩🇪 ")
        #expect(DestinationsScreenModel.flag("local") == "")
    }

    @Test("the menus list programs and countries once, by name")
    func menusListProgramsAndCountriesOnceByName() {
        let rows = [
            DestinationRow(record: record("a", path: "/bin/zed", country: "FR"), status: nil),
            DestinationRow(record: record("b", path: "/bin/Alpha", country: "FR"), status: nil),
            DestinationRow(record: record("c", path: "/bin/zed"), status: nil)
        ]
        #expect(DestinationsScreenModel.programs(in: rows).map(\.key) == ["/bin/Alpha", "/bin/zed"])
        #expect(DestinationsScreenModel.countries(in: rows) == ["FR"])
    }

    @Test("the subtitle counts servers and programs and says whether it records")
    func subtitleCountsAndSaysWhetherItRecords() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = graph.destinationsScreen
        #expect(screen.subtitle(servers: 1, programs: 1).hasPrefix(tr("1 server from 1 program")))
        #expect(screen.subtitle(servers: 1, programs: 3).hasPrefix(String(format: tr("1 server from %d programs"), 3)))
        #expect(screen.subtitle(servers: 3, programs: 1).hasPrefix(String(format: tr("%d servers from 1 program"), 3)))
        #expect(screen.subtitle(servers: 2, programs: 2).hasPrefix(String(format: tr("%d servers from %d programs"), 2, 2)))
        graph.store.settings.monitor.recordDestinations = false
        #expect(screen.subtitle(servers: 2, programs: 2).hasSuffix(tr("recording is off")))
    }

    @Test("the facts add what a record has")
    func factsAddWhatARecordHas() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try graph.store.repository.add(Rule(id: "r", action: .deny), approved: true)
        var r = record()
        r.denied = 2
        r.connections = 5
        r.bytesSent = 0
        r.lastOutcome = .denied
        r.lastRuleID = "r"
        let facts = Dictionary(graph.destinationsScreen.facts(r), uniquingKeysWith: { a, _ in a })
        #expect(facts[tr("Addresses")] == nil, "no addresses recorded")
        #expect(facts[tr("Ports")] == nil)
        #expect(facts[tr("Connections")] == "5 (" + String(format: tr("%d denied"), 2) + ")")
        #expect(facts[tr("Sent")] == ByteFormat.file(0))
        #expect(facts[tr("Last verdict")] == tr("Denied"))
        #expect(facts[tr("Last rule")] != nil)
        r.addresses = ["192.0.2.1"]
        r.ports = [443, 80]
        r.lastRuleID = "gone"
        let more = Dictionary(graph.destinationsScreen.facts(r), uniquingKeysWith: { a, _ in a })
        #expect(more[tr("Ports")] == "443, 80")
        #expect(more[tr("Last rule")] == nil)
    }

    @Test("copied lines are distinct servers or program and server pairs")
    func copiedLinesAreDistinctServersOrProgramPairs() {
        let records = [record("b"), record("a"), record("a", path: "/bin/other")]
        #expect(DestinationsScreenModel.serverLines(records) == ["a", "b"])
        #expect(DestinationsScreenModel.programAndServerLines(records).first == "app → b")
    }

    // MARK: statuses on a schedule

    @Test("the status token changes with the rows, the rules and the profile")
    func statusTokenChangesWithRowsRulesAndProfile() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = graph.destinationsScreen
        var seen = Set([screen.statusToken])
        graph.destinations.merge([connection("1", "a.example.com")])
        #expect(seen.insert(screen.statusToken).inserted, "a new row")
        try graph.store.repository.add(Rule(id: "r", action: .deny), approved: true)
        #expect(seen.insert(screen.statusToken).inserted, "a new rule")
        try graph.store.repository.addProfile(Profile(id: "p", name: "Work"))
        graph.store.activeProfileID = "p"
        #expect(seen.insert(screen.statusToken).inserted, "another profile")
        let group = try graph.store.repository.addGroup(name: "G")
        seen.insert(screen.statusToken)
        try graph.store.repository.setGroupEnabled(false, groupID: group.id)
        #expect(seen.insert(screen.statusToken).inserted, "a group switched off")
    }

    @Test("statuses are delivered at once, then every ten seconds until cancelled")
    func statusesAreDeliveredAtOnceThenEveryTenSecondsUntilCancelled() async {
        let clock = ManualClock()
        let graph = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        graph.destinations.merge([connection("1", "a.example.com")])
        var deliveries = 0
        let task = Task { await graph.destinationsScreen.keepStatusesFresh { _ in deliveries += 1 } }
        await until("the first delivery") { deliveries >= 1 }
        #expect(deliveries == 1)
        await clock.waitForSleepers()
        clock.advance(by: 9)
        for _ in 0..<200 { await Task.yield() }
        #expect(deliveries == 1, "not before ten seconds")
        clock.advance(by: 1)
        await until("the second delivery") { deliveries >= 2 }
        #expect(deliveries == 2)
        task.cancel()
        clock.advance(by: 10)
        await task.value
    }

    @Test("statuses are worked out from today's rules")
    func statusesAreWorkedOutFromTodaysRules() async throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.destinations.merge([connection("1", "tracker.example.com")])
        try graph.store.repository.blockEverywhere(destination: "tracker.example.com")
        let statuses = await graph.destinationsScreen.evaluateStatuses()
        #expect(statuses[graph.destinations.records[0].key]?.kind == .blocked)
    }

    // MARK: actions

    @Test("blocking says what it did and refreshes the simulation")
    func blockingSaysWhatItDidAndRefreshesTheSimulation() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = graph.destinationsScreen
        let refreshes = graph.countingSimulationRefreshes()
        let one = screen.blockEverywhere([record("Tracker.Example.com")])
        #expect(one == .done(String(format: tr("Blocked %@ for every program (in My Blocklist)."), "tracker.example.com")))
        #expect(refreshes() == 1)
        let two = screen.blockEverywhere([record("a.example.com"), record("A.example.com", path: "/bin/b"), record("b.example.com")])
        #expect(two == .done(String(format: tr("Blocked %d servers for every program (in My Blocklist)."), 2)), "servers are counted once")
        let program = screen.blockForProgram([record("c.example.com")])
        #expect(program == .done(String(format: tr("Blocked %@ for %@."), "c.example.com", "app")))
        let pairs = screen.blockForProgram([record("d.example.com"), record("e.example.com")])
        #expect(pairs == .done(String(format: tr("Blocked %d program and server pairs."), 2)))
    }

    @Test("allowing names the profile or every profile")
    func allowingNamesTheProfileOrEveryProfile() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = graph.destinationsScreen
        let home = Profile(id: "home", name: "Home")
        try graph.store.repository.addProfile(home)
        let everywhere = screen.allow([record("a.example.com")], profile: nil)
        #expect(everywhere == .done(String(format: tr("Allowed %@ to reach %@ %@."), "app", "a.example.com", tr("in every profile"))))
        let inHome = screen.allow([record("b.example.com"), record("c.example.com")], profile: home)
        #expect(inHome == .done(String(format: tr("Allowed %d program and server pairs %@."), 2, String(format: tr("in the profile %@"), "Home"))))
    }

    @Test("a failed action reports the error and does not refresh")
    func failedActionReportsTheErrorAndDoesNotRefresh() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let refreshes = graph.countingSimulationRefreshes()
        graph.store.editingLocked = true
        let outcome = graph.destinationsScreen.blockEverywhere([record()])
        guard case .failed = outcome else {
            Issue.record("rule editing is locked")
            return
        }
        #expect(refreshes() == 0)
    }

    @Test("clearing forgets the rows")
    func clearingForgetsTheRows() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.destinations.merge([connection("1", "a.example.com")])
        #expect(graph.destinationsScreen.clear() == .done(tr("The destination list was cleared.")))
        #expect(graph.destinations.records.isEmpty)
    }

    @Test("an export says how many rows it saved and a failure comes back in words")
    func exportSaysHowManyRowsAndAFailureComesBackInWords() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let folder = try scratch.directory()
        let file = folder.appendingPathComponent("copy.csv")
        #expect(graph.destinationsScreen.export([record()], to: file) == .done(String(format: tr("Saved %d rows to %@."), 1, "copy.csv")))
        let failure = graph.destinationsScreen.export([record()], to: folder.appendingPathComponent("nope/copy.csv"))
        guard case .failed = failure else {
            Issue.record("a missing folder fails")
            return
        }
    }

    @Test("Finder is only asked for a file that exists")
    func finderIsOnlyAskedForAFileThatExists() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        #expect(
            graph.destinationsScreen.showInFinder()
                == .failed(tr("There is no destinations file yet. It is written once a connection has been recorded.")))
    }

    @Test("showing a row in the Monitor searches for the server and opens the window")
    func showingInTheMonitorSearchesForTheServerAndOpensTheWindow() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        var opened: [String] = []
        graph.navigator.windowOpener = { opened.append($0) }
        graph.destinationsScreen.showInMonitor(record("a.example.com"))
        #expect(graph.monitor.search == "a.example.com")
        #expect(opened == ["monitor"])
    }

    @Test("the screen keeps the feed watched while it shows")
    func screenKeepsTheFeedWatchedWhileItShows() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.destinationsScreen.screenAppeared()
        #expect(graph.monitor.feed.watchers == 1)
        graph.destinationsScreen.screenDisappeared()
        #expect(graph.monitor.feed.watchers == 0)
    }
}
