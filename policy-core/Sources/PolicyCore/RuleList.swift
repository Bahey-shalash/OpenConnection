import Foundation

/// The rules of a policy, in order. It reads and changes like an array of `Rule`, but keeps long runs of blocklist entries packed
/// (`ListEntries`) and makes their rules when they are asked for: 150,000 names take 6 MB and not 68.
///
/// Going through all of it makes a rule for every entry. What a list entry cannot be (an allow rule, a rule with a program, a profile, a
/// lifetime, notes: anything beyond an unscoped deny of one name or address in a group) is looked for in `individual`, and one group's
/// rules with `rules(inGroup:)`.
public struct RuleList: Sendable {
    enum Segment: Sendable {
        case rules([Rule])
        case entries(ListEntries)

        var count: Int {
            switch self {
            case .rules(let rules): rules.count
            case .entries(let entries): entries.count
            }
        }
    }
    /// None is empty, and no two in a row are `.rules`.
    private(set) var segments: [Segment] = []
    /// The position of each segment's first rule.
    private var starts: [Int] = []
    public private(set) var count = 0

    /// A run shorter than this stays as rules: it takes little, and every packed run is one more table to ask.
    static let packedFrom = 256

    public init() {}
    public init(_ rules: some Sequence<Rule>) {
        if let list = rules as? RuleList {
            self = list
            return
        }
        self.init(segments: [.rules(Array(rules))])
        pack()
    }
    /// The rules moved to one group. Those that are in it already stay as they are.
    public init(_ rules: some Sequence<Rule>, inGroup id: String) {
        let list = RuleList(rules)
        if list.countsByGroup == [id: list.count] {
            self = list
            return
        }
        self.init(
            list.map { rule in
                var rule = rule
                rule.groupID = id
                return rule
            })
    }
    /// Entries of `groupID` for `names`, each with all below it, under the IDs a blocklist gives them.
    init(names: [String], groupID: String) {
        var assembly = Assembly(groupID: groupID)
        assembly.reserve(names.count, bytes: names.reduce(0) { $0 + $1.utf8.count })
        for name in names { assembly.add(.domain, derivingIDOf: name.utf8) }
        self = assembly.finish()
    }
    init(segments: [Segment]) { for segment in segments { append(segment) } }

    // MARK: segments

    mutating func append(_ segment: Segment) {
        guard segment.count > 0 else { return }
        if case .rules(let more) = segment, case .rules(var rules)? = segments.last {
            // Taken out first, so that the array is changed in place and not copied.
            segments[segments.count - 1] = .rules([])
            rules += more
            segments[segments.count - 1] = .rules(rules)
        } else {
            starts.append(count)
            segments.append(segment)
        }
        count += segment.count
    }
    public mutating func append(_ list: RuleList) { for segment in list.segments { append(segment) } }
    func place(of position: Int) -> (segment: Int, offset: Int) {
        precondition(position >= 0 && position < count, "Rule position out of range")
        var (low, high) = (0, starts.count)
        while high - low > 1 {
            let middle = (low + high) / 2
            if starts[middle] <= position { low = middle } else { high = middle }
        }
        return (low, position - starts[low])
    }
    /// The segments of a part of the list.
    private func segments(in range: Range<Int>) -> [Segment] {
        zip(starts, segments).compactMap { start, segment in
            let wanted = range.clamped(to: start..<start + segment.count)
            guard !wanted.isEmpty else { return nil }
            let local = wanted.lowerBound - start..<wanted.upperBound - start
            switch segment {
            case .rules(let rules): return .rules(local.count == rules.count ? rules : Array(rules[local]))
            case .entries(let entries): return entries.keeping(local).map(Segment.entries)
            }
        }
    }
    /// The rules at these positions.
    func part(_ range: Range<Int>) -> RuleList { RuleList(segments: segments(in: range)) }

    /// Packs every long run of list entries that is still kept as rules, together with the packed ones of the same group beside it. Costs
    /// next to nothing when there is none.
    public mutating func pack() {
        guard segments.contains(where: { if case .rules(let rules) = $0 { rules.count >= Self.packedFrom } else { false } }) else { return }
        var packed: [Segment] = []
        for segment in segments {
            if case .rules(let rules) = segment, rules.count >= Self.packedFrom { Self.pack(rules, onto: &packed) } else { packed.append(segment) }
        }
        self = RuleList(segments: packed)
    }
    private static func pack(_ rules: [Rule], onto packed: inout [Segment]) {
        var done = 0
        var builder = ListEntriesBuilder(groupID: "")
        func closeRun(before end: Int) {
            let start = end - builder.count
            guard builder.count >= packedFrom, var run = builder.finish() else { return }
            if start > done {
                packed.append(.rules(Array(rules[done..<start])))
            } else if case .entries(let before)? = packed.last, let longer = before.followed(by: run) {
                // A list that grows by single entries stays one packed run.
                packed.removeLast()
                run = longer
            }
            packed.append(.entries(run))
            done = end
        }
        for (position, rule) in rules.enumerated() {
            if let group = rule.groupID, let entry = ListEntry(rule) {
                if builder.groupID != group {
                    closeRun(before: position)
                    builder = ListEntriesBuilder(groupID: group)
                }
                if builder.append(entry, id: rule.id) { continue }
            }
            closeRun(before: position)
            builder = ListEntriesBuilder(groupID: "")
        }
        closeRun(before: rules.count)
        if done < rules.count { packed.append(.rules(Array(rules[done...]))) }
    }

    // MARK: asking

    /// The rules that are kept whole: all but the packed entries of long blocklists.
    public var individual: [Rule] {
        let parts = segments.compactMap { if case .rules(let rules) = $0 { rules } else { nil } }
        return parts.count == 1 ? parts[0] : Array(parts.joined())
    }
    /// The same with the position of each in the list.
    func forEachIndividual(_ body: (Int, Rule) throws -> Void) rethrows {
        for (start, segment) in zip(starts, segments) {
            if case .rules(let rules) = segment { for (offset, rule) in rules.enumerated() { try body(start + offset, rule) } }
        }
    }
    /// The packed runs, each with the position of its first entry.
    var packedRuns: [(start: Int, entries: ListEntries)] {
        zip(starts, segments).compactMap { start, segment in if case .entries(let entries) = segment { (start, entries) } else { nil } }
    }

    public func position(ofID id: String) -> Int? {
        for (start, segment) in zip(starts, segments) {
            let found =
                switch segment {
                case .rules(let rules): rules.firstIndex { $0.id == id }
                case .entries(let entries): entries.index(ofID: id)
                }
            if let found { return start + found }
        }
        return nil
    }
    /// The rule with this ID.
    public func rule(_ id: String) -> Rule? { position(ofID: id).map { self[$0] } }
    /// The rules with these IDs, in list order.
    public func rules(withIDs ids: Set<String>) -> [Rule] {
        ids.isEmpty
            ? []
            : segments.flatMap { segment in
                switch segment {
                case .rules(let rules): rules.filter { ids.contains($0.id) }
                case .entries(let entries): entries.indices(ofIDs: ids).map(entries.rule)
                }
            }
    }
    public func rules(inGroup id: String) -> RuleList {
        RuleList(
            segments: segments.compactMap { segment in
                switch segment {
                case .rules(let rules): .rules(rules.filter { $0.groupID == id })
                case .entries(let entries): entries.groupID == id ? segment : nil
                }
            })
    }
    /// The rules that are in none of these groups.
    public func rules(outside groups: Set<String>) -> RuleList {
        RuleList(
            segments: segments.compactMap { segment in
                switch segment {
                case .rules(let rules): .rules(rules.filter { $0.groupID.map(groups.contains) != true })
                case .entries(let entries): groups.contains(entries.groupID) ? nil : segment
                }
            })
    }
    /// How many rules each group has.
    public var countsByGroup: [String: Int] {
        var counts: [String: Int] = [:]
        for segment in segments {
            switch segment {
            case .rules(let rules): for rule in rules { if let id = rule.groupID { counts[id, default: 0] += 1 } }
            case .entries(let entries): counts[entries.groupID, default: 0] += entries.count
            }
        }
        return counts
    }
    /// The IDs of the rules that are switched off.
    public var switchedOffIDs: Set<String> {
        var ids: Set<String> = []
        for segment in segments {
            switch segment {
            case .rules(let rules): for rule in rules where rule.enabled == false { ids.insert(rule.id) }
            case .entries(let entries): for index in 0..<entries.count where entries.position(at: index) == .off { ids.insert(entries.id(at: index)) }
            }
        }
        return ids
    }
    /// The IDs of the rules that `other` does not have, in list order. A packed list that both hold is not gone through.
    public func ids(missingIn other: RuleList) -> [String] {
        let shared = Set(other.packedRuns.map { ObjectIdentifier($0.entries) })
        let candidates = segments.filter { if case .entries(let entries) = $0 { !shared.contains(ObjectIdentifier(entries)) } else { true } }
        guard !candidates.isEmpty else { return [] }
        let own = Set(packedRuns.map { ObjectIdentifier($0.entries) })
        var there: Set<String> = []
        for segment in other.segments {
            switch segment {
            case .rules(let rules): for rule in rules { there.insert(rule.id) }
            case .entries(let entries) where !own.contains(ObjectIdentifier(entries)):
                for index in 0..<entries.count { there.insert(entries.id(at: index)) }
            case .entries: break
            }
        }
        return candidates.flatMap { segment -> [String] in
            let ids =
                switch segment {
                case .rules(let rules): rules.map(\.id)
                case .entries(let entries): (0..<entries.count).map(entries.id)
                }
            return ids.filter { !there.contains($0) }
        }
    }

    /// Whether two rules have the same ID.
    var hasRepeatedIDs: Bool {
        var numbers: [UInt64] = []
        numbers.reserveCapacity(count)
        for segment in segments {
            switch segment {
            case .rules(let rules): for rule in rules { numbers.append(Self.number(ofID: rule.id)) }
            case .entries(let entries): entries.appendIDNumbers(to: &numbers)
            }
        }
        var seen = Set<UInt64>(minimumCapacity: count)
        for number in numbers where !seen.insert(number).inserted {
            // Different IDs can share a number, so the IDs themselves decide.
            return Set(lazy.map(\.id)).count != count
        }
        return false
    }
    /// What `ListEntries.appendIDNumbers` gives for the same ID.
    static func number(ofID id: String) -> UInt64 {
        if let short = ListEntryID(id.utf8) { return short.high }
        return UInt64(bitPattern: Int64(id.hashValue))
    }

    // MARK: changing

    /// Changes or drops (nil) the rules that are kept whole and leaves the packed entries as they are.
    public func mapIndividual(_ change: (Rule) throws -> Rule?) rethrows -> RuleList {
        RuleList(
            segments: try segments.map { segment in
                if case .rules(let rules) = segment { .rules(try rules.compactMap(change)) } else { segment }
            })
    }
    public mutating func removeRules(inGroup id: String) { self = rules(outside: [id]) }
    public mutating func removeRules(withIDs ids: Set<String>) {
        guard !ids.isEmpty else { return }
        self = RuleList(
            segments: segments.compactMap { segment in
                switch segment {
                case .rules(let rules): return .rules(rules.filter { !ids.contains($0.id) })
                case .entries(let entries):
                    let gone = Set(entries.indices(ofIDs: ids))
                    return gone.isEmpty ? segment : entries.keeping((0..<entries.count).filter { !gone.contains($0) }).map(Segment.entries)
                }
            })
    }
    public mutating func switchOff(_ ids: Set<String>) { setEnabled(false, of: ids) }
    /// Gives the rules with these IDs this switch (`Rule.enabled`), whatever it says now.
    public mutating func setEnabled(_ enabled: Bool?, of ids: Set<String>) {
        guard !ids.isEmpty else { return }
        for index in segments.indices {
            switch segments[index] {
            case .rules(let rules):
                guard rules.contains(where: { ids.contains($0.id) }) else { continue }
                segments[index] = .rules(
                    rules.map { rule in
                        var rule = rule
                        if ids.contains(rule.id) { rule.enabled = enabled }
                        return rule
                    })
            case .entries(let entries): segments[index] = .entries(entries.switching(entries.indices(ofIDs: ids), to: ListEntry.Switch(enabled)))
            }
        }
    }
    /// The rules for which `isIncluded` holds. A packed list of which nothing goes stays as it is.
    public func filter(_ isIncluded: (Rule) throws -> Bool) rethrows -> RuleList {
        RuleList(
            segments: try segments.compactMap { segment in
                switch segment {
                case .rules(let rules): return .rules(try rules.filter(isIncluded))
                case .entries(let entries): return try entries.keeping((0..<entries.count).filter { try isIncluded(entries.rule(at: $0)) }).map(Segment.entries)
                }
            })
    }
    public mutating func removeAll(where shouldBeRemoved: (Rule) throws -> Bool) rethrows { self = try filter { try !shouldBeRemoved($0) } }
}

// MARK: a collection like an array

extension RuleList: RandomAccessCollection, MutableCollection, RangeReplaceableCollection, ExpressibleByArrayLiteral {
    public init(arrayLiteral rules: Rule...) { self.init(rules) }

    public var startIndex: Int { 0 }
    public var endIndex: Int { count }
    public subscript(position: Int) -> Rule {
        get {
            let place = place(of: position)
            return switch segments[place.segment] {
            case .rules(let rules): rules[place.offset]
            case .entries(let entries): entries.rule(at: place.offset)
            }
        }
        set {
            let place = place(of: position)
            switch segments[place.segment] {
            case .rules(var rules):
                segments[place.segment] = .rules([])
                rules[place.offset] = newValue
                segments[place.segment] = .rules(rules)
            case .entries(let entries):
                let old = entries.rule(at: place.offset)
                guard old != newValue else { return }
                var switched = newValue
                switched.enabled = old.enabled
                if switched == old {
                    segments[place.segment] = .entries(entries.switching([place.offset], to: ListEntry.Switch(newValue.enabled)))
                } else {
                    replaceSubrange(position..<position + 1, with: CollectionOfOne(newValue))
                }
            }
        }
    }
    public mutating func replaceSubrange(_ range: Range<Int>, with rules: some Collection<Rule>) {
        var changed = RuleList(segments: segments(in: 0..<range.lowerBound))
        changed.append(contentsOf: rules)
        for segment in segments(in: range.upperBound..<count) { changed.append(segment) }
        self = changed
    }
    public mutating func append(_ rule: Rule) { append(.rules([rule])) }
    public mutating func append(contentsOf rules: some Sequence<Rule>) { for segment in RuleList(rules).segments { append(segment) } }

    public struct Iterator: IteratorProtocol {
        private var left: ArraySlice<Segment>
        private var offset = 0
        fileprivate init(_ list: RuleList) { left = list.segments[...] }

        public mutating func next() -> Rule? {
            guard let segment = left.first else { return nil }
            let rule =
                switch segment {
                case .rules(let rules): rules[offset]
                case .entries(let entries): entries.rule(at: offset)
                }
            offset += 1
            if offset == segment.count {
                left.removeFirst()
                offset = 0
            }
            return rule
        }
    }
    public func makeIterator() -> Iterator { Iterator(self) }
}

extension RuleList: Equatable {
    public static func == (a: RuleList, b: RuleList) -> Bool {
        guard a.count == b.count else { return false }
        // The same rules can be packed in one list and not in the other.
        guard a.starts == b.starts else { return a.elementsEqual(b) }
        return zip(a.segments, b.segments).allSatisfy { pair in
            switch pair {
            case (.rules(let a), .rules(let b)): a == b
            case (.entries(let a), .entries(let b)): ListEntries.same(a, b)
            case (.rules(let rules), .entries(let entries)), (.entries(let entries), .rules(let rules)):
                rules.indices.allSatisfy { rules[$0] == entries.rule(at: $0) }
            }
        }
    }
}

extension RuleList {
    /// Puts the entries of one group together as they come: packed where that is possible, as rules where not.
    struct Assembly {
        private let groupID: String
        private var list = RuleList()
        private var builder: ListEntriesBuilder

        init(groupID: String) {
            self.groupID = groupID
            builder = ListEntriesBuilder(groupID: groupID)
        }
        mutating func reserve(_ entries: Int, bytes: Int) { builder.reserve(entries, bytes: bytes) }

        mutating func add(_ kind: ListEntry.Kind, _ position: ListEntry.Switch, id: some Collection<UInt8>, value: some Collection<UInt8>) {
            if builder.append(id: id, kind, position, value: value) { return }
            let entry = ListEntry(kind: kind, position: position, value: String(decoding: value, as: UTF8.self))
            add(entry.rule(id: String(decoding: id, as: UTF8.self), groupID: groupID))
        }
        /// An entry under the ID a list gives it.
        mutating func add(_ kind: ListEntry.Kind, _ position: ListEntry.Switch = .unsaid, derivingIDOf value: some Collection<UInt8>) {
            if builder.append(kind, position, derivingIDOf: value) { return }
            let value = String(decoding: value, as: UTF8.self)
            let id = RuleIdentity.listEntry(groupID: groupID, kind: kind.isName ? .domain : .address, value: value)
            add(ListEntry(kind: kind, position: position, value: value).rule(id: id, groupID: groupID))
        }
        /// A rule that is kept whole.
        mutating func add(_ rule: Rule) {
            close()
            list.append(.rules([rule]))
        }
        mutating func finish() -> RuleList {
            close()
            return list
        }
        private mutating func close() {
            guard let entries = builder.finish() else { return }
            list.append(entries.count >= RuleList.packedFrom ? .entries(entries) : .rules((0..<entries.count).map(entries.rule)))
            builder = ListEntriesBuilder(groupID: groupID)
        }
    }
}
