import Clocks
import Foundation
import PolicyWire
import PortsTestSupport

@testable import DNSProxyCore

/// Scripted answers for the gate: name -> result, with an optional delay and a count of what was asked.
final class FakeBlockChecker: DNSBlockChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var table: [String: DNSBlockCheckResult] = [:]
    private var asked: [DNSBlockQuery] = []
    private var answered = 0
    var delay: TimeInterval = 0
    var fallback: DNSBlockCheckResult = .allowed
    private let clock: any WallClock
    init(clock: any WallClock) { self.clock = clock }
    func set(_ name: String, _ result: DNSBlockCheckResult) { lock.withLock { table[name] = result } }
    var queries: [DNSBlockQuery] { lock.withLock { asked } }
    /// How many `check` calls have returned.
    var completed: Int { lock.withLock { answered } }
    func check(_ queries: [DNSBlockQuery]) async -> [DNSBlockCheckResult] {
        lock.withLock { asked += queries }
        if delay > 0 { try? await clock.sleep(for: delay) }
        defer { lock.withLock { answered += 1 } }
        // Asked about aliases, the service answers for those and not for the name.
        return queries.map { query in lock.withLock { (query.aliases ?? [query.name.lowercased()]).lazy.compactMap { self.table[$0] }.first } ?? fallback }
    }
}

/// The handler, checker, upstream, sink and gate of a query handler that asks a `FakeBlockChecker` about every name.
typealias BlockingRig = (handler: DNSQueryHandler, checker: FakeBlockChecker, upstream: ScriptedUpstream, sink: RecordingSink, gate: DNSBlockGate)

func blockingRig(
    timeout: TimeInterval = 1, lifetime: TimeInterval = 30, retryAfterFailure: TimeInterval = 1, clock: ManualClock = ManualClock(), log: EventLog? = nil,
    setup: (FakeBlockChecker) -> Void = { _ in }
) -> BlockingRig {
    let checker = FakeBlockChecker(clock: clock)
    setup(checker)
    let gate = DNSBlockGate(checker: checker, timeout: timeout, cacheLifetime: lifetime, retryAfterFailure: retryAfterFailure, clock: clock)
    let upstream = ScriptedUpstream.answering()
    let sink = RecordingSink()
    return (DNSQueryHandler(upstream: upstream, sink: sink, telemetry: log, blocker: gate, clock: clock), checker, upstream, sink, gate)
}
