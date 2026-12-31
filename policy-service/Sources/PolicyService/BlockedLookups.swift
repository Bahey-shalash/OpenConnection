import PolicyCore

/// A name an app wanted to look up and did not get, because a rule or a list blocks it. Nothing was connected, so there is no address.
struct BlockedLookup: Sendable {
    var name: String
    var ruleID: String
    var processPath: String
    var userID: UInt32
}

/// Which rows of the history stand for blocked lookups. An app that gets no answer asks again and again, for several record types each time,
/// so the lookups of one name by one app within an hour are one row, which is seen again at most once a minute.
struct BlockedLookups {
    enum Place: Equatable {
        case new(id: String)
        case again(id: String)
        /// Its row was written less than a minute ago.
        case written

        var isNew: Bool { if case .new = self { true } else { false } }
        var rowID: String? {
            switch self {
            case .new(let id), .again(let id): id
            case .written: nil
            }
        }
    }
    private struct Key: Hashable {
        var userID: UInt32
        var processPath: String
        var name: String
    }
    private struct Row {
        var id: String
        var openedAt: Int64
        var writtenAt: Int64
    }
    static let rowSeconds: Int64 = 3_600
    static let quietSeconds: Int64 = 60
    /// Rows remembered at once. A forgotten one only means that the next lookup begins a new row.
    static let limit = 2_000
    private var rows: [Key: Row] = [:]
    private var opened: UInt64 = 0
    /// Tells the rows of this run of the service from those of another.
    private let run: String

    init(run: String) { self.run = run }

    mutating func place(of lookup: BlockedLookup, at now: Int64) -> Place {
        let key = Key(userID: lookup.userID, processPath: lookup.processPath, name: lookup.name)
        // A clock that was set back begins a new row too.
        if let row = rows[key], (0..<Self.rowSeconds).contains(now - row.openedAt) {
            guard now - row.writtenAt >= Self.quietSeconds else { return .written }
            rows[key]?.writtenAt = now
            return .again(id: row.id)
        }
        if rows.count >= Self.limit {
            rows = rows.filter { (0..<Self.rowSeconds).contains(now - $0.value.openedAt) }
            if rows.count >= Self.limit { rows = [:] }
        }
        opened += 1
        let id = "lookup-\(run)-\(opened)"
        rows[key] = Row(id: id, openedAt: now, writtenAt: now)
        return .new(id: id)
    }
    /// Whether `flow` is what an app does with the answer to a blocked lookup: the proxy answers with the address of nowhere, and some apps
    /// then try to connect to it. That is the same stopped site, already in the history under its own name.
    func isEcho(_ flow: Flow, at now: Int64) -> Bool {
        guard flow.remoteAddress == "0.0.0.0" || flow.remoteAddress == "::" else { return false }
        return rows.contains { key, row in
            key.userID == flow.userID && key.processPath == flow.process.path && (0..<Self.rowSeconds).contains(now - row.openedAt)
        }
    }
    /// How many are remembered.
    var count: Int { rows.count }
    mutating func forget() { rows = [:] }
}
