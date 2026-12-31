import Foundation
import PolicyCore

/// The rows of a list, in the order they show. Those of a blocklist are places in its rules, and a row is made only when somebody looks
/// at it: a list holds 85,000 names and more, and the page shows thirty.
struct RuleRows: RandomAccessCollection, RuleRowSource {
    /// What a row says besides its rule, as it was when the list was made.
    struct Facts {
        let metadata: [String: RuleMetadata]
        let groups: [RuleGroup]
        let filterEnabled: Bool
        let activeProfileID: String?
        let profiles: [Profile]
        let groupName: String
        let now: Date

        func meta(_ id: String) -> RuleMetadata { metadata[id] ?? RuleMetadata(createdAt: .distantPast) }
        func row(_ rule: Rule) -> RuleRow {
            let inactive = RuleActivity.inactiveReasons(
                of: rule, groups: groups, filterEnabled: filterEnabled, activeProfileID: activeProfileID, at: now)
            return RuleRow(
                rule: rule, meta: meta(rule.id), active: inactive.isEmpty, groupName: rule.groupID.map { _ in groupName },
                profileName: rule.profileID.flatMap { id in profiles.first { $0.id == id }?.name }, now: now)
        }
    }
    private enum Source {
        case made([RuleRow])
        case listed(RuleList, [Int], Facts)
    }
    /// Tells one list from another without going through it, and keeps what was found out about it.
    final class Stamp: Sendable {
        /// The selected IDs that the list shows, for the selection asked about last.
        @MainActor var listed: Kept<Set<String>, Set<String>>?
    }

    private let source: Source
    let stamp = Stamp()

    init(_ rows: [RuleRow]) { source = .made(rows) }
    init(_ rules: RuleList, at places: [Int], facts: Facts) { source = .listed(rules, places, facts) }

    var ruleRows: RuleRows { self }
    var startIndex: Int { 0 }
    var endIndex: Int {
        switch source {
        case .made(let rows): rows.count
        case .listed(_, let places, _): places.count
        }
    }
    subscript(index: Int) -> RuleRow {
        switch source {
        case .made(let rows): rows[index]
        case .listed(let rules, let places, let facts): facts.row(rules[places[index]])
        }
    }

    // MARK: without making the row

    func id(at index: Int) -> String {
        switch source {
        case .made(let rows): rows[index].id
        case .listed(let rules, let places, _): rules.id(at: places[index])
        }
    }
    var ids: LazyMapSequence<Range<Int>, String> { indices.lazy.map { id(at: $0) } }
    func meta(at index: Int) -> RuleMetadata {
        switch source {
        case .made(let rows): rows[index].meta
        case .listed(_, _, let facts): facts.meta(id(at: index))
        }
    }
    func endpoint(at index: Int) -> String {
        if case .listed(let rules, let places, _) = source, let entry = rules.packedEntry(at: places[index]) { return entry.value }
        return self[index].endpoint
    }

    // MARK: parts

    /// Those of `wanted` that the list shows. Kept, so that a redraw with the same selection walks no list.
    @MainActor func listed(_ wanted: Set<String>) -> Set<String> {
        let kept = stamp.listed ?? Kept()
        stamp.listed = kept
        return kept.value(for: wanted) { wanted.intersection(ids) }
    }

    /// All rows made.
    var made: [RuleRow] { if case .made(let rows) = source { rows } else { Array(self) } }
    /// The rows with these IDs, in list order.
    func rows(withIDs wanted: Set<String>) -> [RuleRow] { wanted.isEmpty ? [] : indices.filter { wanted.contains(id(at: $0)) }.map { self[$0] } }
    /// The same rows in another order.
    func reordered(_ order: [Int]) -> RuleRows {
        switch source {
        case .made(let rows): RuleRows(order.map { rows[$0] })
        case .listed(let rules, let places, let facts): RuleRows(rules, at: order.map { places[$0] }, facts: facts)
        }
    }

    /// A row's ID and where it stands. A table asks every row for its ID, which must not make the row.
    struct Place: Identifiable {
        let index: Int
        let id: String
    }
    var places: LazyMapSequence<Range<Int>, Place> { indices.lazy.map { Place(index: $0, id: id(at: $0)) } }
}

/// What the columns of a blocklist can sort.
protocol RuleRowSource { var ruleRows: RuleRows { get } }
extension Array: RuleRowSource where Element == RuleRow {
    var ruleRows: RuleRows { RuleRows(self) }
}

/// The rows of the list on screen, kept until something they are made from changes, so that a redraw goes through no list.
@MainActor final class KeptRows {
    struct Key: Equatable {
        let item: RuleSidebarItem
        let second: Int?
    }
    let kept = Kept<Key, RuleRows>()

    func rows(_ item: RuleSidebarItem, of screen: RulesScreenModel) -> RuleRows {
        kept.value(for: Key(item: item, second: screen.listSecond(item))) { screen.ruleRows(item) }
    }
}

/// The counts on the scope bar, each kept until the rules or the search change, so that a redraw counts nothing.
@MainActor final class KeptCounts {
    struct Key: Equatable {
        let search: String
        /// A program found since then has a name that the search can find.
        let programs: Int
    }
    private(set) var kept: [String: Kept<Key, Int>] = [:]

    func count(_ item: RuleSidebarItem, in repository: RuleRepository, search: String, programs: Int) -> Int {
        let one = kept[item.id] ?? Kept()
        kept[item.id] = one
        return one.value(for: Key(search: search, programs: programs)) { RuleQuery.count(in: repository, item: item, search: search) }
    }
}

extension RulesScreenModel {
    /// The time a list depends on, which nobody observes: texts about expiry and "this week" move on. Nil for a blocklist, whose entries
    /// never run out (`PolicyValidator` row 7).
    func listSecond(_ item: RuleSidebarItem) -> Int? { item.isBlocklist ? nil : Int(repository.now.timeIntervalSinceReferenceDate) }
    /// `list`, without making the rows of a blocklist.
    func ruleRows(_ item: RuleSidebarItem) -> RuleRows {
        if case .blocklist(let id) = item { return blocklistRows(item, id: id) }
        return RuleRows(list(item))
    }
    /// No entry names a program (`PolicyValidator` row 7), so `RuleQuery` leaves them in the list's order.
    private func blocklistRows(_ item: RuleSidebarItem, id: String) -> RuleRows {
        let rules = repository.rules(inGroup: id)
        let facts = RuleRows.Facts(
            metadata: repository.ruleMetadata, groups: repository.groups, filterEnabled: repository.settings.general.filterEnabled,
            activeProfileID: repository.activeProfileID, profiles: repository.profiles, groupName: repository.groupName(id), now: repository.now)
        let found = RuleQuery.places(in: rules, search: search, groupName: repository.groupName)
        return RuleRows(rules, at: Self.arranged(found, of: rules, facts: facts, by: query(item)), facts: facts)
    }
    /// `RuleListQuery.arranged`, on places.
    private static func arranged(_ places: [Int], of rules: RuleList, facts: RuleRows.Facts, by query: RuleListQuery) -> [Int] {
        func meta(_ place: Int) -> RuleMetadata { facts.meta(rules.id(at: place)) }
        func sorted<Key>(_ list: [Int], _ key: (Int) -> Key, _ before: (Key, Key) -> Bool) -> [Int] {
            let keys = list.map(key)
            return list.indices.sorted { before(keys[$0], keys[$1]) }.map { list[$0] }
        }
        let shown =
            switch query.entryFilter {
            case .all: places
            case .used: places.filter { meta($0).useCount > 0 }
            case .disabled: places.filter { (rules.packedEntry(at: $0).map(\.enabled) ?? rules[$0].enabled) == false }
            case .unapproved: places.filter { !meta($0).approved }
            }
        return switch query.sort {
        case .natural: shown
        case .modified: sorted(shown, { meta($0).modifiedAt }, >)
        case .lastUsed: sorted(shown, { meta($0).lastUsedAt ?? .distantPast }, >)
        case .usage: sorted(shown, { meta($0).useCount }, >)
        // A packed entry blocks.
        case .action: sorted(shown, { (rules.packedEntry(at: $0) == nil ? rules[$0].action : .deny).rawValue }, <)
        }
    }
}
