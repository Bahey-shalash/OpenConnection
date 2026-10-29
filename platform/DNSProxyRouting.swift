import Clocks
import Foundation
import PolicyCore
import DNSResolver

// Applies DNSRoutingTable (DNSProxyRoutingModel.swift) to live queries: per-query route selection, upstream caching and
// delivery of the active profile. Original design.

enum DNSRoutingError: Error, Equatable { case noSystemResolver }

struct DNSRoutingStatisticsSnapshot: Equatable, Sendable {
    var base = 0, profile = 0, exception = 0
    /// Queries that needed the system resolver while the OS reported none (answered SERVFAIL, never sent elsewhere).
    var systemUnavailable = 0
}

/// The production `DNSUpstream`: picks a route per query from the table and the active profile, then forwards
/// through an upstream built for that route. Routes are cached by their resolver identities.
final class DNSRoutedUpstream: DNSUpstream, @unchecked Sendable {
    typealias SystemResolvers = (primary: ResolverEndpoint, secondary: ResolverEndpoint?)
    typealias Factory = @Sendable (_ primary: ResolverEndpoint, _ secondary: ResolverEndpoint?) throws -> any DNSUpstream

    private let table: DNSRoutingTable
    private let makeUpstream: Factory
    private let lock = NSLock()
    private var profile: String?
    private var system: SystemResolvers?
    private var upstreams: [String: any DNSUpstream] = [:]
    private var counts = DNSRoutingStatisticsSnapshot()
    private static let cacheLimit = 64

    init(table: DNSRoutingTable, activeProfile: String?, systemResolvers: SystemResolvers?, makeUpstream: @escaping Factory) {
        self.table = table
        profile = activeProfile
        system = systemResolvers
        self.makeUpstream = makeUpstream
    }

    var activeProfile: String? {
        lock.lock()
        defer { lock.unlock() }
        return profile
    }
    /// Takes effect for the next query; queries already in flight finish on the route they started with.
    func setActiveProfile(_ id: String?) {
        lock.lock()
        profile = id
        lock.unlock()
    }
    func setSystemResolvers(_ resolvers: SystemResolvers?) {
        lock.lock()
        system = resolvers
        lock.unlock()
    }
    /// True while every query would go to the system resolvers and none is known.
    var cannotAnswerAnything: Bool {
        lock.lock()
        defer { lock.unlock() }
        if case .system = table.base { return system == nil }
        return false
    }
    var statistics: DNSRoutingStatisticsSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return counts
    }

    /// The decision for a name under the current state (also used by diagnostics and tests).
    func decision(for name: DNSDomain) -> DNSRouteDecision {
        lock.lock()
        let active = profile
        lock.unlock()
        return table.decide(name: name, activeProfile: active)
    }

    func resolve(_ query: Data) async throws -> DNSUpstreamAnswer {
        guard let message = try? DNSWireParser.parse(query), let question = message.questions.first else {
            // The handler validates queries first; an unparsable one can only reach the base route.
            return try await forward(to: table.base, reason: .base, query)
        }
        let decision = self.decision(for: DNSDomain(wireLabels: question.name.labels))
        return try await forward(to: decision.target, reason: decision.reason, query)
    }

    private func forward(to target: DNSRouteTarget, reason: DNSRouteReason, _ query: Data) async throws -> DNSUpstreamAnswer {
        let upstream: any DNSUpstream
        let info: DNSRouteInfo
        do { (upstream, info) = try prepare(target, reason) } catch {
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
    private func prepare(_ target: DNSRouteTarget, _ reason: DNSRouteReason) throws -> (any DNSUpstream, DNSRouteInfo) {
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
            lock.lock()
            let current = system
            if current == nil { counts.systemUnavailable += 1 }
            lock.unlock()
            guard let current else { throw DNSRoutingError.noSystemResolver }
            primary = current.primary
            secondary = current.secondary
        }
        let upstream = try upstream(primary, secondary)
        lock.lock()
        switch reason {
        case .base: counts.base += 1
        case .profile: counts.profile += 1
        case .exception: counts.exception += 1
        }
        lock.unlock()
        return (upstream, Self.info(for: target, reason: reason, system: (primary, secondary)))
    }

    private func upstream(_ primary: ResolverEndpoint, _ secondary: ResolverEndpoint?) throws -> any DNSUpstream {
        let key = Self.identity(primary) + (secondary.map { "|" + Self.identity($0) } ?? "")
        lock.lock()
        if let cached = upstreams[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let created = try makeUpstream(primary, secondary)
        lock.lock()
        if upstreams.count >= Self.cacheLimit { upstreams.removeAll() }
        upstreams[key] = created
        lock.unlock()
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

/// Where the provider learns which profile is active. The service exposes the active profile only to the agent role
/// today (`AgentRPC.activeProfile`), so there is no provider-side implementation yet; the working path is the host
/// saving new settings (`DNSProxySettings.activeProfile`), which makes the OS restart the proxy.
protocol DNSActiveProfileSource: Sendable {
    /// The active profile id, or nil when none is active. Throws when the source is unavailable; the watcher then
    /// keeps the last known profile instead of guessing.
    func currentActiveProfile() async throws -> String?
}

/// Polls a source and applies changes to the router. A failing source never changes the profile.
final class DNSActiveProfileWatcher: @unchecked Sendable {
    private let source: any DNSActiveProfileSource
    private let router: DNSRoutedUpstream
    private let interval: TimeInterval
    private let clock: any WallClock
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    init(source: any DNSActiveProfileSource, router: DNSRoutedUpstream, interval: TimeInterval = 2, clock: any WallClock = SystemClock()) {
        self.source = source
        self.router = router
        self.interval = interval
        self.clock = clock
    }

    /// One poll; returns whether the profile changed.
    @discardableResult func refresh() async -> Bool {
        let latest: String?
        do { latest = try await source.currentActiveProfile() } catch { return false }
        guard latest != router.activeProfile else { return false }
        router.setActiveProfile(latest)
        return true
    }
    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard task == nil else { return }
        task = Task { [self] in
            while !Task.isCancelled {
                await refresh()
                try? await clock.sleep(for: interval)
            }
        }
    }
    func stop() {
        lock.lock()
        let running = task
        task = nil
        lock.unlock()
        running?.cancel()
    }
}
