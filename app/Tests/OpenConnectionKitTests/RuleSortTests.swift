import Testing

@testable import OpenConnectionKit

/// The names of the sorts of the rules list.
struct RuleSortTests {
    @Test("the natural sort is named by the list it orders")
    func naturalSortIsNamedByTheListItOrders() {
        #expect(RuleSort.natural.title(dateOrdered: true) == tr("Date"))
        #expect(RuleSort.natural.title(dateOrdered: false) == tr("Process Name"))
    }
}
