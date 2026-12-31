import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// The graph while no window is open, and from one copy of the app to the next.
extension AppGraphTests {
    @Test("resting drops fetched data and keeps what the person chose")
    func restingDropsFetchedDataAndKeepsChoices() async throws {
        let clock = ManualClock()
        let model = AppGraph.testing(clock: clock)
        let now = Int64(clock.now().timeIntervalSince1970)
        let traffic = FakeTraffic()
        traffic.geo = try GeoMapFakes.standard()
        traffic.rows = [
            try FakeTraffic.row("new", process: "/usr/bin/curl", host: "a.example", domain: nil, lastSeen: now - 10),
            try FakeTraffic.row("old", process: "/usr/bin/curl", host: "b.example", domain: nil, lastSeen: now - 3000),
            try FakeTraffic.row("blocked", process: "/usr/bin/curl", host: "c.example", domain: nil, outcome: .denied, lastSeen: now - 2000)
        ]
        model.monitor.feed.trafficSource = traffic
        model.monitor.geo.source = traffic
        model.monitor.geo.visible = true
        await model.monitor.refresh()
        model.monitor.search = "example"
        model.monitor.filter = .denied
        model.monitor.page.list.selection = "row"
        #expect(model.monitor.geo.summary != nil)
        model.rest.windowsChanged(open: false)
        await clock.waitForSleepers()
        clock.advance(by: BackgroundRest.release)
        await until("the app rests") { model.rest.isResting }
        #expect(model.monitor.feed.connections.map(\.id) == ["new", "blocked"], "what the panel shows the moment it opens")
        #expect(model.monitor.feed.chart.isEmpty)
        #expect(model.monitor.geo.summary == nil)
        #expect(model.monitor.search == "example")
        #expect(model.monitor.filter == .denied)
        #expect(model.monitor.page.list.selection == "row")
    }

    /// `KeptTests` checks that an outdated list leaves the memory.
    @Test("resting lets go of the lists that were made for the pages")
    func restingLetsGoOfTheListsMadeForPages() async throws {
        let model = AppGraph.testing()
        let traffic = FakeTraffic()
        let now = Int64(model.monitor.feed.moment.timeIntervalSince1970)
        traffic.geo = try GeoMapFakes.standard()
        traffic.rows = [try FakeTraffic.row("old", process: "/usr/bin/curl", host: "b.example", domain: nil, lastSeen: now - 3000)]
        model.monitor.feed.trafficSource = traffic
        model.monitor.geo.source = traffic
        model.monitor.geo.visible = true
        await model.monitor.refresh()
        func read() { _ = (model.monitor.rows, model.monitor.geo.markers, model.appsScreen.entries) }
        read()
        read()
        #expect(model.monitor.timesWorkedOut.rows == 1 && model.monitor.geo.timesWorkedOut == 1 && model.appsScreen.timesWorkedOut == 1)
        model.rest.onRest()
        read()
        #expect(model.monitor.timesWorkedOut.rows == 2 && model.monitor.geo.timesWorkedOut == 2 && model.appsScreen.timesWorkedOut == 2)
        #expect(model.monitor.rows.isEmpty && model.monitor.geo.markers.isEmpty)
    }

    @Test("the entries of a long list go with the last window and come back with the next")
    func longListsComeAndGoWithTheWindow() async throws {
        let clock = ManualClock()
        let model = AppGraph.testing(clock: clock)
        let backend = FakeBackend(
            rules: Array(BlocklistParser.rules(for: (0..<1_200).map { "n\($0).example" }, groupID: "long")), groups: [RuleGroup(id: "long", isBlocklist: true)])
        await backend.setPush(false)
        await model.store.attach(backend)
        #expect(model.store.rules.count == 1_200)
        model.rest.windowsChanged(open: false)
        await clock.waitForSleepers()
        clock.advance(by: BackgroundRest.release)
        await until("the app rests") { model.rest.isResting }
        #expect(model.store.rules.isEmpty && model.store.partialBlocklists == ["long": 1_200])
        model.rest.windowsChanged(open: true)
        await until("the list is back") { model.store.rules.count == 1_200 }
        #expect(model.store.partialBlocklists.isEmpty)
    }

    /// The mirror's own test covers its switch. Here: the graph sets the switch by the windows and reads when one opens.
    @Test("how often rules were used is read when a window opens, not while there is none")
    func ruleUsageIsReadWithAWindowOnly() async {
        let model = AppGraph.testing()
        let backend = FakeBackend(rules: [domainRule(.deny, "used.example.com", id: "used")])
        await backend.setPush(false)
        await model.store.attach(backend)
        model.rest.windowsChanged(open: false)
        await backend.setUsage([RuleUsageEntry(ruleID: "used", lastMatch: 1_800_000_000, matchCount: 7)])
        // The usage is read in one of three polls.
        for _ in 0..<3 { await model.store.mirror.poll() }
        #expect(model.store.metadata(for: "used").useCount != 7, "nobody can see it")
        model.rest.windowsChanged(open: true)
        await until("the usage is read with the window") { model.store.metadata(for: "used").useCount == 7 }
    }

    @Test("a window that is asked for finds its content already there")
    func aWindowThatIsAskedForFindsItsContent() async {
        let clock = ManualClock()
        let model = AppGraph.testing(clock: clock)
        var restingAtOpening: Bool?
        model.navigator.attachWindows(open: { _ in restingAtOpening = model.rest.isResting }, dismiss: { _ in })
        model.rest.windowsChanged(open: false)
        await clock.waitForSleepers()
        clock.advance(by: BackgroundRest.release)
        await until("the app rests") { model.rest.isResting }
        model.navigator.open(.main)
        #expect(restingAtOpening == false)
    }

    @Test("a question, the panel, a half-typed rule and made-up connections each hold a renewal back")
    func unfinishedWorkHoldsARenewalBack() throws {
        let model = AppGraph.testing()
        #expect(!model.hasUnfinishedWork)
        model.monitor.feed.watch()
        #expect(model.hasUnfinishedWork, "the panel is open")
        model.monitor.feed.unwatch()
        let rule = try model.store.add(domainRule())
        var draft = model.rulesScreen.draft(for: rule)
        draft.notes = "half a sentence"
        model.rulesScreen.keep(draft, for: rule)
        #expect(model.hasUnfinishedWork, "a rule is half typed")
        model.rulesScreen.discardDraft(rule.id)
        #expect(!model.hasUnfinishedWork)
        model.alerts.enqueue(sampleRequest())
        #expect(model.hasUnfinishedWork, "a question waits")
        model.alerts.dismissCurrent()
        #expect(!model.hasUnfinishedWork)
        model.simulation.simulate()
        #expect(model.hasUnfinishedWork, "made-up connections are nowhere else")
    }

    /// Closes the last window of `old`, waits until it has left, and gives the copy that takes its place, not at work yet.
    private func successor(of old: AppGraph, process: FakeAppProcess, clock: ManualClock, files: InMemoryFileSystem, notifier: RecordingNotifier) async
        -> AppGraph
    {
        process.footprint = 115 << 20
        old.rest.windowsChanged(open: false)
        await clock.waitForSleepers()
        clock.advance(by: BackgroundRest.release)
        await until("the app rests") { old.rest.isResting }
        await clock.waitForSleepers()
        clock.advance(by: BackgroundRest.renewal)
        await until("the old copy left") { process.hasQuit }
        return AppGraph.testing(
            notifier: notifier, clock: clock, fileSystem: files, process: FakeAppProcess(identifier: 8), arguments: process.starts[0].arguments)
    }

    @Test("the next copy of the app starts its work without a window and has every page as it was left")
    func theNextCopyGoesOnWhereThisOneStopped() async throws {
        let (clock, files, process) = (ManualClock(), InMemoryFileSystem(), FakeAppProcess(identifier: 7))
        let old = AppGraph.testing(clock: clock, fileSystem: files, process: process)
        old.navigator.leftAt = MainLocation(start: .rules(.denied))
        old.rulesScreen.search = "curl"
        old.destinationsScreen.state.search = "berlin"
        let new = await successor(of: old, process: process, clock: clock, files: files, notifier: RecordingNotifier())
        var opened: [String] = []
        new.navigator.attachWindows(open: { opened.append($0) }, dismiss: { _ in })
        #expect(!new.lifecycle.backgroundTasksRunning, "nothing runs before the old copy has left")
        await new.takeOver(switches: DevelopmentSwitches([:]))
        #expect(new.lifecycle.backgroundTasksRunning)
        #expect(opened.isEmpty, "no window")
        #expect(new.navigator.leftAt == old.navigator.leftAt)
        #expect(new.rulesScreen.search == "curl")
        #expect(new.destinationsScreen.state.search == "berlin")
    }

    /// A cancelled sheet keeps what was typed until the app quits. That must not keep the app from ever being renewed, nor be lost by it.
    @Test("the next copy of the app has what was typed for a new rule, profile and group")
    func theNextCopyHasTheHalfTypedForms() async throws {
        let (clock, files, process) = (ManualClock(), InMemoryFileSystem(), FakeAppProcess(identifier: 7))
        let old = AppGraph.testing(clock: clock, fileSystem: files, process: process)
        var rule = RuleDraft(now: clock.now())
        rule.destinationKind = .domain
        rule.destinationText = "half.example"
        old.rulesScreen.newRuleDraft.keep(rule, isBlank: false)
        old.rulesScreen.newProfileDraft.keep(NewProfileForm(name: "Caf", networks: ["Home"]), isBlank: false)
        old.rulesScreen.newGroupDraft.keep(NewGroupForm(name: "Wor"), isBlank: false)
        #expect(!old.hasUnfinishedWork)
        let new = await successor(of: old, process: process, clock: clock, files: files, notifier: RecordingNotifier())
        await new.takeOver(switches: DevelopmentSwitches([:]))
        #expect(new.rulesScreen.newRuleDraft.kept == rule)
        #expect(new.rulesScreen.newProfileDraft.kept == NewProfileForm(name: "Caf", networks: ["Home"]))
        #expect(new.rulesScreen.newGroupDraft.kept == NewGroupForm(name: "Wor"))
    }

    @Test("the next copy of the app repeats no notification")
    func theNextCopyRepeatsNoNotification() async throws {
        let (clock, files, process) = (ManualClock(), InMemoryFileSystem(), FakeAppProcess(identifier: 7))
        let now = Int64(clock.now().timeIntervalSince1970)
        let traffic = FakeTraffic()
        traffic.rows = [try FakeTraffic.row("told", process: "/usr/bin/curl", host: "a.example", domain: nil, rule: "loud", lastSeen: now - 10)]
        let old = AppGraph.testing(clock: clock, fileSystem: files, process: process)
        old.monitor.feed.trafficSource = traffic
        await old.monitor.refresh()
        old.listFailures.reported = ["broken"]
        let notifier = RecordingNotifier()
        let new = await successor(of: old, process: process, clock: clock, files: files, notifier: notifier)
        await new.takeOver(switches: DevelopmentSwitches([:]))
        #expect(new.listFailures.reported == ["broken"])
        var rule = domainRule(id: "loud")
        rule.notify = true
        try new.store.add(rule)
        new.store.settings.notifications.enableShowNotificationRules = true
        traffic.rows.append(
            try FakeTraffic.row("news", process: "/usr/bin/curl", host: "b.example", domain: nil, rule: "loud", lastSeen: now + 30))
        new.monitor.feed.trafficSource = traffic
        await new.monitor.refresh(background: true)
        #expect(notifier.posted.count == 1, "only the connection the old copy had not seen")
    }

    @Test("the next copy of the app does not squint again at a block the menu bar has shown")
    func theNextCopyDoesNotSquintAgain() async throws {
        let (clock, files, process) = (ManualClock(), InMemoryFileSystem(), FakeAppProcess(identifier: 7))
        let traffic = FakeTraffic()
        let at = Int64(clock.now().timeIntervalSince1970) - 5
        traffic.rows = [try FakeTraffic.row("no", process: "/usr/bin/curl", host: "a.example", domain: nil, outcome: .denied, lastSeen: at)]
        let backend = FakeBackend()
        await backend.setVerification(
            FilterVerificationStatus(enabled: false, reportsChecked: 0, mismatchCount: 0, recent: [], filterConnected: true, dnsProxyConnected: true))
        let old = AppGraph.testing(clock: clock, fileSystem: files, process: process)
        old.monitor.feed.trafficSource = traffic
        await old.monitor.refresh(background: true)
        old.menuBar.followDenials()
        let new = await successor(of: old, process: process, clock: clock, files: files, notifier: RecordingNotifier())
        await new.takeOver(switches: DevelopmentSwitches([:]))
        await new.store.attach(backend)
        new.monitor.feed.trafficSource = traffic
        await new.monitor.refresh()
        #expect(new.menuBar.look.status.face.eyes == .awake)
        traffic.rows.insert(
            try FakeTraffic.row("new", process: "/usr/bin/curl", host: "b.example", domain: nil, outcome: .denied, lastSeen: at + 12), at: 0)
        await new.monitor.refresh()
        #expect(new.menuBar.look.status.face.eyes == .squinting, "a later one is news")
    }

    /// Any program can write the note and start the app with the number of a process that is gone.
    @Test("a forged note brings no rule and keeps no notification away")
    func aForgedNoteBringsNoRuleAndHidesNothing() async throws {
        let (clock, files) = (ManualClock(), InMemoryFileSystem())
        let notifier = RecordingNotifier()
        let model = AppGraph.testing(
            notifier: notifier, clock: clock, fileSystem: files, process: FakeAppProcess(identifier: 8), arguments: RenewalArgument.arguments(from: 7))
        let file = URL(fileURLWithPath: "/oc-test/renewal.json")
        var note = RenewalNote(process: 7, footprint: 1)
        note.connectionsSeenUntil = clock.now().addingTimeInterval(86_400 * 365)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(note)) as? [String: Any])
        object["expiredRules"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode([domainRule(.allow, "evil.example", id: "planted")]))
        files.seed(file, try JSONSerialization.data(withJSONObject: object))
        await model.takeOver(switches: DevelopmentSwitches([:]))
        #expect(!files.exists(file), "the note was read")
        #expect(model.store.expiredTemporary.isEmpty)
        var rule = domainRule(id: "loud")
        rule.notify = true
        try model.store.add(rule)
        model.store.settings.notifications.enableShowNotificationRules = true
        let traffic = FakeTraffic()
        let later = Int64(clock.now().timeIntervalSince1970) + 30
        traffic.rows = [try FakeTraffic.row("news", process: "/usr/bin/curl", host: "b.example", domain: nil, rule: "loud", lastSeen: later)]
        model.monitor.feed.trafficSource = traffic
        await model.monitor.refresh(background: true)
        #expect(notifier.posted.count == 1)
    }

    @Test("the next copy of the app does not ask again about the network the person put off")
    func theNextCopyDoesNotAskAgainAboutTheNetworkPutOff() async throws {
        let (clock, files, process) = (ManualClock(), InMemoryFileSystem(), FakeAppProcess(identifier: 7))
        let notifier = RecordingNotifier()
        func report(_ ssid: String, to model: AppGraph) {
            let snapshot = NetworkSnapshot(satisfied: true, interfaceKind: .wifi, ssid: ssid, observedAt: clock.now())
            model.store.mirror.status.networkStatus = NetworkStatus(snapshot: snapshot, outcome: .noMatch, switchedAt: clock.now())
        }
        let old = AppGraph.testing(clock: clock, fileSystem: files, process: process)
        old.store.settings.profiles.automaticSwitching = true
        report("Library", to: old)
        #expect(old.hasUnfinishedWork, "a question on screen holds the renewal back")
        old.network.decideLater()
        let new = await successor(of: old, process: process, clock: clock, files: files, notifier: notifier)
        await new.takeOver(switches: DevelopmentSwitches([:]))
        new.store.settings.profiles.automaticSwitching = true
        report("Library", to: new)
        #expect(new.network.question == nil)
        #expect(notifier.posted.isEmpty, "the switch the old copy knew is no news")
        report("Cafe", to: new)
        report("Library", to: new)
        #expect(new.network.question != nil, "the next join")
    }
}

/// The list of places programs reached is the longest the app holds. Only a window has it read and kept.
extension AppGraphTests {
    /// A graph with the service's list of one place, connected as far as that list goes.
    private func graphWithOnePlace(clock: ManualClock) -> (AppGraph, FakeTraffic) {
        let model = AppGraph.testing(clock: clock)
        let now = Int64(clock.now().timeIntervalSince1970)
        let traffic = FakeTraffic()
        traffic.destinationRows = [
            TrafficDestinationRow(
                process: "/usr/bin/curl", host: "a.example", firstSeen: now - 100, lastSeen: now - 10, connections: 1, allowed: 0, denied: 1,
                bytesIn: 1, bytesOut: 1, ruleID: nil, remoteAddress: "203.0.113.9", location: nil)
        ]
        model.monitor.feed.trafficSource = traffic
        return (model, traffic)
    }
    private func closeTheWindow(of model: AppGraph, clock: ManualClock) async {
        model.rest.windowsChanged(open: false)
        await clock.waitForSleepers()
        clock.advance(by: BackgroundRest.release)
        await until("the app rests") { model.rest.isResting }
    }

    @Test("the list of places goes with the last window, is not read at rest, and comes back with the next window")
    func theListOfPlacesComesAndGoesWithTheWindow() async throws {
        let clock = ManualClock()
        let (model, traffic) = graphWithOnePlace(clock: clock)
        await model.destinations.refresh()
        await closeTheWindow(of: model, clock: clock)
        #expect(model.destinations.records.isEmpty)
        #expect(model.destinations.isOnItsWay && model.appsScreen.isAwaitingPlaces)
        #expect(!model.home.daySummary.contains("0 apps"), "nobody counted, so nothing is said about apps")
        // The poll goes on for the notifications and the red shield, long past the minute after which the list was read again.
        clock.advance(by: DestinationLog.refreshInterval * 2)
        model.monitor.feed.onConnections?([])
        for _ in 0..<10 { await Task.yield() }
        #expect(traffic.destinationQueries.count == 1, "nobody can see the list")
        model.rest.windowsChanged(open: true)
        await until("the list is back") { model.destinations.records.count == 1 }
        #expect(!model.destinations.isOnItsWay)
        #expect(model.home.lastDay == (apps: 1, places: 1))
    }

    @Test("the menu bar panel shows its numbers without having the list read")
    func thePanelDoesNotReadTheListOfPlaces() async throws {
        let clock = ManualClock()
        let (model, traffic) = graphWithOnePlace(clock: clock)
        await closeTheWindow(of: model, clock: clock)
        model.monitor.feed.watch()
        await model.monitor.refresh()
        for _ in 0..<10 { await Task.yield() }
        #expect(traffic.connectionCalls > 0, "the panel's own numbers were read")
        #expect(traffic.destinationQueries.isEmpty && model.destinations.records.isEmpty)
        #expect(model.home.blockedLately(limit: 3).isEmpty && !model.home.headline.isEmpty)
    }

    @Test("a rule's program is looked for among the places also before a page has asked for them")
    func programsAreFoundAmongPlacesNotReadYet() async {
        let (model, _) = graphWithOnePlace(clock: ManualClock())
        #expect(model.destinations.records.isEmpty)
        #expect(await model.rulesScreen.seenPrograms() == ["/usr/bin/curl"])
    }
}
