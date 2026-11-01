import AgentClient
import PolicyCore
import PolicyWire
import PortsTestSupport
import XCTest
@testable import OpenConnectionKit

/// What each model learns from the others at launch, and the ticker's schedule. Pinned before the wiring moved to the composition root.
@MainActor final class AppPartsWiringTests: XCTestCase {
    private final class RecordingActivator: SystemExtensionActivating {
        var profileChanges: [String?] = []
        func state(of component: ActivationComponent) -> ActivationState { .notInstalled }
        func activate(_ component: ActivationComponent) async -> ActivationState { .active }
        func deactivate(_ component: ActivationComponent) async -> ActivationState { .notInstalled }
        func activeProfileDidChange(_ id: String?) { profileChanges.append(id) }
        func uninstallAll() async -> String { "" }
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

    func testEachNotificationKindFollowsItsSetting() {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        let enabled = model.alerts.context.notificationsEnabled
        XCTAssertTrue(enabled(.connectionAlert), "connection alerts have no switch")
        model.store.settings.notifications.alertTimeout = false
        XCTAssertFalse(enabled(.alertTimeout))
        model.store.settings.notifications.profileSwitching = false
        XCTAssertFalse(enabled(.profileSwitch))
        model.store.settings.notifications.silentModeConnections = false
        XCTAssertFalse(enabled(.silentMode))
        model.store.settings.notifications.subscriptionUpdates = true
        XCTAssertTrue(enabled(.subscription))
        model.store.settings.notifications.enableShowNotificationRules = false
        XCTAssertFalse(enabled(.ruleNotification))
        XCTAssertTrue(enabled(.connectionAlert))
    }

    func testAlertsReadTheStoreForTheirRulesAndDefaults() throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        model.store.settings.alert.timeoutSeconds = 77
        XCTAssertEqual(model.alerts.context.settings().timeoutSeconds, 77)
        model.store.settings.advanced.markNewRulesUnapproved = true
        XCTAssertTrue(model.alerts.context.markNewRulesUnapproved())
        XCTAssertEqual(model.alerts.context.sessionUserID(), getuid(), "with no service the signed-in user is this process's")
        try model.store.addProfile(Profile(id: "p", name: "Work"))
        model.store.activeProfileID = "p"
        XCTAssertEqual(model.alerts.context.activeProfileID(), "p")
        _ = try XCTUnwrap(model.alerts.context.authoring).add(domainRule(.allow, "a.example.com", id: "from-alert"), approved: false)
        XCTAssertNotNil(model.store.rule("from-alert"))
        XCTAssertFalse(model.store.metadata(for: "from-alert").approved)
    }

    func testAPollRefreshesAlertsTheMonitorAndTheConfiguration() async throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        let backend = FakeBackend()
        await backend.setPush(false)
        await model.store.attach(backend)
        let traffic = FakeTraffic()
        model.monitor.feed.trafficSource = traffic
        model.monitor.feed.watch()
        await model.router.simulated.enqueue(sampleRequest())
        await backend.setRule(domainRule(.allow, "other.example.com", id: "elsewhere"))
        await model.service.onPoll?()
        XCTAssertEqual(model.alerts.queue.pending.count, 1, "the poll fetched the prompts")
        XCTAssertEqual(traffic.connectionCalls, 1, "the poll refreshed the monitor")
        XCTAssertNotNil(model.store.rule("elsewhere"), "the poll saw the service's new revision")
    }

    func testAPushedPromptHintRefreshesTheAlerts() async {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        await model.router.simulated.enqueue(sampleRequest())
        model.store.onPromptsChanged?()
        await until("the hint fetched the prompts") { !model.alerts.queue.pending.isEmpty }
    }

    func testAnActiveProfileChangeReachesActivationAndTheSimulation() async throws {
        let activator = RecordingActivator()
        let model = AppGraph.testing(activator: activator, notifier: RecordingNotifier())
        let before = model.simulation.notice
        try model.store.addProfile(Profile(id: "p", name: "Work"))
        model.store.activeProfileID = "p"
        XCTAssertEqual(activator.profileChanges, ["p"])
        XCTAssertNotEqual(model.simulation.notice, before, "the simulation evaluated its flows again")
        XCTAssertTrue(model.simulation.notice.hasPrefix("Evaluated"))
    }

    func testAnAnsweredAlertIsRecordedAndARemoteStorePolls() async throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        let backend = FakeBackend()
        await backend.setPush(false)
        await model.store.attach(backend)
        await model.router.simulated.enqueue(sampleRequest())
        await model.alerts.refresh()
        await backend.setRule(domainRule(.allow, "other.example.com", id: "elsewhere"))
        model.alerts.queue.choice.lifetime = .once
        await model.alerts.submit(.deny)
        XCTAssertTrue(model.alerts.queue.pending.isEmpty)
        XCTAssertTrue(model.simulation.notice.hasPrefix("Evaluated"), "the answer was recorded in the simulation")
        await until("the answer started a poll") { model.store.rule("elsewhere") != nil }
    }

    func testFetchedConnectionsReachTheDestinationLogOnlyWhileRecording() async throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        let traffic = FakeTraffic()
        let seen = Int64(model.store.now.timeIntervalSince1970)
        traffic.rows = [try FakeTraffic.row("c1", process: "/usr/bin/curl", host: "example.com", domain: "example.com", lastSeen: seen)]
        model.monitor.feed.trafficSource = traffic
        model.store.settings.monitor.recordDestinations = false
        await model.monitor.refresh()
        XCTAssertTrue(model.destinations.records.isEmpty)
        model.store.settings.monitor.recordDestinations = true
        await model.monitor.refresh()
        XCTAssertEqual(model.destinations.records.count, 1)
    }

    func testVerdictsUseTheSimulatedSessionWithNoService() {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        XCTAssertEqual(model.verdicts.loginSessionID(), "sim-session")
    }

    func testMonitorPreferencesAreTheSettingsAndDrivePartsThatFollowThem() throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        model.monitor.range = .day
        XCTAssertEqual(model.store.settings.monitor.range, .day)
        model.store.settings.monitor.sort = .name
        XCTAssertEqual(model.monitor.sort, .name)
        XCTAssertFalse(model.dns.includeOtherUsers())
        model.monitor.userScope = .all
        XCTAssertTrue(model.dns.includeOtherUsers())
        let list = try model.store.addGroup(name: "List", isBlocklist: true)
        var entry = domainRule(.deny, "ads.example.com", id: "entry")
        entry.groupID = list.id
        try model.store.add(entry)
        try model.store.add(domainRule(.deny, "b.example.com", id: "plain"))
        XCTAssertEqual(model.monitor.feed.blocklistRuleIDs(), ["entry"])
        let used = Date(timeIntervalSince1970: 1_800_000_000)
        model.monitor.feed.onRuleUse?(["plain": used])
        XCTAssertEqual(model.store.metadata(for: "plain").useCount, 1)
        XCTAssertEqual(model.store.metadata(for: "plain").lastUsedAt, used)
    }

    func testAClientReachesEveryConsumerAndLosingItClearsThem() async throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        let configuration = try AgentServiceConfiguration(
            serviceName: "local.openconnection.test.no-such-service", peerPin: .developer(team: "ABCDE12345", bundleIdentifier: "test.no-such-service"),
            privileged: false)
        let client = try AgentClient(configuration: configuration)
        model.service.onClient?(client)
        XCTAssertNotNil(model.monitor.feed.trafficSource)
        XCTAssertNotNil(model.monitor.geo.source)
        XCTAssertNotNil(model.dns.source)
        await until("the failed attach reported and the simulation refreshed") {
            model.store.syncMessage != nil && model.simulation.notice.hasPrefix("Evaluated")
        }
        XCTAssertFalse(model.store.isRemote, "a service that cannot be read leaves the local configuration in place")
        model.service.onClient?(nil)
        XCTAssertNil(model.monitor.feed.trafficSource)
        XCTAssertNil(model.monitor.geo.source)
        XCTAssertNil(model.dns.source)
        client.disconnect()
    }

    /// Alerts every second, the update check at 5 s (and every 900 s), destinations saved every 10 s, expired rules removed every 30 s.
    func testTheTickerKeepsItsSchedule() async throws {
        let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let files = InMemoryFileSystem()
        let log = URL(fileURLWithPath: "/oc-test/destinations.csv")
        let updater = CountingUpdater()
        let model = AppGraph.testing(updater: updater, notifier: RecordingNotifier(), destinationLogURL: log, clock: clock, fileSystem: files)
        model.store.settings.update.automaticChecks = true
        model.store.settings.alert.timeoutEnabled = true
        model.store.settings.alert.timeoutSeconds = 100
        model.alerts.enqueue(sampleRequest())
        var timed = domainRule(.deny, "timed.example.com", id: "timed")
        timed.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(1))
        try model.store.add(timed)
        let traffic = FakeTraffic()
        let seen = Int64(clock.now().timeIntervalSince1970)
        traffic.rows = [try FakeTraffic.row("c1", process: "/usr/bin/curl", host: "example.com", domain: "example.com", lastSeen: seen)]
        model.monitor.feed.trafficSource = traffic
        await model.monitor.refresh()
        model.lifecycle.start()
        func runTick() async {
            await clock.waitForSleepers()
            clock.advance(by: 1)
            await clock.waitForSleepers()
        }
        for _ in 1...4 { await runTick() }
        XCTAssertEqual(model.alerts.countdown.remainingSeconds, 96, "the alert counts down every second")
        XCTAssertEqual(updater.checks, [], "no update check before five seconds")
        await runTick()
        XCTAssertEqual(updater.checks, [false], "the first check is a scheduled one at five seconds")
        for _ in 6...9 { await runTick() }
        XCTAssertFalse(files.exists(log), "destinations are not saved before ten seconds")
        await runTick()
        XCTAssertTrue(files.exists(log), "destinations are saved at ten seconds")
        for _ in 11...29 { await runTick() }
        XCTAssertNotNil(model.store.rule("timed"), "expired rules stay until thirty seconds")
        await runTick()
        XCTAssertNil(model.store.rule("timed"), "expired rules go at thirty seconds")
        XCTAssertEqual(updater.checks.count, 1)
    }
}
