import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionKit

/// The stages of the rules list after `RuleQuery`, moved out of the view (BUG-CFG-04: the list the user sees is the list that is tested).
struct RuleListQueryTests {
    private let me = RuleListQueryFakes.me
    private func rule(_ id: String, action: Action = .allow, path: String? = nil) -> Rule { RuleListQueryFakes.rule(id, action: action, path: path) }
    private func row(
        _ r: Rule, useCount: Int = 0, modified: Date = Date(timeIntervalSince1970: 0), lastUsed: Date? = nil, approved: Bool = true
    ) -> RuleRow {
        RuleListQueryFakes.row(r, useCount: useCount, modified: modified, lastUsed: lastUsed, approved: approved)
    }

    @Test("a blocklist starts by last use and has no filter stage")
    func blocklistStartsByLastUseAndHasNoFilterStage() {
        #expect(RuleListQuery(item: .blocklist("b")).sort == .lastUsed)
        #expect(RuleListQuery(item: .all).sort == .natural)
        var query = RuleListQuery(item: .all)
        query.filter.verdicts = [.deny]
        let rules = [rule("a", action: .allow), rule("b", action: .deny)]
        #expect(query.filtered(rules, item: .all, currentUserID: me).map(\.id) == ["b"])
        #expect(query.filtered(rules, item: .blocklist("x"), currentUserID: me).map(\.id) == ["a", "b"])
    }

    @Test("the entry filter applies only to blocklists")
    func entryFilterAppliesOnlyToBlocklists() {
        var disabled = rule("off")
        disabled.enabled = false
        let rows = [row(rule("used"), useCount: 2), row(disabled), row(rule("new"), approved: false)]
        var query = RuleListQuery(item: .blocklist("x"))
        query.sort = .natural
        query.entryFilter = .used
        #expect(query.arranged(rows, item: .blocklist("x")).map(\.id) == ["used"])
        query.entryFilter = .disabled
        #expect(query.arranged(rows, item: .blocklist("x")).map(\.id) == ["off"])
        query.entryFilter = .unapproved
        #expect(query.arranged(rows, item: .blocklist("x")).map(\.id) == ["new"])
        #expect(query.arranged(rows, item: .all).count == 3)
        query.entryFilter = .all
        #expect(query.arranged(rows, item: .blocklist("x")).count == 3)
    }

    @Test("each sort orders the rows by its own measure")
    func eachSortOrdersTheRowsByItsOwnMeasure() {
        let early = Date(timeIntervalSince1970: 10)
        let late = Date(timeIntervalSince1970: 20)
        let a = row(rule("a", action: .deny), useCount: 1, modified: early, lastUsed: late)
        let b = row(rule("b", action: .allow), useCount: 5, modified: late)
        var query = RuleListQuery(item: .all)
        #expect(query.arranged([a, b], item: .all).map(\.id) == ["a", "b"], "natural keeps the query's order")
        query.sort = .modified
        #expect(query.arranged([a, b], item: .all).map(\.id) == ["b", "a"])
        query.sort = .lastUsed
        #expect(query.arranged([a, b], item: .all).map(\.id) == ["a", "b"], "never used comes last")
        query.sort = .usage
        #expect(query.arranged([a, b], item: .all).map(\.id) == ["b", "a"])
        query.sort = .action
        #expect(query.arranged([a, b], item: .all).map(\.id) == ["b", "a"])
    }
}
