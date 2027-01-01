import Foundation

/// What one connection list has open and selected, and the lines it shows for the monitor's rows. A value, so each window keeps its own.
public struct MonitorListState: Codable, Equatable, Sendable {
    /// One line of the list.
    public enum Item: Identifiable, Sendable {
        case row(MonitorRow, depth: Int)
        case more(parent: String, count: Int, depth: Int)
        case hidden
        public var id: String {
            switch self {
            case .row(let r, _): r.id
            case .more(let p, _, _): "more:" + p
            case .hidden: "hidden-connections"
            }
        }
    }

    public static let childLimit = 4, topLimit = 200
    /// A click on a map pin opens the list down to the servers only when it is this short, and this deep.
    static let openOnPlaceRowLimit = 40, openOnPlaceDepth = 3

    public var selection: String? {
        // Who picked a row has gone on from the one a link asked for. That one must not take its place when it arrives.
        didSet { if selection != nil { pendingSelect = nil } }
    }
    public private(set) var expanded: Set<String> = []
    /// Parents whose full child list is shown ("N more…" was clicked). The empty id stands for the top level.
    public private(set) var showAll: Set<String> = []
    private var seeded = false
    /// Row names to select once the rows have arrived, the parent first: a link from another page, screenshots and checks.
    public private(set) var pendingSelect: [String]?
    /// The program of the first of them, where it is an app: two apps can have the same name.
    private var pendingProgram: String?

    public init(pendingSelect: String? = nil) { self.pendingSelect = pendingSelect.map { [$0] } }
    /// Asks for a row by name before the rows are there.
    public mutating func selectWhenThere(_ title: String) { selectWhenThere([title]) }
    /// The same for a row under another one, such as a site under its app. The last name counts when the first is not there.
    public mutating func selectWhenThere(_ titles: [String], program: String? = nil) {
        pendingSelect = titles.isEmpty ? nil : titles
        pendingProgram = program
    }

    /// The rows as they stood when `held` was taken, each brought up to date (`SteadyLines`): nothing moves, and new rows wait.
    public static func steady(_ fresh: [MonitorRow], held: [MonitorRow]?) -> [MonitorRow] {
        guard let held, !held.isEmpty else { return fresh }
        let before = Dictionary(held.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return SteadyLines.shown(fresh, held: held).map { row in
            guard let children = before[row.id]?.children else { return row }
            var row = row
            row.children = steady(row.children ?? [], held: children)
            return row
        }
    }
    /// How many rows would show in `fresh` and wait while `shown` is on screen.
    public func waiting(_ fresh: [MonitorRow], behind shown: [MonitorRow]) -> Int {
        func ids(_ rows: [MonitorRow]) -> Set<String> {
            Set(items(rows, hasHidden: false).compactMap { if case .row(let row, _) = $0 { row.id } else { nil } })
        }
        return ids(fresh).subtracting(ids(shown)).count
    }
    /// One level up from the selected row: to the row it is under, or to no selection. False when nothing was selected.
    public mutating func goUp(_ rows: [MonitorRow]) -> Bool {
        guard let id = selection else { return false }
        let path = Self.path(toID: id, in: rows) ?? []
        selection = path.count > 1 ? path[path.count - 2] : nil
        return true
    }

    /// The lines for `rows`: open parents show their first children, long lists a "more" line, and hidden traffic one line at the end.
    public func items(_ rows: [MonitorRow], hasHidden: Bool) -> [Item] {
        var out: [Item] = []
        func add(_ r: MonitorRow, _ depth: Int) {
            out.append(.row(r, depth: depth))
            guard expanded.contains(r.id), let kids = r.children else { return }
            let limit = showAll.contains(r.id) ? kids.count : Self.childLimit
            for k in kids.prefix(limit) { add(k, depth + 1) }
            if kids.count > limit { out.append(.more(parent: r.id, count: kids.count - limit, depth: depth + 1)) }
        }
        let limit = showAll.contains("") ? rows.count : Self.topLimit
        for r in rows.prefix(limit) { add(r, 0) }
        if rows.count > limit { out.append(.more(parent: "", count: rows.count - limit, depth: 0)) }
        if hasHidden { out.append(.hidden) }
        return out
    }

    /// The selected row, wherever it is in the tree.
    public func selectedRow(in rows: [MonitorRow]) -> MonitorRow? { Self.find(selection, in: rows) }
    private static func find(_ id: String?, in rows: [MonitorRow]) -> MonitorRow? {
        guard let id else { return nil }
        for r in rows {
            if r.id == id { return r }
            if let c = r.children, let f = find(id, in: c) { return f }
        }
        return nil
    }

    /// Ids from the top level down to the first row titled `title`.
    public static func path(to title: String, of program: String? = nil, in rows: [MonitorRow]) -> [String]? {
        for r in rows {
            if r.title == title, program == nil || r.program == program { return [r.id] }
            if let c = r.children, let rest = path(to: title, of: program, in: c) { return [r.id] + rest }
        }
        return nil
    }

    public mutating func toggle(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }
    /// "N more…" was clicked.
    public mutating func showAllChildren(of parent: String) { showAll.insert(parent) }
    /// The first row to arrive starts open, once per list.
    public mutating func seedFirstRow(_ first: String?) {
        if !seeded, let first {
            expanded.insert(first)
            seeded = true
        }
    }
    /// A click on a pin shows that place in the inspector, so the row selection gives way to it, and the (now filtered) list opens
    /// down to the servers at that place.
    public mutating func placesPicked(_ places: Set<String>, rows: [MonitorRow]) {
        guard !places.isEmpty else { return }
        selection = nil
        pendingSelect = nil
        var open = expanded
        func openAll(_ rs: [MonitorRow], depth: Int) {
            for r in rs where depth < Self.openOnPlaceDepth {
                if let c = r.children {
                    open.insert(r.id)
                    openAll(c, depth: depth + 1)
                }
            }
        }
        if rows.count <= Self.openOnPlaceRowLimit { openAll(rows, depth: 0) }
        expanded = open
    }
    /// Selects the first row titled `title`, of `program` when that is known, with its parents open. False when the list has none.
    @discardableResult public mutating func show(_ title: String, of program: String? = nil, in rows: [MonitorRow]) -> Bool {
        guard let path = Self.path(to: title, of: program, in: rows) else { return false }
        expanded.formUnion(path.dropLast())
        // A row past the first few of its parent, or of the list, is only there once all of them show.
        showAll.formUnion([""] + path.dropLast())
        selection = path.last
        return true
    }
    /// The right arrow key: opens the selected row, and goes on to its first child when it is open already.
    public mutating func stepIn(_ rows: [MonitorRow]) {
        guard let row = selectedRow(in: rows), let first = row.children?.first else { return }
        if expanded.contains(row.id) { selection = first.id } else { expanded.insert(row.id) }
    }
    /// The left arrow key: closes the selected row, and goes out to its parent when it is closed already.
    public mutating func stepOut(_ rows: [MonitorRow]) {
        guard let id = selection, let path = Self.path(toID: id, in: rows) else { return }
        if expanded.contains(id) { expanded.remove(id) } else if path.count > 1 { selection = path[path.count - 2] }
    }
    private static func path(toID id: String, in rows: [MonitorRow]) -> [String]? {
        for r in rows {
            if r.id == id { return [id] }
            if let c = r.children, let rest = path(toID: id, in: c) { return [r.id] + rest }
        }
        return nil
    }
    /// Screenshots and checks: selects the asked-for row with its parents open, once it has arrived.
    public mutating func selectPending(in rows: [MonitorRow]) {
        guard let names = pendingSelect, let last = names.last else { return }
        var under: [String]?
        if names.count > 1, let above = Self.path(to: names[0], of: pendingProgram, in: rows), let row = Self.find(above.last, in: rows),
            let below = Self.path(to: last, in: row.children ?? [])
        {
            under = above + below
        }
        guard let path = under ?? Self.path(to: last, of: names.count > 1 ? nil : pendingProgram, in: rows) else { return }
        pendingSelect = nil
        expanded.formUnion(path.dropLast())
        showAll.formUnion([""] + path.dropLast())
        selection = path.last
    }
}
