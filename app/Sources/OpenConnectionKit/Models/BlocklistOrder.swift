import Foundation

extension RuleRow {
    /// What the columns of a blocklist sort by.
    var usedAt: Date { meta.lastUsedAt ?? .distantPast }
    var uses: Int { meta.useCount }
}

/// The column a blocklist's entries are sorted by, and which way. Without one they stand as the list has them.
struct BlocklistOrder: Equatable, RawRepresentable {
    enum Column: String { case site, lastUsed, useCount }
    var column: Column?
    var ascending = true

    init(column: Column? = nil, ascending: Bool = true) {
        self.column = column
        self.ascending = ascending
    }
    /// "site" or, the other way round, "-site".
    init(rawValue: String) {
        ascending = !rawValue.hasPrefix("-")
        column = Column(rawValue: String(rawValue.drop { $0 == "-" }))
    }
    var rawValue: String { column.map { (ascending ? "" : "-") + $0.rawValue } ?? "" }

    init(_ comparators: [KeyPathComparator<RuleRow>]) {
        guard let first = comparators.first else { return }
        let columns: [(PartialKeyPath<RuleRow>, Column)] = [(\RuleRow.endpoint, .site), (\RuleRow.usedAt, .lastUsed), (\RuleRow.uses, .useCount)]
        column = columns.first { $0.0 == first.keyPath }?.1
        ascending = first.order == .forward
    }
    var comparators: [KeyPathComparator<RuleRow>] {
        let order: SortOrder = ascending ? .forward : .reverse
        return switch column {
        case .site: [KeyPathComparator(\RuleRow.endpoint, order: order)]
        case .lastUsed: [KeyPathComparator(\RuleRow.usedAt, order: order)]
        case .useCount: [KeyPathComparator(\RuleRow.uses, order: order)]
        case nil: []
        }
    }
}

/// The sorted order of a long list, worked out once for each choice and each set of entries. An entry that is used meanwhile keeps its place,
/// so that no row moves away under the pointer.
@MainActor final class SortedEntries {
    private var order = BlocklistOrder()
    private var ids: [String] = []
    private var places: [Int] = []
    /// How often the list was sorted. For tests.
    private(set) var timesSorted = 0

    func rows(_ list: [RuleRow], by wanted: BlocklistOrder) -> [RuleRow] {
        guard wanted.column != nil else { return list }
        let now = list.map(\.id)
        if wanted != order || now != ids {
            (order, ids) = (wanted, now)
            places = list.indices.sorted(by: Self.comparison(list, wanted))
            timesSorted += 1
        }
        return places.map { list[$0] }
    }
    private static func comparison(_ list: [RuleRow], _ order: BlocklistOrder) -> (Int, Int) -> Bool {
        func by<Value: Comparable>(_ values: [Value]) -> (Int, Int) -> Bool {
            { a, b in order.ascending ? values[a] < values[b] : values[b] < values[a] }
        }
        return switch order.column {
        case .lastUsed: by(list.map(\.usedAt))
        case .useCount: by(list.map(\.uses))
        default: by(list.map(\.endpoint))
        }
    }
}
