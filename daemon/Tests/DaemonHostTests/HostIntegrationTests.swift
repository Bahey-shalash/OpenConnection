import XCTest
import Clocks
import CryptoKit
import FileSystemPort
import Foundation
import HTTPTransport
import PolicyCore
import PortsTestSupport
import PolicyService
import ProcessIdentityBoundary
import SubscriptionUpdater
import TrafficStats
@testable import DaemonHost
import PolicyWire

// MARK: test seams (no real network, no real time)

/// The online lists' server for one host under test: a handler answers every request through the HTTP port, as the URLProtocol stub
/// did, so the transport's own limits (HTTPS only, redirect hops, body cap) apply exactly as in production.
final class StubNetwork: @unchecked Sendable {
    struct Reply {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
    }
    let transport = ScriptedHTTPTransport()
    private let lock = NSLock()
    private var handler: (@Sendable (HTTPRequest) -> Reply)?
    private var seen = 0

    init() {
        transport.respond { [unowned self] request in
            let handler = lock.withLock {
                seen += 1
                return self.handler
            }
            guard let reply = handler?(request) else { return .failure(.transport("cannot connect")) }
            return .response(status: reply.status, headers: reply.headers, body: reply.body)
        }
    }
    /// Replaces the handler and forgets the requests counted so far.
    func reset(_ handler: @escaping @Sendable (HTTPRequest) -> Reply) {
        lock.withLock {
            self.handler = handler
            seen = 0
        }
    }
    var requestCount: Int { lock.withLock { seen } }
}

extension HTTPRequest {
    func value(forHTTPHeaderField name: String) -> String? { headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value }
}

/// The test's clock: a `ManualClock` every loop and store of the host shares, with the spelling the tests use.
final class TestClock: Sendable {
    let manual = ManualClock()
    var now: Date { manual.now() }
    /// Moves the time forward (wall and elapsed) and wakes every loop whose deadline has passed.
    func advance(_ seconds: TimeInterval) { manual.advance(by: seconds) }
}

extension HostEnvironment {
    /// The five ports of a host under test: `clock`, the real file system (the tests work in real folders), `network`'s scripted
    /// transport, the live code-signing adapter (the tests admit their own process over real XPC) and an `admin` group of `admins`
    /// (the test's own user unless a test says otherwise). Every other seam is left to the host, as in production, unless a test sets it.
    static func testing(clock: TestClock = TestClock(), network: StubNetwork = StubNetwork(), admins: Set<UInt32> = [geteuid()]) -> HostEnvironment {
        HostEnvironment(
            clock: clock.manual, fileSystem: LiveFileSystem(), transport: network.transport, codeSigning: SecurityCodeSigning.shared,
            groupMembership: FixedGroupMembership.admins(admins))
    }
}

extension DaemonRuntime {
    /// How many loops of a started host sleep on its clock between their turns: the expiry ticker and, when switched on, the online-list
    /// and the geolocation schedules. The history checkpoint's loop went with the retired history store.
    nonisolated var sleepingLoops: Int { 1 + (subscriptions == nil ? 0 : 1) + (geoUpdates == nil ? 0 : 1) }
    /// Returns once every loop of the started host sleeps again, so whatever the last clock step woke has finished its turn.
    func settled(on clock: TestClock) async { await clock.manual.waitForSleepers(sleepingLoops) }
}

/// Lets a test await something a recorder receives (an XPC push) instead of polling for it: the recorder calls `notify()` after every
/// change, and each waiter's condition is checked then. XCTest's waiter bounds the wait, so a missing event fails instead of hanging.
final class EventSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [(condition: @Sendable () -> Bool, expectation: XCTestExpectation)] = []

    func notify() {
        let met = lock.withLock { () -> [XCTestExpectation] in
            var ready: [XCTestExpectation] = []
            waiters.removeAll { waiter in
                guard waiter.condition() else { return false }
                ready.append(waiter.expectation)
                return true
            }
            return ready
        }
        for expectation in met { expectation.fulfill() }
    }

    /// True once `condition` holds, false when it did not within `timeout` seconds.
    func wait(timeout: TimeInterval = 5, until condition: @escaping @Sendable () -> Bool) async -> Bool {
        let expectation = XCTestExpectation(description: "event")
        let met = lock.withLock { () -> Bool in
            if condition() { return true }
            waiters.append((condition, expectation))
            return false
        }
        if met { return true }
        return await XCTWaiter().fulfillment(of: [expectation], timeout: timeout) == .completed
    }
}

struct FixedKeychain: KeychainReadBackend {
    func read(_ request: KeychainReadRequest) throws -> Data { Data(repeating: 7, count: 32) }
}

final class HostIntegrationTests: XCTestCase, @unchecked Sendable {
    private func folder() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/daemon-integration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return url
    }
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
    private struct Fixture {
        var folder: URL
        var settings: DaemonSettings
        var runtime: DaemonRuntime
        var clock: TestClock
        var network: StubNetwork
        var keys: KeychainKeyProvider
    }
    private func fixture(rules: [Rule] = [], writers: [UInt32]? = nil, admins: Set<UInt32> = [geteuid()]) async throws -> Fixture {
        let folder = try folder()
        let opts = settings(folder, writers: writers)
        let provider = try keys(opts)
        let store = EncryptedConfigurationStore(url: URL(fileURLWithPath: opts.configurationPath), keys: provider)
        _ = try await store.save(Configuration(policy: Policy(rules: rules)), keyIdentifier: opts.keyIdentifier, expectedRevision: nil)
        let clock = TestClock()
        let network = StubNetwork()
        var environment = HostEnvironment.testing(clock: clock, network: network, admins: admins)
        environment.networkSource = FakePathSource()
        environment.wifiNames = NoWiFiNames()
        environment.generationCounter = InMemoryGenerationCounter()
        environment.originClassifier = FixedClientOrigin(.direct)
        let runtime = try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment)
        return Fixture(folder: folder, settings: opts, runtime: runtime, clock: clock, network: network, keys: provider)
    }
    private func overrideListeners() throws -> ListenerOverride {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        return ListenerOverride(agent: NSXPCListener.anonymous(), provider: NSXPCListener.anonymous(), agentPin: pin, providerPin: pin)
    }
    private func list(_ body: String, etag: String) -> StubNetwork.Reply {
        .init(status: 200, headers: ["Content-Type": "text/plain", "ETag": etag], body: Data(body.utf8))
    }
    private let subscription = SubscriptionConfig(
        id: "ads", url: "https://lists.example.com/ads.txt", kind: .blocklist, groupID: "ads-group", updateInterval: 3600)

    func testSubscriptionsRunOnTheirScheduleAndReachTheLivePolicyThroughTheConfigStore() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.folder) }
        let first = list("ads.example.com\ntrack.example.net\n", etag: "\"v1\"")
        f.network.reset { _ in first }
        let updater = try XCTUnwrap(f.runtime.subscriptionUpdater)
        let scheduler = try XCTUnwrap(f.runtime.subscriptions)
        try await updater.add(subscription)
        try await f.runtime.start(listeners: try overrideListeners())
        // Due immediately: the first pass downloads and applies, then every loop sleeps.
        await f.runtime.settled(on: f.clock)
        var passes = await scheduler.history.count
        XCTAssertEqual(passes, 1)
        var snapshot = await f.runtime.configuration.snapshot()
        XCTAssertEqual(snapshot.revision, 2)
        XCTAssertEqual(snapshot.configuration.policy.rules.filter { $0.groupID == "ads-group" }.count, 2)
        XCTAssertEqual(snapshot.configuration.policy.groups?.first { $0.id == "ads-group" }?.isBlocklist, true)
        // The live coordinator decides with the new rules; the saved file has them too.
        var flow = Flow(
            id: "f1", process: ProcessIdentity(path: "/usr/bin/curl"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1",
            remotePort: 443, verifiedHostnames: ["ads.example.com"], timestamp: f.clock.now)
        flow.loginSessionID = "s"
        guard case .decided(let decision) = try await f.runtime.policy.evaluate(flow, principal: AgentPrincipal(userID: 501, sessionID: "s")) else {
            return XCTFail("Blocklisted name should be decided")
        }
        XCTAssertEqual(decision.action, .deny)
        let saved = try await EncryptedConfigurationStore(url: URL(fileURLWithPath: f.settings.configurationPath), keys: f.keys).load()
        XCTAssertEqual(saved?.revision, 2)
        // The scheduler now sleeps until the subscription's next due time and does not poll before.
        XCTAssertEqual(f.network.requestCount, 1)
        // The person disables one entry. A later update with unchanged validators leaves everything alone (304).
        let disabledID = try XCTUnwrap(snapshot.configuration.policy.rules.first { $0.groupID == "ads-group" }?.id)
        _ = try await f.runtime.configuration.apply(
            ConfigurationChange(expectedRevision: 2, operations: [.setRuleEnabled(id: disabledID, enabled: false)]), as: .internal)
        f.network.reset { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")
            return .init(status: 304)
        }
        f.clock.advance(3599)
        await f.runtime.settled(on: f.clock)
        passes = await scheduler.history.count
        XCTAssertEqual(passes, 1, "nothing is due before the hour")
        XCTAssertEqual(f.network.requestCount, 0)
        f.clock.advance(2)
        await f.runtime.settled(on: f.clock)
        passes = await scheduler.history.count
        XCTAssertEqual(passes, 2, "the scheduler woke when the subscription came due")
        let notModified = await scheduler.history.last
        XCTAssertEqual(notModified?.outcome, .notModified)
        XCTAssertEqual(notModified?.applied, false)
        snapshot = await f.runtime.configuration.snapshot()
        XCTAssertEqual(snapshot.revision, 3, "a 304 does not write")
        // New content: one entry stays, one goes, one is new. The disabled flag survives for a kept entry.
        let newer = list("ads.example.com\ntrack.example.net\nnew.example.org\n", etag: "\"v2\"")
        f.network.reset { _ in newer }
        f.clock.advance(3601)
        await f.runtime.settled(on: f.clock)
        passes = await scheduler.history.count
        XCTAssertEqual(passes, 3)
        snapshot = await f.runtime.configuration.snapshot()
        XCTAssertEqual(snapshot.revision, 4)
        let group = snapshot.configuration.policy.rules.filter { $0.groupID == "ads-group" }
        XCTAssertEqual(group.count, 3)
        XCTAssertEqual(group.first { $0.id == disabledID }?.enabled, false)
        // A failing server keeps the last good rules and backs off.
        f.network.reset { _ in .init(status: 500) }
        f.clock.advance(3601)
        await f.runtime.settled(on: f.clock)
        passes = await scheduler.history.count
        XCTAssertEqual(passes, 4)
        let lastOutcome = await scheduler.history.last?.outcome
        guard case .failed? = lastOutcome else { return XCTFail("Expected a failure") }
        snapshot = await f.runtime.configuration.snapshot()
        XCTAssertEqual(snapshot.revision, 4)
        XCTAssertEqual(snapshot.configuration.policy.rules.filter { $0.groupID == "ads-group" }.count, 3)
        f.clock.advance(299)
        await f.runtime.settled(on: f.clock)
        passes = await scheduler.history.count
        XCTAssertEqual(passes, 4, "the back-off is not over yet")
        f.clock.advance(2)
        await f.runtime.settled(on: f.clock)
        passes = await scheduler.history.count
        XCTAssertEqual(passes, 5, "first failure waits the base back-off")
        try await f.runtime.stop()
        XCTAssertEqual(f.clock.manual.sleeperCount, 0, "stop cancels every sleep, the scheduler's too")
        let running = await scheduler.isRunning
        XCTAssertFalse(running)
    }

    func testUpdateThatCannotBeSavedIsKeptAndRetriedWithoutDownloadingAgain() async throws {
        let f = try await fixture()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.folder.path)
            try? FileManager.default.removeItem(at: f.folder)
        }
        let only = list("ads.example.com\n", etag: "\"v1\"")
        f.network.reset { _ in only }
        let updater = try XCTUnwrap(f.runtime.subscriptionUpdater)
        let scheduler = try XCTUnwrap(f.runtime.subscriptions)
        try await updater.add(subscription)
        // The configuration folder is read-only: the encrypted store cannot replace its file, so nothing is applied.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: f.folder.path)
        let runs = await scheduler.runDue()
        XCTAssertEqual(runs.count, 1)
        XCTAssertFalse(runs[0].applied)
        XCTAssertEqual(runs[0].applyError, ServiceReplyError.storageFailure.wire)
        var snapshot = await f.runtime.configuration.snapshot()
        XCTAssertEqual(snapshot.revision, 1, "a failed save changes neither memory nor disk")
        XCTAssertTrue(snapshot.configuration.policy.rules.isEmpty)
        // Storage works again: the next pass applies the kept download without another request.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.folder.path)
        let retried = await scheduler.runDue()
        XCTAssertEqual(retried.first?.applied, true)
        XCTAssertEqual(f.network.requestCount, 1)
        snapshot = await f.runtime.configuration.snapshot()
        XCTAssertEqual(snapshot.configuration.policy.rules.filter { $0.groupID == "ads-group" }.count, 1)
        XCTAssertEqual(snapshot.revision, 2)
    }

    /// SRP-SUB-03: the download is recorded as the live version only after the scheduler wrote its rules. While the write fails, the
    /// stored status is still "never updated" (so a restart fetches the list again), and the retry commits it.
    func testUpdateThatCannotBeSavedIsNotRecordedUntilItIsApplied() async throws {
        let f = try await fixture()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.folder.path)
            try? FileManager.default.removeItem(at: f.folder)
        }
        let only = list("ads.example.com\n", etag: "\"v1\"")
        f.network.reset { _ in only }
        let updater = try XCTUnwrap(f.runtime.subscriptionUpdater)
        let scheduler = try XCTUnwrap(f.runtime.subscriptions)
        try await updater.add(subscription)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: f.folder.path)
        let runs = await scheduler.runDue()
        XCTAssertFalse(runs[0].applied)
        var statuses = try await updater.statuses()
        var status = try XCTUnwrap(statuses.first)
        XCTAssertEqual(status.phase, .neverUpdated)
        XCTAssertEqual(status.ruleCount, 0)
        XCTAssertNil(status.lastSuccess)
        let due = try await updater.dueIDs()
        XCTAssertEqual(due, ["ads"], "still due, so the next pass or a restart fetches it again")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.folder.path)
        let retried = await scheduler.runDue()
        XCTAssertEqual(retried.first?.applied, true)
        statuses = try await updater.statuses()
        status = try XCTUnwrap(statuses.first)
        XCTAssertEqual(status.phase, .upToDate)
        XCTAssertEqual(status.ruleCount, 1)
        XCTAssertNotNil(status.lastSuccess)
    }

    func testPromptDeadlinesExpireFromTheRunningHostWithoutAnyRPC() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.folder) }
        try await f.runtime.start(listeners: try overrideListeners())
        var flow = Flow(
            id: "slow", process: ProcessIdentity(path: "/usr/bin/curl"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1",
            remotePort: 443, timestamp: f.clock.now)
        flow.loginSessionID = "s"
        guard case .pending = try await f.runtime.policy.evaluate(flow, principal: AgentPrincipal(userID: 501, sessionID: "s")) else {
            return XCTFail("Expected prompt")
        }
        await f.runtime.settled(on: f.clock)
        var pending = await f.runtime.policy.pendingCount
        XCTAssertEqual(pending, 1)
        f.clock.advance(31)
        await f.runtime.settled(on: f.clock)
        pending = await f.runtime.policy.pendingCount
        XCTAssertEqual(pending, 0, "the ticker expired the prompt with no RPC")
        // The expired prompt was a decision: the monitor statistics saw it (denied) after the tick settled them.
        let rows = try await f.runtime.traffic.connections(userID: 501, TrafficConnectionsQuery())
        XCTAssertEqual(rows.first?.outcome, .denied)
        try await f.runtime.stop()
        XCTAssertEqual(f.clock.manual.sleeperCount, 0)
    }

    /// Owner decision 2 through the host: with no `configurationWriterUserIDs` the members of `admin` are the writers; a list names
    /// them instead, whatever the group says.
    func testConfigurationOverRealXPCThroughTheHostAndWriterList() async throws {
        let me = geteuid()
        let cases: [(writers: [UInt32]?, admins: Set<UInt32>, allowed: Bool)] = [
            (nil, [me], true), (nil, [me &+ 1], false), ([me], [], true), ([me &+ 1], [me], false)
        ]
        for (writers, admins, allowed) in cases {
            let f = try await fixture(writers: writers, admins: admins)
            defer { try? FileManager.default.removeItem(at: f.folder) }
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
            let label = "writers \(String(describing: writers)), admins \(admins)"
            if allowed {
                let result = try WireCoding.decoder.decode(ConfigurationChangeResult.self, from: try reply.get())
                XCTAssertEqual(result.revision, 2, label)
                XCTAssertEqual(result.effectiveMode, .silentDeny, label)
            } else if case .failure(let refusal) = reply {
                XCTAssertEqual(refusal, .unauthorized, label)
            } else {
                XCTFail("a write that should be refused was applied: \(label)")
            }
            let status = await f.runtime.status()
            XCTAssertEqual(status.configurationRevision, allowed ? 2 : 1, label)
            try await f.runtime.stop()
        }
    }

    func testOptionalSettingsKeepOldFilesWorkingAndValidate() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = """
            {"providerTeam":"A1B2C3D4E5","providerBundleIdentifier":"local.openconnection.provider","agentTeam":"A1B2C3D4E5",\
            "agentBundleIdentifier":"local.openconnection.agent",
             "providerMachService":"local.openconnection.provider","agentMachService":"local.openconnection.agent",\
            "configurationPath":"\(folder.path)/c.enc","historyPath":"\(folder.path)/h.enc",
             "keychainAccount":"a","keyIdentifier":"k","historySaveIntervalSeconds":30}
            """
        let decoded = try JSONDecoder().decode(DaemonSettings.self, from: Data(old.utf8))
        try decoded.validate()
        XCTAssertEqual(decoded.resolvedSettingsPath, folder.path + "/c.enc.settings")
        XCTAssertEqual(decoded.resolvedTrafficStatsPath, folder.path + "/h.enc.traffic")
        XCTAssertEqual(decoded.resolvedSubscriptionsPath, folder.path + "/c.enc.subscriptions")
        XCTAssertEqual(decoded.resolvedExpiryInterval, 1)
        var s = settings(folder)
        XCTAssertNoThrow(try s.validate())
        s = DaemonSettings(
            providerTeam: s.providerTeam, providerBundleIdentifier: s.providerBundleIdentifier, agentTeam: s.agentTeam,
            agentBundleIdentifier: s.agentBundleIdentifier,
            providerMachService: s.providerMachService, agentMachService: s.agentMachService, configurationPath: s.configurationPath,
            historyPath: s.historyPath,
            keychainAccount: s.keychainAccount, keyIdentifier: s.keyIdentifier, settingsPath: s.historyPath)
        XCTAssertThrowsError(try s.validate(), "settings must not share a path with history")
        s = DaemonSettings(
            providerTeam: s.providerTeam, providerBundleIdentifier: s.providerBundleIdentifier, agentTeam: s.agentTeam,
            agentBundleIdentifier: s.agentBundleIdentifier,
            providerMachService: s.providerMachService, agentMachService: s.agentMachService, configurationPath: s.configurationPath,
            historyPath: s.historyPath,
            keychainAccount: s.keychainAccount, keyIdentifier: s.keyIdentifier, expiryIntervalSeconds: 0)
        XCTAssertThrowsError(try s.validate())
    }

    func testTrafficKeyIsSeparateFromHistoryAndConfigurationKeys() throws {
        let master = SymmetricKey(data: Data(repeating: 9, count: 32))
        let traffic = try TrafficKeyDerivation.derive(master: master, keyIdentifier: "v1")
        let history = try HistoryKeyDerivation.derive(master: master, keyIdentifier: "v1")
        func bytes(_ key: SymmetricKey) -> Data { key.withUnsafeBytes { Data($0) } }
        XCTAssertNotEqual(bytes(traffic), bytes(history))
        XCTAssertNotEqual(bytes(traffic), bytes(master))
        XCTAssertEqual(bytes(traffic), bytes(try TrafficKeyDerivation.derive(master: master, keyIdentifier: "v1")))
    }
}
