import Clocks
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import Testing

@testable import DNSProxyCore

/// `DNSBlockGate`: the answer of the service always wins over the gate's own timer (BUG-PLAT-01), answers are cached per application
/// and name, concurrent lookups share one request, and a slow or dead service fails open (N07). The gate is driven through a query
/// handler over a `FakeBlockChecker` and a `ManualClock`.
struct DNSBlockGateTests {
    private let token = Data(repeating: 7, count: 32)
    private let blocked = DNSBlockCheckResult.blocked(DNSBlockVerdict(ruleID: "rule-1", groupID: "list-1"))

    private struct BlockingChecker: DNSBlockChecking {
        func check(_ queries: [DNSBlockQuery]) async -> [DNSBlockCheckResult] {
            queries.map { _ in .blocked(DNSBlockVerdict(ruleID: "rule", groupID: "list")) }
        }
    }

    /// Pins invariants.md K20 and N07: a service that answers "blocked" in time is never reported as unavailable, and never
    /// suspends checking. Before the fix, cancelling the timer before delivering the answer let the woken timer report
    /// `.unavailable` first.
    @Test("a blocked answer is never replaced by the cancelled timer")
    func aBlockedAnswerIsNeverReplacedByTheCancelledTimer() async {
        let gate = DNSBlockGate(checker: BlockingChecker(), timeout: 5, cacheLifetime: 0, retryAfterFailure: 5)
        let token = Data(repeating: 7, count: 32)
        let lookups = 20_000
        let lost = await withTaskGroup(of: Int.self) { group in
            for index in 0..<lookups {
                group.addTask { await gate.verdict(name: "n\(index).example", queryType: 1, token: token) == nil ? 1 : 0 }
            }
            return await group.reduce(0, +)
        }
        // The loss needed the cancelled timer to run before the answer was delivered, about one lookup in 20,000, so this run
        // rarely caught it; `aTimerWhoseSleepWasCancelledNeverReportsUnavailable` catches the cause on every run.
        #expect(lost == 0, "blocked answers reported as unavailable")
    }

    /// Pins invariants.md K20 (BUG-PLAT-01) on every run: the gate's sleep ends with cancellation at once (what a cancelled timer's
    /// sleep does) before the service answers "blocked". The cancelled timer reports nothing, so the block is answered and checking is
    /// not suspended. Before the fix the timer swallowed the cancellation and reported `.unavailable` first.
    @Test("a timer whose sleep was cancelled never reports unavailable")
    func aTimerWhoseSleepWasCancelledNeverReportsUnavailable() async {
        let sleeps = SleepCounter()
        let answer = AsyncGate()
        let gate = DNSBlockGate(
            checker: HeldBlockingChecker(answer: answer), timeout: 5, cacheLifetime: 0, retryAfterFailure: 5, clock: CancelledSleepClock(sleeps: sleeps))
        let token = Data(repeating: 7, count: 32)
        let lookup = Task { await gate.verdict(name: "tracker.example", queryType: 1, token: token) }
        await until("the timer's sleep has ended") { sleeps.count >= 1 }
        for _ in 0..<20 { await Task.yield() }  // the cancelled timer runs to its end before the service answers
        await answer.open()
        let verdict = await lookup.value
        #expect(verdict == DNSBlockVerdict(ruleID: "rule", groupID: "list"), "the block is answered")
        let next = await gate.verdict(name: "other.example", queryType: 1, token: token)
        #expect(next != nil)
        #expect(gate.requestCount == 2, "checking was not suspended as if the service had failed")
    }

    @Test("an answer is cached per application and name for the lifetime")
    func answersAreCachedPerApplicationAndNameForTheLifetime() async throws {
        let clock = ManualClock()
        let r = blockingRig(lifetime: 30, clock: clock) { $0.set("tracker.example", self.blocked) }
        let other = Data(repeating: 8, count: 32)
        for _ in 0..<3 { _ = await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: token) }
        _ = await r.handler.handle(DNS.query("TRACKER.example", type: 28), channel: .datagram, appAuditToken: token)
        #expect(r.checker.queries.count == 1, "repeats and other types of the same name cost no round trip, whatever the case")
        _ = await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: other)
        #expect(r.checker.queries.count == 2, "another application is asked separately")
        // Allowed answers are cached too.
        for _ in 0..<3 { _ = await r.handler.handle(DNS.query("fine.example"), channel: .datagram, appAuditToken: token) }
        #expect(r.checker.queries.count == 3)
        clock.advance(by: 29)
        _ = await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: token)
        #expect(r.checker.queries.count == 3, "still cached after 29 s")
        clock.advance(by: 2)
        r.checker.set("tracker.example", .allowed)
        let reply = try #require(await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: token))
        #expect(r.checker.queries.count == 4, "asked again after the lifetime")
        #expect(r.upstream.received.count == 4, "three fine.example lookups and now the unblocked name: the policy change shows")
        #expect(try DNSWireParser.parse(reply).answers.count == 1)
    }

    /// Pins invariants.md N08: a new rule, list or exception reaches names asked a moment ago without waiting for the lifetime.
    @Test("a policy change forgets the kept answers, also those still on their way")
    func aPolicyChangeForgetsTheAnswers() async {
        let clock = ManualClock()
        let r = blockingRig(clock: clock)
        func ask() async -> DNSBlockVerdict? { await r.gate.verdict(name: "tracker.example", queryType: 1, token: token) }
        r.gate.follow(revision: "one")
        #expect(await ask() == nil)
        r.checker.set("tracker.example", blocked)
        r.gate.follow(revision: "one")
        r.gate.follow(revision: nil)
        #expect(await ask() == nil, "nothing changed, so the kept answer stands")
        r.gate.follow(revision: "two")
        #expect(await ask() != nil)
        // An answer the service gave before the change and that arrives after it is not kept.
        r.gate.follow(revision: "three")
        r.checker.delay = 0.1
        let late = Task { await ask() }
        await clock.waitForSleepers(2)
        r.gate.follow(revision: "four")
        clock.advance(by: 0.1)
        #expect(await late.value != nil)
        r.checker.delay = 0
        r.checker.set("tracker.example", .allowed)
        #expect(await ask() == nil)
        #expect(r.gate.requestCount == 4)
    }

    @Test("concurrent lookups of one name share one request")
    func concurrentLookupsOfOneNameShareOneRequest() async throws {
        let clock = ManualClock()
        let r = blockingRig(clock: clock) {
            $0.set("tracker.example", self.blocked)
            $0.delay = 0.1
        }
        let a = Task { await r.handler.handle(DNS.query("tracker.example", type: 1), channel: .datagram, appAuditToken: self.token) }
        let aaaa = Task { await r.handler.handle(DNS.query("tracker.example", type: 28), channel: .datagram, appAuditToken: self.token) }
        await clock.waitForSleepers(3)  // the shared request's delay and each lookup's deadline
        clock.advance(by: 0.1)
        let replies = await [a.value, aaaa.value]
        #expect(replies.compactMap { $0 }.count == 2)
        #expect(r.checker.queries.count == 1)
        #expect(r.gate.requestCount == 1)
        #expect(r.upstream.received.isEmpty)
    }

    @Test("the cache is bounded and keeps the newest entry")
    func cacheIsBounded() async {
        // Time stands still: on a loaded machine the real clock could let an entry expire between two lookups.
        let clock = ManualClock()
        let checker = FakeBlockChecker(clock: clock)
        let gate = DNSBlockGate(checker: checker, cacheLimit: 8, clock: clock)
        for index in 0..<40 { _ = await gate.verdict(name: "n\(index).example", queryType: 1, token: token) }
        _ = await gate.verdict(name: "n39.example", queryType: 1, token: token)
        #expect(checker.queries.count == 40, "the newest entry is still cached")
    }

    /// A clock set back an hour kept old answers, and the pause after a failure, for that hour: blocked names were looked up all the time.
    @Test("a clock that is set back neither keeps an answer nor stretches the pause after a failure")
    func aClockThatIsSetBackChangesNothing() async {
        let clock = ManualClock()
        let checker = FakeBlockChecker(clock: clock)
        let gate = DNSBlockGate(checker: checker, clock: clock)
        _ = await gate.verdict(name: "kept.example", queryType: 1, token: token)
        clock.advance(by: -3_600)
        clock.advance(by: 30)
        _ = await gate.verdict(name: "kept.example", queryType: 1, token: token)
        #expect(checker.queries.count == 2)
        checker.fallback = .unavailable
        _ = await gate.verdict(name: "a.example", queryType: 1, token: token)
        clock.advance(by: -3_600)
        clock.advance(by: 1)
        _ = await gate.verdict(name: "b.example", queryType: 1, token: token)
        #expect(checker.queries.count == 4)
    }

    @Test("a slow service fails open within the deadline and is not cached")
    func slowServiceFailsOpenWithinTheDeadlineAndIsNotCached() async throws {
        let clock = ManualClock()
        let r = blockingRig(timeout: 0.05, retryAfterFailure: 1, clock: clock) {
            $0.set("tracker.example", self.blocked)
            $0.delay = 0.4
        }
        let first = Task { await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: self.token) }
        await clock.waitForSleepers(2)  // the slow service and the gate's deadline
        clock.advance(by: 0.05)
        let firstReply = await first.value
        let reply = try #require(firstReply)
        #expect(clock.sleeperCount == 1, "the query did not wait for the slow service")
        #expect(r.upstream.received.count == 1, "forwarded normally")
        #expect(try DNSWireParser.parse(reply).answers.count == 1)
        #expect(r.handler.statistics.snapshot.blocked == 0)
        // While suspended the service is not asked at all, so a dead service costs one deadline, not one per query.
        _ = await r.handler.handle(DNS.query("other.example"), channel: .datagram, appAuditToken: token)
        #expect(r.checker.queries.count == 1)
        // The late answer fills the cache once the suspension is over, so the next query is blocked without a new request.
        clock.advance(by: 0.4)
        await until("the slow service answered") { r.checker.completed == 1 }
        clock.advance(by: 2)
        let next = try #require(await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: token))
        #expect(try DNSWireParser.parse(next).answers.first.map { $0.ttl } == 60)
        #expect(r.upstream.received.count == 2, "only the first and the unrelated name were forwarded")
    }

    @Test("an unavailable service means resolve normally and ask again later")
    func unavailableServiceMeansResolveNormallyAndAskAgainLater() async throws {
        let clock = ManualClock()
        let r = blockingRig(retryAfterFailure: 1, clock: clock) { $0.fallback = .unavailable }
        for _ in 0..<2 { _ = await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: token) }
        #expect(r.upstream.received.count == 2)
        #expect(r.checker.queries.count == 1, "suspended after the failure")
        clock.advance(by: 1.5)
        r.checker.fallback = .blocked(DNSBlockVerdict(ruleID: "r", groupID: nil))
        let reply = try #require(await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: token))
        #expect(r.checker.queries.count == 2)
        #expect(r.upstream.received.count == 2, "blocked once the service answers again")
        #expect(try DNSWireParser.parse(reply).answers.count == 1)
    }
}

/// Answers "blocked" once the test opens `answer`, after a timer whose sleep ends at once would have reported.
private struct HeldBlockingChecker: DNSBlockChecking {
    let answer: AsyncGate
    func check(_ queries: [DNSBlockQuery]) async -> [DNSBlockCheckResult] {
        await answer.wait()
        return queries.map { _ in .blocked(DNSBlockVerdict(ruleID: "rule", groupID: "list")) }
    }
}

/// A clock whose sleeps end at once with cancellation, like the sleep of a task that was cancelled.
private struct CancelledSleepClock: WallClock {
    let sleeps: SleepCounter
    func now() -> Date { SystemClock().now() }
    func uptime() -> TimeInterval { SystemClock().uptime() }
    func elapsed() -> TimeInterval { SystemClock().elapsed() }
    func sleep(until deadline: Date, tolerance: TimeInterval) async throws {
        sleeps.add()
        throw CancellationError()
    }
    func sleep(untilUptime deadline: TimeInterval, tolerance: TimeInterval) async throws {
        sleeps.add()
        throw CancellationError()
    }
    func sleep(untilElapsed deadline: TimeInterval, tolerance: TimeInterval) async throws {
        sleeps.add()
        throw CancellationError()
    }
}
private final class SleepCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}
