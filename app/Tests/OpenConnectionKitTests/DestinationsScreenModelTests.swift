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
        // Åland belongs to the A, and not behind the Z.
        let more = rows + [DestinationRow(record: record("d", path: "/bin/zed", country: "AX"), status: nil)]
        #expect(DestinationsScreenModel.countries(in: more) == ["AX", "FR"])
    }

    @Test("the subtitle counts servers and programs and says whether it records")
    func subtitleCountsAndSaysWhetherItRecords() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = graph.destinationsScreen
        #expect(screen.subtitle(servers: 1, programs: 1).hasPrefix(tr("1 site, 1 app")))
        #expect(screen.subtitle(servers: 1, programs: 3).hasPrefix(String(format: tr("1 site, %d apps"), 3)))
        #expect(screen.subtitle(servers: 3, programs: 1).hasPrefix(String(format: tr("%d sites, 1 app"), 3)))
        #expect(screen.subtitle(servers: 2, programs: 2) == String(format: tr("%d sites, %d apps"), 2, 2), "no file name while recording")
        graph.store.settings.monitor.recordHistory = false
        #expect(screen.subtitle(servers: 2, programs: 2).hasSuffix(tr("recording is off")))
    }

    @Test("what the row menu copies stands in the order of the list")
    func menuKeepsTheOrderOfTheList() {
        let rows = ["c.example.com", "a.example.com", "b.example.com"].map { DestinationRow(record: record($0), status: nil) }
        let picked = DestinationsScreenModel.picked([rows[1].id, rows[0].id], of: rows)
        #expect(DestinationsScreenModel.programAndServerLines(picked) == ["app → c.example.com", "app → a.example.com"])
    }

    @Test("only the picked places that are listed are acted on")
    func onlyListedPicksAreActedOn() {
        let screen = AppGraph.testing(notifier: RecordingNotifier()).destinationsScreen
        let rows = [record("a.example.com"), record("b.example.com")].map { DestinationRow(record: $0, status: nil) }
        screen.selection = Set(rows.map(\.id))
        #expect(screen.listedSelection([rows[1]]).map(\.destination) == ["b.example.com"])
        #expect(screen.listedSelection([]).isEmpty)
    }

    @Test("the facts add what a record has")
    func factsAddWhatARecordHas() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try graph.store.repository.add(Rule(id: "r", action: .deny), approved: true)
        var r = record()
        r.denied = 2
        r.connections = 5
        r.bytesSent = 0
        r.bytesReceived = 7
        r.lastOutcome = .denied
        r.lastRuleID = "r"
        let facts = Dictionary(graph.destinationsScreen.facts(r), uniquingKeysWith: { a, _ in a })
        #expect(facts[tr("Addresses")] == nil, "no addresses recorded")
        #expect(facts[tr("Ports")] == nil)
        #expect(facts[tr("Connections")] == "5 (" + String(format: tr("%d blocked"), 2) + ")")
        #expect(facts[tr("Sent")] == ByteFormat.file(0))
        #expect(facts[tr("What happened")] == tr("Blocked"))
        #expect(facts[tr("Last rule")] != nil)
        r.addresses = ["192.0.2.1"]
        r.ports = [443, 80]
        r.lastRuleID = "gone"
        let more = Dictionary(graph.destinationsScreen.facts(r), uniquingKeysWith: { a, _ in a })
        #expect(more[tr("Ports")] == "443, 80")
        #expect(more[tr("Last rule")] == nil)
    }

    /// Very short connections often get no amount from macOS, and "0 bytes" claimed that nothing was sent.
    @Test("an amount that nobody reported is not called 0 bytes", arguments: [(0, 0, 0), (1, 0, 0), (2, 0, 0), (0, 5, 0), (0, 0, 5)])
    func anUnreportedAmountIsNotZero(denied: Int, sent: UInt64, received: UInt64) {
        var r = record()
        (r.connections, r.denied, r.bytesSent, r.bytesReceived) = (2, denied, sent, received)
        let isUnknown = denied < 2 && sent + received == 0
        let facts = Dictionary(AppGraph.testing(notifier: RecordingNotifier()).destinationsScreen.facts(r), uniquingKeysWith: { a, _ in a })
        #expect(facts[tr("Sent")] == (isUnknown ? tr("Not known") : ByteFormat.file(sent)))
        #expect(facts[tr("Received")] == (isUnknown ? tr("Not known") : ByteFormat.file(received)))
        var row = MonitorFakes.row()
        (row.allowed, row.denied, row.sent, row.received) = (2 - denied, denied, sent, received)
        #expect(row.isAmountUnknown == isUnknown)
    }

    @Test("copied lines are distinct servers or program and server pairs")
    func copiedLinesAreDistinctServersOrProgramPairs() {
        let records = [record("b"), record("a"), record("a", path: "/bin/other")]
        #expect(DestinationsScreenModel.serverLines(records) == ["a", "b"])
        #expect(DestinationsScreenModel.programAndServerLines(records).first == "app → b")
    }

    // MARK: changes that can be taken back

    @Test("blocking from the list is said, and undo takes it back")
    func blockingFromTheListIsSaidAndCanBeUndone() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let outcome = graph.destinationsScreen.blockForProgram([record()])
        #expect(graph.history.said?.offersUndo == true)
        #expect(outcome == .done(try #require(graph.history.said?.text)))
        #expect(graph.store.repository.rules.contains { $0.action == .deny })
        graph.history.undo()
        #expect(!graph.store.repository.rules.contains { $0.action == .deny })
    }

    @Test("blocking what is blocked already is still answered")
    func blockingWhatIsBlockedAlreadyIsStillAnswered() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        _ = graph.destinationsScreen.blockForProgram([record()])
        graph.history.hush()
        _ = graph.destinationsScreen.blockForProgram([record()])
        #expect(graph.history.said != nil)
    }

    // MARK: statuses on a schedule

    @Test("the status token changes with the rows, the rules and the profile")
    func statusTokenChangesWithRowsRulesAndProfile() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = graph.destinationsScreen
        var seen = Set([screen.statusToken])
        graph.destinations.show([record("a.example.com", path: "/Applications/App.app/Contents/MacOS/App")])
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
        graph.destinations.show([record("a.example.com", path: "/Applications/App.app/Contents/MacOS/App")])
        var deliveries = 0
        let task = Task { await graph.destinationsScreen.keepStatusesFresh { _ in deliveries += 1 } }
        await clock.waitForSleepers()  // it sleeps only after a delivery
        #expect(deliveries == 1)
        clock.advance(by: 9)
        for _ in 0..<200 { await Task.yield() }
        #expect(deliveries == 1, "not before ten seconds")
        clock.advance(by: 1)
        await clock.waitForSleepers()
        #expect(deliveries == 2)
        task.cancel()
        clock.advance(by: 10)
        await task.value
    }

    @Test("statuses are worked out from today's rules")
    func statusesAreWorkedOutFromTodaysRules() async throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.destinations.show([record("tracker.example.com", path: "/Applications/App.app/Contents/MacOS/App")])
        try graph.store.repository.blockSite("tracker.example.com")
        let statuses = await graph.destinationsScreen.evaluateStatuses()
        #expect(statuses[graph.destinations.records[0].key]?.kind == .blocked)
    }

    // MARK: actions

    @Test("blocking says what it did")
    func blockingSaysWhatItDid() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = graph.destinationsScreen
        let one = screen.blockForEveryApp([record("Tracker.Example.com")])
        #expect(
            one == .done(String(format: tr("Blocked %@ for every app. It is in Sites You Blocked."), "tracker.example.com")),
            "the site that was picked, not its neighbours")
        let two = screen.blockForEveryApp([record("a.example.com"), record("A.example.com", path: "/bin/b"), record("b.example.com")])
        #expect(two == .done(String(format: tr("Blocked %d sites for every app. They are in Sites You Blocked."), 2)), "servers are counted once")
        let program = screen.blockForProgram([record("c.example.com")])
        #expect(program == .done(String(format: tr("Blocked %@ for %@."), "c.example.com", "app")))
        let pairs = screen.blockForProgram([record("d.example.com"), record("e.example.com")])
        #expect(pairs == .done(String(format: tr("Blocked %d sites for their apps."), 2)))
    }

    @Test("blocking a site for every app says when a stronger rule still lets one reach it")
    func blockingForEveryAppSaysWhoStillGetsThrough() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        var rule = domainRule(.allow, "mail.example.org", process: "/bin/app")
        rule.priority = RulePriority.extraHigh
        try graph.store.repository.add(rule)
        let problem = tr("Another rule still allows %@.", "mail.example.org")
        #expect(graph.destinationsScreen.blockForEveryApp([record("mail.example.org")]) == .done(problem))
        #expect(graph.history.said?.text == problem)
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
        #expect(inHome == .done(String(format: tr("Allowed %d sites for their apps %@."), 2, String(format: tr("in the profile %@"), "Home"))))
    }

    @Test("a failed action reports the error")
    func failedActionReportsTheError() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.store.editingLocked = true
        let outcome = graph.destinationsScreen.blockForEveryApp([record()])
        guard case .failed = outcome else {
            Issue.record("rule editing is locked")
            return
        }
    }

    @Test("an export says how many rows it saved and a failure comes back in words")
    func exportSaysHowManyRowsAndAFailureComesBackInWords() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let folder = try scratch.directory()
        let file = folder.appendingPathComponent("copy.csv")
        #expect(graph.destinationsScreen.export([record()], to: file) == .done(tr("Saved %lld rows to %@.", count: 1, "copy.csv")))
        let failure = graph.destinationsScreen.export([record()], to: folder.appendingPathComponent("nope/copy.csv"))
        guard case .failed = failure else {
            Issue.record("a missing folder fails")
            return
        }
    }

    @Test("\"Show on the Map\" goes to the Map page of the main window, narrowed to the site")
    func showOnTheMapGoesToThePage() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.monitor.filter = .denied
        graph.destinationsScreen.showInMonitor(record("a.example.com"))
        #expect(graph.navigator.pending == .activity, "the page, not a second window")
        #expect(graph.monitor.search == "a.example.com")
        #expect(graph.monitor.filter == .all)
        #expect(graph.monitor.centre == .map)
        #expect(graph.monitor.page.list.pendingSelect == ["app", "a.example.com"])
    }

    @Test("\"Show Connections\" opens the log with at least the last day, for one site or the whole app")
    func showConnectionsOpensTheLog() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.destinationsScreen.showConnections(record("a.example.com"), toThisSiteOnly: false)
        #expect(graph.navigator.pending == .activity)
        #expect(graph.monitor.centre == .log)
        #expect(graph.monitor.search == "/bin/app")
        #expect(graph.monitor.page.list.pendingSelect == ["app"])
        #expect((graph.monitor.range.seconds ?? .infinity) >= 86_400)
        graph.destinationsScreen.showConnections(record("a.example.com"), toThisSiteOnly: true)
        #expect(graph.monitor.search == "a.example.com")
    }

    @Test("a link to a site shows it although the local network was switched off")
    func aLinkShowsALocalSiteAlthoughTheLocalNetworkWasOff() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.monitor.includeLocalNetwork = false
        graph.destinationsScreen.showConnections(record("192.168.1.5"), toThisSiteOnly: true)
        #expect(graph.monitor.includeLocalNetwork)
        #expect(!graph.monitor.narrowedBy.contains(tr("No local network")))
    }

    @Test("a link shows the local network for the visit and leaves the switch as the person set it")
    func aLinkLeavesTheLocalNetworkSwitchAlone() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.monitor.includeLocalNetwork = false
        graph.destinationsScreen.showConnections(record("192.168.1.5"), toThisSiteOnly: true)
        #expect(!graph.monitor.feed.readPreferences().includeLocalNetwork)
        graph.monitor.search = ""
        #expect(!graph.monitor.includeLocalNetwork)
    }

    @Test("\"Show in History\" searches for the site and picks its row")
    func showInHistoryPicksTheRow() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.destinationsScreen.state.statusFilter = .blocked
        graph.destinationsScreen.showInHistory(site: "a.example.com", app: "/bin/app")
        #expect(graph.navigator.pending == .destinations)
        #expect(graph.destinationsScreen.state.search == "a.example.com")
        #expect(graph.destinationsScreen.state.statusFilter == .all)
        #expect(graph.destinationsScreen.selection == [record("a.example.com").key])
    }

    @Test("the screen keeps the feed watched while it shows")
    func screenKeepsTheFeedWatchedWhileItShows() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.destinationsScreen.screenAppeared()
        #expect(graph.monitor.feed.watchers == 1)
        graph.destinationsScreen.screenDisappeared()
        #expect(graph.monitor.feed.watchers == 0)
    }

    @Test("the same statuses again are no news to the page")
    func sameStatusesAreNoNews() {
        var state = DestinationsScreenState()
        #expect(state.isNews([:]), "the first answer always is, or the page would say that it is still reading")
        state.receive(statuses: ["a": .unknown])
        #expect(!state.isNews(["a": .unknown]))
        #expect(state.isNews(["a": DestinationStatus(kind: .blocked, blocklistName: nil, ruleID: nil, detail: "")]))
    }
}

extension DestinationsScreenModelTests {
    @Test("History opened for one app shows that app, whatever was filtered before")
    func showOnlyOneApp() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = graph.destinationsScreen
        screen.state.search = "example"
        screen.state.statusFilter = .blocked
        screen.showInHistory(site: "", app: "/opt/tool")
        #expect(screen.state.programFilter == "/opt/tool")
        #expect(screen.state.search.isEmpty && screen.state.statusFilter == .all)
        #expect(screen.selection.isEmpty, "no single site was asked for")
    }

    /// An answer to an alert names a signed app by its signature and not by its path.
    @Test("a rule that names an app by its signature shows in the statuses")
    func ruleThatNamesAnAppBySignatureShowsInTheStatuses() async throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let pattern = IdentityPattern(codeIdentifier: "com.example.app", teamIdentifier: "ABCDE12345", requireTrustedSignature: true)
        var rule = Rule(id: "r", action: .deny)
        rule.process = pattern
        try graph.store.repository.add(rule, approved: true)
        let screen = graph.destinationsScreen
        screen.readSignature = { _ in CodeSignatureInfo(identifier: "com.example.app", teamIdentifier: "ABCDE12345") }
        graph.destinations.show([record()])
        let statuses = await screen.evaluateStatuses()
        #expect(statuses[record().key]?.kind == .blocked)
    }

    /// A click on Block ends the page's task and starts another. Reading a signature is not cut short by that.
    @Test("statuses worked out with the rules of before do not replace the ones of now")
    func olderStatusesComeLate() async throws {
        let graph = AppGraph.testing(clock: ManualClock())
        let screen = graph.destinationsScreen
        graph.destinations.show([record()])
        let reading = Occurrence()
        var read: CheckedContinuation<Void, Never>?
        screen.readSignature = { _ in
            await withCheckedContinuation {
                read = $0
                reading.fulfill()
            }
            return nil
        }
        var shown: [DestinationStatus.Kind?] = []
        let before = Task { await screen.keepStatusesFresh { shown.append($0.values.first?.kind) } }
        await reading.wait(timeout: .seconds(60))  // a busy machine can take long to get there
        screen.readSignature = { _ in nil }
        try graph.store.repository.blockSite(record().destination)
        before.cancel()
        let now = Task { await screen.keepStatusesFresh { shown.append($0.values.first?.kind) } }
        await until("the new statuses are there") { !shown.isEmpty }
        read?.resume()
        await before.value
        #expect(shown == [.blocked], "the old answer is dropped")
        now.cancel()
        await now.value
    }
}
