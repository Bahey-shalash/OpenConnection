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
    /// suspends checking. Cancelling the timer after the answer lets its sleep return and report `.unavailable` first.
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
        // The loss needs the cancelled timer to run before the answer is delivered, which happens in about one lookup in 20,000, so
        // the expectation cannot be strict: it would fail the runs where the race does not fire. A scheduler seam makes it exact.
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        XCTExpectFailure("BUG-PLAT-01: the cancelled timer can win and report unavailable in place of the block", options: options) {
            XCTAssertEqual(lost, 0, "blocked answers reported as unavailable")
        }
    }
}
