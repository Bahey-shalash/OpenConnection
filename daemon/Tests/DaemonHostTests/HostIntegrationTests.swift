import XCTest
import Foundation
import CryptoKit
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
import SubscriptionUpdater
import TrafficStats
@testable import DaemonHost

// MARK: test seams (no real network, no real time)

final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
    }
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> Reply)?
    nonisolated(unsafe) static var seen: [URLRequest] = []
    static let lock = NSLock()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.seen.append(request)
        let h = Self.handler
        Self.lock.unlock()
        guard let reply = h?(request), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: reply.body) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    static func reset(_ h: @escaping @Sendable (URLRequest) -> Reply) {
        lock.lock()
        handler = h
        seen = []
        lock.unlock()
    }
    static var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return seen.count
    }
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return time
    }
    func advance(_ seconds: TimeInterval) {
        lock.lock()
        time = time.addingTimeInterval(seconds)
        lock.unlock()
    }
}

actor ManualTimer: ServiceTimer {
    private struct Sleeper {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }
    private var sleepers: [Sleeper] = []
    private(set) var deadlines: [Date] = []
    func sleep(until deadline: Date) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                deadlines.append(deadline)
                sleepers.append(Sleeper(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }
    private func cancel(_ id: UUID) {
        guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return }
        sleepers.remove(at: index).continuation.resume(throwing: CancellationError())
    }
    var sleeping: Int { sleepers.count }
    func fire() {
        let all = sleepers
        sleepers.removeAll()
        for sleeper in all { sleeper.continuation.resume() }
    }
}

func waitUntil(_ timeout: TimeInterval = 5, _ condition: @escaping () async -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !(await condition()) {
        if Date() > end { return false }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    return true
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
        var expiryTimer: ManualTimer
        var subscriptionTimer: ManualTimer
        var keys: KeychainKeyProvider
    }
    private func fixture(rules: [Rule] = []) async throws -> Fixture {
        let folder = try folder()
        let opts = settings(folder)
        let provider = try keys(opts)
        let store = EncryptedConfigurationStore(url: URL(fileURLWithPath: opts.configurationPath), keys: provider)
        _ = try await store.save(Configuration(policy: Policy(rules: rules)), keyIdentifier: opts.keyIdentifier, expectedRevision: nil)
        let clock = TestClock()
        let expiry = ManualTimer()
        let subs = ManualTimer()
        let fetcher = HTTPSFetcher(protocolClasses: [StubProtocol.self])
        let runtime = try await DaemonRuntime.prepare(
            settings: opts, keys: provider,
            environment: HostEnvironment(
                clock: { clock.now }, timer: expiry, subscriptionTimer: subs, fetcher: fetcher, networkSource: FakePathSource(), wifiNames: NoWiFiNames(),
                generationCounter: InMemoryGenerationCounter(), originClassifier: FixedClientOrigin(.direct)))
        return Fixture(folder: folder, settings: opts, runtime: runtime, clock: clock, expiryTimer: expiry, subscriptionTimer: subs, keys: provider)
    }
    private func overrideListeners() throws -> ListenerOverride {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        return ListenerOverride(agent: NSXPCListener.anonymous(), provider: NSXPCListener.anonymous(), agentPin: pin, providerPin: pin)
    }
    private func list(_ body: String, etag: String) -> StubProtocol.Reply {
        .init(status: 200, headers: ["Content-Type": "text/plain", "ETag": etag], body: Data(body.utf8))
    }
    private let subscription = SubscriptionConfig(
        id: "ads", url: "https://lists.example.com/ads.txt", kind: .blocklist, groupID: "ads-group", updateInterval: 3600)

    func testSubscriptionsRunOnTheirScheduleAndReachTheLivePolicyThroughTheConfigStore() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.folder) }
        StubProtocol.reset { _ in self.list("ads.example.com\ntrack.example.net\n", etag: "\"v1\"") }
        let updater = try XCTUnwrap(f.runtime.subscriptionUpdater)
        let scheduler = try XCTUnwrap(f.runtime.subscriptions)
        try await updater.add(subscription)
        try await f.runtime.start(listeners: try overrideListeners())
        // Due immediately: the first pass downloads and applies.
        let first = await waitUntil { await scheduler.history.count >= 1 }
        XCTAssertTrue(first)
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
        let waiting = await waitUntil { await f.subscriptionTimer.sleeping == 1 }
        XCTAssertTrue(waiting)
        let wake = await f.subscriptionTimer.deadlines.last
        XCTAssertEqual(wake, f.clock.now.addingTimeInterval(3600))
        XCTAssertEqual(StubProtocol.requestCount, 1)
        // The person disables one entry. A later update with unchanged validators leaves everything alone (304).
        let disabledID = try XCTUnwrap(snapshot.configuration.policy.rules.first { $0.groupID == "ads-group" }?.id)
        _ = try await f.runtime.configuration.apply(ConfigurationChange(expectedRevision: 2, operations: [.setRuleEnabled(id: disabledID, enabled: false)]))
        StubProtocol.reset { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")
            return .init(status: 304)
        }
        f.clock.advance(3601)
        await f.subscriptionTimer.fire()
        let second = await waitUntil { await scheduler.history.count >= 2 }
        XCTAssertTrue(second)
        let notModified = await scheduler.history.last
        XCTAssertEqual(notModified?.outcome, .notModified)
        XCTAssertEqual(notModified?.applied, false)
        snapshot = await f.runtime.configuration.snapshot()
        XCTAssertEqual(snapshot.revision, 3, "a 304 does not write")
        // New content: one entry stays, one goes, one is new. The disabled flag survives for a kept entry.
        StubProtocol.reset { _ in self.list("ads.example.com\ntrack.example.net\nnew.example.org\n", etag: "\"v2\"") }
        let gotSleeper = await waitUntil { await f.subscriptionTimer.sleeping == 1 }
        XCTAssertTrue(gotSleeper)
        f.clock.advance(3601)
        await f.subscriptionTimer.fire()
        let third = await waitUntil { await scheduler.history.count >= 3 }
        XCTAssertTrue(third)
        snapshot = await f.runtime.configuration.snapshot()
        XCTAssertEqual(snapshot.revision, 4)
        let group = snapshot.configuration.policy.rules.filter { $0.groupID == "ads-group" }
        XCTAssertEqual(group.count, 3)
        XCTAssertEqual(group.first { $0.id == disabledID }?.enabled, false)
        // A failing server keeps the last good rules and backs off.
        StubProtocol.reset { _ in .init(status: 500) }
        let again = await waitUntil { await f.subscriptionTimer.sleeping == 1 }
        XCTAssertTrue(again)
        f.clock.advance(3601)
        await f.subscriptionTimer.fire()
        let fourth = await waitUntil { await scheduler.history.count >= 4 }
        XCTAssertTrue(fourth)
        let lastOutcome = await scheduler.history.last?.outcome
        guard case .failed? = lastOutcome else { return XCTFail("Expected a failure") }
        snapshot = await f.runtime.configuration.snapshot()
        XCTAssertEqual(snapshot.revision, 4)
        XCTAssertEqual(snapshot.configuration.policy.rules.filter { $0.groupID == "ads-group" }.count, 3)
        let backoff = await waitUntil { await f.subscriptionTimer.sleeping == 1 }
        XCTAssertTrue(backoff)
        let retry = await f.subscriptionTimer.deadlines.last
        XCTAssertEqual(retry, f.clock.now.addingTimeInterval(300), "first failure waits the base back-off")
        try await f.runtime.stop()
        let slept = await f.subscriptionTimer.sleeping
        XCTAssertEqual(slept, 0, "stop cancels the scheduler's sleep")
        let running = await scheduler.isRunning
        XCTAssertFalse(running)
    }

    func testUpdateThatCannotBeSavedIsKeptAndRetriedWithoutDownloadingAgain() async throws {
        let f = try await fixture()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.folder.path)
            try? FileManager.default.removeItem(at: f.folder)
        }
        StubProtocol.reset { _ in self.list("ads.example.com\n", etag: "\"v1\"") }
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
        XCTAssertEqual(StubProtocol.requestCount, 1)
        snapshot = await f.runtime.configuration.snapshot()
        XCTAssertEqual(snapshot.configuration.policy.rules.filter { $0.groupID == "ads-group" }.count, 1)
        XCTAssertEqual(snapshot.revision, 2)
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
        let sleeping = await waitUntil { await f.expiryTimer.sleeping == 1 }
        XCTAssertTrue(sleeping)
        f.clock.advance(31)
        await f.expiryTimer.fire()
        let expired = await waitUntil { await f.runtime.policy.pendingCount == 0 }
        XCTAssertTrue(expired)
        // The expired prompt was a decision: the monitor statistics saw it (denied) after the tick settled them.
        let rows = try await f.runtime.traffic.connections(userID: 501, TrafficConnectionsQuery())
        XCTAssertEqual(rows.first?.outcome, "denied")
        try await f.runtime.stop()
        let leftover = await f.expiryTimer.sleeping
        XCTAssertEqual(leftover, 0)
    }

    func testConfigurationOverRealXPCThroughTheHostAndWriterList() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.folder) }
        let listeners = try overrideListeners()
        try await f.runtime.start(listeners: listeners)
        let connection = NSXPCConnection(listenerEndpoint: listeners.agent.endpoint)
        connection.setCodeSigningRequirement(listeners.agentPin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let body = try ConfigurationWire.encoder.encode(ConfigurationChange(expectedRevision: 1, operations: [.setOperationMode(.silentDeny)]))
        let reply: Data = try await withCheckedThrowingContinuation { continuation in
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ continuation.resume(throwing: $0) }) as? AgentRPC else {
                return continuation.resume(throwing: ServiceReplyError.unavailable)
            }
            proxy.updateConfiguration(payload: body) { data, error in
                if let data { continuation.resume(returning: data) } else { continuation.resume(throwing: ServiceReplyError(wire: error ?? "none")) }
            }
        }
        let result = try ConfigurationWire.decoder.decode(ConfigurationChangeResult.self, from: reply)
        XCTAssertEqual(result.revision, 2)
        XCTAssertEqual(result.effectiveMode, .silentDeny)
        let status = await f.runtime.status()
        XCTAssertEqual(status.configurationRevision, 2)
        try await f.runtime.stop()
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
        let open = folder.appendingPathComponent("open")
        try FileManager.default.createDirectory(at: open, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o777])
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: open.path)
        XCTAssertThrowsError(try LocalStorageBoundary.validateDirectory(open), "a world-writable directory is not acceptable storage")
        XCTAssertNoThrow(try LocalStorageBoundary.validateDirectory(folder.appendingPathComponent("not-created-yet")))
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
