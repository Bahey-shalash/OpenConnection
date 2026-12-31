import Clocks
import Foundation
import NetworkExtension
import PolicyWire
import ProcessIdentityBoundary
import DNSProxyCore
import DNSResolver

// Original NEDNSProxyProvider. Vendor evidence only establishes that the installed product declares a
// provider class named LSDNSProxyProvider for the `com.apple.networkextension.dns-proxy` slot and the
// `dns-proxy-systemextension` entitlement. Everything below is our own design.

enum DNSProxyError: Error, Equatable { case alreadyStarted, noUsableSystemResolver, invalidBundleConfiguration, serviceUnavailable, stopped }

/// Receives the system's DNS flows, forwards each query through the resolver package and returns the
/// answer. Returning false from handleNewFlow (not configured, stopped, flow limit) rejects the flow. In the test VM
/// (macOS 27) a rejected flow was not resolved by the system either, so rejecting is kept to those cases.
///
/// The provider starts and stops the proxy; `DNSProxyComposition` builds it and `DNSStoredSettingsFetch` gets its settings when
/// macOS starts it without any (SRP-PLAT-04), switching over when they arrive after the start or change while it runs. Every mutable
/// field is guarded by `lock`.
@available(macOS 15.4, *)
@objc(OpenConnectionDNSProxyProvider)
final class XPCDNSProxyProvider: NEDNSProxyProvider {
    private let lock = NSLock()
    private var engine: DNSProxyEngine?
    private var sink: XPCDNSObservationSink?
    private var router: DNSRoutedUpstream?
    private var transport: NetworkDNSTransport?
    /// Runs from the first start to the stop.
    private var networkWatch: AnyObject?
    /// When the running proxy was last given the system resolvers; nil when it has yet to get them all.
    private var resolversReadAt: TimeInterval?
    /// Until when a reading may still give the resolvers of the network before.
    private var resolversSettleAt: TimeInterval = 0
    /// macOS says when they change (`networkWatch`), and new flows share a reading for this long: a page opens dozens of flows at once, and each
    /// reading asks macOS twice. The NetworkExtension view may follow a change a little later, so for as long after one every flow reads them.
    static let resolversStayFresh: TimeInterval = 5
    private var watcher: DNSActiveProfileWatcher?
    private var reporter: DNSTelemetryReporter?
    /// The settings fetch of a start without options or after a change, and its channel; a stop cancels both (BUG-PLAT-04). One runs at a time.
    private var settingsTask: Task<Bool, Never>?
    private var isFetchingSettings = false
    private var settingsChannel: (any DNSStoredSettingsSource)?
    private var stopped = false
    /// The settings the running proxy was built from.
    private var running: DNSProxySettings?
    var settingsInUse: DNSProxySettings? { lock.withLock { running } }
    /// Seams for tests: the stored-settings channel, the pause between fetch attempts and the clock. The OS creates this class, so the
    /// live clock is its default; everything the provider builds (the sink, the resolver, the telemetry, the flow watch) gets this one.
    var clock: any WallClock = SystemClock()
    var makeSettingsSource: (() throws -> any DNSStoredSettingsSource)?
    var makeServiceChannel: (() throws -> XPCDNSObservationSink)?
    var savedSettings: any DNSSavedSettingsStore = EncryptedDNSSavedSettings.live
    var settingsRetryInterval: TimeInterval = 1
    var log = ServiceLog.shared
    var watchNetwork: (@escaping @Sendable (Bool) -> Void) -> AnyObject? = { NetworkChangeWatch(onChange: $0) }
    lazy var systemResolvers: () -> (DNSRoutedUpstream.SystemResolvers?, scoped: [DNSScopedResolvers]) = { [unowned self] in
        (DNSProxySystemResolvers.current(systemDNSSettings), DNSProxySystemResolvers.scoped(systemDNSSettings))
    }

    override func startProxy(options: [String: Any]? = nil, completionHandler: @escaping (Error?) -> Void) {
        lock.withLock { stopped = false }
        // macOS 27 does not pass NEDNSProxyProviderProtocol.providerConfiguration as start options (seen in the test VM: the
        // options lacked it while the saved configuration had it), and NEDNSProxyManager in the extension sees only its own,
        // empty configuration. The app stores the same settings with the service; fetch them over the pinned channel. At boot the
        // service may still be starting, so keep asking for a while. Options that do come were saved when the proxy was last turned on, so they
        // are older than what the service has, and count only where nothing else is there.
        let channel: any DNSStoredSettingsSource
        do { channel = try makeSettingsSource?() ?? Self.serviceChannel(clock: clock) } catch {
            guard options?[DNSProxySettings.optionsKey] == nil else {
                start(options: options, completionHandler: completionHandler)
                return
            }
            log.error(.dns, "DNS proxy could not start", detail: "\(error)")
            completionHandler(error)
            return
        }
        let fetch = DNSStoredSettingsFetch(source: channel, retryInterval: settingsRetryInterval, clock: clock)
        let completion = NECompletion(handler: completionHandler)
        let saved = savedSettings.load().flatMap(usableSettings) ?? (try? DNSProxySettings(options: options))
        // A stop cancels this task and waits for it, so the start completion comes first and nothing is built after the stop.
        lock.lock()
        settingsChannel = channel
        isFetchingSettings = true
        settingsTask = Task { [self] in
            defer { lock.withLock { isFetchingSettings = false } }
            await fetchThenStart(fetch, channel: channel, saved: saved, completion: completion)
            return true
        }
        lock.unlock()
    }

    /// The rest of a start, inside the start task. `saved` is what to run with when the service has nothing usable.
    private func fetchThenStart(
        _ fetch: DNSStoredSettingsFetch, channel: any DNSStoredSettingsSource, saved: DNSProxySettings?, completion: NECompletion<Error?>
    ) async {
        // With a saved copy there is nothing to wait for: one attempt picks up a change the user just made, and otherwise the copy is used.
        let stored = await fetch.run(attempts: saved == nil ? DNSStoredSettingsFetch.attempts : 1) { lock.withLock { stopped } }
        guard !lock.withLock({ stopped }) else {
            channel.invalidate()
            completion(DNSProxyError.stopped)
            return
        }
        if let stored, usableSettings(stored) != nil {
            channel.invalidate()
            savedSettings.save(stored)
            start(options: [DNSProxySettings.optionsKey: stored], completionHandler: completion.handler)
            return
        }
        // The service does not answer (still starting at boot, or stopped), or with settings this version cannot run. The user's saved settings
        // carry on where there are any. On the first start ever, or with nothing stored yet, run the system-resolver mode, which sends every
        // query where it would go without the proxy, so names are still attributed. Either way it lasts only until the service answers.
        let problem = stored == nil ? "cannot get its settings from the service" : "cannot use the settings the service has"
        log.error(.dns, "DNS proxy \(problem); using \(saved == nil ? "the system resolvers" : "its saved settings") for now")
        start(
            options: [DNSProxySettings.optionsKey: saved?.dictionary() ?? DNSProxySettings(source: .system).dictionary()],
            completionHandler: completion.handler)
        // The service did answer. The watcher sees when its settings change again.
        guard stored == nil else {
            channel.invalidate()
            return
        }
        let late = await fetch.runUntilAnswered { lock.withLock { stopped } }
        channel.invalidate()
        if let late { await switchToStoredSettings(late) }
    }

    /// The service's settings changed: fetches the proxy's own and switches to them. macOS does not start a running DNS proxy again when its
    /// configuration is saved (seen in the test VM), and a restart would let lookups pass it for a moment. False when the service did not
    /// answer, or while another fetch runs.
    func adoptStoredSettings() async -> Bool {
        let fetching = lock.withLock { () -> Task<Bool, Never>? in
            guard engine != nil, !stopped, !isFetchingSettings, let channel = try? makeSettingsSource?() ?? Self.serviceChannel(clock: clock) else {
                return nil
            }
            isFetchingSettings = true
            settingsChannel = channel
            let task = Task { [self] in
                defer { lock.withLock { isFetchingSettings = false } }
                let stored = try? await channel.storedProxySettings()
                channel.invalidate()
                guard let stored, !lock.withLock({ stopped }) else { return false }
                await switchToStoredSettings(stored)
                return true
            }
            settingsTask = task
            return task
        }
        return await fetching?.value ?? false
    }

    private func start(options: [String: Any]?, completionHandler: @escaping (Error?) -> Void) {
        do {
            // The settings sit under one namespaced key so extra keys added by the OS cannot be confused for settings.
            let settings = try DNSProxySettings(options: options)
            let (graph, channel) = try build(settings)
            lock.lock()
            guard engine == nil, !stopped else {
                let error = stopped ? DNSProxyError.stopped : DNSProxyError.alreadyStarted
                lock.unlock()
                channel?.invalidate()
                throw error
            }
            install(graph, channel, settings)
            networkWatch = watchNetwork { [weak self] network in self?.networkChanged(network) }
            // Before the lock opens: a stop right after it would find them not started, and nothing would stop them later.
            graph.watcher?.start()
            graph.reporter?.start()
            lock.unlock()
            completionHandler(nil)
        } catch {
            log.error(.dns, "DNS proxy could not start", detail: "\(error)")
            completionHandler(error)
        }
    }

    /// The settings if this version can run them, for a saved copy or a reply that is about to be saved.
    private func usableSettings(_ dictionary: [String: Any]) -> DNSProxySettings? {
        try? DNSProxySettings(options: [DNSProxySettings.optionsKey: dictionary])
    }

    /// Replaces the running proxy with one built from the settings the service has answered with, and saves them. Unchanged settings keep the
    /// running proxy, and so does another active profile, which the watcher follows. It runs inside the settings task, so a stop waits for it.
    /// Flows in progress end with the old engine and their programs ask again; new flows use the new one.
    private func switchToStoredSettings(_ stored: [String: Any]) async {
        do {
            let settings = try DNSProxySettings(options: [DNSProxySettings.optionsKey: stored])
            savedSettings.save(stored)
            guard var current = settingsInUse else { return }
            current.activeProfile = settings.activeProfile
            guard current != settings else { return }
            let (graph, channel) = try build(settings)
            // The new channel connects before the old one closes, so the service sees a proxy all the time, and the new engine starts with the
            // profile that is active now. Without an answer the profile in the settings has to do.
            if let state = try? await channel?.currentState() { graph.router.setActiveProfile(state.activeProfile) }
            // Read and replaced in one step, so a stop either sees the old proxy or the new one. `withLock` because this function is async.
            let replaced = lock.withLock { () -> (DNSProxyEngine?, XPCDNSObservationSink?, DNSActiveProfileWatcher?, DNSTelemetryReporter?)? in
                guard engine != nil, !stopped else { return nil }
                let old = (engine, sink, watcher, reporter)
                install(graph, channel, settings)
                graph.watcher?.start()
                graph.reporter?.start()
                return old
            }
            guard let (oldEngine, oldChannel, oldWatcher, oldReporter) = replaced else {
                channel?.invalidate()
                return
            }
            oldWatcher?.stop()
            oldReporter?.stop()
            await oldEngine?.stop()
            oldChannel?.invalidate()
            log.notice(.dns, "DNS proxy now uses its stored settings")
        } catch {
            log.error(.dns, "DNS proxy keeps the settings it has: the stored ones cannot be used", detail: "\(error)")
        }
    }

    private func build(_ settings: DNSProxySettings) throws -> (DNSProxyGraph, XPCDNSObservationSink?) {
        let system = systemResolvers().0
        log.notice(
            .dns,
            "DNS proxy set up: \(systemDNSSettings?.count ?? 0) NetworkExtension DNS setting(s), system resolver "
                + "\(system == nil ? "not known yet" : "found")"
        )
        // One lazily connected, pinned channel to the service serves attribution, the active-profile poll, the dashboard and blocking.
        // Without attribution a missing bundle configuration only means the proxy runs without the service.
        let makeChannel = { [self] in try makeServiceChannel?() ?? Self.serviceChannel(clock: clock) }
        let channel = settings.recordAttribution ? try makeChannel() : (try? makeChannel())
        let graph = DNSProxyComposition.make(settings: settings, channel: channel, systemResolvers: system, clock: clock) { [weak self] in
            await self?.adoptStoredSettings() ?? true
        }
        return (graph, channel)
    }

    /// The caller holds `lock`.
    private func install(_ graph: DNSProxyGraph, _ channel: XPCDNSObservationSink?, _ settings: DNSProxySettings) {
        engine = graph.engine
        sink = channel
        router = graph.router
        resolversReadAt = nil
        transport = graph.transport
        watcher = graph.watcher
        reporter = graph.reporter
        running = settings
    }

    override func stopProxy(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        lock.lock()
        stopped = true
        let starting = settingsTask
        let fetching = settingsChannel
        settingsTask = nil
        settingsChannel = nil
        let stopping = engine
        let closing = sink
        let watching = watcher
        let reporting = reporter
        engine = nil
        sink = nil
        router = nil
        transport = nil
        networkWatch = nil
        watcher = nil
        reporter = nil
        running = nil
        lock.unlock()
        watching?.stop()
        reporting?.stop()
        starting?.cancel()
        fetching?.invalidate()
        let completion = NECompletion<Void>(handler: completionHandler)
        Task {
            // A start still fetching its settings ends now and calls its completion (with `stopped`) before this one.
            _ = await starting?.value
            await stopping?.stop()
            closing?.invalidate()
            completion(())
        }
    }

    override func handleNewFlow(_ flow: NEAppProxyFlow) -> Bool {
        guard let engine = lock.withLock({ engine }) else { return false }
        followSystemResolversForNewFlow()
        let token = flow.metaData.sourceAppAuditToken
        let login = WiFiLogin.isLoginWindow(flow.metaData.sourceAppSigningIdentifier)
        if let tcp = flow as? NEAppProxyTCPFlow { return engine.acceptStreamFlow(NETCPFlowIO(tcp), appAuditToken: token, forLoginWindow: login) }
        if let udp = flow as? NEAppProxyUDPFlow { return engine.acceptDatagramFlow(NEUDPFlowIO(udp), appAuditToken: token, forLoginWindow: login) }
        return false
    }

    /// The OS can change the system resolvers with the network; the system route and the exceptions to it follow, for flows already open too.
    private func followSystemResolvers() {
        guard let router = lock.withLock({ router }) else { return }
        let now = clock.uptime()
        let (resolvers, scoped) = systemResolvers()
        router.setSystemResolvers(resolvers, scoped: scoped, network: DNSProxySystemResolvers.ofNetwork(besides: resolvers))
        lock.withLock {
            // The proxy may have been replaced meanwhile, and the new one has not got them.
            guard self.router === router else { return }
            resolversReadAt = resolvers != nil && now >= resolversSettleAt ? now : nil
        }
    }
    /// For a new flow: only when they were not read just now. Without a watch every flow reads them.
    func followSystemResolversForNewFlow() {
        let now = clock.uptime()
        let areFresh = lock.withLock { networkWatch != nil && resolversReadAt.map { now - $0 < Self.resolversStayFresh } == true }
        if !areFresh { followSystemResolvers() }
    }
    private func networkChanged(_ network: Bool) {
        let settled = clock.uptime() + Self.resolversStayFresh
        lock.withLock { resolversSettleAt = settled }
        followSystemResolvers()
        if network { lock.withLock { transport }?.networkChanged() }
    }

    /// The pinned channel to the service, from the same signed-Info.plist metadata as the filter provider; absent metadata refuses
    /// the channel.
    private static func serviceChannel(clock: any WallClock) throws -> XPCDNSObservationSink {
        guard let service = Bundle.main.object(forInfoDictionaryKey: "OpenConnectionPolicyServiceName") as? String,
            let team = Bundle.main.object(forInfoDictionaryKey: "OpenConnectionPolicyTeamIdentifier") as? String,
            let identifier = Bundle.main.object(forInfoDictionaryKey: "OpenConnectionPolicyBundleIdentifier") as? String
        else { throw DNSProxyError.invalidBundleConfiguration }
        return try XPCDNSObservationSink(serviceName: service, daemonPin: .developer(team: team, bundleIdentifier: identifier), clock: clock, answers: .shared)
    }
}
