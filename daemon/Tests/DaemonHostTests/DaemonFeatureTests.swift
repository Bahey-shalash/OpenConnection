import XCTest
import Foundation
import CryptoKit
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
import SubscriptionUpdater
import TrafficStats
@testable import DaemonHost
import PolicyWire

// MARK: fakes

final class FakePathSource: NetworkPathSource, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (ObservedPath) -> Void)?
    private(set) var starts = 0, cancels = 0
    func start(_ handler: @escaping @Sendable (ObservedPath) -> Void) {
        lock.withLock {
            self.handler = handler
            starts += 1
        }
    }
    func cancel() {
        lock.withLock {
            handler = nil
            cancels += 1
        }
    }
    func emit(_ path: ObservedPath) {
        let h = lock.withLock { handler }
        h?(path)
    }
}
struct FakeWiFi: WiFiNetworkNaming {
    let names: [String: String]
    func ssid(forInterface name: String?) -> String? { name.flatMap { names[$0] } }
}
final class Recorder: NSObject, AgentChangeReceiver, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ChangeNotification] = []
    private let signal = EventSignal()
    func serviceDidChange(payload: Data) {
        guard let value = try? WireCoding.decoder.decode(ChangeNotification.self, from: payload) else { return }
        lock.withLock { stored.append(value) }
        signal.notify()
    }
    /// True once the pushes received satisfy `condition` (checked at every push), false after five seconds without.
    func waitFor(_ condition: @escaping @Sendable (Recorder) -> Bool) async -> Bool { await signal.wait { [unowned self] in condition(self) } }
    var received: [ChangeNotification] { lock.withLock { stored } }
    func contains(_ kind: ChangeKind) -> Bool { received.contains { $0.kinds.contains(kind) } }
    func clear() { lock.withLock { stored.removeAll() } }
}
final class ScriptedLiveness: ProcessLivenessChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var table: [String: Bool] = [:]
    func set(_ id: String, alive: Bool) { lock.withLock { table[id] = alive } }
    func isAlive(instanceID: String) -> Bool? { lock.withLock { table[instanceID] } }
}

final class DaemonFeatureTests: XCTestCase, @unchecked Sendable {
    private struct Host {
        var folder: URL
        var settings: DaemonSettings
        var runtime: DaemonRuntime
        var clock: TestClock
        var network: StubNetwork
        var source: FakePathSource
        var keys: KeychainKeyProvider
        var listeners: ListenerOverride?
    }
    private let work = Profile(id: "work", name: "Work", mode: .silentDeny, priority: 1, networks: [NetworkMatch(wifiSSID: "Office")])
    private let home = Profile(id: "home", name: "Home", mode: .silentAllow, priority: 0, networks: [NetworkMatch(networkFingerprint: "gw:192.168.1.1")])

    private func folder() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/daemon-feature-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        TestDirectoryCleanup.track(url)
        return url
    }
    private func options(_ folder: URL, writers: [UInt32]? = nil, extra: ((inout [String: Any]) -> Void)? = nil) throws -> DaemonSettings {
        var json: [String: Any] = [
            "providerTeam": "A1B2C3D4E5", "providerBundleIdentifier": "local.openconnection.provider", "agentTeam": "A1B2C3D4E5",
            "agentBundleIdentifier": "local.openconnection.agent",
            "providerMachService": "local.openconnection.provider", "agentMachService": "local.openconnection.agent",
            "configurationPath": folder.appendingPathComponent("configuration.enc").path, "historyPath": folder.appendingPathComponent("history.enc").path,
            "keychainAccount": "master-v1", "keyIdentifier": "configuration-v1", "historySaveIntervalSeconds": 30
        ]
        if let writers { json["configurationWriterUserIDs"] = writers }
        extra?(&json)
        return try JSONDecoder().decode(DaemonSettings.self, from: JSONSerialization.data(withJSONObject: json))
    }
    /// Builds a host. With `existing` the files of an earlier host are reused (a restart).
    private func host(
        profiles: [Profile] = [], rules: [Rule] = [], settingsJSON: String? = nil, existing: Host? = nil, writers: [UInt32]? = nil,
        wifi: [String: String] = [:],
        liveness: (any ProcessLivenessChecking)? = nil, counter: (any GenerationCounterStore)? = nil, extra: ((inout [String: Any]) -> Void)? = nil,
        start: Bool = true
    ) async throws -> Host {
        let folder = try existing?.folder ?? folder()
        let opts = try options(folder, writers: writers, extra: extra)
        let keys = try KeychainKeyProvider(account: opts.keychainAccount, keyIdentifier: opts.keyIdentifier, backend: FixedKeychain())
        if existing == nil {
            _ = try await EncryptedConfigurationStore(url: URL(fileURLWithPath: opts.configurationPath), keys: keys)
                .save(Configuration(policy: Policy(rules: rules), profiles: profiles), keyIdentifier: opts.keyIdentifier, expectedRevision: nil)
            if let settingsJSON {
                _ = try await EncryptedSettingsStore(url: URL(fileURLWithPath: opts.resolvedSettingsPath), keys: keys, keyIdentifier: opts.keyIdentifier).save(
                    Data(settingsJSON.utf8), expectedRevision: nil)
            }
        }
        let clock = existing?.clock ?? TestClock()
        let network = existing?.network ?? StubNetwork()
        let source = FakePathSource()
        var environment = HostEnvironment.testing(clock: clock, network: network)
        environment.networkSource = source
        environment.wifiNames = FakeWiFi(names: wifi)
        environment.liveness = liveness
        environment.generationCounter = counter ?? InMemoryGenerationCounter()
        environment.originClassifier = FixedClientOrigin(.direct)
        let runtime = try await DaemonRuntime.prepare(settings: opts, keys: keys, environment: environment)
        var result = Host(folder: folder, settings: opts, runtime: runtime, clock: clock, network: network, source: source, keys: keys, listeners: nil)
        if start {
            let token = try AuditProcessIdentity.currentProcessAuditToken()
            let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
            let listeners = ListenerOverride(agent: NSXPCListener.anonymous(), provider: NSXPCListener.anonymous(), agentPin: pin, providerPin: pin)
            try await runtime.start(listeners: listeners)
            result.listeners = listeners
        }
        return result
    }
    private func connect(_ host: Host, receiver: (any AgentChangeReceiver)? = nil) throws -> NSXPCConnection {
        let listeners = try XCTUnwrap(host.listeners)
        let connection = NSXPCConnection(listenerEndpoint: listeners.agent.endpoint)
        connection.setCodeSigningRequirement(listeners.agentPin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        if let receiver {
            connection.exportedInterface = NSXPCInterface(with: AgentChangeReceiver.self)
            connection.exportedObject = receiver
        }
        connection.resume()
        return connection
    }
    private func call<T: Decodable>(_ type: T.Type, _ connection: NSXPCConnection, _ send: (any AgentRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void)
        async throws -> T
    {
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ continuation.resume(throwing: $0) }) as? AgentRPC else {
                return continuation.resume(throwing: ServiceReplyError.unavailable)
            }
            send(proxy) { data, error in
                if let data { continuation.resume(returning: data) } else { continuation.resume(throwing: ServiceReplyError(wire: error ?? "none")) }
            }
        }
        return try WireCoding.decoder.decode(type, from: data)
    }
    private func cleanup(_ host: Host) { try? FileManager.default.removeItem(at: host.folder) }
    private func wifi(_ gateway: String?, name: String = "en0") -> ObservedPath {
        ObservedPath(satisfied: true, interfaceName: name, interfaceKind: .wifi, gateway: gateway)
    }

    // MARK: network discovery

    func testNetworkChangesSwitchTheProfileAndAreSavedAndPushedToAgents() async throws {
        let settings = #"{"schema":1,"settings":{"profiles":{"automaticSwitching":true}}}"#
        let h = try await host(profiles: [work, home], settingsJSON: settings, wifi: ["en0": "Office"])
        defer { cleanup(h) }
        let recorder = Recorder()
        let agent = try connect(h, receiver: recorder)
        defer { agent.invalidate() }
        _ = try await call(ChangeNotification.self, agent) { $0.subscribeToChanges(withReply: $1) }
        let started = h.source.starts
        XCTAssertEqual(started, 1)
        // The OS reports the office Wi-Fi: SSID from the Wi-Fi seam, profile matched by the existing network logic.
        h.source.emit(wifi("10.1.1.1"))
        await h.runtime.discovery?.idle()
        let switched = await h.runtime.configuration.activeProfileState().profileID
        XCTAssertEqual(switched, "work")
        let pushed = await recorder.waitFor { $0.contains(.activeProfile) && $0.contains(.network) }
        XCTAssertTrue(pushed)
        XCTAssertEqual(recorder.received.last?.state?.activeProfileID, "work")
        let state = try await call(ActiveProfileState.self, agent) { $0.activeProfile(withReply: $1) }
        XCTAssertEqual(state.source, .automatic)
        let status = try await call(NetworkStatus.self, agent) { $0.networkStatus(withReply: $1) }
        XCTAssertEqual(status.snapshot?.ssid, "Office")
        XCTAssertEqual(status.snapshot?.gateway, "10.1.1.1")
        XCTAssertEqual(status.snapshot?.interfaceName, "en0")
        XCTAssertEqual(status.outcome, .switched)
        // The same path again is not reported twice; a wired network with the home gateway switches to "home".
        h.source.emit(wifi("10.1.1.1"))
        h.source.emit(ObservedPath(satisfied: true, interfaceName: "en5", interfaceKind: .wired, gateway: "192.168.1.1"))
        await h.runtime.discovery?.idle()
        let home = await h.runtime.configuration.activeProfileState().profileID
        XCTAssertEqual(home, "home")
        let reported = await h.runtime.discovery?.reported
        XCTAssertEqual(reported, 2)
        // Going offline for a moment does not undo it.
        h.source.emit(ObservedPath(satisfied: false))
        await h.runtime.discovery?.idle()
        let afterOffline = await h.runtime.configuration.activeProfileState().profileID
        XCTAssertEqual(afterOffline, "home")
        try await h.runtime.stop()
        XCTAssertEqual(h.source.cancels, 1, "stopping the host stops the path monitor")

        // Restart: the profile comes back from the encrypted state before any network report.
        let again = try await host(existing: h, wifi: ["en0": "Office"])
        let restored = await again.runtime.configuration.activeProfileState()
        XCTAssertEqual(restored.profileID, "home")
        XCTAssertEqual(restored.source, .restored)
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: "/usr/bin/curl"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "198.51.100.9",
            remotePort: 443, timestamp: again.clock.now)
        var admitted = flow
        admitted.loginSessionID = "s"
        guard case .decided(let decision) = try await again.runtime.policy.evaluate(admitted, principal: AgentPrincipal(userID: 501, sessionID: "s")) else {
            return XCTFail("silent allow decides")
        }
        XCTAssertEqual(decision.action, .allow, "the restored profile's mode applies at once")
        try await again.runtime.stop()
    }

    func testDiscoveryOnlyRecordsWhenAutomaticSwitchingIsOffAndCanBeDisabledByTheHost() async throws {
        let h = try await host(profiles: [work], wifi: ["en0": "Office"])
        defer { cleanup(h) }
        h.source.emit(wifi("10.1.1.1"))
        await h.runtime.discovery?.idle()
        let recorded = await h.runtime.configuration.networkStatus().outcome
        XCTAssertEqual(recorded, .disabled)
        let none = await h.runtime.configuration.activeProfileState().profileID
        XCTAssertNil(none)
        try await h.runtime.stop()
        let off = try await host(extra: { $0["networkDiscoveryEnabled"] = false })
        defer { cleanup(off) }
        XCTAssertNil(off.runtime.discovery)
        XCTAssertEqual(off.source.starts, 0)
        try await off.runtime.stop()
    }

    func testPathObservationConvertsToTheSnapshotTheProfileLogicUses() {
        let snapshot = NetworkSnapshot(satisfied: true, interfaceName: "en0", interfaceKind: .wifi, gateway: "10.0.0.1", ssid: "Net", observedAt: Date())
        let context = snapshot.context
        XCTAssertEqual(context.networkFingerprint, "gw:10.0.0.1")
        XCTAssertEqual(context.wifiSSID, "Net")
        XCTAssertEqual(context.interfaceName, "en0")
        // The real monitor can be started and stopped without any network access of ours.
        let system = SystemNetworkPathSource()
        let seen = expectation(description: "first path report")
        seen.assertForOverFulfill = false
        system.start { _ in seen.fulfill() }
        wait(for: [seen], timeout: 5)
        system.cancel()
    }

    // MARK: subscriptions over the host's XPC

    func testSubscriptionManagementThroughTheHostWithRealScheduler() async throws {
        let h = try await host()
        defer { cleanup(h) }
        h.network.reset { _ in
            .init(
                status: 200, headers: ["Content-Type": "text/plain", "ETag": "\"v1\""],
                body: Data("! Title\n||ads.example.com^\n||track.example.net^\n##.banner\n".utf8))
        }
        let agent = try connect(h)
        defer { agent.invalidate() }
        let recorder = Recorder()
        let watcher = try connect(h, receiver: recorder)
        defer { watcher.invalidate() }
        _ = try await call(ChangeNotification.self, watcher) { $0.subscribeToChanges(withReply: $1) }
        let empty = try await call([SubscriptionInfo].self, agent) { $0.subscriptions(withReply: $1) }
        XCTAssertTrue(empty.isEmpty)
        let descriptor = SubscriptionDescriptor(
            id: "ads", url: "https://lists.example.com/ads.txt", kind: .blocklist, groupID: "ads-group", updateIntervalSeconds: 3600)
        let added = try await call(SubscriptionInfo.self, agent) { proxy, reply in
            proxy.addSubscription(payload: try! WireCoding.encoder.encode(descriptor), withReply: reply)
        }
        XCTAssertEqual(added.phase, .neverUpdated)
        XCTAssertNotNil(added.nextDue)
        let sawAdd = await recorder.waitFor { $0.contains(.subscriptions) }
        XCTAssertTrue(sawAdd)
        // Invalid input comes back as an invalid error, nothing is stored.
        do {
            _ = try await call(SubscriptionInfo.self, agent) { proxy, reply in
                proxy.addSubscription(
                    payload: try! WireCoding.encoder.encode(
                        SubscriptionDescriptor(id: "bad", url: "http://insecure.example/x", kind: .blocklist, groupID: "g")), withReply: reply)
            }
            XCTFail("Insecure URL accepted")
        } catch let error as ServiceReplyError { guard case .invalid = error else { return XCTFail("\(error)") } }
        // Update now: downloads, parses, applies through the configuration store.
        recorder.clear()
        let result = try await call(SubscriptionUpdateResult.self, agent) { proxy, reply in
            proxy.updateSubscription(payload: try! WireCoding.encoder.encode(SubscriptionUpdateRequest(id: "ads")), withReply: reply)
        }
        XCTAssertEqual(result.outcome, .updated)
        XCTAssertTrue(result.applied)
        XCTAssertEqual(result.revision, 2)
        XCTAssertEqual(result.info.phase, .upToDate)
        XCTAssertEqual(result.info.ruleCount, 2)
        XCTAssertNotNil(result.info.lastSuccess)
        XCTAssertNil(result.info.lastError)
        XCTAssertNotNil(result.info.parseCounts, "adblock lists report what they ignored")
        let pushed = await recorder.waitFor { $0.contains(.subscriptions) && $0.contains(.configuration) }
        XCTAssertTrue(pushed)
        let snapshot = await h.runtime.configuration.snapshot()
        XCTAssertEqual(snapshot.configuration.policy.rules.filter { $0.groupID == "ads-group" }.count, 2)
        // A failing server shows up as the status, the old rules stay.
        h.network.reset { _ in .init(status: 500) }
        let failed = try await call(SubscriptionUpdateResult.self, agent) { proxy, reply in
            proxy.updateSubscription(payload: try! WireCoding.encoder.encode(SubscriptionUpdateRequest(id: "ads")), withReply: reply)
        }
        XCTAssertEqual(failed.outcome, .failed)
        XCTAssertFalse(failed.applied)
        XCTAssertEqual(failed.info.phase, .failing)
        XCTAssertEqual(failed.info.consecutiveFailures, 1)
        XCTAssertNotNil(failed.info.lastError)
        XCTAssertEqual(failed.info.ruleCount, 2)
        // The schedule can be changed after adding: manual means no next update.
        let manual = try await call(SubscriptionInfo.self, agent) { proxy, reply in
            proxy.setSubscriptionSchedule?(
                payload: try! WireCoding.encoder.encode(SubscriptionScheduleChange(id: "ads", updateIntervalSeconds: 0)), withReply: reply)
        }
        XCTAssertEqual(manual.descriptor.updateIntervalSeconds, 0)
        // Disable: the schedule skips it; enable again.
        let off = try await call(SubscriptionInfo.self, agent) { proxy, reply in
            proxy.setSubscriptionActive(payload: try! WireCoding.encoder.encode(SubscriptionActivation(id: "ads", active: false)), withReply: reply)
        }
        XCTAssertEqual(off.phase, .disabled)
        let skipped = try await call(SubscriptionUpdateResult.self, agent) { proxy, reply in
            proxy.updateSubscription(payload: try! WireCoding.encoder.encode(SubscriptionUpdateRequest(id: "ads")), withReply: reply)
        }
        XCTAssertEqual(skipped.outcome, .skipped)
        // Remove with its rules.
        _ = try await call(ConfigurationRevisions.self, agent) { proxy, reply in
            proxy.removeSubscription(payload: try! WireCoding.encoder.encode(SubscriptionRemoval(id: "ads", deleteRules: true)), withReply: reply)
        }
        let gone = try await call([SubscriptionInfo].self, agent) { $0.subscriptions(withReply: $1) }
        XCTAssertTrue(gone.isEmpty)
        let cleaned = await h.runtime.configuration.snapshot()
        XCTAssertTrue(cleaned.configuration.policy.rules.filter { $0.groupID == "ads-group" }.isEmpty)
        XCTAssertFalse((cleaned.configuration.policy.groups ?? []).contains { $0.id == "ads-group" })
        do {
            _ = try await call(SubscriptionUpdateResult.self, agent) { proxy, reply in
                proxy.updateSubscription(payload: try! WireCoding.encoder.encode(SubscriptionUpdateRequest(id: "ads")), withReply: reply)
            }
            XCTFail("Removed subscription updated")
        } catch let error as ServiceReplyError { XCTAssertEqual(error, .invalid("Unknown online list")) }
        try await h.runtime.stop()
    }

    func testSubscriptionRPCsAreUnavailableWhenTheHostRunsNoScheduler() async throws {
        let h = try await host(extra: { $0["subscriptionsEnabled"] = false })
        defer { cleanup(h) }
        let agent = try connect(h)
        defer { agent.invalidate() }
        do {
            _ = try await call([SubscriptionInfo].self, agent) { $0.subscriptions(withReply: $1) }
            XCTFail("Listed without a scheduler")
        } catch let error as ServiceReplyError { XCTAssertEqual(error, .unavailable) }
        try await h.runtime.stop()
    }

    // MARK: ended processes through the running host

    func testTheHostNoticesEndedProcessesAndAllowsCancellingTheirPrompts() async throws {
        let live = ScriptedLiveness()
        let h = try await host(liveness: live)
        defer { cleanup(h) }
        let recorder = Recorder()
        let agent = try connect(h, receiver: recorder)
        defer { agent.invalidate() }
        _ = try await call(ChangeNotification.self, agent) { $0.subscribeToChanges(withReply: $1) }
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let session = "audit-session:\(try AuditProcessIdentity.inspectToken(token).auditSessionID)"
        var flow = Flow(
            id: "gone", process: ProcessIdentity(path: "/usr/bin/curl", instanceID: "proc-1"), userID: geteuid(), direction: .outgoing, transport: .tcp,
            remoteAddress: "198.51.100.9", remotePort: 443, timestamp: h.clock.now)
        flow.loginSessionID = session
        guard case .pending(let prompt) = try await h.runtime.policy.evaluate(flow, principal: AgentPrincipal(userID: geteuid(), sessionID: session)) else {
            return XCTFail("Expected prompt")
        }
        let sawNew = await recorder.waitFor { $0.received.contains { $0.kinds.contains(.prompts) && $0.state?.pendingPromptCount == 1 } }
        XCTAssertTrue(sawNew)
        recorder.clear()
        // The process ends; the next tick of the running host (no RPC) finds it and announces a prompt change.
        live.set("proc-1", alive: false)
        await h.runtime.settled(on: h.clock)
        h.clock.advance(1)
        let announced = await recorder.waitFor { $0.contains(.prompts) }
        XCTAssertTrue(announced)
        let cancelled = try await call(PromptCancelResult.self, agent) { proxy, reply in
            proxy.cancelPrompt(payload: try! WireCoding.encoder.encode(PromptCancelRequest(token: prompt.token)), withReply: reply)
        }
        XCTAssertEqual(cancelled.cancelled, [prompt.token])
        let pending = await h.runtime.policy.pendingCount
        XCTAssertEqual(pending, 0)
        try await h.runtime.stop()
    }

    // MARK: statistics anti-rollback

    func testRestoredOlderStatisticsAreSurfacedInHostStatusAndTheHostKeepsRunning() async throws {
        let counter = InMemoryGenerationCounter()  // stands in for the Keychain item: outside the data directory
        let allow = Rule(id: "allow-all", action: .allow)
        let h = try await host(rules: [allow], counter: counter)
        defer { cleanup(h) }
        func admit(_ id: String) async throws {
            var flow = Flow(
                id: id, process: ProcessIdentity(path: "/usr/bin/curl"), userID: geteuid(), direction: .outgoing, transport: .tcp,
                remoteAddress: "198.51.100.9", remotePort: 443, timestamp: h.clock.now)
            flow.loginSessionID = "s"
            _ = try await h.runtime.policy.evaluate(flow, principal: AgentPrincipal(userID: geteuid(), sessionID: "s"))
        }
        try await admit("one")
        await h.runtime.traffic.drain()
        let trafficPath = URL(fileURLWithPath: h.settings.resolvedTrafficStatsPath)
        let backup = h.folder.appendingPathComponent("traffic-backup")
        try FileManager.default.copyItem(at: trafficPath, to: backup)
        try await admit("two")
        await h.runtime.traffic.drain()
        let healthy = await h.runtime.status()
        XCTAssertEqual(healthy.statistics.state, .ok)
        try await h.runtime.stop()
        // A restore of the whole statistics directory, counter file included.
        try FileManager.default.removeItem(at: trafficPath)
        try FileManager.default.copyItem(at: backup, to: trafficPath)
        let restarted = try await host(rules: [allow], existing: h, counter: counter)
        let status = await restarted.runtime.status()
        XCTAssertEqual(status.statistics.state, .rollbackDetected)
        XCTAssertTrue(status.listenersActive, "the filter service still runs")
        let agent = try connect(restarted)
        defer { agent.invalidate() }
        let reported = try await call(TrafficStoreStatus.self, agent) { $0.trafficStatus(withReply: $1) }
        XCTAssertEqual(reported.state, .rollbackDetected)
        do {
            _ = try await call([TrafficConnectionRow].self, agent) { proxy, reply in
                proxy.trafficConnections(payload: try! WireCoding.encoder.encode(TrafficConnectionsQuery()), withReply: reply)
            }
            XCTFail("Answered from a rolled-back store")
        } catch let error as ServiceReplyError { XCTAssertEqual(error, .invalid("statistics-rollback-detected")) }
        try await restarted.runtime.traffic.acceptRollback()
        let accepted = await restarted.runtime.status()
        XCTAssertEqual(accepted.statistics.state, .ok)
        try await restarted.runtime.stop()
    }

    func testProtectedGenerationCounterDetectsDamageAndTamperingWithAFakeBackend() throws {
        let key = SymmetricKey(data: Data(repeating: 7, count: 32))
        let backend = InMemoryGenerationBackend()
        let counter = ProtectedGenerationCounter(backend: backend, key: key)
        XCTAssertNil(try counter.load())
        try counter.store(41)
        try counter.store(42)
        XCTAssertEqual(try counter.load(), 42)
        // Another key (a different installation) cannot read it; a flipped bit is noticed.
        XCTAssertThrowsError(try ProtectedGenerationCounter(backend: backend, key: SymmetricKey(data: Data(repeating: 8, count: 32))).load())
        var bytes = try XCTUnwrap(backend.read())
        bytes[9] ^= 1
        try backend.write(bytes)
        XCTAssertThrowsError(try counter.load()) { XCTAssertEqual($0 as? TrafficStatsError, .corrupt("generation counter authentication")) }
        try backend.write(Data([1, 2, 3]))
        XCTAssertThrowsError(try counter.load())
    }

    func testNewSettingsKeysValidateAndOldFilesStillLoad() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let plain = try options(folder)
        XCTAssertNoThrow(try plain.validate())
        XCTAssertEqual(plain.resolvedStatePath, folder.path + "/configuration.enc.state")
        XCTAssertNil(plain.generationCounterPath)
        let outside = try options(folder, extra: { $0["generationCounterPath"] = "/private/tmp/oc-generation-outside" })
        XCTAssertNoThrow(try outside.validate())
        let inside = try options(folder, extra: { $0["generationCounterPath"] = folder.path + "/history.enc.traffic/traffic.generation" })
        XCTAssertThrowsError(try inside.validate(), "a counter inside the statistics directory is restored with it")
        let relative = try options(folder, extra: { $0["generationCounterPath"] = "relative/path" })
        XCTAssertThrowsError(try relative.validate())
        let sameAsState = try options(folder, extra: { $0["statePath"] = folder.path + "/history.enc" })
        XCTAssertThrowsError(try sameAsState.validate())
        let keychain = try options(folder, extra: { $0["generationCounterKeychainAccount"] = "traffic-generation-v1" })
        XCTAssertNoThrow(try keychain.validate())
    }
    func testCommandLineToolIsASecondAgentIdentityOfItsOwn() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let plain = try options(folder)
        XCTAssertNil(plain.cliBundleIdentifier)
        XCTAssertEqual(plain.agentBundleIdentifiers, [plain.agentBundleIdentifier])
        let cli = try options(folder, extra: { $0["cliBundleIdentifier"] = "local.openconnection.cli" })
        XCTAssertNoThrow(try cli.validate())
        XCTAssertEqual(cli.agentBundleIdentifiers, [cli.agentBundleIdentifier, "local.openconnection.cli"])
        let sameAsApp = try options(folder, extra: { $0["cliBundleIdentifier"] = $0["agentBundleIdentifier"] })
        XCTAssertThrowsError(try sameAsApp.validate())
        let sameAsProvider = try options(folder, extra: { $0["cliBundleIdentifier"] = $0["providerBundleIdentifier"] })
        XCTAssertThrowsError(try sameAsProvider.validate(), "the filter's identity must never be accepted as an agent")
        let injected = try options(folder, extra: { $0["cliBundleIdentifier"] = "x\" or true" })
        XCTAssertThrowsError(try injected.validate())
    }
}
