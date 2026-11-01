import PolicyCore
import PortsTestSupport
import TrafficStats
import XCTest
@testable import OpenConnectionKit

/// The Destinations screen's filter, statuses and actions, moved out of the view (SRP-ACT-06).
@MainActor final class DestinationsScreenTests: XCTestCase {
    override func setUp() async throws { RegistrableDomain.use(PublicSuffixList.bundled) }
    override func tearDown() async throws { RegistrableDomain.use(nil) }
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func record(_ server: String = "api.example.com", path: String = "/bin/app", country: String? = nil, city: String? = nil) -> DestinationRecord {
        var r = DestinationRecord(
            key: DestinationRecord.key(process: path, destination: server), processPath: path, destination: server, firstSeen: t0, lastSeen: t0)
        r.country = country
        r.city = city
        return r
    }
    private func status(_ kind: DestinationStatus.Kind) -> DestinationStatus { DestinationStatus(kind: kind, blocklistName: nil, ruleID: nil, detail: "") }
    private func connection(_ id: String, _ host: String) -> MonitorConnection {
        MonitorConnection(id: id, processPath: "/Applications/App.app/Contents/MacOS/App", host: host, remoteAddress: "203.0.113.4", firstSeen: t0)
    }

    // MARK: rows and filters

    func testAStatusIsNilUntilTheFirstEvaluationThenKnownOrUnknown() {
        var state = DestinationsScreenState()
        let r = record()
        XCTAssertNil(state.status(of: r))
        state.receive(statuses: [:])
        XCTAssertEqual(state.status(of: r)?.kind, .unknown)
        state.receive(statuses: [r.key: status(.blocked)])
        XCTAssertEqual(state.status(of: r)?.kind, .blocked)
        XCTAssertEqual(state.rows(of: [r]).first?.status?.kind, .blocked)
    }
    func testTheStatusFilterKeepsItsKindAndNeverDecidedKeepsUnevaluatedRows() {
        var state = DestinationsScreenState()
        state.sortOrder = []
        let rows = [
            DestinationRow(record: record("a.example.com"), status: status(.blocked)),
            DestinationRow(record: record("b.example.com"), status: status(.allowed)),
            DestinationRow(record: record("c.example.com"), status: status(.unknown)), DestinationRow(record: record("d.example.com"), status: nil)
        ]
        func kept() -> [String] { state.visible(rows).map(\.server) }
        XCTAssertEqual(kept().count, 4)
        state.statusFilter = .blocked
        XCTAssertEqual(kept(), ["a.example.com"])
        state.statusFilter = .allowed
        XCTAssertEqual(kept(), ["b.example.com"])
        state.statusFilter = .undecided
        XCTAssertEqual(kept(), ["c.example.com", "d.example.com"])
    }
    func testProgramAndCountryFiltersAndTheSearchEachRestrict() {
        var state = DestinationsScreenState()
        var ported = record("a.example.com", path: "/bin/one", country: "DE", city: "Berlin")
        ported.addresses = ["192.0.2.9"]
        let rows = [DestinationRow(record: ported, status: nil), DestinationRow(record: record("b.example.org", path: "/bin/two", country: "FR"), status: nil)]
        state.programFilter = "/bin/one"
        XCTAssertEqual(state.visible(rows).map(\.server), ["a.example.com"])
        state.programFilter = nil
        state.countryFilter = "FR"
        XCTAssertEqual(state.visible(rows).map(\.server), ["b.example.org"])
        state.countryFilter = nil
        for (query, expected) in [
            ("/BIN/TWO", "b.example.org"), (" berlin ", "a.example.com"), ("192.0.2.9", "a.example.com"), ("example.org", "b.example.org")
        ] {
            state.search = query
            XCTAssertEqual(state.visible(rows).map(\.server), [expected], query)
        }
    }
    func testVisibleRowsAreSortedNewestFirstByDefault() {
        let state = DestinationsScreenState()
        var older = record("old.example.com")
        older.lastSeen = t0.addingTimeInterval(-10)
        let rows = [DestinationRow(record: older, status: nil), DestinationRow(record: record("new.example.com"), status: nil)]
        XCTAssertEqual(state.visible(rows).map(\.server), ["new.example.com", "old.example.com"])
    }
    func testFiltersAreActiveUntilReset() {
        var state = DestinationsScreenState()
        XCTAssertFalse(state.filtersActive)
        state.search = "   "
        XCTAssertFalse(state.filtersActive, "blank is not a search")
        state.search = "x"
        XCTAssertTrue(state.filtersActive)
        state.statusFilter = .blocked
        state.programFilter = "p"
        state.countryFilter = "c"
        state.resetFilters()
        XCTAssertFalse(state.filtersActive)
        XCTAssertEqual(state.search, "")
    }
    func testOutcomesBecomeANoticeOrAnError() {
        var state = DestinationsScreenState()
        state.receive(.done("saved"))
        XCTAssertEqual(state.notice, "saved")
        XCTAssertNil(state.error)
        state.receive(.failed("no"))
        XCTAssertEqual(state.error, "no")
    }
    func testRowsRankBlockedAllowedThenTheRest() {
        XCTAssertEqual(DestinationRow(record: record(), status: status(.blocked)).statusRank, 0)
        XCTAssertEqual(DestinationRow(record: record(), status: status(.allowed)).statusRank, 1)
        XCTAssertEqual(DestinationRow(record: record(), status: status(.unknown)).statusRank, 2)
        XCTAssertEqual(DestinationRow(record: record(), status: nil).statusRank, 2)
    }

    // MARK: text

    func testThePlaceNamesTheCityAndCountryOrSaysItIsLocalOrUnknown() {
        XCTAssertEqual(DestinationsScreenModel.place(record()), "–")
        XCTAssertEqual(DestinationsScreenModel.place(record(country: "")), "–")
        XCTAssertEqual(DestinationsScreenModel.place(record(country: "local")), tr("Local network"))
        let name = Locale.current.localizedString(forRegionCode: "DE") ?? "DE"
        XCTAssertEqual(DestinationsScreenModel.place(record(country: "DE", city: "Berlin")), "Berlin, " + name)
        XCTAssertEqual(DestinationsScreenModel.countryName("local"), tr("Local network"))
        XCTAssertEqual(DestinationsScreenModel.flag("de"), "🇩🇪 ")
        XCTAssertEqual(DestinationsScreenModel.flag("local"), "")
    }
    func testTheMenusListProgramsAndCountriesOnceByName() {
        let rows = [
            DestinationRow(record: record("a", path: "/bin/zed", country: "FR"), status: nil),
            DestinationRow(record: record("b", path: "/bin/Alpha", country: "FR"), status: nil),
            DestinationRow(record: record("c", path: "/bin/zed"), status: nil)
        ]
        XCTAssertEqual(DestinationsScreenModel.programs(in: rows).map(\.key), ["/bin/Alpha", "/bin/zed"])
        XCTAssertEqual(DestinationsScreenModel.countries(in: rows), ["FR"])
    }
    func testTheSubtitleCountsAndSaysWhetherItRecords() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = graph.destinationsScreen
        XCTAssertTrue(screen.subtitle(servers: 1, programs: 1).hasPrefix(tr("1 server from 1 program")))
        XCTAssertTrue(screen.subtitle(servers: 1, programs: 3).hasPrefix(String(format: tr("1 server from %d programs"), 3)))
        XCTAssertTrue(screen.subtitle(servers: 3, programs: 1).hasPrefix(String(format: tr("%d servers from 1 program"), 3)))
        XCTAssertTrue(screen.subtitle(servers: 2, programs: 2).hasPrefix(String(format: tr("%d servers from %d programs"), 2, 2)))
        graph.store.settings.monitor.recordDestinations = false
        XCTAssertTrue(screen.subtitle(servers: 2, programs: 2).hasSuffix(tr("recording is off")))
    }
    func testTheFactsAddWhatARecordHas() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try graph.store.repository.add(Rule(id: "r", action: .deny), approved: true)
        var r = record()
        r.denied = 2
        r.connections = 5
        r.bytesSent = 0
        r.lastOutcome = .denied
        r.lastRuleID = "r"
        let facts = Dictionary(graph.destinationsScreen.facts(r), uniquingKeysWith: { a, _ in a })
        XCTAssertNil(facts[tr("Addresses")], "no addresses recorded")
        XCTAssertNil(facts[tr("Ports")])
        XCTAssertEqual(facts[tr("Connections")], "5 (" + String(format: tr("%d denied"), 2) + ")")
        XCTAssertEqual(facts[tr("Sent")], ByteFormat.file(0))
        XCTAssertEqual(facts[tr("Last verdict")], tr("Denied"))
        XCTAssertNotNil(facts[tr("Last rule")])
        r.addresses = ["192.0.2.1"]
        r.ports = [443, 80]
        r.lastRuleID = "gone"
        let more = Dictionary(graph.destinationsScreen.facts(r), uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(more[tr("Ports")], "443, 80")
        XCTAssertNil(more[tr("Last rule")])
    }
    func testCopiedLinesAreDistinctServersOrProgramPairs() {
        let records = [record("b"), record("a"), record("a", path: "/bin/other")]
        XCTAssertEqual(DestinationsScreenModel.serverLines(records), ["a", "b"])
        XCTAssertEqual(DestinationsScreenModel.programAndServerLines(records).first, "app → b")
    }

    // MARK: statuses on a schedule

    func testTheTokenChangesWithRowsRulesAndProfile() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = graph.destinationsScreen
        var seen = Set([screen.statusToken])
        graph.destinations.merge([connection("1", "a.example.com")])
        XCTAssertTrue(seen.insert(screen.statusToken).inserted, "a new row")
        try graph.store.repository.add(Rule(id: "r", action: .deny), approved: true)
        XCTAssertTrue(seen.insert(screen.statusToken).inserted, "a new rule")
        try graph.store.repository.addProfile(Profile(id: "p", name: "Work"))
        graph.store.activeProfileID = "p"
        XCTAssertTrue(seen.insert(screen.statusToken).inserted, "another profile")
        let group = try graph.store.repository.addGroup(name: "G")
        seen.insert(screen.statusToken)
        try graph.store.repository.setGroupEnabled(false, groupID: group.id)
        XCTAssertTrue(seen.insert(screen.statusToken).inserted, "a group switched off")
    }
    func testStatusesAreDeliveredAtOnceThenEveryTenSecondsUntilCancelled() async throws {
        let clock = ManualClock()
        let graph = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        graph.destinations.merge([connection("1", "a.example.com")])
        var deliveries = 0
        let task = Task { await graph.destinationsScreen.keepStatusesFresh { _ in deliveries += 1 } }
        func wait(for count: Int) async throws {
            for _ in 0..<2000 where deliveries < count { try await Task.sleep(nanoseconds: 1_000_000) }
            XCTAssertEqual(deliveries, count)
        }
        try await wait(for: 1)
        clock.advance(by: 9)
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(deliveries, 1, "not before ten seconds")
        clock.advance(by: 1)
        try await wait(for: 2)
        task.cancel()
        clock.advance(by: 10)
        await task.value
    }
    func testStatusesAreWorkedOutFromTodaysRules() async throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.destinations.merge([connection("1", "tracker.example.com")])
        try graph.store.repository.blockEverywhere(destination: "tracker.example.com")
        let statuses = await graph.destinationsScreen.evaluateStatuses()
        XCTAssertEqual(statuses[graph.destinations.records[0].key]?.kind, .blocked)
    }

    // MARK: actions

    /// Counts how many times the simulation re-evaluates its one flow.
    private func countingRefreshes(_ graph: AppGraph) -> () -> Int {
        graph.simulation.simulate()
        var count = 0
        graph.simulation.onDecision = { _, _ in count += 1 }
        return { count }
    }
    func testBlockingSaysWhatItDidAndRefreshesTheSimulation() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = graph.destinationsScreen
        let refreshes = countingRefreshes(graph)
        let one = screen.blockEverywhere([record("Tracker.Example.com")])
        XCTAssertEqual(one, .done(String(format: tr("Blocked %@ for every program (in My Blocklist)."), "tracker.example.com")))
        XCTAssertEqual(refreshes(), 1)
        let two = screen.blockEverywhere([record("a.example.com"), record("A.example.com", path: "/bin/b"), record("b.example.com")])
        XCTAssertEqual(two, .done(String(format: tr("Blocked %d servers for every program (in My Blocklist)."), 2)), "servers are counted once")
        let program = screen.blockForProgram([record("c.example.com")])
        XCTAssertEqual(program, .done(String(format: tr("Blocked %@ for %@."), "c.example.com", "app")))
        let pairs = screen.blockForProgram([record("d.example.com"), record("e.example.com")])
        XCTAssertEqual(pairs, .done(String(format: tr("Blocked %d program and server pairs."), 2)))
    }
    func testAllowingNamesTheProfileOrEveryProfile() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = graph.destinationsScreen
        let home = Profile(id: "home", name: "Home")
        try graph.store.repository.addProfile(home)
        XCTAssertEqual(
            screen.allow([record("a.example.com")], profile: nil),
            .done(String(format: tr("Allowed %@ to reach %@ %@."), "app", "a.example.com", tr("in every profile"))))
        XCTAssertEqual(
            screen.allow([record("b.example.com"), record("c.example.com")], profile: home),
            .done(String(format: tr("Allowed %d program and server pairs %@."), 2, String(format: tr("in the profile %@"), "Home"))))
    }
    func testAFailedActionReportsTheErrorAndDoesNotRefresh() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let refreshes = countingRefreshes(graph)
        graph.store.editingLocked = true
        guard case .failed = graph.destinationsScreen.blockEverywhere([record()]) else { return XCTFail("rule editing is locked") }
        XCTAssertEqual(refreshes(), 0)
    }
    func testClearingForgetsTheRows() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.destinations.merge([connection("1", "a.example.com")])
        XCTAssertEqual(graph.destinationsScreen.clear(), .done(tr("The destination list was cleared.")))
        XCTAssertTrue(graph.destinations.records.isEmpty)
    }
    func testExportSaysHowManyRowsAndAFailureComesBackInWords() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oc-destinations-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("copy.csv")
        XCTAssertEqual(graph.destinationsScreen.export([record()], to: file), .done(String(format: tr("Saved %d rows to %@."), 1, "copy.csv")))
        guard case .failed = graph.destinationsScreen.export([record()], to: folder.appendingPathComponent("nope/copy.csv")) else {
            return XCTFail("a missing folder fails")
        }
    }
    func testFinderAsksForAFileThatExists() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        XCTAssertEqual(
            graph.destinationsScreen.showInFinder(), .failed(tr("There is no destinations file yet. It is written once a connection has been recorded.")))
    }
    func testShowingInTheMonitorSearchesForTheServerAndOpensTheWindow() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        var opened: [String] = []
        graph.navigator.windowOpener = { opened.append($0) }
        graph.destinationsScreen.showInMonitor(record("a.example.com"))
        XCTAssertEqual(graph.monitor.search, "a.example.com")
        XCTAssertEqual(opened, ["monitor"])
    }
    func testTheScreenKeepsTheFeedWatchedWhileItShows() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.destinationsScreen.screenAppeared()
        XCTAssertEqual(graph.monitor.feed.watchers, 1)
        graph.destinationsScreen.screenDisappeared()
        XCTAssertEqual(graph.monitor.feed.watchers, 0)
    }
}
