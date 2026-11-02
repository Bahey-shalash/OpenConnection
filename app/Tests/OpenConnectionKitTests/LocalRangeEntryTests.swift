import Testing

@testable import OpenConnectionKit

/// A range typed into the Monitor settings is added trimmed, once, and only when it is valid.
struct LocalRangeEntryTests {
    @Test("a monitor range is added trimmed, once, and only when valid")
    func monitorRangeIsAddedTrimmedOnceAndOnlyWhenValid() {
        #expect(LocalRangeEntry.accepted("  10.8.0.0/16 ", existing: []) == "10.8.0.0/16")
        #expect(LocalRangeEntry.accepted("10.8.0.0/16", existing: ["10.8.0.0/16"]) == nil, "already on the list")
        #expect(LocalRangeEntry.accepted("not a range", existing: []) == nil)
        #expect(LocalRangeEntry.accepted("", existing: []) == nil)
    }
}
