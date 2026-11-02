import Testing

@testable import OpenConnectionKit

/// BUG-CFG-04: "Approve and Select Next" moves through the visible list, not through every unapproved rule.
struct RuleReviewQueueTests {
    @Test("the next rule comes from the visible rows in their order")
    func nextRuleComesFromTheVisibleRowsInTheirOrder() {
        // The visible list (filtered and sorted) is c, b, e. Rule a is unapproved too but hidden by the filter.
        let unapproved: Set<String> = ["a", "b", "c", "d", "e"]
        let next = RuleReviewQueue.next(after: "c", in: ["c", "b", "e"]) { unapproved.contains($0) }
        #expect(next == "b")
        #expect(next != "a")
    }

    @Test("approved rows and the current row are skipped")
    func approvedRowsAndTheCurrentRowAreSkipped() {
        let unapproved: Set<String> = ["e"]
        #expect(RuleReviewQueue.next(after: "c", in: ["c", "b", "e"]) { unapproved.contains($0) } == "e")
        #expect(RuleReviewQueue.next(after: "c", in: ["c"]) { _ in true } == nil)
        #expect(RuleReviewQueue.next(after: "c", in: [], isUnapproved: { _ in true }) == nil)
    }
}
