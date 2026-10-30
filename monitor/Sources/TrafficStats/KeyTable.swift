import Foundation

/// The names of one counter kind and the slot each one has (SRP-MON-01). Slot 0 is the kind's fixed name ("(other)" for the
/// named kinds), so a full table can still credit everything somewhere. Slots freed by `hide` or the name sweep are reused before
/// the table grows, which keeps it bounded by the configuration.
struct KeyTable: Sendable, Equatable {
    var names: [String]
    var index: [String: UInt32] = [:]
    /// Slots whose name was released; reused before the table grows.
    var free: [UInt32] = []

    init(fixedName: String) { names = [fixedName] }

    init(names: [String], index: [String: UInt32], free: [UInt32]) {
        self.names = names
        self.index = index
        self.free = free
    }

    /// Slots in use, the fixed one included.
    var used: Int { names.count - free.count }

    func slot(of name: String) -> UInt32? { index[name] }

    func name(at slot: UInt32) -> String {
        Int(slot) < names.count ? names[Int(slot)] : "?"
    }

    /// The slot of `name`, given one if the table has room; nil when it is full.
    mutating func intern(_ name: String, limit: Int) -> UInt32? {
        if let i = index[name] { return i }
        if let i = free.popLast() {
            names[Int(i)] = name
            index[name] = i
            return i
        }
        guard names.count < limit else { return nil }
        let i = UInt32(names.count)
        names.append(name)
        index[name] = i
        return i
    }

    /// Forgets the name in `slot` (never the fixed slot 0) and keeps the slot for reuse.
    mutating func release(_ slot: UInt32) {
        let i = Int(slot)
        guard i > 0, i < names.count, !names[i].isEmpty else { return }
        index.removeValue(forKey: names[i])
        names[i] = ""
        free.append(slot)
    }

    /// The tenth of `candidates` (at least one) with the lowest score, then the lowest name: the slots the name sweep frees.
    func sweepVictims(_ candidates: [UInt32], score: (UInt32) -> UInt64) -> [UInt32] {
        let ordered = candidates.sorted { (score($0), names[Int($0)]) < (score($1), names[Int($1)]) }
        return Array(ordered.prefix(max(1, candidates.count / 10)))
    }

    // MARK: Snapshot section

    func encode(into w: inout ByteWriter) {
        w.uv(UInt64(names.count))
        for n in names { w.string(n) }
    }

    /// Reads one table of at most `limit` names. Empty names after slot 0 are free slots; a repeated name is damage.
    static func decode(from r: inout ByteReader, limit: Int) throws -> KeyTable {
        let n = try r.count()
        guard n >= 1, n <= limit else { throw TrafficStatsError.corrupt("intern size") }
        var names: [String] = []
        var index: [String: UInt32] = [:]
        var free: [UInt32] = []
        for i in 0..<n {
            let s = try r.string()
            names.append(s)
            guard i > 0 else { continue }
            if s.isEmpty {
                free.append(UInt32(i))
            } else {
                guard index.updateValue(UInt32(i), forKey: s) == nil else { throw TrafficStatsError.corrupt("duplicate name") }
            }
        }
        return KeyTable(names: names, index: index, free: free)
    }
}
