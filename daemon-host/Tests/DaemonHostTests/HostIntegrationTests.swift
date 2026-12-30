import Clocks
import CryptoKit
import FileSystemPort
import Foundation
import HTTPTransport
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import SubscriptionUpdater
import Testing
import TrafficStats

@testable import DaemonHost

/// The host's schedulers, stores and XPC calls against the real file system and real code signing: the online lists on their
/// schedule, a save that fails and is retried, prompt deadlines, and who may write the configuration. Time is a `ManualClock`.
@Suite(.tags(.integration))
struct HostIntegrationTests {
    private let scratch = ScratchFolder("daemon-integration")

    private func settings(_ folder: URL, writers: [UInt32]? = nil) -> DaemonSettings {
        DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.provider", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.agent",
            providerMachService: "local.openconnection.provider", agentMachService: "local.openconnection.agent",
            configurationPath: folder.appendingPathComponent("configuration.enc").path, historyPath: folder.appendingPathComponent("history.enc").path,
            keychainAccount: "master-v1", keyIdentifier: "configuration-v1", configurationWriterUserIDs: writers)
    }
    private func keys(_ settings: DaemonSettings) throws -> KeychainKeyProvider {
        try KeychainKeyProvider(account: settings.keychainAccount, keyIdentifier: settings.keyIdentifier, backend: FixedKeychain())
    }
    struct Fixture {
        var folder: URL
        var settings: DaemonSettings
        var runtime: DaemonRuntime
        var clock: TestClock
        var network: StubNetwork
        var keys: KeychainKeyProvider
    }
    func fixture(rules: [Rule] = [], writers: [UInt32]? = nil, admins: Set<UInt32> = [geteuid()]) async throws -> Fixture {
        let folder = try scratch.privateDirectory()
        let opts = settings(folder, writers: writers)
        let provider = try keys(opts)
        let store = EncryptedConfigurationStore(url: URL(fileURLWithPath: opts.configurationPath), keys: provider)
        _ = try await store.save(Configuration(policy: Policy(rules: rules)), keyIdentifier: opts.keyIdentifier, expectedRevision: nil)
        let clock = TestClock()
        let network = StubNetwork()
        let environment = HostEnvironment.quiet(clock: clock, network: network, admins: admins)
        let runtime = try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment)
        return Fixture(folder: folder, settings: opts, runtime: runtime, clock: clock, network: network, keys: provider)
    }
    private func overrideListeners() throws -> ListenerOverride {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(#require(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        return ListenerOverride(agent: NSXPCListener.anonymous(), provider: NSXPCListener.anonymous(), agentPin: pin, providerPin: pin)
    }
    func list(_ body: String, etag: String) -> StubNetwork.Reply {
        .init(status: 200, headers: ["Content-Type": "text/plain", "ETag": etag], body: Data(body.utf8))
    }
    let subscription = SubscriptionConfig(
        id: "ads", url: "https://lists.example.com/ads.txt", kind: .blocklist, groupID: "ads-group", updateInterval: 3600)

    @Test("lists run on their schedule and reach the live policy through the configuration store")
    func listsRunOnTheirScheduleAndReachTheLivePolicyThroughTheConfigurationStore() async throws {
        let f = try await fixture()
        let first = list("ads.example.com\ntrack.example.net\n", etag: "\"v1\"")
        f.network.reset { _ in first }
        let updater = try #require(f.runtime.subscriptionUpdater)
        let scheduler = try #require(f.runtime.subscriptions)
        try await updater.add(subscription)
        try await f.runtime.start(listeners: try overrideListeners())
        // Due immediately: the first pass downloads and applies, then every loop sleeps.
        await f.runtime.settled(on: f.clock)
        var passes = await scheduler.history.count
        #expect(passes == 1)
        var snapshot = await f.runtime.configuration.snapshot()
        #expect(snapshot.revision == 2)
        #expect(snapshot.configuration.policy.rules.filter { $0.groupID == "ads-group" }.count == 2)
        #expect(snapshot.configuration.policy.groups?.first { $0.id == "ads-group" }?.isBlocklist == true)
        // The live coordinator decides with the new rules; the saved file has them too.
        var flow = Flow(
            id: "f1", process: ProcessIdentity(path: "/usr/bin/curl"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1",
            remotePort: 443, verifiedHostnames: ["ads.example.com"], timestamp: f.clock.now)
        flow.loginSessionID = "s"
        guard case .decided(let decision) = try await f.runtime.policy.evaluate(flow, principal: AgentPrincipal(userID: 501, sessionID: "s")) else {
            Issue.record("Blocklisted name should be decided")
            return
        }
        #expect(decision.action == .deny)
        let saved = try await EncryptedConfigurationStore(url: URL(fileURLWithPath: f.settings.configurationPath), keys: f.keys).load()
        #expect(saved?.revision == 2)
        // The scheduler now sleeps until the subscription's next due time and does not poll before.
        #expect(f.network.requestCount == 1)
        // The person disables one entry. A later update with unchanged validators leaves everything alone (304).
        let disabledID = try #require(snapshot.configuration.policy.rules.first { $0.groupID == "ads-group" }?.id)
        _ = try await f.runtime.configuration.apply(
            ConfigurationChange(expectedRevision: 2, operations: [.setRuleEnabled(id: disabledID, enabled: false)]), as: .internal)
        f.network.reset { request in
            #expect(request.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"")
            return .init(status: 304)
        }
        f.clock.advance(3599)
        await f.runtime.settled(on: f.clock)
        passes = await scheduler.history.count
        #expect(passes == 1, "nothing is due before the hour")
        #expect(f.network.requestCount == 0)
        f.clock.advance(2)
        await f.runtime.settled(on: f.clock)
        passes = await scheduler.history.count
        #expect(passes == 2, "the scheduler woke when the subscription came due")
        let notModified = await scheduler.history.last
        #expect(notModified?.outcome == .notModified)
        #expect(notModified?.applied == false)
        snapshot = await f.runtime.configuration.snapshot()
        #expect(snapshot.revision == 3, "a 304 does not write")
        // New content: one entry stays, one goes, one is new. The disabled flag survives for a kept entry.
        let newer = list("ads.example.com\ntrack.example.net\nnew.example.org\n", etag: "\"v2\"")
        f.network.reset { _ in newer }
        f.clock.advance(3601)
        await f.runtime.settled(on: f.clock)
        passes = await scheduler.history.count
        #expect(passes == 3)
        snapshot = await f.runtime.configuration.snapshot()
        #expect(snapshot.revision == 4)
        let group = snapshot.configuration.policy.rules.filter { $0.groupID == "ads-group" }
        #expect(group.count == 3)
        #expect(group.first { $0.id == disabledID }?.enabled == false)
        // A failing server keeps the last good rules and backs off.
        f.network.reset { _ in .init(status: 500) }
        f.clock.advance(3601)
        await f.runtime.settled(on: f.clock)
        passes = await scheduler.history.count
        #expect(passes == 4)
        let lastOutcome = await scheduler.history.last?.outcome
        guard case .failed? = lastOutcome else {
            Issue.record("Expected a failure")
            return
        }
        snapshot = await f.runtime.configuration.snapshot()
        #expect(snapshot.revision == 4)
        #expect(snapshot.configuration.policy.rules.filter { $0.groupID == "ads-group" }.count == 3)
        f.clock.advance(299)
        await f.runtime.settled(on: f.clock)
        passes = await scheduler.history.count
        #expect(passes == 4, "the back-off is not over yet")
        f.clock.advance(2)
        await f.runtime.settled(on: f.clock)
        passes = await scheduler.history.count
        #expect(passes == 5, "first failure waits the base back-off")
        try await f.runtime.stop()
        #expect(f.clock.manual.sleeperCount == 0, "stop cancels every sleep, the scheduler's too")
        let running = await scheduler.isRunning
        #expect(!running)
    }

    @Test("an update that cannot be saved is kept and retried without downloading again")
    func updateThatCannotBeSavedIsKeptAndRetriedWithoutDownloadingAgain() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.folder.path) }
        let only = list("ads.example.com\n", etag: "\"v1\"")
        f.network.reset { _ in only }
        let updater = try #require(f.runtime.subscriptionUpdater)
        let scheduler = try #require(f.runtime.subscriptions)
        try await updater.add(subscription)
        // The configuration folder is read-only: the encrypted store cannot replace its file, so nothing is applied.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: f.folder.path)
        let runs = await scheduler.runDue()
        #expect(runs.count == 1)
        #expect(!(runs[0].applied))
        #expect(runs[0].applyError == ServiceReplyError.storageFailure.wire)
        var snapshot = await f.runtime.configuration.snapshot()
        #expect(snapshot.revision == 1, "a failed save changes neither memory nor disk")
        #expect(snapshot.configuration.policy.rules.isEmpty)
        // Still failing: the list is due as before, but its download is kept and not made again.
        let again = await scheduler.runDue()
        #expect(again.map(\.applied) == [false])
        #expect(f.network.requestCount == 1)
        // Storage works again: the next pass applies the kept download without another request.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.folder.path)
        let retried = await scheduler.runDue()
        #expect(retried.first?.applied == true)
        #expect(f.network.requestCount == 1)
        snapshot = await f.runtime.configuration.snapshot()
        #expect(snapshot.configuration.policy.rules.filter { $0.groupID == "ads-group" }.count == 1)
        #expect(snapshot.revision == 2)
    }

    @Test("an update that cannot be saved is not recorded until it is applied")
    func updateThatCannotBeSavedIsNotRecordedUntilItIsApplied() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.folder.path) }
        let only = list("ads.example.com\n", etag: "\"v1\"")
        f.network.reset { _ in only }
        let updater = try #require(f.runtime.subscriptionUpdater)
        let scheduler = try #require(f.runtime.subscriptions)
        try await updater.add(subscription)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: f.folder.path)
        let runs = await scheduler.runDue()
        #expect(!(runs[0].applied))
        var statuses = try await updater.statuses()
        var status = try #require(statuses.first)
        #expect(status.phase == .failing, "the failure shows on the list")
        #expect(status.ruleCount == 0)
        #expect(status.lastSuccess == nil)
        #expect(status.nextDue == f.clock.now.addingTimeInterval(5), "scheduled, so the next pass or a restart fetches it again")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.folder.path)
        let retried = await scheduler.runDue()
        #expect(retried.first?.applied == true)
        statuses = try await updater.statuses()
        status = try #require(statuses.first)
        #expect(status.phase == .upToDate)
        #expect(status.ruleCount == 1)
        #expect(status.lastSuccess != nil)
    }

    /// Pins R-30: a quiet host woke once a second for its tick, twice a minute to look at its program and once a minute per schedule.
    @Test("with nothing going on the whole host wakes less than once a minute", .timeLimit(.minutes(1)))
    func aQuietHostRests() async throws {
        let f = try await fixture()
        try await f.runtime.start(listeners: try overrideListeners())
        await f.runtime.settled(on: f.clock)
        #expect(await f.clock.manual.passQuietly(3_600) == 12, "the tick's safety look; the clean-up of ended rules falls on every other one")
        try await f.runtime.stop()
    }

    /// The old clean-up counted uptime, which stands still while the Mac sleeps, so a rule that ended overnight stayed listed for another
    /// ten minutes. It counts for nothing from the moment it ends either way.
    @Test("a rule that ended while the Mac slept is deleted right after waking", .timeLimit(.minutes(1)))
    func aRuleThatEndedDuringSleepIsDeletedAfterWaking() async throws {
        let end = TestClock().now.addingTimeInterval(3_600)
        var timed = Rule(id: "timed", action: .allow, destination: Destination(.any))
        timed.lifetime = Lifetime(.untilDate, deadline: end)
        let f = try await fixture(rules: [timed])
        try await f.runtime.start(listeners: try overrideListeners())
        await f.runtime.settled(on: f.clock)
        #expect(await f.runtime.configuration.currentPolicy().rules.map(\.id) == ["timed"])
        // Asleep: the wall clock moves on and uptime does not.
        f.clock.manual.setWallClock(to: end.addingTimeInterval(1))
        await f.runtime.settled(on: f.clock)
        #expect(await f.runtime.configuration.currentPolicy().rules.isEmpty)
        try await f.runtime.stop()
    }

    @Test("prompt deadlines expire from the running host without any RPC")
    func promptDeadlinesExpireFromTheRunningHostWithoutAnyRPC() async throws {
        let f = try await fixture()
        try await f.runtime.start(listeners: try overrideListeners())
        var flow = Flow(
            id: "slow", process: ProcessIdentity(path: "/usr/bin/curl"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1",
            remotePort: 443, timestamp: f.clock.now)
        flow.loginSessionID = "s"
        guard case .pending = try await f.runtime.policy.evaluate(flow, principal: AgentPrincipal(userID: 501, sessionID: "s")) else {
            Issue.record("Expected prompt")
            return
        }
        // The question ends the rest of the tick, which now comes every second.
        await f.clock.manual.waitForNextWake(in: 1)
        var pending = await f.runtime.policy.pendingCount
        #expect(pending == 1)
        f.clock.advance(1)
        await f.runtime.settled(on: f.clock)
        #expect(f.clock.manual.secondsUntilNextWake == 1, "the question still waits")
        f.clock.advance(30)
        await f.runtime.settled(on: f.clock)
        pending = await f.runtime.policy.pendingCount
        #expect(pending == 0, "the ticker expired the prompt with no RPC")
        // The expired prompt was a decision: the monitor statistics saw it (denied) after the tick settled them.
        let rows = try await f.runtime.traffic.connections(userID: 501, TrafficConnectionsQuery())
        #expect(rows.first?.outcome == .denied)
        try await f.runtime.stop()
        #expect(f.clock.manual.sleeperCount == 0)
    }

    /// Offsets from the test's own user ID, so a row reads the same whoever runs the tests.
    private struct WriterRow: Sendable, CustomTestStringConvertible {
        var writers: [UInt32]?
        var admins: Set<UInt32>
        var allowed: Bool
        var testDescription: String { "writers \(String(describing: writers)), admins \(admins)" }
    }

    private static let writerRows: [WriterRow] = [
        WriterRow(writers: nil, admins: [0], allowed: true), WriterRow(writers: nil, admins: [1], allowed: false),
        WriterRow(writers: [0], admins: [], allowed: true), WriterRow(writers: [1], admins: [0], allowed: false)
    ]

    /// Owner decision 2 through the host: with no `configurationWriterUserIDs` the members of `admin` are the writers; a list names
    /// them instead, whatever the group says.
    @Test("configuration over real XPC is written by the admin group or by the writer list", arguments: writerRows)
    private func configurationOverRealXPCIsWrittenByTheAdminGroupOrByTheWriterList(row: WriterRow) async throws {
        let me = geteuid()
        let writers = row.writers.map { $0.map { me &+ $0 } }
        let admins = Set(row.admins.map { me &+ $0 })
        let allowed = row.allowed
        let f = try await fixture(writers: writers, admins: admins)
        let listeners = try overrideListeners()
        try await f.runtime.start(listeners: listeners)
        let connection = NSXPCConnection(listenerEndpoint: listeners.agent.endpoint)
        connection.setCodeSigningRequirement(listeners.agentPin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let body = try WireCoding.encoder.encode(ConfigurationChange(expectedRevision: 1, operations: [.setOperationMode(.silentDeny)]))
        let reply: Result<Data, ServiceReplyError> = try await withCheckedThrowingContinuation { continuation in
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ continuation.resume(throwing: $0) }) as? AgentRPC else {
                return continuation.resume(throwing: ServiceReplyError.unavailable)
            }
            proxy.updateConfiguration(payload: body) { data, error in
                continuation.resume(returning: data.map { .success($0) } ?? .failure(ServiceReplyError(wire: error ?? "none")))
            }
        }
        let label = row.testDescription
        if allowed {
            let result = try WireCoding.decoder.decode(ConfigurationChangeResult.self, from: try reply.get())
            #expect(result.revision == 2, "\(label)")
            #expect(result.effectiveMode == .silentDeny, "\(label)")
        } else if case .failure(let refusal) = reply {
            #expect(refusal == .unauthorized, "\(label)")
        } else {
            Issue.record("a write that should be refused was applied: \(label)")
        }
        let status = await f.runtime.status()
        #expect(status.configurationRevision == (allowed ? 2 : 1), "\(label)")
        try await f.runtime.stop()
    }
}
