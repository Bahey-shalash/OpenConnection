import XCTest
import Foundation
import PolicyService
@testable import FilterPlatform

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
    /// sleep does) while the service answers "blocked" 50 ms later. The cancelled timer reports nothing, so the block is answered
    /// and checking is not suspended. Before the fix the timer swallowed the cancellation and reported `.unavailable` first.
    func testATimerWhoseSleepWasCancelledNeverReportsUnavailable() async {
        let gate = DNSBlockGate(
            checker: SlowBlockingChecker(), timeout: 5, cacheLifetime: 0, retryAfterFailure: 5, sleep: { _ in throw CancellationError() })
        let token = Data(repeating: 7, count: 32)
        let verdict = await gate.verdict(name: "tracker.example", queryType: 1, token: token)
        XCTAssertEqual(verdict, DNSBlockVerdict(ruleID: "rule", groupID: "list"), "the block is answered")
        let next = await gate.verdict(name: "other.example", queryType: 1, token: token)
        XCTAssertNotNil(next)
        XCTAssertEqual(gate.requestCount, 2, "checking was not suspended as if the service had failed")
    }
}

/// Answers "blocked" after 50 ms, long after a timer whose sleep ends at once would have reported.
private struct SlowBlockingChecker: DNSBlockChecking {
    func check(_ queries: [DNSBlockQuery]) async -> [DNSBlockCheckResult] {
        try? await Task.sleep(nanoseconds: 50_000_000)
        return queries.map { _ in .blocked(DNSBlockVerdict(ruleID: "rule", groupID: "list")) }
    }
}
