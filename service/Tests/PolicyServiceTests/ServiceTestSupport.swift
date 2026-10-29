import XCTest
import Clocks
import Foundation
import CryptoKit
import PolicyCore
import PortsTestSupport
import ProcessIdentityBoundary
import ConnectionHistory
import TrafficStats
@testable import PolicyService
import PolicyWire

struct StaticKeys: ConfigurationKeyProvider {
    let bytes: Data
    init(_ byte: UInt8 = 3) { bytes = Data(repeating: byte, count: 32) }
    func key(for identifier: String) throws -> SymmetricKey { SymmetricKey(data: bytes) }
}

/// The test's clock: a `ManualClock` that the coordinator, the stores and the ticker share, with the spelling the tests use.
final class MutableClock: Sendable {
    let manual: ManualClock
    init(_ time: Date = Date(timeIntervalSince1970: 1_800_000_000)) { manual = ManualClock(now: time) }
    var now: Date { manual.now() }
    /// Moves the time forward and wakes every sleeper whose deadline has passed.
    func advance(_ seconds: TimeInterval) { manual.advance(by: seconds) }
    var clock: any WallClock { manual }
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

/// For the few states that change only when the system tears an XPC connection down, which nothing in the test can await. Polls.
func waitForTeardown(_ timeout: TimeInterval = 5, _ condition: @escaping () async -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !(await condition()) {
        if Date() > end { return false }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    return true
}

extension TrustedFlowResolver {
    /// The live resolver without the responsibility lookup: the test runner's responsible process (Xcode, a terminal) would otherwise
    /// become the primary program of every flow the tests admit with their own token.
    static let ownProcess = TrustedFlowResolver(identity: ProcessIdentityResolver.live, responsible: .disabled)
}

/// A token for a scripted process of this user and session: the test's own token with another pid (and pid version), so the
/// service derives the same principal for it while `FakeCodeSigning` answers for the process.
func scriptedToken(pid: Int32, version: UInt32 = 1) throws -> Data {
    var token = try AuditProcessIdentity.currentProcessAuditToken()
    token.withUnsafeMutableBytes { raw in
        raw.storeBytes(of: UInt32(bitPattern: pid), toByteOffset: 20, as: UInt32.self)
        raw.storeBytes(of: version, toByteOffset: 28, as: UInt32.self)
    }
    return token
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
        rules: [Rule] = [], groups: [RuleGroup] = [], profiles: [Profile] = [], writers: Set<UInt32>? = nil, admins: Set<UInt32> = [geteuid()],
        bootID: String = "boot:test",
        askDuration: TimeInterval = 30, withSettings: Bool = true, origin: ClientOrigin = .direct, liveness: (any ProcessLivenessChecking)? = nil,
        subscriptions: (any SubscriptionManaging)? = nil, directory existing: URL? = nil, activeProfileID: String? = nil, clock: (any WallClock)? = nil,
        identityGuard: ApplicationIdentityGuard? = nil, keys keyProvider: (any ConfigurationKeyProvider)? = nil, keyID: String = "k1",
        dns: DNSTelemetryHub? = nil, processResolver: (any DNSProcessResolving)? = nil, geo: (any GeoLocationProviding)? = nil,
        queryIdentity: (any DNSQueryIdentityResolving)? = nil, codeSigning: (any CodeSigningInspecting)? = nil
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
        // The ports the daemon's root would build: the clock, the code-signing adapter (live unless a test scripts its processes) and the
        // resolvers on top of them. Responsibility is off, so this process stays the primary program of the flows it admits.
        let wallClock = clock ?? SystemClock()
        let signing = codeSigning ?? SecurityCodeSigning.shared
        let resolver = ProcessIdentityResolver(inspector: signing, clock: wallClock)
        let flowResolver = TrustedFlowResolver(identity: resolver, responsible: .disabled)
        let processLiveness = liveness ?? AuditTokenLiveness(codeSigning: signing)
        let coordinator = try PolicyCoordinator(
            policy: ConfigurationProjection.effectivePolicy(configuration: loaded.configuration, activeProfileID: activeProfileID), askDuration: askDuration,
            clock: wallClock, observer: hub, liveness: processLiveness, changes: changes, identityGuard: identityGuard,
            appleVerifier: AuditTokenAppleVerifier(checker: CodeSignatureChecker(inspector: signing, clock: wallClock), clock: wallClock),
            ancestry: KernelProcessAncestry(liveness: processLiveness))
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
            listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, history: history, flowResolver: flowResolver,
            dns: DNSAttributionService.makeDefault(identity: resolver, clock: wallClock), traffic: hub, bootID: bootID,
            verifier: configuration.filterVerifier, dnsTelemetry: dns,
            processResolver: processResolver ?? AuditDNSProcessResolver(identity: resolver, clock: wallClock),
            dnsBlockingEnabled: { await configuration.enforcedSettings().dnsBlocking },
            failMode: { await configuration.enforcedSettings().filterFailMode },
            queryIdentity: queryIdentity ?? TrustedDNSQueryIdentityResolver(resolver: flowResolver, clock: wallClock))
        let agent = AuthenticatedAgentListener(
            listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, history: history, configuration: configuration, traffic: hub,
            writers: ConfigurationWriters(listed: writers.map { Array($0) }, membership: FixedGroupMembership.admins(admins)),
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
    /// One round trip on `connection`. A connection delivers in order, so every push the service sent on it before answering has
    /// arrived once this returns: a test asserts the absence of a push after it instead of after a sleep.
    func barrier(_ connection: NSXPCConnection) async throws { _ = try await agentCall(connection) { $0.prompts(withReply: $1) } }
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
            remoteAddress: address, remotePort: 443, timestamp: Date(timeIntervalSince1970: 1_800_000_000))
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
        try WireCoding.decoder.decode(type, from: try await agentCall(connection, send))
    }
    /// Prompts use the plain JSONEncoder of the original agent interface (dates as numbers).
    func prompts(_ connection: NSXPCConnection) async throws -> [Prompt] {
        try WireCoding.decoder.decode([Prompt].self, from: try await agentCall(connection) { $0.prompts(withReply: $1) })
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
            id: id, sourceAppAuditToken: processToken ?? token, direction: .outgoing, transport: .tcp, remoteAddress: address, remotePort: port,
            observedAt: Date())
        let payload = try WireCoding.encoder.encode(envelope)
        let data = try await providerCall(provider) { $0.evaluate(payload: payload, withReply: $1) }
        return (id, try WireCoding.decoder.decode(ProviderEvaluation.self, from: data))
    }
    func report(_ provider: NSXPCConnection, id: UUID, disposition: Action, sequence: UInt64, sent: UInt64, received: UInt64, closed: Bool = false) async throws
        -> Bool
    {
        let report = ProviderReport(
            flowID: id, disposition: disposition,
            observation: TrafficObservation(sequence: sequence, observedAt: Date(), sent: sent, received: received, closed: closed))
        let payload = try WireCoding.encoder.encode(report)
        let data = try await providerCall(provider) { proxy, reply in proxy.report(payload: payload) { reply(Data([$0 ? 1 : 0]), nil) } }
        return data == Data([1])
    }
}

/// Records pushed notifications.
final class ChangeRecorder: NSObject, AgentChangeReceiver, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ChangeNotification] = []
    private let signal = EventSignal()
    func serviceDidChange(payload: Data) {
        guard let value = try? WireCoding.decoder.decode(ChangeNotification.self, from: payload) else { return }
        lock.lock()
        stored.append(value)
        lock.unlock()
        signal.notify()
    }
    /// True once the pushes received satisfy `condition` (checked at every push), false after `timeout` seconds without.
    func waitFor(timeout: TimeInterval = 5, _ condition: @escaping @Sendable (ChangeRecorder) -> Bool) async -> Bool {
        await signal.wait(timeout: timeout) { [unowned self] in condition(self) }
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
        return SubscriptionUpdateResult(info: info, outcome: .updated, applied: true, revision: 2)
    }
}

/// The service's own calls, for tests that act as a scheduler or set up state: they say `.internal` once here instead of at every
/// call. The service itself has no default authority (SRP-SVC-07).
extension ConfigurationService {
    @discardableResult
    func apply(_ change: ConfigurationChange) async throws -> ConfigurationChangeResult { try await apply(change, as: .internal) }
    @discardableResult
    func updateSettings(_ change: SettingsChange) async throws -> UInt64 { try await updateSettings(change, as: .internal) }
    @discardableResult
    func setActiveProfile(_ id: String?) async throws -> ActiveProfileState { try await setActiveProfile(id, as: .internal) }
    func respond(_ reply: PromptReply, principal: AgentPrincipal) async throws -> PromptReplyResult {
        try await respond(reply, principal: principal, as: .internal)
    }
    func resolveIdentityChange(_ reply: IdentityChangeReply, principal: AgentPrincipal) async throws -> IdentityChangeResult {
        try await resolveIdentityChange(reply, principal: principal, as: .internal)
    }
    func removeCodeRequirement(key: String) async throws -> [CodeRequirementRecord] { try await removeCodeRequirement(key: key, as: .internal) }
    func recrypt(_ request: RecryptRequest) async throws -> RecryptResult { try await recrypt(request, as: .internal) }
}
