import XCTest
import Clocks
import Foundation
import PolicyService
@testable import DNSProxyCore
@testable import FilterPlatform
import PolicyWire

/// `DNSBlockGate.verdict`: the answer of the service always wins over the gate's own timer (BUG-PLAT-01).
final class DNSBlockGateTests: XCTestCase {
    private struct BlockingChecker: DNSBlockChecking {
        func check(_ queries: [DNSBlockQuery]) async -> [DNSBlockCheckResult] {
            queries.map { _ in .blocked(DNSBlockVerdict(ruleID: "rule", groupID: "list")) }
        }
    }

    /// Pins invariants.md K20 and N07: a service that answers "blocked" in time is never reported as unavailable, and never
    /// suspends checking. Before the fix, cancelling the timer before delivering the answer let the woken timer report
    /// `.unavailable` first.
    func testABlockedAnswerIsNeverReplacedByTheCancelledTimer() async {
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
        // rarely caught it; `testATimerWhoseSleepWasCancelledNeverReportsUnavailable` catches the cause on every run.
        XCTAssertEqual(lost, 0, "blocked answers reported as unavailable")
    }

    /// Pins invariants.md K20 (BUG-PLAT-01) on every run: the gate's sleep ends with cancellation at once (what a cancelled timer's
    /// sleep does) before the service answers "blocked". The cancelled timer reports nothing, so the block is answered and checking is
    /// not suspended. Before the fix the timer swallowed the cancellation and reported `.unavailable` first.
    func testATimerWhoseSleepWasCancelledNeverReportsUnavailable() async {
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
        XCTAssertEqual(verdict, DNSBlockVerdict(ruleID: "rule", groupID: "list"), "the block is answered")
        let next = await gate.verdict(name: "other.example", queryType: 1, token: token)
        XCTAssertNotNil(next)
        XCTAssertEqual(gate.requestCount, 2, "checking was not suspended as if the service had failed")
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
    func sleep(until deadline: Date) async throws {
        sleeps.add()
        throw CancellationError()
    }
    func sleep(untilUptime deadline: TimeInterval) async throws {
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
