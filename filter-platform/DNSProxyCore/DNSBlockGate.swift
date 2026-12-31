import Clocks
import Foundation
import Synchronization
import PolicyWire

/// What the service said about one name.
public struct DNSBlockVerdict: Equatable, Sendable {
    public let ruleID: String
    public let groupID: String?
    /// The name behind the asked one that is blocked; nil when it is the asked name itself.
    public let alias: String?
    public init(ruleID: String, groupID: String?, alias: String? = nil) {
        self.ruleID = ruleID
        self.groupID = groupID
        self.alias = alias
    }
}
public enum DNSBlockCheckResult: Equatable, Sendable {
    case allowed
    case blocked(DNSBlockVerdict)
    /// The service did not answer (down, slow, refused, malformed): the name is resolved normally.
    case unavailable
}
public protocol DNSBlockChecking: Sendable {
    /// One result per query, in order. May return fewer or throw nothing: missing entries count as `.unavailable`.
    func check(_ queries: [DNSBlockQuery]) async -> [DNSBlockCheckResult]
}

/// Asks the service whether a name is blocked, with a short deadline, a small cache and fail-open behaviour.
/// - Answers (blocked and allowed) are cached per application token, lowercase name and aliases for `cacheLifetime`, so a repeated lookup costs no
///   round trip. The service says when the policy changed (`follow`, with the metrics every 2 s) and the answers are forgotten.
/// - Identical lookups in flight (A and AAAA of one name) share one request; a late answer after the deadline still fills the cache.
/// - Every span is measured in uptime: a clock that is set back must neither keep an old answer nor stop the checks for as long.
/// - A failure or timeout is never cached, and suspends checking for `retryAfterFailure` so a dead service costs one deadline, not one per query.
final class DNSBlockGate: Sendable {
    private struct Key: Hashable {
        let token: Data
        let name: String
        let aliases: [String]
    }
    private struct State {
        var cache: [Key: (verdict: DNSBlockVerdict?, at: TimeInterval)] = [:]
        var inflight: [Key: Task<DNSBlockCheckResult, Never>] = [:]
        /// The policy the kept answers belong to, and how often it changed: an answer asked for before a change is not kept.
        var revision: String?
        var changes = 0
        var suspendedUntil = -TimeInterval.infinity
        /// Requests sent to the checker (not served from the cache or an in-flight request).
        var requests = 0
    }
    private let checker: any DNSBlockChecking
    let timeout: TimeInterval, cacheLifetime: TimeInterval, retryAfterFailure: TimeInterval
    private let cacheLimit: Int
    private let clock: any WallClock
    private let state = Mutex(State())

    init(
        checker: any DNSBlockChecking, timeout: TimeInterval = 0.15, cacheLifetime: TimeInterval = 30, cacheLimit: Int = 4096,
        retryAfterFailure: TimeInterval = 1, clock: any WallClock = SystemClock()
    ) {
        self.checker = checker
        self.timeout = timeout
        self.cacheLifetime = cacheLifetime
        self.cacheLimit = cacheLimit
        self.retryAfterFailure = retryAfterFailure
        self.clock = clock
    }
    /// Number of requests sent to the checker (not served from the cache or an in-flight request).
    var requestCount: Int { state.withLock { $0.requests } }

    private enum Lookup { case cached(DNSBlockVerdict?), skip, pending(Task<DNSBlockCheckResult, Never>) }
    /// Cache hit, suspension or the (new or shared) request for `key`. Synchronous so the lock is never held across a suspension point.
    private func lookup(_ key: Key, _ query: DNSBlockQuery) -> Lookup {
        state.withLock { state in
            let now = clock.uptime()
            if let hit = state.cache[key], now - hit.at < cacheLifetime { return .cached(hit.verdict) }
            if now < state.suspendedUntil { return .skip }
            if let running = state.inflight[key] { return .pending(running) }
            state.requests += 1
            let task = Task { [checker, changes = state.changes] () -> DNSBlockCheckResult in
                let result = await checker.check([query]).first ?? .unavailable
                self.complete(key, result, askedAt: changes)
                return result
            }
            state.inflight[key] = task
            return .pending(task)
        }
    }

    /// The blocking verdict for `name`, or nil to resolve it normally (allowed, unknown, or the service did not answer in time). With `aliases`,
    /// the names its answer points to, the verdict is about those.
    func verdict(name: String, aliases: [String] = [], queryType: UInt16, token: Data) async -> DNSBlockVerdict? {
        let aliases = aliases.prefix(DNSBlockQuery.maximumAliases).map { $0.lowercased() }
        let key = Key(token: token, name: name.lowercased(), aliases: aliases)
        let query = DNSBlockQuery(name: name, queryType: queryType, appAuditToken: token, aliases: aliases.isEmpty ? nil : aliases)
        let task: Task<DNSBlockCheckResult, Never>
        switch lookup(key, query) {
        case .cached(let verdict): return verdict
        case .skip: return nil
        case .pending(let found): task = found
        }
        let result = await firstAnswer(of: task, by: clock.uptime() + timeout, clock: clock, else: .unavailable)
        if case .blocked(let verdict) = result { return verdict }
        if result == .unavailable {
            state.withLock { $0.suspendedUntil = max($0.suspendedUntil, clock.uptime() + retryAfterFailure) }
        }
        return nil
    }

    /// Forgets every answer when `revision` is another than the last one, and says whether it was. A service that names none leaves the cache
    /// to its lifetime.
    @discardableResult
    func follow(revision: String?) -> Bool {
        guard let revision else { return false }
        return state.withLock { state in
            guard state.revision != revision else { return false }
            state.revision = revision
            state.changes += 1
            state.cache.removeAll()
            state.inflight.removeAll()
            return true
        }
    }
    /// The revision the answers belong to now; nil before the service named one.
    var followedRevision: String? { state.withLock { $0.revision } }

    private func complete(_ key: Key, _ result: DNSBlockCheckResult, askedAt changes: Int) {
        state.withLock { state in
            guard state.changes == changes else { return }
            state.inflight.removeValue(forKey: key)
            let verdict: DNSBlockVerdict?
            switch result {
            case .unavailable: return
            case .allowed: verdict = nil
            case .blocked(let found): verdict = found
            }
            let now = clock.uptime()
            if state.cache.count >= cacheLimit {
                state.cache = state.cache.filter { now - $0.value.at < cacheLifetime }
                if state.cache.count >= cacheLimit { state.cache.removeAll() }
            }
            state.cache[key] = (verdict, now)
        }
    }
}

/// The one answer somebody who waits gets: the result or the deadline, whichever comes first.
private final class Once<Value: Sendable>: Sendable {
    private let continuation: Mutex<CheckedContinuation<Value, Never>?>
    init(_ continuation: CheckedContinuation<Value, Never>) { self.continuation = Mutex(continuation) }
    func finish(_ value: Value) {
        let current = continuation.withLock { continuation -> CheckedContinuation<Value, Never>? in
            defer { continuation = nil }
            return continuation
        }
        current?.resume(returning: value)
    }
}
/// The result of `task`, or `fallback` once `deadline`, an uptime, has passed. The task runs on, so one that ignores its cancellation does
/// not hold up whoever waits, as it would in a task group.
func firstAnswer<Value: Sendable>(
    of task: Task<Value, Never>, by deadline: TimeInterval, clock: any WallClock, else fallback: Value
) async -> Value {
    await withCheckedContinuation { continuation in
        let once = Once(continuation)
        // The answer is delivered before the timer is cancelled, and a cancelled timer reports nothing, so a cancelled
        // timer can never replace a real answer with `fallback` (BUG-PLAT-01).
        let timer = Task {
            guard (try? await clock.sleep(untilUptime: deadline)) != nil, !Task.isCancelled else { return }
            once.finish(fallback)
        }
        Task {
            let value = await task.value
            once.finish(value)
            timer.cancel()
        }
    }
}
