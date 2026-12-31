import Foundation

/// Counters by key in one block, ordered by key. The history holds thousands of these, one per time bucket and per row, most with a few
/// entries, and a dictionary costs several times its contents: an object of its own with a bitmap, and room for entries it does not have.
struct CounterMap<Key: Comparable & Sendable>: Sequence, Sendable, Equatable {
    typealias Element = (key: Key, value: Counters)
    private var entries: [Element] = []

    init() {}
    init(_ key: Key, _ value: Counters) { entries = [(key, value)] }
    init(_ dictionary: [Key: Counters]) where Key: Hashable {
        entries.reserveCapacity(dictionary.count)
        for (key, value) in dictionary { entries.append((key, value)) }
        entries.sort { $0.key < $1.key }
    }

    var count: Int { entries.count }
    var isEmpty: Bool { entries.isEmpty }
    var keys: LazyMapSequence<[Element], Key> { entries.lazy.map(\.key) }
    func makeIterator() -> IndexingIterator<[Element]> { entries.makeIterator() }
    mutating func reserveCapacity(_ count: Int) { entries.reserveCapacity(count) }

    static func == (first: CounterMap, second: CounterMap) -> Bool {
        first.entries.elementsEqual(second.entries) { $0.key == $1.key && $0.value == $1.value }
    }

    /// Where `key` is, or where it would go.
    private func position(of key: Key) -> (index: Int, found: Bool) {
        // Keys mostly come in order (time slots, a snapshot being read).
        if let last = entries.last, last.key < key { return (entries.count, false) }
        var low = 0
        var high = entries.count
        while low < high {
            let middle = (low + high) / 2
            if entries[middle].key < key { low = middle + 1 } else { high = middle }
        }
        return (low, low < entries.count && entries[low].key == key)
    }

    subscript(key: Key) -> Counters? {
        get {
            let at = position(of: key)
            return at.found ? entries[at.index].value : nil
        }
        set {
            let at = position(of: key)
            switch (at.found, newValue) {
            case (true, let value?): entries[at.index].value = value
            case (true, nil): entries.remove(at: at.index)
            case (false, let value?): entries.insert((key, value), at: at.index)
            case (false, nil): break
            }
        }
    }

    subscript(key: Key, default value: @autoclosure () -> Counters) -> Counters {
        get { self[key] ?? value() }
        _modify {
            let at = position(of: key)
            if !at.found { entries.insert((key, value()), at: at.index) }
            yield &entries[at.index].value
        }
    }

    mutating func removeValue(forKey key: Key) { self[key] = nil }

    /// Adds every entry of `other` in one pass over both, into a block of just the size needed.
    mutating func add(_ other: CounterMap) {
        var common = 0
        var mine = 0
        for (key, _) in other.entries {
            while mine < entries.count, entries[mine].key < key { mine += 1 }
            if mine < entries.count, entries[mine].key == key { common += 1 }
        }
        var merged: [Element] = []
        merged.reserveCapacity(entries.count + other.entries.count - common)
        mine = 0
        for entry in other.entries {
            while mine < entries.count, entries[mine].key < entry.key {
                merged.append(entries[mine])
                mine += 1
            }
            if mine < entries.count, entries[mine].key == entry.key {
                var sum = entries[mine]
                sum.value.add(entry.value)
                merged.append(sum)
                mine += 1
            } else {
                merged.append(entry)
            }
        }
        merged.append(contentsOf: entries[mine...])
        entries = merged
    }
}
