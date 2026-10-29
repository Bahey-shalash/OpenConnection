import Clocks
import Foundation
import Network
import NetworkExtension
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import DNSResolver
import SystemConfiguration

// Original NEDNSProxyProvider. Vendor evidence only establishes that the installed product declares a
// provider class named LSDNSProxyProvider for the `com.apple.networkextension.dns-proxy` slot and the
// `dns-proxy-systemextension` entitlement. Everything below is our own design.

enum DNSProxyError: Error, Equatable { case alreadyStarted, noUsableSystemResolver, invalidBundleConfiguration, serviceUnavailable, stopped }

/// Where `startProxy` fetches the settings the app stored with the service (the pinned service channel).
protocol DNSStoredSettingsSource: AnyObject, Sendable {
    func storedProxySettings() async throws -> [String: Any]
    func invalidate()
}

/// Maps the OS-reported system DNS settings to our resolver endpoints. Only addresses and
/// authenticated names present in those settings are used; nothing is invented.
enum DNSProxySystemResolvers {
    static func endpoints(from settings: [NEDNSSettings]?) throws -> (primary: ResolverEndpoint, secondary: ResolverEndpoint?) {
        var found: [ResolverEndpoint] = []
        for entry in settings ?? [] {
            for server in entry.servers {
                let endpoint: ResolverEndpoint?
                switch entry.dnsProtocol {
                case .cleartext:
                    endpoint = try? ResolverEndpoint(kind: .udp, host: server)
                case .TLS:
                    endpoint = try? ResolverEndpoint(kind: .tls, host: server, serverName: (entry as? NEDNSOverTLSSettings)?.serverName)
                case .HTTPS:
                    if let url = (entry as? NEDNSOverHTTPSSettings)?.serverURL, let host = url.host {
                        endpoint = try? ResolverEndpoint(kind: .https, host: host, port: UInt16(url.port ?? 443), url: url)
                    } else {
                        endpoint = nil
                    }
                @unknown default: endpoint = nil
                }
                if let endpoint, !found.contains(endpoint) { found.append(endpoint) }
            }
        }
        guard let primary = found.first else { throw DNSProxyError.noUsableSystemResolver }
        return (primary, found.dropFirst().first)
    }
    /// The resolvers macOS itself uses (`State:/Network/Global/DNS`, plain DNS). `systemDNSSettings` stayed empty for the whole
    /// life of the proxy in the test VM, while mDNSResponder kept sending its queries to these servers.
    static func endpoints(fromServers servers: [String]) throws -> (primary: ResolverEndpoint, secondary: ResolverEndpoint?) {
        var found: [ResolverEndpoint] = []
        // Routable addresses first: a scoped link-local resolver (fe80::…%en0) answered slowly in the test VM.
        let ordered = servers.filter { !$0.contains("%") } + servers.filter { $0.contains("%") }
        for server in ordered { if let endpoint = try? ResolverEndpoint(kind: .udp, host: server), !found.contains(endpoint) { found.append(endpoint) } }
        guard let primary = found.first else { throw DNSProxyError.noUsableSystemResolver }
        return (primary, found.dropFirst().first)
    }
    static func globalServers() -> [String] {
        let value = SCDynamicStoreCopyValue(nil, "State:/Network/Global/DNS" as CFString) as? [String: Any]
        return value?[kSCPropNetDNSServerAddresses as String] as? [String] ?? []
    }
    /// What the provider uses: the NetworkExtension view when it has one, otherwise the global configuration.
    static func current(_ settings: [NEDNSSettings]?) -> (primary: ResolverEndpoint, secondary: ResolverEndpoint?)? {
        (try? endpoints(from: settings)) ?? (try? endpoints(fromServers: globalServers()))
    }
}

// MARK: Flow adapters

private final class FlowCloser: @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false
    func once(_ body: () -> Void) {
        lock.lock()
        let first = !closed
        closed = true
        lock.unlock()
        if first { body() }
    }
}

@available(macOS 15.4, *)
final class NEUDPFlowIO: DNSDatagramIO, @unchecked Sendable {
    /// The SDK's nw_endpoint_t-based datagram calls are not imported into Swift (verified by compiling
    /// against the installed MacOSX SDK), so the endpoint objects of the older API are carried opaquely.
    /// `NWEndpoint` is ambiguous between NetworkExtension and Network here, hence the inferred cast.
    struct Peer: @unchecked Sendable {
        let raw: AnyObject
        /// Runs `body` with this peer as a one-element array of whatever endpoint class the SDK expects.
        func withEndpoints<T>(_ body: ([T]) -> Void) -> Bool {
            guard let typed = raw as? T else { return false }
            body([typed])
            return true
        }
    }
    private let flow: NEAppProxyUDPFlow
    private let closer = FlowCloser()
    init(_ flow: NEAppProxyUDPFlow) { self.flow = flow }
    func open() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            flow.open(withLocalFlowEndpoint: nil) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
    @available(macOS, deprecated: 15.0, message: "Only the pre-15 datagram API is visible to Swift; see Peer.")
    func read() async throws -> [(Data, Peer)] {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[(Data, Peer)], Error>) in
            flow.readDatagrams { datagrams, endpoints, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let datagrams, let endpoints, datagrams.count == endpoints.count else {
                    continuation.resume(throwing: DNSProxyError.invalidBundleConfiguration)
                    return
                }
                continuation.resume(returning: Array(zip(datagrams, endpoints.map { Peer(raw: $0) })))
            }
        }
    }
    @available(macOS, deprecated: 15.0, message: "Only the pre-15 datagram API is visible to Swift; see Peer.")
    func write(_ data: Data, to peer: Peer) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let sent = peer.withEndpoints { endpoints in
                flow.writeDatagrams([data], sentBy: endpoints) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
            if !sent { continuation.resume(throwing: DNSProxyError.invalidBundleConfiguration) }
        }
    }
    func close(_ error: Error?) {
        closer.once {
            flow.closeReadWithError(error)
            flow.closeWriteWithError(error)
        }
    }
}

@available(macOS 15.4, *)
final class NETCPFlowIO: DNSStreamIO, @unchecked Sendable {
    private let flow: NEAppProxyTCPFlow
    private let closer = FlowCloser()
    init(_ flow: NEAppProxyTCPFlow) { self.flow = flow }
    func open() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            flow.open(withLocalFlowEndpoint: nil) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
    func read() async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            flow.readData { data, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: data ?? Data()) }
            }
        }
    }
    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            flow.write(data) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
    func close(_ error: Error?) {
        closer.once {
            flow.closeReadWithError(error)
            flow.closeWriteWithError(error)
        }
    }
}

// MARK: Provider

/// Receives the system's DNS flows, forwards each query through the resolver package and returns the
/// answer. Returning false from handleNewFlow (not configured, stopped, flow limit) rejects the flow. In the test VM
/// (macOS 27) a rejected flow was not resolved by the system either, so rejecting is kept to those cases.
@available(macOS 15.4, *)
@objc(OpenConnectionDNSProxyProvider)
final class XPCDNSProxyProvider: NEDNSProxyProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var engine: DNSProxyEngine?
    private var sink: XPCDNSObservationSink?
    private var router: DNSRoutedUpstream?
    private var watcher: DNSActiveProfileWatcher?
    private var reporter: DNSTelemetryReporter?
    /// The settings fetch of a start without options, and its channel; a stop cancels both (BUG-PLAT-04).
    private var startTask: Task<Void, Never>?
    private var settingsChannel: (any DNSStoredSettingsSource)?
    private var stopped = false
    /// Seams for tests: the stored-settings channel, the pause between fetch attempts and the clock. The OS creates this class, so the
    /// live clock is its default; everything the provider builds (the sink, the resolver, the telemetry, the flow watch) gets this one.
    var clock: any WallClock = SystemClock()
    var makeSettingsSource: (() throws -> any DNSStoredSettingsSource)?
    var settingsRetryInterval: TimeInterval = 1

    /// Overrides the active-profile source (tests, other transports). When nil, the service channel itself is the source:
    /// `ProviderRPC.activeDNSProfile` over the same pinned connection the attribution sink uses, so a profile switch reaches
    /// the running proxy without a restart. The profile in the settings is only the starting value.
    nonisolated(unsafe) static var activeProfileSourceFactory: (@Sendable () -> (any DNSActiveProfileSource)?)?

    override func startProxy(options: [String: Any]? = nil, completionHandler: @escaping (Error?) -> Void) {
        lock.withLock { stopped = false }
        if options?[DNSProxySettings.optionsKey] != nil {
            start(options: options, completionHandler: completionHandler)
            return
        }
        // macOS 27 does not pass NEDNSProxyProviderProtocol.providerConfiguration as start options (seen in the test VM: the
        // options lacked it while the saved configuration had it), and NEDNSProxyManager in the extension sees only its own,
        // empty configuration. The app stores the same settings with the service; fetch them over the pinned channel. At boot the
        // service may still be starting, so keep asking for a while.
        let channel: any DNSStoredSettingsSource
        do { channel = try makeSettingsSource?() ?? XPCDNSObservationSink.fromBundle(clock: clock) } catch {
            Log.error(.dns, "DNS proxy could not start: \(error)")
            completionHandler(error)
            return
        }
        let retryInterval = settingsRetryInterval
        // A stop cancels this task and waits for it, so the start completion comes first and nothing is built after the stop.
        lock.lock()
        settingsChannel = channel
        startTask = Task { [self] in
            var stored: [String: Any]?
            for attempt in 0..<Self.settingsAttempts where !Task.isCancelled && !lock.withLock({ stopped }) {
                if let settings = try? await channel.storedProxySettings() {
                    stored = settings
                    break
                }
                if attempt + 1 < Self.settingsAttempts { try? await clock.sleep(for: retryInterval) }
            }
            channel.invalidate()
            guard !lock.withLock({ stopped }) else {
                completionHandler(DNSProxyError.stopped)
                return
            }
            // Nothing stored (service still starting at boot, or settings not pushed yet): run the system-resolver mode, which sends every
            // query where it would go without the proxy, so names are still attributed. Stored settings apply at the next start.
            if stored == nil { Log.error(.dns, "DNS proxy found no stored settings; using the system resolvers until its next start") }
            start(options: [DNSProxySettings.optionsKey: stored ?? DNSProxySettings(source: .system).dictionary()], completionHandler: completionHandler)
        }
        lock.unlock()
    }
    private static let settingsAttempts = 15

    private func start(options: [String: Any]?, completionHandler: @escaping (Error?) -> Void) {
        let clock = self.clock
        do {
            // The settings sit under one namespaced key so extra keys added by the OS cannot be confused for settings.
            let settings = try DNSProxySettings(options: options)
            let system = DNSProxySystemResolvers.current(systemDNSSettings)
            // Each new flow reads the system resolvers again (they change with the network).
            Log.notice(
                .dns,
                "DNS proxy starting: \(systemDNSSettings?.count ?? 0) NetworkExtension DNS setting(s), system resolver "
                    + "\(system == nil ? "not known yet" : "found")"
            )
            // One lazily connected, pinned channel to the service serves attribution and the active-profile poll. Without attribution
            // a missing bundle configuration only means the profile stays at the value in the settings.
            let channel: XPCDNSObservationSink? =
                settings.recordAttribution ? try XPCDNSObservationSink.fromBundle(clock: clock) : (try? XPCDNSObservationSink.fromBundle(clock: clock))
            let sink = settings.recordAttribution ? channel : nil
            let delay = settings.secondaryDelay
            let timeout = settings.queryTimeout
            // One transport for every upstream this start builds, so DoH connections are reused across routes.
            let transport = NetworkDNSTransport(clock: clock)
            let router = DNSRoutedUpstream(table: settings.routingTable, activeProfile: settings.activeProfile, systemResolvers: system) { primary, secondary in
                try ResolverUpstream(primary: primary, secondary: secondary, secondaryDelay: delay, timeout: timeout, clock: clock, transport: transport)
            }
            // Dashboard and log: statistics are kept in memory for two minutes and reported to the service; log records only while someone watches.
            let collector = DNSTelemetryCollector(clock: clock)
            if case .encrypted(let primary, let secondary) = settings.routingTable.base { collector.setConfigured(primary: primary, secondary: secondary) }
            let reporter = channel.map { DNSTelemetryReporter(collector: collector, sink: $0, clock: clock) }
            // Blocked names are answered here (Pi-hole style); the service decides, and a service that cannot answer in time means "resolve normally".
            let blocker = channel.map { DNSBlockGate(checker: $0, clock: clock) }
            let handler = DNSQueryHandler(
                upstream: router, sink: sink, maximumUDPPayload: settings.maximumUDPPayload, telemetry: reporter == nil ? nil : collector, blocker: blocker,
                clock: clock)
            let limits = DNSProxyLimits(
                maximumFlows: settings.maximumConcurrentFlows, maximumQueriesInFlightPerFlow: settings.maximumQueriesInFlightPerFlow,
                idleTimeout: settings.flowIdleTimeout)
            let profileSource: (any DNSActiveProfileSource)? = Self.activeProfileSourceFactory?() ?? channel
            let watcher = profileSource.map { DNSActiveProfileWatcher(source: $0, router: router, clock: clock) }
            lock.lock()
            guard engine == nil, !stopped else {
                let error = stopped ? DNSProxyError.stopped : DNSProxyError.alreadyStarted
                lock.unlock()
                channel?.invalidate()
                throw error
            }
            engine = DNSProxyEngine(handler: handler, limits: limits, clock: clock)
            self.sink = channel
            self.router = router
            self.watcher = watcher
            self.reporter = reporter
            lock.unlock()
            watcher?.start()
            reporter?.start()
            completionHandler(nil)
        } catch {
            Log.error(.dns, "DNS proxy could not start: \(error)")
            completionHandler(error)
        }
    }

    override func stopProxy(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        lock.lock()
        stopped = true
        let starting = startTask
        let fetching = settingsChannel
        startTask = nil
        settingsChannel = nil
        let stopping = engine
        let closing = sink
        let watching = watcher
        let reporting = reporter
        engine = nil
        sink = nil
        router = nil
        watcher = nil
        reporter = nil
        lock.unlock()
        watching?.stop()
        reporting?.stop()
        starting?.cancel()
        fetching?.invalidate()
        Task {
            // A start still fetching its settings ends now and calls its completion (with `stopped`) before this one.
            await starting?.value
            await stopping?.stop()
            closing?.invalidate()
            completionHandler()
        }
    }

    override func handleNewFlow(_ flow: NEAppProxyFlow) -> Bool {
        guard let engine = currentEngine() else { return false }
        // The OS can change the system resolvers with the network; exceptions to the system resolver follow it.
        currentRouter()?.setSystemResolvers(DNSProxySystemResolvers.current(systemDNSSettings))
        let token = flow.metaData.sourceAppAuditToken
        if let tcp = flow as? NEAppProxyTCPFlow { return engine.acceptStreamFlow(NETCPFlowIO(tcp), appAuditToken: token) }
        if let udp = flow as? NEAppProxyUDPFlow { return engine.acceptDatagramFlow(NEUDPFlowIO(udp), appAuditToken: token) }
        return false
    }

    private func currentEngine() -> DNSProxyEngine? {
        lock.lock()
        defer { lock.unlock() }
        return engine
    }
    private func currentRouter() -> DNSRoutedUpstream? {
        lock.lock()
        defer { lock.unlock() }
        return router
    }

    /// Switches the active profile for queries that start from now on.
    func applyActiveProfile(_ id: String?) { currentRouter()?.setActiveProfile(id) }
}

// MARK: Attribution transport

/// Sends completed DNS exchanges to the policy service's provider-role endpoint. The connection is
/// code-pinned exactly like the filter bridge's. Unlike filter decisions, an observation is
/// advisory, so this sink connects lazily, never blocks DNS beyond its own deadline, retries after a
/// pause and never replays an old observation: unavailable service means no verified names, not a
/// guess.
final class XPCDNSObservationSink: DNSObservationSink, @unchecked Sendable {
    private enum Destination { case service(String), endpoint(NSXPCListenerEndpoint) }
    private let destination: Destination
    private let pin: PeerCodePin
    private let requestTimeout: TimeInterval
    /// Deadline of the active-profile poll. Longer than an observation's: nothing waits on it.
    var profileTimeout: TimeInterval { max(requestTimeout, 1) }
    private let retryInterval: TimeInterval
    /// Times the call deadlines and the pause before a reconnect (`nextAttempt` is an uptime).
    private let clock: any WallClock
    private let lock = NSLock()
    private var connection: NSXPCConnection?
    private var readyConnection: ObjectIdentifier?
    private var handshaking = false
    private var nextAttempt = -TimeInterval.infinity
    private var invalidated = false

    init(
        serviceName: String, daemonPin: PeerCodePin, requestTimeout: TimeInterval = 0.2, retryInterval: TimeInterval = 2,
        clock: any WallClock = SystemClock()
    ) throws {
        guard !serviceName.isEmpty,
            serviceName.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46].contains($0) }),
            requestTimeout > 0, retryInterval >= 0
        else { throw DNSProxyError.invalidBundleConfiguration }
        destination = .service(serviceName)
        pin = daemonPin
        self.requestTimeout = requestTimeout
        self.retryInterval = retryInterval
        self.clock = clock
    }
    /// Anonymous endpoints allow a real local transport test without a launchd service.
    init(
        endpoint: NSXPCListenerEndpoint, daemonPin: PeerCodePin, requestTimeout: TimeInterval = 0.2, retryInterval: TimeInterval = 2,
        clock: any WallClock = SystemClock()
    ) {
        destination = .endpoint(endpoint)
        pin = daemonPin
        self.requestTimeout = requestTimeout
        self.retryInterval = retryInterval
        self.clock = clock
    }
    /// Same signed-Info.plist metadata as the filter provider; absent metadata refuses startup.
    static func fromBundle(_ bundle: Bundle = .main, clock: any WallClock) throws -> XPCDNSObservationSink {
        guard let service = bundle.object(forInfoDictionaryKey: "OpenConnectionPolicyServiceName") as? String,
            let team = bundle.object(forInfoDictionaryKey: "OpenConnectionPolicyTeamIdentifier") as? String,
            let identifier = bundle.object(forInfoDictionaryKey: "OpenConnectionPolicyBundleIdentifier") as? String
        else { throw DNSProxyError.invalidBundleConfiguration }
        return try XPCDNSObservationSink(serviceName: service, daemonPin: .developer(team: team, bundleIdentifier: identifier), clock: clock)
    }

    func invalidate() {
        lock.lock()
        invalidated = true
        let old = connection
        connection = nil
        lock.unlock()
        old?.invalidate()
    }

    static func envelope(_ observation: DNSExchangeObservation) -> DNSObservationEnvelope? {
        guard observation.appAuditToken.count == AuditProcessIdentity.auditTokenByteCount else { return nil }
        let host = observation.resolver.host
        let numeric = IPv4Address(host) != nil || IPv6Address(host) != nil
        // The configured transport is reported even when UDP later fell back to TCP inside the
        // resolver; attribution compares a lookup with itself, so the label is informational.
        return DNSObservationEnvelope(
            appAuditToken: observation.appAuditToken, query: observation.query, response: observation.response,
            resolverHost: host, resolverAddress: numeric ? host : nil,
            resolverPort: observation.resolver.port, resolverTransport: DNSResolverTransport(observation.resolver.kind))
    }

    func record(_ observation: DNSExchangeObservation) async -> Bool {
        guard let envelope = Self.envelope(observation), let payload = try? WireCoding.encoder.encode(envelope), payload.count <= 262_144,
            let (connection, needsHandshake) = activeConnection()
        else { return false }
        // DNS bytes are sent only after the pinned peer has answered `ready`: a reply is accepted only
        // from a peer meeting the code requirement, whereas a request may be delivered before the
        // requirement is enforced (observed with anonymous listeners in the tests).
        if needsHandshake {
            let ready = await exchange(connection) { $0.ready(withReply: $1) }
            finishHandshake(connection, succeeded: ready)
            guard ready else {
                drop(connection)
                return false
            }
        }
        return await exchange(connection) { $0.observeDNS(payload: payload, withReply: $1) }
    }

    private func finishHandshake(_ connection: NSXPCConnection, succeeded: Bool) {
        lock.lock()
        defer { lock.unlock() }
        handshaking = false
        if succeeded, self.connection === connection { readyConnection = ObjectIdentifier(connection) }
    }

    private func exchange(_ connection: NSXPCConnection, _ send: (any ProviderRPC, @escaping @Sendable (Bool) -> Void) -> Void) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let gate = ReplyGate(continuation)
            guard
                let proxy = connection.remoteObjectProxyWithErrorHandler({ [weak self, weak connection] _ in
                    if let self, let connection { self.drop(connection) }
                    gate.finish(false)
                }) as? ProviderRPC
            else {
                gate.finish(false)
                return
            }
            gate.expire(after: requestTimeout, clock: clock, with: false)
            send(proxy) { gate.finish($0) }
        }
    }

    /// Returns the live connection and whether it still needs its first `ready` round trip. Only one
    /// handshake runs at a time; observations arriving meanwhile are dropped, not queued.
    private func activeConnection() -> (NSXPCConnection, Bool)? {
        lock.lock()
        defer { lock.unlock() }
        guard !invalidated else { return nil }
        if let connection {
            if readyConnection == ObjectIdentifier(connection) { return (connection, false) }
            guard !handshaking else { return nil }
            handshaking = true
            return (connection, true)
        }
        guard clock.uptime() >= nextAttempt else { return nil }
        let created: NSXPCConnection
        switch destination {
        case .service(let name): created = NSXPCConnection(machServiceName: name, options: .privileged)
        case .endpoint(let endpoint): created = NSXPCConnection(listenerEndpoint: endpoint)
        }
        created.setCodeSigningRequirement(pin.requirement)
        created.remoteObjectInterface = NSXPCInterface(with: ProviderRPC.self)
        created.invalidationHandler = { [weak self, weak created] in if let self, let created { self.drop(created) } }
        created.interruptionHandler = { [weak self, weak created] in if let self, let created { self.drop(created) } }
        connection = created
        readyConnection = nil
        handshaking = true
        created.resume()
        return (created, true)
    }
    private func drop(_ failed: NSXPCConnection) {
        lock.lock()
        if connection === failed {
            connection = nil
            readyConnection = nil
            handshaking = false
            nextAttempt = clock.uptime() + retryInterval
        }
        lock.unlock()
        failed.invalidate()
    }
}

private final class ReplyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var timer: Task<Void, Never>?
    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
    func finish(_ value: Bool) {
        lock.lock()
        let current = continuation
        continuation = nil
        let pendingTimer = timer
        timer = nil
        lock.unlock()
        pendingTimer?.cancel()
        current?.resume(returning: value)
    }
    /// Finishes with `value` once `seconds` of elapsed time have passed on `clock`, unless the gate finished before.
    func expire(after seconds: TimeInterval, clock: any WallClock, with value: Bool) {
        let deadline = clock.uptime() + seconds
        let task = Task { [self] in
            do { try await clock.sleep(untilUptime: deadline) } catch { return }
            finish(value)
        }
        lock.lock()
        if continuation == nil { task.cancel() } else { timer = task }
        lock.unlock()
    }
}

// MARK: Active profile over the service channel

extension XPCDNSObservationSink: DNSStoredSettingsSource {}

extension XPCDNSObservationSink: DNSActiveProfileSource {
    /// Asks the service which profile is active. Any failure (service down, handshake not finished, refused, malformed answer)
    /// throws, so the watcher keeps the last known profile; an answer of nil means the service says no profile is active.
    func currentActiveProfile() async throws -> String? {
        guard let (connection, needsHandshake) = activeConnection() else { throw DNSProxyError.serviceUnavailable }
        if needsHandshake {
            let ready = await exchange(connection) { $0.ready(withReply: $1) }
            finishHandshake(connection, succeeded: ready)
            guard ready else {
                drop(connection)
                throw DNSProxyError.serviceUnavailable
            }
        }
        let answer: (Data?, String?) = await withCheckedContinuation { continuation in
            let gate = ProfileReplyGate(continuation)
            guard
                let proxy = connection.remoteObjectProxyWithErrorHandler({ [weak self, weak connection] _ in
                    if let self, let connection { self.drop(connection) }
                    gate.finish(nil, "transport")
                }) as? ProviderRPC
            else {
                gate.finish(nil, "proxy")
                return
            }
            gate.expire(after: max(profileTimeout, 0.2), clock: clock)
            proxy.activeDNSProfile { gate.finish($0, $1) }
        }
        guard answer.1 == nil, let data = answer.0, let reply = try? WireCoding.decoder.decode(ActiveDNSProfileReply.self, from: data) else {
            throw DNSProxyError.serviceUnavailable
        }
        return reply.profileID
    }
}

extension XPCDNSObservationSink {
    /// The proxy settings the app stored with the service (`ProviderRPC.dnsProxySettings`), as the dictionary `DNSProxySettings`
    /// parses. Throws when the service cannot be reached or has none; the caller retries or refuses to start.
    func storedProxySettings() async throws -> [String: Any] {
        guard let (connection, needsHandshake) = activeConnection() else { throw DNSProxyError.serviceUnavailable }
        if needsHandshake {
            let ready = await exchange(connection) { $0.ready(withReply: $1) }
            finishHandshake(connection, succeeded: ready)
            guard ready else {
                drop(connection)
                throw DNSProxyError.serviceUnavailable
            }
        }
        let answer: (Data?, String?) = await withCheckedContinuation { continuation in
            let gate = ProfileReplyGate(continuation)
            guard
                let proxy = connection.remoteObjectProxyWithErrorHandler({ [weak self, weak connection] _ in
                    if let self, let connection { self.drop(connection) }
                    gate.finish(nil, "transport")
                }) as? ProviderRPC
            else {
                gate.finish(nil, "proxy")
                return
            }
            gate.expire(after: max(profileTimeout, 0.2), clock: clock)
            proxy.dnsProxySettings { gate.finish($0, $1) }
        }
        guard answer.1 == nil, let data = answer.0, data.count <= 65_536,
            let dictionary = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { throw DNSProxyError.serviceUnavailable }
        return dictionary
    }
}

private final class ProfileReplyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(Data?, String?), Never>?
    private var timer: Task<Void, Never>?
    init(_ continuation: CheckedContinuation<(Data?, String?), Never>) { self.continuation = continuation }
    func finish(_ data: Data?, _ error: String?) {
        lock.lock()
        let current = continuation
        continuation = nil
        let pendingTimer = timer
        timer = nil
        lock.unlock()
        pendingTimer?.cancel()
        current?.resume(returning: (data, error))
    }
    /// Finishes with the "timeout" error once `seconds` of elapsed time have passed on `clock`, unless the gate finished before.
    func expire(after seconds: TimeInterval, clock: any WallClock) {
        let deadline = clock.uptime() + seconds
        let task = Task { [self] in
            do { try await clock.sleep(untilUptime: deadline) } catch { return }
            finish(nil, "timeout")
        }
        lock.lock()
        if continuation == nil { task.cancel() } else { timer = task }
        lock.unlock()
    }
}

// MARK: DNS dashboard and log over the service channel

extension XPCDNSObservationSink: DNSTelemetrySink {
    func sendMetrics(_ report: DNSMetricsReport) async -> DNSTelemetryAck? {
        guard let payload = try? WireCoding.encoder.encode(report), payload.count <= 65_536 else { return nil }
        return await telemetryCall(payload) { proxy, payload, reply in proxy.sendDNSMetrics(payload: payload, withReply: reply) }
    }
    func sendLogEntries(_ batch: DNSLogBatch) async -> DNSTelemetryAck? {
        guard let payload = try? WireCoding.encoder.encode(batch), payload.count <= 524_288 else { return nil }
        return await telemetryCall(payload) { proxy, payload, reply in proxy.sendDNSLogEntries(payload: payload, withReply: reply) }
    }

    /// Same lazily connected, pinned connection as the attribution; any failure answers nil and the data is dropped, never queued.
    private func telemetryCall(_ payload: Data, _ send: (any ProviderRPC, Data, @escaping @Sendable (Data?, String?) -> Void) -> Void) async -> DNSTelemetryAck?
    {
        guard let data = await providerCall(payload, timeout: max(profileTimeout, 0.2), send) else { return nil }
        return try? WireCoding.decoder.decode(DNSTelemetryAck.self, from: data)
    }

    /// One request on the shared pinned connection: handshake if needed, then `send`, answered within `timeout`. nil on any failure or error string.
    fileprivate func providerCall(_ payload: Data, timeout: TimeInterval, _ send: (any ProviderRPC, Data, @escaping @Sendable (Data?, String?) -> Void) -> Void)
        async -> Data?
    {
        guard let (connection, needsHandshake) = activeConnection() else { return nil }
        if needsHandshake {
            let ready = await exchange(connection) { $0.ready(withReply: $1) }
            finishHandshake(connection, succeeded: ready)
            guard ready else {
                drop(connection)
                return nil
            }
        }
        let answer: (Data?, String?) = await withCheckedContinuation { continuation in
            let gate = ProfileReplyGate(continuation)
            guard
                let proxy = connection.remoteObjectProxyWithErrorHandler({ [weak self, weak connection] _ in
                    if let self, let connection { self.drop(connection) }
                    gate.finish(nil, "transport")
                }) as? ProviderRPC
            else {
                gate.finish(nil, "proxy")
                return
            }
            gate.expire(after: timeout, clock: clock)
            send(proxy, payload) { gate.finish($0, $1) }
        }
        guard answer.1 == nil else { return nil }
        return answer.0
    }
}

// MARK: DNS blocking over the service channel

extension XPCDNSObservationSink: DNSBlockChecking {
    /// Deadline of one blocking request. The gate's own deadline is the same, so a slow service costs the query at most this long.
    static let blockRequestTimeout: TimeInterval = 0.15

    /// `ProviderRPC.dnsBlockDecisions`: the service resolves each token to the process itself; the proxy sends names and tokens only.
    func check(_ queries: [DNSBlockQuery]) async -> [DNSBlockCheckResult] {
        let unavailable = [DNSBlockCheckResult](repeating: .unavailable, count: queries.count)
        guard !queries.isEmpty, queries.count <= DNSBlockRequest.maximumQueries,
            let payload = try? WireCoding.encoder.encode(DNSBlockRequest(queries: queries)), payload.count <= 65_536,
            let data = await providerCall(
                payload, timeout: Self.blockRequestTimeout, { proxy, payload, reply in proxy.dnsBlockDecisions(payload: payload, withReply: reply) }),
            let reply = try? WireCoding.decoder.decode(DNSBlockReply.self, from: data), reply.answers.count == queries.count
        else { return unavailable }
        return reply.answers.map { answer in
            guard answer.blocked else { return .allowed }
            guard let rule = answer.ruleID else { return .allowed }
            return .blocked(DNSBlockVerdict(ruleID: rule, groupID: answer.groupID))
        }
    }
}
