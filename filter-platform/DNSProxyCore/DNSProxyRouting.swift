import Clocks
import Foundation
import PolicyCore
import Synchronization
import DNSResolver

// Applies DNSRoutingTable (DNSProxyRoutingModel.swift) to live queries: per-query route selection, upstream caching and
// delivery of the active profile. Original design.

enum DNSRoutingError: Error, Equatable { case noSystemResolver }

struct DNSRoutingStatisticsSnapshot: Equatable, Sendable {
    var base = 0, profile = 0, exception = 0
    /// Queries that needed the system resolver while the OS reported none (answered SERVFAIL, never sent elsewhere).
    var systemUnavailable = 0
}

/// Resolvers that are only for the names in `domain`: a VPN's or a configuration profile's, for the names of its own network.
public struct DNSScopedResolvers: Sendable {
    public let domain: DNSDomain
    public let resolvers: DNSRoutedUpstream.SystemResolvers
    public init(domain: DNSDomain, resolvers: DNSRoutedUpstream.SystemResolvers) {
        self.domain = domain
        self.resolvers = resolvers
    }
}

/// The production `DNSUpstream`: picks a route per query from the table and the active profile, then forwards
/// through an upstream built for that route. Routes are cached by their resolver identities.
public final class DNSRoutedUpstream: DNSUpstream {
    public typealias SystemResolvers = (primary: ResolverEndpoint, secondary: ResolverEndpoint?)
    typealias Factory = @Sendable (_ primary: ResolverEndpoint, _ secondary: ResolverEndpoint?) throws -> any DNSUpstream

    private struct State {
        var profile: String?
        var system: SystemResolvers?
        var scoped: [DNSScopedResolvers] = []
        /// The network's own servers, unencrypted, for when `system` is encrypted.
        var network: SystemResolvers?
        /// The servers that can be reached before the login on a Wi-Fi.
        var beforeLogin: SystemResolvers? {
            guard let system, [system.primary, system.secondary].compactMap(\.self).allSatisfy({ $0.kind == .udp || $0.kind == .tcp }) else { return network }
            return system
        }
        var upstreams: [String: any DNSUpstream] = [:]
        var counts = DNSRoutingStatisticsSnapshot()
    }
    private let table: DNSRoutingTable
    private let makeUpstream: Factory
    private let state: Mutex<State>
    private static let cacheLimit = 64

    init(table: DNSRoutingTable, activeProfile: String?, systemResolvers: SystemResolvers?, makeUpstream: @escaping Factory) {
        self.table = table
        state = Mutex(State(profile: activeProfile, system: systemResolvers))
        self.makeUpstream = makeUpstream
    }

    var activeProfile: String? { state.withLock { $0.profile } }
    /// Takes effect for the next query; queries already in flight finish on the route they started with.
    public func setActiveProfile(_ id: String?) { state.withLock { $0.profile = id } }
    /// The resolvers the OS reports now, which the system route and the exceptions to it follow, and those it uses for some names only.
    /// - Parameter network: the servers the network named, unencrypted. Only the login on a Wi-Fi needs them.
    public func setSystemResolvers(_ resolvers: SystemResolvers?, scoped: [DNSScopedResolvers] = [], network: SystemResolvers? = nil) {
        state.withLock { state in
            state.system = resolvers
            state.scoped = scoped
            state.network = network
        }
    }
    /// True while every query would go to the system resolvers and none is known.
    var cannotAnswerAnything: Bool {
        state.withLock { state in
            if case .system = table.base { return state.system == nil }
            return false
        }
    }
    var statistics: DNSRoutingStatisticsSnapshot { state.withLock { $0.counts } }

    /// The decision for a name under the current state (also used by diagnostics and tests).
    func decision(for name: DNSDomain) -> DNSRouteDecision {
        let active = state.withLock { $0.profile }
        return table.decide(name: name, activeProfile: active)
    }

    func resolve(_ query: Data) async throws -> DNSUpstreamAnswer { try await resolve(query, forLoginWindow: false) }
    func resolve(_ query: Data, forLoginWindow: Bool) async throws -> DNSUpstreamAnswer {
        guard let message = try? DNSWireParser.parse(query), let question = message.questions.first else {
            // The handler validates queries first; an unparsable one can only reach the base route.
            return try await forward(to: table.base, reason: .base, query)
        }
        let name = DNSDomain(wireLabels: question.name.labels)
        let decision = self.decision(for: name)
        if case .plain = decision.target { return try await forward(to: decision.target, reason: decision.reason, query) }
        // Only the network's own server knows these names, and a public resolver should not hear them. A server the user named for the
        // domain wins; an exception without one means "as the network says", which is this.
        if let scope = scope(for: name) {
            var reason = DNSRouteReason.exception(domain: scope.domain.description, profile: nil)
            if case .exception = decision.reason { reason = decision.reason }
            return try await forward(to: .system, reason: reason, query, network: scope.resolvers)
        }
        // Before the login on a Wi-Fi's own page no other server can be reached, so this must not wait for the encrypted one, which the
        // system's own can be too.
        if forLoginWindow || WiFiLogin.checkNames.contains(name), let network = serversBeforeLogin(insteadOf: decision.target) {
            return try await forward(to: .system, reason: .exception(domain: name.description, profile: nil), query, network: network)
        }
        // An encrypted server on this network is the user's own and may know such names, so it keeps them.
        if case .encrypted(let chosen, _) = decision.target, !DNSLocalNames.isOnLocalNetwork(chosen),
            let local = DNSLocalNames.route(name, type: question.type, system: state.withLock({ $0.system }))
        {
            return try await forward(
                to: .system, reason: .exception(domain: local.zone.description, profile: nil), query, network: local.resolvers)
        }
        return try await forward(to: decision.target, reason: decision.reason, query)
    }
    /// The network's own servers, or nil when they are unknown or `target` is them already.
    private func serversBeforeLogin(insteadOf target: DNSRouteTarget) -> SystemResolvers? {
        state.withLock { state in
            guard let network = state.beforeLogin else { return nil }
            if case .system = target, let system = state.system, system == network { return nil }
            return network
        }
    }
    /// The resolvers the network has for `name` alone; the longest domain wins, then the first.
    private func scope(for name: DNSDomain) -> DNSScopedResolvers? {
        var best: DNSScopedResolvers?
        for scope in state.withLock({ $0.scoped }) where scope.domain.covers(name) && scope.domain.labels.count > best?.domain.labels.count ?? 0 {
            best = scope
        }
        return best
    }

    /// - Parameter network: what `.system` stands for, when not the general system resolvers.
    private func forward(
        to target: DNSRouteTarget, reason: DNSRouteReason, _ query: Data, network: SystemResolvers? = nil
    ) async throws -> DNSUpstreamAnswer {
        let upstream: any DNSUpstream
        let info: DNSRouteInfo
        do { (upstream, info) = try prepare(target, reason, network) } catch {
            throw DNSUpstreamFailure(underlying: error, route: Self.info(for: target, reason: reason, system: nil))
        }
        do {
            var answer = try await upstream.resolve(query)
            answer.route = info
            return answer
        } catch { throw DNSUpstreamFailure(underlying: error, route: info) }
    }

    /// Which card a route belongs to: exceptions and "encryption off" profiles are the unencrypted ones.
    private static func info(for target: DNSRouteTarget, reason: DNSRouteReason, system: SystemResolvers?) -> DNSRouteInfo {
        switch target {
        case .encrypted(let first, let second): return DNSRouteInfo(reason: reason, unencrypted: false, primary: first, secondary: second)
        case .plain(let server): return DNSRouteInfo(reason: reason, unencrypted: true, primary: server, secondary: nil)
        case .system:
            return DNSRouteInfo(
                reason: reason,
                unencrypted: {
                    if case .base = reason { return false }
                    return true
                }(), primary: system?.primary, secondary: system?.secondary)
        }
    }

    /// Synchronous so the lock is never held across a suspension point.
    private func prepare(_ target: DNSRouteTarget, _ reason: DNSRouteReason, _ network: SystemResolvers?) throws -> (any DNSUpstream, DNSRouteInfo) {
        let primary: ResolverEndpoint
        let secondary: ResolverEndpoint?
        switch target {
        case .encrypted(let first, let second):
            primary = first
            secondary = second
        case .plain(let server):
            primary = server
            secondary = nil
        case .system:
            let current =
                network
                ?? state.withLock { state -> SystemResolvers? in
                    if state.system == nil { state.counts.systemUnavailable += 1 }
                    return state.system
                }
            guard let current else { throw DNSRoutingError.noSystemResolver }
            primary = current.primary
            secondary = current.secondary
        }
        let upstream = try upstream(primary, secondary)
        state.withLock { state in
            switch reason {
            case .base: state.counts.base += 1
            case .profile: state.counts.profile += 1
            case .exception: state.counts.exception += 1
            }
        }
        return (upstream, Self.info(for: target, reason: reason, system: (primary, secondary)))
    }

    private func upstream(_ primary: ResolverEndpoint, _ secondary: ResolverEndpoint?) throws -> any DNSUpstream {
        let key = Self.identity(primary) + (secondary.map { "|" + Self.identity($0) } ?? "")
        if let cached = state.withLock({ $0.upstreams[key] }) { return cached }
        let created = try makeUpstream(primary, secondary)
        state.withLock { state in
            if state.upstreams.count >= Self.cacheLimit { state.upstreams.removeAll() }
            state.upstreams[key] = created
        }
        return created
    }
    private static func identity(_ endpoint: ResolverEndpoint) -> String {
        [
            endpoint.kind.rawValue, endpoint.host, String(endpoint.port), endpoint.serverName ?? "", endpoint.url?.absoluteString ?? "",
            endpoint.spkiSHA256?.map { String(format: "%02x", $0) }.joined() ?? "", endpoint.bootstrapAddress ?? ""
        ].joined(separator: "/")
    }
}

// MARK: Active profile delivery

/// Where the provider learns which profile is active: the service channel (`ProviderRPC.activeDNSProfile`), polled by the watcher.
/// The profile in the settings is only the starting value.
public protocol DNSActiveProfileSource: Sendable {
    /// Throws when the source is unavailable; the watcher then keeps the last known profile instead of guessing.
    func currentState() async throws -> DNSServiceState
    /// The state once it is another than the one named, however long that takes. Throws when the source is unavailable, and now and again
    /// without a reason, so that a change nobody announced is found too.
    func nextState(after stateID: String) async throws -> DNSServiceState
}
/// What the service says when the proxy asks.
public struct DNSServiceState: Equatable, Sendable {
    /// The active profile id, or nil when none is active.
    public var activeProfile: String?
    /// Another number than last time: the proxy's own settings may have changed. nil from a service that does not say.
    public var settingsRevision: UInt64?
    /// Names this state for `nextState`. nil from a service that cannot say when it changes and has to be asked again.
    public var stateID: String?
    public init(activeProfile: String?, settingsRevision: UInt64? = nil, stateID: String? = nil) {
        self.activeProfile = activeProfile
        self.settingsRevision = settingsRevision
        self.stateID = stateID
    }
}

/// Follows a source, applies profile changes to the router and says when the service's settings changed. A failing source changes nothing. It
/// waits to be told of the next state and asks only again and again, every `interval`, while the source fails or cannot tell.
public final class DNSActiveProfileWatcher: Sendable {
    private let source: any DNSActiveProfileSource
    private let router: DNSRoutedUpstream
    private let interval: TimeInterval
    private let clock: any WallClock
    private let task = Mutex<Task<Void, Never>?>(nil)
    /// The settings revision that was dealt with.
    private let seenSettings = Mutex<UInt64?>(nil)
    /// Fetches the proxy's settings again and returns whether that worked; if not, it is asked again at the next poll.
    private let settingsChanged: @Sendable () async -> Bool
    /// Told of every answer while the watcher runs: the service may want the statistics, or is there again.
    private let onAnswer: @Sendable () -> Void
    init(
        source: any DNSActiveProfileSource, router: DNSRoutedUpstream, interval: TimeInterval = 2, clock: any WallClock = SystemClock(),
        settingsChanged: @escaping @Sendable () async -> Bool = { true }, onAnswer: @escaping @Sendable () -> Void = {}
    ) {
        self.onAnswer = onAnswer
        self.source = source
        self.router = router
        self.interval = interval
        self.clock = clock
        self.settingsChanged = settingsChanged
    }

    /// Asks once; returns whether the profile changed.
    @discardableResult func refresh() async -> Bool {
        guard let latest = try? await source.currentState() else { return false }
        return await apply(latest)
    }
    /// Returns whether the profile changed.
    private func apply(_ latest: DNSServiceState) async -> Bool {
        let isNew = latest.activeProfile != router.activeProfile
        if isNew {
            router.setActiveProfile(latest.activeProfile)
            // The proxy keeps a copy of its settings for a start without the service, and that copy names the profile to start with.
            seenSettings.withLock { $0 = nil }
        }
        // The first answer counts as a change too: the settings may have changed between the proxy's start and this answer.
        if let revision = latest.settingsRevision, revision != seenSettings.withLock({ $0 }), await settingsChanged() {
            seenSettings.withLock { $0 = revision }
        }
        return isNew
    }
    /// The state after `known`, or the present one without it. Returns what to wait on next, or nil when the source has to be asked again
    /// after a pause: it failed, cannot tell, repeats itself, or its settings could not be fetched yet.
    private func follow(after known: String?) async -> String? {
        let latest = if let known { try? await source.nextState(after: known) } else { try? await source.currentState() }
        guard let latest, !Task.isCancelled else { return nil }
        _ = await apply(latest)
        onAnswer()
        let settingsAreIn = latest.settingsRevision == nil || latest.settingsRevision == seenSettings.withLock { $0 }
        return settingsAreIn && latest.stateID != known ? latest.stateID : nil
    }
    public func start() {
        task.withLock { task in
            guard task == nil else { return }
            task = Task { [self] in
                var known: String?
                while !Task.isCancelled {
                    known = await follow(after: known)
                    if known == nil { try? await clock.sleep(for: interval) }
                }
            }
        }
    }
    public func stop() {
        let running = task.withLock { task -> Task<Void, Never>? in
            defer { task = nil }
            return task
        }
        running?.cancel()
    }
}
