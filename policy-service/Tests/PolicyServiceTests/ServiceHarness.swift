import Clocks
import CryptoKit
import FileSystemPort
import Foundation
import PolicyCore
import PortsTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Testing
import TrafficStats
import PolicyWire
import PolicyWireTestSupport

@testable import PolicyService

/// Lets a test await something a recorder receives (an XPC push) instead of polling for it: the recorder calls `notify()` after every
/// change, and each waiter's condition is checked then. The timeout is real time and only ends a wait that a regression made endless,
/// so a missing event fails instead of hanging.
final class EventSignal: @unchecked Sendable {
    private struct Waiter {
        let condition: @Sendable () -> Bool
        let continuation: CheckedContinuation<Bool, Never>
    }
    private let lock = NSLock()
    private var waiters: [UUID: Waiter] = [:]

    func notify() {
        let ready = lock.withLock { () -> [CheckedContinuation<Bool, Never>] in
            let met = waiters.filter { $0.value.condition() }
            for id in met.keys { waiters[id] = nil }
            return met.values.map(\.continuation)
        }
        for continuation in ready { continuation.resume(returning: true) }
    }

    /// True once `condition` holds, false when it did not within `timeout` seconds.
    func wait(timeout: TimeInterval = 5, until condition: @escaping @Sendable () -> Bool) async -> Bool {
        let id = UUID()
        let timer = Task {
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            self.expire(id)
        }
        let met = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let ready = lock.withLock { () -> Bool in
                if condition() { return true }
                waiters[id] = Waiter(condition: condition, continuation: continuation)
                return false
            }
            if ready { continuation.resume(returning: true) }
        }
        timer.cancel()
        return met
    }

    private func expire(_ id: UUID) {
        let waiter = lock.withLock { () -> Waiter? in
            defer { waiters[id] = nil }
            return waiters[id]
        }
        waiter?.continuation.resume(returning: false)
    }
}

/// For the few states that change only when the system tears an XPC connection down, which nothing in the test can await. Polls in real
/// time (the one wait on the wall clock the service tests keep, with `EventSignal`'s timeout).
func waitForTeardown(_ timeout: TimeInterval = 5, _ condition: @escaping () async -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !(await condition()) {
        if Date() > end { return false }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    return true
}

/// Sends one call and reports whether its reply block ran (true) or the connection failed first (false). A call that does neither within
/// `timeout` records an issue at the caller.
func replyDelivered(
    _ connection: NSXPCConnection, timeout: Duration = .seconds(5), sourceLocation: SourceLocation = #_sourceLocation,
    _ send: (AnyObject, @escaping @Sendable () -> Void) -> Void
) async -> Bool {
    let outcome = GuardedValue<Bool?>(nil)
    let done = Occurrence()
    let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
        outcome.mutate { if $0 == nil { $0 = false } }
        done.fulfill()
    }
    send(proxy as AnyObject) {
        outcome.mutate { if $0 == nil { $0 = true } }
        done.fulfill()
    }
    await done.wait(timeout: timeout, "reply or failure", sourceLocation: sourceLocation)
    return outcome.value ?? false
}

/// One agent call that is expected to be answered: the reply's data and error text, or nil when the connection failed first or nothing
/// came back within `timeout` (which records an issue at the caller).
func agentReply(
    _ connection: NSXPCConnection, timeout: Duration = .seconds(5), sourceLocation: SourceLocation = #_sourceLocation,
    _ send: (any AgentRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void
) async -> (data: Data?, error: String?)? {
    let answer = GuardedValue<(data: Data?, error: String?)?>(nil)
    let done = Occurrence()
    guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in done.fulfill() }) as? AgentRPC else { return nil }
    send(proxy) { data, error in
        answer.mutate { if $0 == nil { $0 = (data, error) } }
        done.fulfill()
    }
    await done.wait(timeout: timeout, "reply or failure", sourceLocation: sourceLocation)
    return answer.value
}

/// Expects `body` to fail with exactly `expected`, as the service's reply error.
func expectFailure(_ expected: ServiceReplyError, _ body: () async throws -> Void, sourceLocation: SourceLocation = #_sourceLocation) async {
    await #expect(throws: expected, sourceLocation: sourceLocation) { try await body() }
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
    /// Owns the folder: it goes when the harness is released, and a harness that restarts on it keeps it.
    let scratch: ScratchFolder
    let clock: MutableClock?
    let coordinator: PolicyCoordinator
    let configuration: ConfigurationService
    let hub: TrafficStatsHub
    let providerServer: AuthenticatedProviderListener
    let agentServer: AuthenticatedAgentListener
    let pin: PeerCodePin
    let token: Data
    let executablePath: String
    let configStore: EncryptedConfigurationStore
    let keys = StaticKeys()
    let changes: ServiceChangeHub
    let accessLog: ProgramAccessLog
    var connections: [NSXPCConnection] = []
    var guardian: ApplicationIdentityGuard?

    static func make(
        rules: [Rule] = [], groups: [RuleGroup] = [], profiles: [Profile] = [], writers: Set<UInt32>? = nil, admins: Set<UInt32> = [geteuid()],
        bootID: String = "boot:test",
        askDuration: TimeInterval = 30, withSettings: Bool = true, origin: ClientOrigin = .direct, liveness: (any ProcessLivenessChecking)? = nil,
        subscriptions: (any SubscriptionManaging)? = nil, restarting previous: ServiceHarness? = nil, activeProfileID: String? = nil,
        clock: (any WallClock)? = nil,
        identityGuard: ApplicationIdentityGuard? = nil, keys keyProvider: (any ConfigurationKeyProvider)? = nil, keyID: String = "k1",
        dns: DNSTelemetryHub? = nil, processResolver: (any DNSProcessResolving)? = nil, geo: (any GeoLocationProviding)? = nil,
        queryIdentity: (any DNSQueryIdentityResolving)? = nil, codeSigning: (any CodeSigningInspecting)? = nil
    ) async throws -> ServiceHarness {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(#require(identity.codeDirectoryHash))
        let scratch = previous?.scratch ?? ScratchFolder("service")
        let directory = try previous?.directory ?? scratch.privateDirectory()
        let keys: any ConfigurationKeyProvider = keyProvider ?? StaticKeys()
        let store = EncryptedConfigurationStore(url: directory.appendingPathComponent("configuration.enc"), keys: keys)
        if previous == nil {
            let initial = Configuration(policy: Policy(rules: rules, groups: groups), profiles: profiles)
            _ = try await store.save(initial, keyIdentifier: keyID, expectedRevision: nil)
        }
        let storedConfiguration = try await store.load()
        let loaded = try #require(storedConfiguration)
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
        dns?.follow(changes)
        dns?.setOthersHiddenProvider { await configuration.enforcedSettings().hideConnectionsFromOtherUsers }
        changes.setStateProvider { principal in
            let summary = await configuration.summary(for: principal.userID)
            return ChangeState(
                revisions: summary.revisions, activeProfileID: summary.activeProfileID,
                pendingPromptCount: await coordinator.pendingPromptCount(for: principal),
                filterMismatchCount: configuration.filterVerifier.mismatchCount)
        }
        let provider = AuthenticatedProviderListener(
            listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, flowResolver: flowResolver,
            dns: DNSAttributionService.makeDefault(identity: resolver, clock: wallClock), traffic: hub, bootID: bootID,
            verifier: configuration.filterVerifier, dnsTelemetry: dns,
            processResolver: processResolver ?? AuditDNSProcessResolver(identity: resolver, clock: wallClock),
            dnsBlockingEnabled: { await configuration.enforcedSettings().blocksNames },
            failMode: { await configuration.enforcedSettings().filterFailMode },
            queryIdentity: queryIdentity ?? TrustedDNSQueryIdentityResolver(resolver: flowResolver, clock: wallClock))
        let accessLog = ProgramAccessLog(url: directory.appendingPathComponent("access"), clock: wallClock, fileSystem: LiveFileSystem())
        let agent = AuthenticatedAgentListener(
            listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, configuration: configuration, traffic: hub,
            writers: ConfigurationWriters(listed: writers.map { Array($0) }, membership: FixedGroupMembership.admins(admins)),
            subscriptions: subscriptions, changes: changes, originClassifier: FixedClientOrigin(origin), dnsTelemetry: dns, accessLog: accessLog)
        provider.activate()
        agent.activate()
        let harness = ServiceHarness(
            directory: directory, scratch: scratch, coordinator: coordinator, configuration: configuration, hub: hub,
            provider: provider, agent: agent, pin: pin, token: token, path: identity.executablePath ?? "", store: store, changes: changes, accessLog: accessLog)
        harness.guardian = identityGuard
        return harness
    }
    private init(
        directory: URL, scratch: ScratchFolder, coordinator: PolicyCoordinator, configuration: ConfigurationService, hub: TrafficStatsHub,
        provider: AuthenticatedProviderListener, agent: AuthenticatedAgentListener, pin: PeerCodePin, token: Data, path: String,
        store: EncryptedConfigurationStore, changes: ServiceChangeHub, accessLog: ProgramAccessLog
    ) {
        self.directory = directory
        self.scratch = scratch
        clock = nil
        self.coordinator = coordinator
        self.configuration = configuration
        self.hub = hub
        providerServer = provider
        agentServer = agent
        self.pin = pin
        self.token = token
        executablePath = path
        configStore = store
        self.changes = changes
        self.accessLog = accessLog
    }
    func shutdown() async {
        for connection in connections { connection.invalidate() }
        await providerServer.stop()
        await agentServer.stop()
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
