import Testing

@testable import OpenConnectionKit

/// The entries of the rules list: which row of a cluster shows its program.
struct RuleEntryTests {
    @Test("only the first row of a cluster shows its program")
    func onlyTheFirstRowOfAClusterShowsItsProgram() {
        let rows = [
            RuleListQueryFakes.row(RuleListQueryFakes.rule("a", path: "/bin/x")), RuleListQueryFakes.row(RuleListQueryFakes.rule("b", path: "/bin/x")),
            RuleListQueryFakes.row(RuleListQueryFakes.rule("c", path: "/bin/y"))
        ]
        #expect(RuleEntry.entries(rows, sort: .natural, item: .all).map(\.showProcess) == [true, false, true])
        #expect(RuleEntry.entries(rows, sort: .usage, item: .all).map(\.showProcess) == [true, true, true], "another sort breaks the clusters")
        #expect(RuleEntry.entries(rows, sort: .natural, item: .recentlyUsed).map(\.showProcess) == [true, true, true], "lists by date never cluster")
    }
}
