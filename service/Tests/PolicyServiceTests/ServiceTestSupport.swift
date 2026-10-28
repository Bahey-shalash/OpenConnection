import XCTest
import Foundation
import CryptoKit
import PolicyCore
import ProcessIdentityBoundary
import ConnectionHistory
import TrafficStats
@testable import PolicyService

struct StaticKeys: ConfigurationKeyProvider {
    let bytes: Data
    init(_ byte: UInt8 = 3) { bytes = Data(repeating: byte, count: 32) }
    func key(for identifier: String) throws -> SymmetricKey { SymmetricKey(data: bytes) }
}

final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: Date
    init(_ time: Date = Date(timeIntervalSince1970: 1_800_000_000)) { self.time = time }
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
    var clock: ServiceClock { { [self] in now } }
}

/// A timer the test releases by hand. Honors cancellation.
actor ManualTimer: ServiceTimer {
    private struct Sleeper {
        let id: UUID
        let deadline: Date
        let continuation: CheckedContinuation<Void, any Error>
    }
    private var sleepers: [Sleeper] = []
    private(set) var requestedDeadlines: [Date] = []
    func sleep(until deadline: Date) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                requestedDeadlines.append(deadline)
                sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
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
    /// Wakes every sleeper, as if its deadline had passed.
    func fire() {
        let all = sleepers
        sleepers.removeAll()
        for sleeper in all { sleeper.continuation.resume() }
    }
    func waitForSleepers(_ count: Int = 1, timeout: TimeInterval = 5) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while sleepers.count < count {
            if Date() > end { return false }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        return true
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

func makeTestDirectory() throws -> URL {
    let url = URL(fileURLWithPath: "/private/tmp/service-config-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    TestDirectoryCleanup.track(url)
    return url
}

private final class OneShot: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, any Error>?
    init(_ continuation: CheckedContinuation<Data, any Error>) { self.continuation = continuation }
    func finish(_ result: Result<Data, any Error>) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume(with: result)
    }
    func reply(_ data: Data?, _ error: String?) {
        if let error {
            finish(.failure(ServiceReplyError(wire: error)))
        } else if let data {
            finish(.success(data))
        } else {
            finish(.failure(ServiceReplyError.other("empty reply")))
        }
    }
}

/// Real code-pinned local XPC: provider and agent listeners around one coordinator, configuration service and hub.
final class ServiceHarness: @unchecked Sendable {
    let directory: URL
    let clock: MutableClock?
    let coordinator: PolicyCoordinator
    let configuration: ConfigurationService
    let hub: TrafficStatsHub
    let history: ConnectionHistoryStore
    let providerServer: AuthenticatedProviderListener
    let agentServer: AuthenticatedAgentListener
    let pin: PeerCodePin
    let token: Data
    let executablePath: String
    let configStore: EncryptedConfigurationStore
    let keys = StaticKeys()
    let changes: ServiceChangeHub
    var connections: [NSXPCConnection] = []
    var guardian: ApplicationIdentityGuard?

    static func make(
        rules: [Rule] = [], groups: [RuleGroup] = [], profiles: [Profile] = [], writers: Set<UInt32>? = nil, bootID: String = "boot:test",
        askDuration: TimeInterval = 30, withSettings: Bool = true, origin: ClientOrigin = .direct, liveness: any ProcessLivenessChecking = AuditTokenLiveness(),
        subscriptions: (any SubscriptionManaging)? = nil, directory existing: URL? = nil, activeProfileID: String? = nil, clock: ServiceClock? = nil,
        identityGuard: ApplicationIdentityGuard? = nil, keys keyProvider: (any ConfigurationKeyProvider)? = nil, keyID: String = "k1",
        dns: DNSTelemetryHub? = nil, processResolver: (any DNSProcessResolving)? = nil, geo: (any GeoLocationProviding)? = nil,
        queryIdentity: (any DNSQueryIdentityResolving)? = nil
    ) async throws -> ServiceHarness {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(identity.codeDirectoryHash))
        let directory = try existing ?? makeTestDirectory()
        let keys: any ConfigurationKeyProvider = keyProvider ?? StaticKeys()
        let store = EncryptedConfigurationStore(url: directory.appendingPathComponent("configuration.enc"), keys: keys)
        if existing == nil {
            let initial = Configuration(policy: Policy(rules: rules, groups: groups), profiles: profiles)
            _ = try await store.save(initial, keyIdentifier: keyID, expectedRevision: nil)
        }
        let storedConfiguration = try await store.load()
        let loaded = try XCTUnwrap(storedConfiguration)
        let hub = try TrafficStatsHub(
            directory: directory.appendingPathComponent("traffic"), key: SymmetricKey(data: Data(repeating: 5, count: 32)), durable: false)
        let changes = ServiceChangeHub()
        await hub.setGeoProvider(geo)
        let coordinator = try PolicyCoordinator(
            policy: ConfigurationProjection.effectivePolicy(configuration: loaded.configuration, activeProfileID: activeProfileID), askDuration: askDuration,
            clock: clock ?? { Date() }, observer: hub, liveness: liveness, changes: changes, identityGuard: identityGuard)
        let settings = withSettings ? EncryptedSettingsStore(url: directory.appendingPathComponent("settings.enc"), keys: keys, keyIdentifier: keyID) : nil
        let state = EncryptedSettingsStore(
            url: directory.appendingPathComponent("state.enc"), keys: keys, keyIdentifier: keyID, format: EncryptedSettingsStore.stateFormat)
        let configuration = try await ConfigurationService(
            store: store, settingsStore: settings, keyIdentifier: keyID, loaded: loaded, activeProfileID: activeProfileID, coordinator: coordinator,
            traffic: hub, stateStore: state, changes: changes)
        dns?.setOthersHiddenProvider { await configuration.enforcedSettings().hideConnectionsFromOtherUsers }
        changes.setStateProvider { principal in
            let summary = await configuration.summary()
            return ChangeState(
                revisions: summary.revisions, activeProfileID: summary.activeProfileID,
                pendingPromptCount: await coordinator.pendingPromptCount(for: principal),
                filterMismatchCount: configuration.filterVerifier.mismatchCount)
        }
        let history = try ConnectionHistoryStore()
        let provider = AuthenticatedProviderListener(
            listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, history: history, traffic: hub, bootID: bootID,
            verifier: configuration.filterVerifier,
            dnsTelemetry: dns, processResolver: processResolver ?? AuditDNSProcessResolver(),
            dnsBlockingEnabled: { await configuration.enforcedSettings().dnsBlocking }, queryIdentity: queryIdentity ?? TrustedDNSQueryIdentityResolver())
        let agent = AuthenticatedAgentListener(
            listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, history: history, configuration: configuration, traffic: hub,
            configurationWriters: writers,
            subscriptions: subscriptions, changes: changes, originClassifier: FixedClientOrigin(origin), dnsTelemetry: dns)
        provider.activate()
        agent.activate()
        let harness = ServiceHarness(
            directory: directory, coordinator: coordinator, configuration: configuration, hub: hub, history: history, provider: provider, agent: agent,
            pin: pin, token: token, path: identity.executablePath ?? "", store: store, changes: changes)
        harness.guardian = identityGuard
        return harness
    }
    private init(
        directory: URL, coordinator: PolicyCoordinator, configuration: ConfigurationService, hub: TrafficStatsHub, history: ConnectionHistoryStore,
        provider: AuthenticatedProviderListener, agent: AuthenticatedAgentListener, pin: PeerCodePin, token: Data, path: String,
        store: EncryptedConfigurationStore, changes: ServiceChangeHub
    ) {
        self.directory = directory
        clock = nil
        self.coordinator = coordinator
        self.configuration = configuration
        self.hub = hub
        self.history = history
        providerServer = provider
        agentServer = agent
        self.pin = pin
        self.token = token
        executablePath = path
        configStore = store
        self.changes = changes
    }
    func shutdown(keepFiles: Bool = false) async {
        for connection in connections { connection.invalidate() }
        await providerServer.stop()
        await agentServer.stop()
        if !keepFiles { try? FileManager.default.removeItem(at: directory) }
    }
    func connectAgent() -> NSXPCConnection { connect(agentServer.listener.endpoint, AgentRPC.self) }
    /// An agent connection that also exports a change receiver, as a client must to get pushes.
    func connectAgent(receiver: any AgentChangeReceiver) -> NSXPCConnection {
        let connection = NSXPCConnection(listenerEndpoint: agentServer.listener.endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.exportedInterface = NSXPCInterface(with: AgentChangeReceiver.self)
        connection.exportedObject = receiver
        connection.resume()
        connections.append(connection)
        return connection
    }
    /// Session string the service derives for this process's connections.
    var sessionID: String { "audit-session:\((try? AuditProcessIdentity.inspectToken(token).auditSessionID) ?? 0)" }
    var principal: AgentPrincipal { AgentPrincipal(userID: geteuid(), sessionID: sessionID) }
    /// A flow with an explicit process instance, handed straight to the coordinator (bypassing the provider), so a test can
    /// have several "processes" and decide which of them have ended.
    func manualFlow(_ id: String, path: String, instance: String, address: String = "198.51.100.5") -> Flow {
        var flow = Flow(
            id: id, process: ProcessIdentity(path: path, instanceID: instance), userID: geteuid(), direction: .outgoing, transport: .tcp,
            remoteAddress: address, remotePort: 443)
        flow.loginSessionID = sessionID
        return flow
    }
    func connectProvider() -> NSXPCConnection { connect(providerServer.listener.endpoint, ProviderRPC.self) }
    func connect(_ endpoint: NSXPCListenerEndpoint, _ type: Protocol) -> NSXPCConnection {
        let connection = NSXPCConnection(listenerEndpoint: endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: type)
        connection.resume()
        connections.append(connection)
        return connection
    }

    func agentCall(_ connection: NSXPCConnection, _ send: (any AgentRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let gate = OneShot(continuation)
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ gate.finish(.failure($0)) }) as? AgentRPC else {
                gate.finish(.failure(ServiceReplyError.unavailable))
                return
            }
            send(proxy) { gate.reply($0, $1) }
        }
    }
    func agentDecode<T: Decodable>(_ type: T.Type, _ connection: NSXPCConnection, _ send: (any AgentRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void)
        async throws -> T
    {
        try ConfigurationWire.decoder.decode(type, from: try await agentCall(connection, send))
    }
    /// Prompts use the plain JSONEncoder of the original agent interface (dates as numbers).
    func prompts(_ connection: NSXPCConnection) async throws -> [Prompt] {
        try JSONDecoder().decode([Prompt].self, from: try await agentCall(connection) { $0.prompts(withReply: $1) })
    }
    func providerCall(_ connection: NSXPCConnection, _ send: (any ProviderRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let gate = OneShot(continuation)
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ gate.finish(.failure($0)) }) as? ProviderRPC else {
                gate.finish(.failure(ServiceReplyError.unavailable))
                return
            }
            send(proxy) { gate.reply($0, $1) }
        }
    }
    /// Admits a synthetic flow of the test process through the provider interface.
    func admit(_ provider: NSXPCConnection, address: String, id: UUID = UUID(), port: UInt16 = 443, token processToken: Data? = nil) async throws -> (
        id: UUID, evaluation: ProviderEvaluation
    ) {
        let envelope = ProviderFlowEnvelope(
            id: id, sourceAppAuditToken: processToken ?? token, direction: .outgoing, transport: .tcp, remoteAddress: address, remotePort: port)
        let payload = try JSONEncoder().encode(envelope)
        let data = try await providerCall(provider) { $0.evaluate(payload: payload, withReply: $1) }
        return (id, try JSONDecoder().decode(ProviderEvaluation.self, from: data))
    }
    func report(_ provider: NSXPCConnection, id: UUID, disposition: Action, sequence: UInt64, sent: UInt64, received: UInt64, closed: Bool = false) async throws
        -> Bool
    {
        let report = ProviderReport(
            flowID: id, disposition: disposition,
            observation: TrafficObservation(sequence: sequence, observedAt: Date(), sent: sent, received: received, closed: closed))
        let payload = try JSONEncoder().encode(report)
        let data = try await providerCall(provider) { proxy, reply in proxy.report(payload: payload) { reply(Data([$0 ? 1 : 0]), nil) } }
        return data == Data([1])
    }
}

/// Records pushed notifications.
final class ChangeRecorder: NSObject, AgentChangeReceiver, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ChangeNotification] = []
    func serviceDidChange(payload: Data) {
        guard let value = try? ConfigurationWire.decoder.decode(ChangeNotification.self, from: payload) else { return }
        lock.lock()
        stored.append(value)
        lock.unlock()
    }
    var received: [ChangeNotification] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
    func contains(_ kind: ChangeKind) -> Bool { received.contains { $0.kinds.contains(kind) } }
    func clear() {
        lock.lock()
        stored.removeAll()
        lock.unlock()
    }
}

/// Answers from a table; any other process is "unknown".
final class ScriptedLiveness: ProcessLivenessChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var table: [String: Bool] = [:]
    init(_ table: [String: Bool] = [:]) { self.table = table }
    func set(_ instance: String, alive: Bool) {
        lock.lock()
        table[instance] = alive
        lock.unlock()
    }
    func isAlive(instanceID: String) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return table[instanceID]
    }
}

/// In-memory stand-in for the host's subscription manager.
actor FakeSubscriptions: SubscriptionManaging {
    private var items: [String: SubscriptionInfo] = [:]
    private(set) var updates: [(String, Bool)] = []
    func list() throws -> [SubscriptionInfo] { items.values.sorted { $0.descriptor.id < $1.descriptor.id } }
    func add(_ descriptor: SubscriptionDescriptor) throws -> SubscriptionInfo {
        guard items[descriptor.id] == nil else { throw PolicyError.invalid("Duplicate online list id") }
        guard descriptor.url.hasPrefix("https://") else { throw PolicyError.invalid("Online list addresses must use HTTPS") }
        let info = SubscriptionInfo(descriptor: descriptor, phase: .neverUpdated)
        items[descriptor.id] = info
        return info
    }
    func remove(id: String, deleteRules: Bool) throws { guard items.removeValue(forKey: id) != nil else { throw PolicyError.invalid("Unknown online list") } }
    func setActive(id: String, active: Bool) throws -> SubscriptionInfo {
        guard var info = items[id] else { throw PolicyError.invalid("Unknown online list") }
        info.descriptor.active = active
        info.phase = active ? .neverUpdated : .disabled
        items[id] = info
        return info
    }
    func setInterval(id: String, seconds: Double) throws -> SubscriptionInfo {
        guard var info = items[id] else { throw PolicyError.invalid("Unknown online list") }
        info.descriptor.updateIntervalSeconds = seconds
        items[id] = info
        return info
    }
    func update(id: String, force: Bool) throws -> SubscriptionUpdateResult {
        guard var info = items[id] else { throw PolicyError.invalid("Unknown online list") }
        updates.append((id, force))
        info.phase = .upToDate
        info.ruleCount = 3
        info.lastSuccess = Date(timeIntervalSince1970: 1_800_000_000)
        items[id] = info
        return SubscriptionUpdateResult(info: info, outcome: "updated", applied: true, revision: 2)
    }
}
