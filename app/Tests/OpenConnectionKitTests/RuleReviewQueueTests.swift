import XCTest

@testable import OpenConnectionKit

/// BUG-CFG-04: "Approve and Select Next" moves through the visible list, not through every unapproved rule.
final class RuleReviewQueueTests: XCTestCase {
    func testTheNextRuleComesFromTheVisibleRowsInTheirOrder() {
        // The visible list (filtered and sorted) is c, b, e. Rule a is unapproved too but hidden by the filter.
        let unapproved: Set<String> = ["a", "b", "c", "d", "e"]
        XCTAssertEqual(RuleReviewQueue.next(after: "c", in: ["c", "b", "e"]) { unapproved.contains($0) }, "b")
        XCTAssertNotEqual(RuleReviewQueue.next(after: "c", in: ["c", "b", "e"]) { unapproved.contains($0) }, "a")
    }
    func testApprovedAndCurrentRowsAreSkipped() {
        let unapproved: Set<String> = ["e"]
        XCTAssertEqual(RuleReviewQueue.next(after: "c", in: ["c", "b", "e"]) { unapproved.contains($0) }, "e")
        XCTAssertEqual(RuleReviewQueue.next(after: "c", in: ["c"]) { _ in true }, nil)
        XCTAssertNil(RuleReviewQueue.next(after: "c", in: [], isUnapproved: { _ in true }))
    }
}
