import Foundation

/// The entries of one blocklist packed into a few arrays: the values one after the other, and for each entry where its value ends, its kind
/// and switch, and its ID. As a full `Rule` an entry takes about 450 bytes with its index, here about 40, and there are hundreds of
/// thousands. A `Rule` is made when somebody asks for one and is the same as the rule that was packed.
///
/// It never changes, so the stored configuration, the engine and every copy of a policy share one, and an edit elsewhere leaves it alone.
/// Every value is finished (`ListEntry.isFinished`) and every ID plain, which `ListEntriesBuilder` sees to.
final class ListEntries: Sendable {
    private enum IDs: Sendable {
        case derived(high: [UInt64], low: [UInt16])
        case text([UInt8], ends: [UInt32])
    }
    let groupID: String
    let count: Int
    private let text: [UInt8]
    private let ends: [UInt32]
    private let marks: [UInt8]
    private let ids: IDs
    /// Depends on the values and kinds alone, so a copy with other switches shares it.
    private let lookup: ListEntryLookup

    fileprivate init(_ parts: ListEntriesBuilder) {
        groupID = parts.groupID
        count = parts.marks.count
        text = parts.text
        ends = parts.ends
        marks = parts.marks
        ids = parts.idText.isEmpty ? .derived(high: parts.high, low: parts.low) : .text(parts.idText, ends: parts.idEnds)
        lookup = ListEntryLookup()
    }
    private init(_ other: ListEntries, marks: [UInt8]) {
        groupID = other.groupID
        count = other.count
        text = other.text
        ends = other.ends
        ids = other.ids
        lookup = other.lookup
        self.marks = marks
    }

    // MARK: one entry

    func kind(at index: Int) -> ListEntry.Kind { ListEntry.Kind(rawValue: marks[index] & 3) ?? .domain }
    func position(at index: Int) -> ListEntry.Switch { ListEntry.Switch(rawValue: marks[index] >> 2) ?? .unsaid }
    static func mark(_ kind: ListEntry.Kind, _ position: ListEntry.Switch) -> UInt8 { kind.rawValue | position.rawValue << 2 }

    private static func range(_ ends: [UInt32], _ index: Int) -> Range<Int> { (index == 0 ? 0 : Int(ends[index - 1]))..<Int(ends[index]) }
    func withValue<Result>(at index: Int, _ body: (UnsafeRawBufferPointer) -> Result) -> Result {
        let range = Self.range(ends, index)
        return text.withUnsafeBytes { body(UnsafeRawBufferPointer(rebasing: $0[range])) }
    }
    func value(at index: Int) -> String { withValue(at: index) { String(decoding: $0, as: UTF8.self) } }
    func id(at index: Int) -> String {
        switch ids {
        case .derived(let high, let low): ListEntryID(high: high[index], low: low[index]).text
        case .text(let text, let ends): String(decoding: text[Self.range(ends, index)], as: UTF8.self)
        }
    }
    /// The entry's ID when it is written the way list entries of this product are.
    func shortID(at index: Int) -> ListEntryID? {
        guard case .derived(let high, let low) = ids else { return ListEntryID(id(at: index).utf8) }
        return ListEntryID(high: high[index], low: low[index])
    }
    func rule(at index: Int) -> Rule {
        ListEntry(kind: kind(at: index), position: position(at: index), value: value(at: index)).rule(id: id(at: index), groupID: groupID)
    }

    // MARK: finding entries

    /// The first entry with this ID.
    func index(ofID wanted: String) -> Int? {
        switch ids {
        case .derived(let high, let low):
            guard let wanted = ListEntryID(wanted.utf8) else { return nil }
            var from = high.startIndex
            while let found = high[from...].firstIndex(of: wanted.high) {
                if low[found] == wanted.low { return found }
                from = found + 1
            }
            return nil
        case .text: return (0..<count).first { id(at: $0) == wanted }
        }
    }
    /// The entries with one of these IDs, ascending.
    func indices(ofIDs wanted: Set<String>) -> [Int] {
        guard case .derived(let high, let low) = ids else { return (0..<count).filter { wanted.contains(id(at: $0)) } }
        let wanted = Set(wanted.compactMap { ListEntryID($0.utf8) })
        guard !wanted.isEmpty else { return [] }
        return (0..<count).filter { wanted.contains(ListEntryID(high: high[$0], low: low[$0])) }
    }
    /// A number for each entry's ID: equal for equal IDs, and seldom for different ones.
    func appendIDNumbers(to numbers: inout [UInt64]) {
        switch ids {
        case .derived(let high, _): numbers += high
        case .text: for index in 0..<count { numbers.append(RuleList.number(ofID: id(at: index))) }
        }
    }

    /// The entries whose value is `name` or a parent of it. `RuleMatcher` still judges each one.
    func collect(_ name: ListNameQuery, from start: Int, into found: inout Set<Int>) {
        lookup.tables(of: self).collect(name, in: self, from: start, into: &found)
    }
    /// The networks that hold the address.
    func collect(_ address: IPAddress, from start: Int, into found: inout Set<Int>) {
        lookup.tables(of: self).collect(address, from: start, into: &found)
    }
    /// Makes the tables `collect` reads now and not at the first question.
    func prepareLookup() { _ = lookup.tables(of: self) }
    /// Whether two entries say the same (kind and value).
    var hasRepeatedValues: Bool { lookup.tables(of: self).hasRepeats }
    /// The name entries with exactly this value.
    func names(equalTo name: String) -> [Int] { lookup.tables(of: self).names(equalTo: name, in: self) }

    // MARK: other lists made of this one

    func switching(_ indices: [Int], to position: ListEntry.Switch) -> ListEntries {
        guard !indices.isEmpty else { return self }
        var marks = marks
        for index in indices { marks[index] = Self.mark(kind(at: index), position) }
        return ListEntries(self, marks: marks)
    }
    /// This list and `more` as one. Nil when they are of different groups or too long together.
    func followed(by more: ListEntries) -> ListEntries? {
        guard more.groupID == groupID, text.count + more.text.count < Int(UInt32.max), count + more.count < Int(Int32.max) else { return nil }
        var builder = ListEntriesBuilder(groupID: groupID)
        builder.reserve(count + more.count, bytes: text.count + more.text.count)
        for list in [self, more] { for index in 0..<list.count { builder.append(list, index) } }
        return builder.finish()
    }
    /// The list with only these entries, ascending. Nil when none is left.
    func keeping(_ kept: some Collection<Int>) -> ListEntries? {
        if kept.count == count { return self }
        var builder = ListEntriesBuilder(groupID: groupID)
        builder.reserve(kept.count, bytes: count == 0 ? 0 : text.count / count * kept.count)
        for index in kept { builder.append(self, index) }
        return builder.finish()
    }

    // MARK: comparing

    /// Whether one entry of `a` and one of `b` give the same rule.
    static func same(_ a: ListEntries, _ index: Int, _ b: ListEntries, _ other: Int) -> Bool {
        guard a.marks[index] == b.marks[other], a.groupID == b.groupID else { return false }
        let sameValue = a.withValue(at: index) { value in
            b.withValue(at: other) { $0.count == value.count && memcmp($0.baseAddress, value.baseAddress, value.count) == 0 }
        }
        guard sameValue else { return false }
        if case .derived(let high, let low) = a.ids, case .derived(let otherHigh, let otherLow) = b.ids {
            return high[index] == otherHigh[other] && low[index] == otherLow[other]
        }
        return a.id(at: index) == b.id(at: other)
    }
    static func same(_ a: ListEntries, _ b: ListEntries) -> Bool {
        if a === b { return true }
        guard a.count == b.count, a.groupID == b.groupID, a.marks == b.marks, a.ends == b.ends, a.text == b.text else { return false }
        switch (a.ids, b.ids) {
        case (.derived(let high, let low), .derived(let otherHigh, let otherLow)): return high == otherHigh && low == otherLow
        case (.text(let text, let ends), .text(let otherText, let otherEnds)): return ends == otherEnds && text == otherText
        default: return (0..<a.count).allSatisfy { a.id(at: $0) == b.id(at: $0) }
        }
    }
}

/// Collects the entries of one `ListEntries`.
struct ListEntriesBuilder {
    let groupID: String
    fileprivate var text: [UInt8] = []
    fileprivate var ends: [UInt32] = []
    fileprivate var marks: [UInt8] = []
    /// IDs as numbers while every one is a list entry's own; from the first other one on, all as text.
    fileprivate var high: [UInt64] = []
    fileprivate var low: [UInt16] = []
    fileprivate var idText: [UInt8] = []
    fileprivate var idEnds: [UInt32] = []
    var count: Int { marks.count }

    init(groupID: String) { self.groupID = groupID }

    mutating func reserve(_ entries: Int, bytes: Int) {
        text.reserveCapacity(bytes)
        ends.reserveCapacity(entries)
        marks.reserveCapacity(entries)
        high.reserveCapacity(entries)
        low.reserveCapacity(entries)
    }

    /// Adds an entry. False, with nothing added, when its value is not finished or its ID not plain: that rule stays a whole `Rule`.
    mutating func append(
        id: some Collection<UInt8>, _ kind: ListEntry.Kind, _ position: ListEntry.Switch, value: some Collection<UInt8>
    ) -> Bool {
        guard ListEntry.isPlainID(id), ListEntry.isFinished(value, kind), hasRoom(value.count, id.count) else { return false }
        add(value, ListEntries.mark(kind, position))
        if idEnds.isEmpty, let short = ListEntryID(id) { add(short) } else { add(idText: id) }
        return true
    }
    mutating func append(_ entry: ListEntry, id: String) -> Bool { append(id: id.utf8, entry.kind, entry.position, value: entry.value.utf8) }
    /// The same under the ID a list gives the entry.
    mutating func append(_ kind: ListEntry.Kind, _ position: ListEntry.Switch, derivingIDOf value: some Collection<UInt8>) -> Bool {
        guard ListEntry.isFinished(value, kind), hasRoom(value.count, ListEntryID.length) else { return false }
        let start = text.count
        add(value, ListEntries.mark(kind, position))
        let id = text.withUnsafeBytes {
            ListEntryID(groupID: groupID, kind: kind.isName ? .domain : .address, value: UnsafeRawBufferPointer(rebasing: $0[start...]))
        }
        if idEnds.isEmpty { add(id) } else { add(idText: id.text.utf8) }
        return true
    }
    /// Adds an entry of another list, which was checked when that one was made.
    mutating func append(_ other: ListEntries, _ index: Int) {
        other.withValue(at: index) { add($0, ListEntries.mark(other.kind(at: index), other.position(at: index))) }
        if idEnds.isEmpty, let short = other.shortID(at: index) { add(short) } else { add(idText: other.id(at: index).utf8) }
    }
    mutating func finish() -> ListEntries? {
        guard count > 0 else { return nil }
        // Room that growing arrays leave would stay for as long as the list does.
        Self.trim(&text)
        Self.trim(&ends)
        Self.trim(&marks)
        Self.trim(&high)
        Self.trim(&low)
        Self.trim(&idText)
        Self.trim(&idEnds)
        return ListEntries(self)
    }
    private static func trim<Element>(_ array: inout [Element]) {
        guard array.capacity > array.count + array.count / 8 + 64 else { return }
        array = array.withUnsafeBufferPointer { Array($0) }
    }

    /// The places of values and IDs are 32-bit numbers.
    private func hasRoom(_ value: Int, _ id: Int) -> Bool {
        text.count + value < Int(UInt32.max) && idText.count + id < Int(UInt32.max) && marks.count < Int(Int32.max)
    }
    private mutating func add(_ value: some Collection<UInt8>, _ mark: UInt8) {
        text.append(contentsOf: value)
        ends.append(UInt32(text.count))
        marks.append(mark)
    }
    private mutating func add(_ id: ListEntryID) {
        high.append(id.high)
        low.append(id.low)
    }
    private mutating func add(idText id: some Collection<UInt8>) {
        if idEnds.isEmpty {
            for index in high.indices {
                idText.append(contentsOf: ListEntryID(high: high[index], low: low[index]).text.utf8)
                idEnds.append(UInt32(idText.count))
            }
            (high, low) = ([], [])
        }
        idText.append(contentsOf: id)
        idEnds.append(UInt32(idText.count))
    }
}
