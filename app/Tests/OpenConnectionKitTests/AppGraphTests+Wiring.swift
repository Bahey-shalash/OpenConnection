import AgentClient
import PolicyCore
import PolicyWire
import PortsTestSupport
@testable import OpenConnectionKit
import Foundation
import Testing

/// What each model learns from the others at launch, and the ticker's schedule.
extension AppGraphTests {
    private final class RecordingActivator: SystemExtensionActivating {
        var profileChanges: [String?] = []
        func state(of component: ActivationComponent) -> ActivationState { .notInstalled }
        func activate(_ component: ActivationComponent) async -> ActivationState { .active }
        func deactivate(_ component: ActivationComponent) async -> ActivationState { .notInstalled }
        func activeProfileDidChange(_ id: String?) { profileChanges.append(id) }
        func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String { "" }
    }

    /// Says what macOS lists, which changes without a word.
    private final class ListedParts: SystemExtensionActivating {
        var proxy = ActivationState.active
        private var seen = ActivationState.active
        func refreshState() async { seen = proxy }
        func state(of component: ActivationComponent) -> ActivationState { component == .dnsProxy ? seen : .active }
        func activate(_ component: ActivationComponent) async -> ActivationState { .active }
        func deactivate(_ component: ActivationComponent) async -> ActivationState { .notInstalled }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String { "" }
    }
    /// With the DNS proxy off since an hour, Home said "Partly Protected" and the sidebar and the Blocking page nothing, until someone opened System.
    @Test("a part that stops while the app runs is seen on every page, and so is its return")
    func stoppedPartIsSeenEverywhere() async throws {
        let parts = ListedParts()
        let graph = AppGraph.testing(activator: parts)
        graph.store.settings.dns.enabled = true
        let backend = FakeBackend()
        func say(proxyConnected: Bool) async {
            await backend.setVerification(
                FilterVerificationStatus(
                    enabled: false, reportsChecked: 0, mismatchCount: 0, recent: [], filterConnected: true, dnsProxyConnected: proxyConnected))
            await graph.store.mirror.refreshStatus()
        }
        await say(proxyConnected: true)
        await graph.store.attach(backend)
        await say(proxyConnected: true)
        #expect(graph.activation.allRun(protection: graph.controls.protection))

        parts.proxy = .turnedOff
        await say(proxyConnected: false)
        #expect(!graph.activation.allRun(protection: graph.controls.protection), "before macOS was asked too")
        await until("macOS is asked") { graph.activation.state(.dnsProxy) == .turnedOff }
        #expect(graph.home.explanation == ProtectionState.namesUnchecked.detail)
        parts.proxy = .unavailable("Another app's has taken its place.")
        await graph.activation.refreshFromSystem()
        #expect(graph.home.explanation == ProtectionState.namesUnchecked.detail + " Another app's has taken its place.")

        parts.proxy = .active
        await say(proxyConnected: true)
        await until("macOS is asked again") { graph.activation.state(.dnsProxy).isActive }
    }

    /// A filter that macOS lists as on and does not switch off while `refuses`.
    private final class StubbornFilter: SystemExtensionActivating {
        var refuses = true
        private var isOn = true
        func state(of component: ActivationComponent) -> ActivationState { isOn || component != .filterExtension ? .active : .turnedOff }
        func activate(_ component: ActivationComponent) async -> ActivationState { .active }
        func deactivate(_ component: ActivationComponent) async -> ActivationState {
            if refuses { return .failed("No permission.") }
            isOn = false
            return .turnedOff
        }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String { "" }
    }
    /// The app said "Your Mac is not protected" then and took the button away, while every connection was still blocked.
    @Test("when the filter cannot be switched off, the app goes on saying that everything is blocked, and says why")
    func filterThatCannotBeSwitchedOffStillBlocks() async {
        let filter = StubbornFilter()
        let graph = AppGraph.testing(activator: filter)
        graph.controls.operationMode = .silentDeny
        #expect(graph.controls.isHeldClosed)

        await graph.controls.letEverythingThrough()
        #expect(graph.controls.isHeldClosed && graph.activation.state(.filterExtension).isActive)
        #expect(graph.controls.notice?.contains("No permission.") == true)
        #expect(graph.history.said?.text == graph.controls.notice)

        filter.refuses = false
        await graph.controls.letEverythingThrough()
        #expect(!graph.controls.isHeldClosed && graph.controls.notice == nil)
    }

    private final class CountingUpdater: SoftwareUpdating, @unchecked Sendable {
        private let lock = NSLock()
        private var forced: [Bool] = []
        var checks: [Bool] { lock.withLock { forced } }
        var configurationProblem: String? { nil }
        func apply(channel: UpdateChannel, automatic: Bool, interval: TimeInterval) {}
        func check(force: Bool) async throws -> UpdateCheckOutcome {
            lock.withLock { forced.append(force) }
            return .notDue
        }
        func skip(version: String) {}
        func skippedVersions() -> [String] { [] }
        func clearSkipped() {}
        func install(_ offer: UpdateOffer) async throws -> String { "" }
        func rollback() throws -> String { "" }
    }

    @Test("each notification kind follows its setting")
    func eachNotificationKindFollowsItsSetting() {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        let enabled = model.alerts.context.notificationsEnabled
        #expect(enabled(.connectionAlert), "connection alerts have no switch")
        model.store.settings.notifications.alertTimeout = false
        #expect(!enabled(.alertTimeout))
        model.store.settings.notifications.profileSwitching = false
        #expect(!enabled(.profileSwitch))
        model.store.settings.notifications.listFailures = false
        #expect(!enabled(.subscription))
        model.store.settings.notifications.enableShowNotificationRules = false
        #expect(!enabled(.ruleNotification))
        #expect(enabled(.connectionAlert))
    }

    @Test("the alerts read the store for their rules and defaults")
    func alertsReadTheStoreForTheirRulesAndDefaults() throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        model.store.settings.alert.timeoutSeconds = 77
        #expect(model.alerts.context.settings().timeoutSeconds == 77)
        model.store.settings.advanced.markNewRulesUnapproved = true
        #expect(model.alerts.context.markNewRulesUnapproved())
        #expect(model.alerts.context.sessionUserID() == getuid(), "with no service the signed-in user is this process's")
        try model.store.addProfile(Profile(id: "p", name: "Work"))
        model.store.activeProfileID = "p"
        #expect(model.alerts.context.activeProfileID() == "p")
        _ = try #require(model.alerts.context.authoring).add(domainRule(.allow, "a.example.com", id: "from-alert"), approved: false)
        #expect(model.store.rule("from-alert") != nil)
        #expect(!model.store.metadata(for: "from-alert").approved)
    }

    @Test("a poll refreshes the alerts, the monitor and the configuration")
    func pollRefreshesAlertsTheMonitorAndTheConfiguration() async throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        let backend = FakeBackend()
        await backend.setPush(false)
        await model.store.attach(backend)
        let traffic = FakeTraffic()
        model.monitor.feed.trafficSource = traffic
        model.monitor.feed.watch()
        // Another question than the one the poll brings: asking the source as well would merge this one instead.
        model.router.setService(FakeSource([sampleRequest(host: "asked-again.example.org")]))
        await backend.setRule(domainRule(.allow, "other.example.com", id: "elsewhere"))
        let asked = sampleRequest()
        await model.service.onPoll?([asked])
        #expect(model.alerts.queue.pending.map(\.id) == [asked.id], "the poll's own questions are merged, and nobody asks a second time")
        #expect(traffic.connectionCalls == 1, "the poll refreshed the monitor")
        #expect(model.store.rule("elsewhere") != nil, "the poll saw the service's new revision")
    }

    @Test("a pushed prompt hint refreshes the alerts")
    func pushedPromptHintRefreshesTheAlerts() async {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        model.router.setService(FakeSource([sampleRequest()]))
        model.store.onPromptsChanged?()
        await until("the hint fetched the prompts") { !model.alerts.queue.pending.isEmpty }
    }

    @Test("an active profile change reaches the activation")
    func activeProfileChangeReachesActivation() async throws {
        let activator = RecordingActivator()
        let model = AppGraph.testing(activator: activator, notifier: RecordingNotifier())
        try model.store.addProfile(Profile(id: "p", name: "Work"))
        model.store.activeProfileID = "p"
        #expect(activator.profileChanges == ["p"])
    }

    @Test("an answered alert is recorded and a remote store polls")
    func answeredAlertIsRecordedAndARemoteStorePolls() async throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        let backend = FakeBackend()
        await backend.setPush(false)
        await model.store.attach(backend)
        model.router.setService(FakeSource([sampleRequest()]))
        await model.alerts.refresh()
        await backend.setRule(domainRule(.allow, "other.example.com", id: "elsewhere"))
        model.alerts.queue.choice.lifetime = .once
        await model.alerts.submit(.deny)
        #expect(model.alerts.queue.pending.isEmpty)
        await until("the answer started a poll") { model.store.rule("elsewhere") != nil }
    }

    @Test("the places are the service's list: a live connection adds none, and the list is read when it changes")
    func thePlacesAreTheServicesListNotLiveConnections() async throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        let traffic = FakeTraffic()
        let seen = Int64(model.store.now.timeIntervalSince1970)
        traffic.rows = [try FakeTraffic.row("c1", process: "/usr/bin/curl", host: "example.com", domain: "example.com", lastSeen: seen)]
        model.monitor.feed.trafficSource = traffic
        await model.monitor.refresh()
        #expect(model.destinations.records.isEmpty, "a live connection is not a place: the service's list is")
        traffic.destinationRows = [
            TrafficDestinationRow(
                process: "/usr/bin/curl", host: "example.com", firstSeen: seen, lastSeen: seen, connections: 1, allowed: 1, denied: 0, bytesIn: 1, bytesOut: 2)
        ]
        await model.destinations.refresh()
        #expect(model.destinations.records.map(\.destination) == ["example.com"])
    }

    @Test("history kept while the app was closed is read as soon as the service connects")
    func historyIsReadWhenTheServiceConnects() async throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        let configuration = try AgentServiceConfiguration(
            serviceName: "local.openconnection.test.no-such-service", peerPin: .developer(team: "ABCDE12345", bundleIdentifier: "test.no-such-service"),
            privileged: false)
        model.service.onClient?(try AgentClient(configuration: configuration))
        await until("the places are asked for when the service connects") { model.destinations.lastRefreshed != nil }
    }

    @Test("no places file is written while the app runs, not even by a round of its background work")
    func noPlacesFileIsWritten() async throws {
        let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let files = InMemoryFileSystem()
        let model = AppGraph.testing(
            notifier: RecordingNotifier(), destinationLogURL: URL(fileURLWithPath: "/oc-test/OpenConnection/destinations.csv"), clock: clock,
            fileSystem: files)
        let traffic = FakeTraffic()
        let seen = Int64(clock.now().timeIntervalSince1970)
        traffic.rows = [try FakeTraffic.row("c1", process: "/usr/bin/curl", host: "example.com", domain: "example.com", lastSeen: seen)]
        traffic.destinationRows = [
            TrafficDestinationRow(
                process: "/usr/bin/curl", host: "example.com", firstSeen: seen, lastSeen: seen, connections: 1, allowed: 1, denied: 0, bytesIn: 1, bytesOut: 2)
        ]
        model.monitor.feed.trafficSource = traffic
        await model.monitor.refresh()
        await model.destinations.refresh()
        model.lifecycle.start()
        for _ in 0..<35 {
            await clock.waitForSleepers()
            clock.advance(by: 30)
            await clock.waitForSleepers()
        }
        #expect(model.destinations.records.count == 1)
        #expect(
            !files.paths.contains { $0.hasSuffix("destinations.csv") || $0.hasSuffix("destinations.state.json") },
            "the list is the service's and lives in memory here")
    }

    @Test("verdicts use the simulated session when there is no service")
    func verdictsUseTheSimulatedSessionWithNoService() {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        #expect(model.verdicts.loginSessionID() == "sim-session")
    }

    @Test("the monitor preferences are the settings and drive the parts that follow them")
    func monitorPreferencesAreTheSettingsAndDrivePartsThatFollowThem() throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        model.monitor.range = .day
        #expect(model.store.settings.monitor.range == .day)
        model.store.settings.monitor.sort = .name
        #expect(model.monitor.sort == .name)
        #expect(!model.dns.includeOtherUsers())
        model.monitor.userScope = .all
        #expect(model.dns.includeOtherUsers())
        let list = try model.store.addGroup(name: "List", isBlocklist: true)
        var entry = domainRule(.deny, "ads.example.com", id: "entry")
        entry.groupID = list.id
        try model.store.add(entry)
        try model.store.add(domainRule(.deny, "b.example.com", id: "plain"))
        let listed = model.monitor.feed.listedRules()
        #expect(listed.counts == [list.id: 1] && listed.among(["entry", "plain"]) == ["entry"])
        let used = Date(timeIntervalSince1970: 1_800_000_000)
        model.monitor.feed.onRuleUse?(["plain": used])
        #expect(model.store.metadata(for: "plain").useCount == 1)
        #expect(model.store.metadata(for: "plain").lastUsedAt == used)
    }

    /// Alerts every second, the update check at 5 s and every 900 s.
    @Test("the background work keeps its schedule")
    func backgroundWorkKeepsItsSchedule() async throws {
        let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let files = InMemoryFileSystem()
        let log = URL(fileURLWithPath: "/oc-test/destinations.csv")
        let updater = CountingUpdater()
        let model = AppGraph.testing(updater: updater, notifier: RecordingNotifier(), destinationLogURL: log, clock: clock, fileSystem: files)
        model.store.settings.update.automaticChecks = true
        model.store.settings.alert.timeoutEnabled = true
        model.store.settings.alert.timeoutSeconds = 20
        model.alerts.enqueue(sampleRequest())
        let traffic = FakeTraffic()
        let seen = Int64(clock.now().timeIntervalSince1970)
        traffic.rows = [try FakeTraffic.row("c1", process: "/usr/bin/curl", host: "example.com", domain: "example.com", lastSeen: seen)]
        model.monitor.feed.trafficSource = traffic
        await model.monitor.refresh()
        model.lifecycle.start()
        // The housekeeping and the countdown both have to wait again, or the one that does not misses a second. The third is the time to start.
        func runTick(sleepers: Int = 3) async {
            await clock.waitForSleepers(sleepers)
            clock.advance(by: 1)
            await clock.waitForSleepers(sleepers)
        }
        for _ in 1...4 { await runTick() }
        #expect(model.alerts.countdown.remainingSeconds == 16, "the alert counts down every second")
        #expect(updater.checks == [], "no update check before five seconds")
        await runTick()
        #expect(updater.checks == [false], "the first check is a scheduled one at five seconds")
        model.alerts.dismissCurrent()
        clock.advance(by: 1)
        await until("nothing is counted down any more") { clock.sleeperCount == 2 }
        #expect(!files.exists(log), "the places are the service's: the housekeeping writes no places file")
        #expect(updater.checks.count == 1)
    }

    /// Pins R-30: the app looked for ended rules every 30 s, and showed one that long after its end.
    @Test("a quiet app wakes four times an hour, and a rule goes a second after its end, also when the end came during sleep", .timeLimit(.minutes(1)))
    func aQuietAppRests() async throws {
        let clock = ManualClock()
        let model = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        model.lifecycle.start()
        await clock.waitForSleepers(2)
        clock.advance(by: 5)
        clock.advance(by: QuickControls.startTime)
        await until("only the housekeeping waits") { clock.sleeperCount == 1 && model.controls.protection != .starting }
        #expect(await clock.passQuietly(3_600) == 4)

        func add(_ id: String, endsIn seconds: TimeInterval) throws {
            var rule = domainRule(.deny, "\(id).example.com", id: id)
            rule.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(seconds))
            try model.store.add(rule)
        }
        // The later rule is there first: the sooner one ends the wait for it.
        try add("later", endsIn: 90)
        try add("sooner", endsIn: 10)
        await clock.waitForNextWake(in: 11)
        clock.advance(by: 11)
        await until("the sooner rule is gone") { model.store.rule("sooner") == nil }
        #expect(model.store.rule("later") != nil)
        // The Mac sleeps past the end of the other: only the wall clock went on.
        await clock.waitForNextWake(in: 30)
        clock.advance(by: 30)
        await clock.waitForNextWake(in: 50)
        clock.setWallClock(to: clock.now().addingTimeInterval(3_600))
        await until("the later rule is gone") { model.store.rule("later") == nil }
    }

    @Test("a quiet app counts nothing: one waiting task, and a question brings the seconds back")
    func aQuietAppCountsNothing() async throws {
        let clock = ManualClock()
        let model = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        model.store.settings.alert.timeoutEnabled = true
        model.store.settings.alert.timeoutSeconds = 2
        model.lifecycle.start()
        await clock.waitForSleepers(2)
        clock.advance(by: QuickControls.startTime)
        await until("only the housekeeping waits") { clock.sleeperCount == 1 && model.controls.protection != .starting }
        model.alerts.enqueue(sampleRequest())
        await until("the countdown waits for its second") { clock.sleeperCount == 2 }
        clock.advance(by: 1)
        await until("one second is counted") { model.alerts.countdown.remainingSeconds == 1 }
        model.alerts.cancelCurrent(all: true)
        await until("the countdown waits once more") { clock.sleeperCount == 2 }
        clock.advance(by: 1)
        await until("nothing counts any more") { clock.sleeperCount == 1 }
    }

    @Test("the service is asked seldom while nothing shows live numbers")
    func serviceIsAskedSeldomWhileNothingShowsLiveNumbers() async throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        #expect(model.service.pollInterval() == 2, "without pushes the poll is the only source")
        await model.store.attach(FakeBackend())
        #expect(model.store.mirror.pushActive)
        #expect(model.service.pollInterval() == 30)
        model.monitor.feed.watch()
        #expect(model.service.pollInterval() == 2, "a view that shows live numbers")
        model.monitor.feed.unwatch()
        model.store.settings.controlCenter.numericRates = true
        #expect(model.service.pollInterval() == MonitorFeed.rateInterval, "the speed in the menu bar, of which the service has ten seconds at a time")
        model.store.settings.controlCenter.numericRates = false
        model.alerts.enqueue(sampleRequest())
        #expect(model.service.pollInterval() == 2, "an open question")
    }
}
