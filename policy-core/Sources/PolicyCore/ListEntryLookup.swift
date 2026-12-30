import Foundation
import Synchronization

/// A name to look for in blocklists, with the hash of the name and of each of its parents, so that every list is asked with the same work.
struct ListNameQuery {
    let bytes: [UInt8]
    /// Where the name and each parent begin, longest first, and their hashes.
    let suffixes: [(start: Int, hash: Int)]

    /// `name` is normalized. Every parent on a "." is taken, the empty one behind a last dot is not.
    init(_ name: String) {
        let bytes = Array(name.utf8)
        self.bytes = bytes
        suffixes = bytes.withUnsafeBytes { all in
            var starts = [0]
            for (index, byte) in all.enumerated() where byte == UInt8(ascii: ".") && index + 1 < all.count { starts.append(index + 1) }
            return starts.map { ($0, ListEntryLookup.hash(UnsafeRawBufferPointer(rebasing: all[$0...]))) }
        }
    }
}

/// The tables that find an entry of a `ListEntries` by name or address. They are made at the first question and kept: the app holds
/// lists too and never asks.
final class ListEntryLookup: Sendable {
    private let made = Mutex<Tables?>(nil)

    func tables(of entries: ListEntries) -> Tables {
        made.withLock { made in
            if let made { return made }
            let tables = Tables(entries)
            made = tables
            return tables
        }
    }

    /// `Hasher` is seeded anew in every process, so nobody can write a list whose names all fall on one place.
    static func hash(_ bytes: UnsafeRawBufferPointer) -> Int {
        var hasher = Hasher()
        hasher.combine(bytes: bytes)
        return hasher.finalize()
    }

    final class Tables: Sendable {
        /// Name entries by hash with linear probing: 0 for a free place, otherwise the entry's index + 1. At most three quarters are taken.
        private let slots: [UInt32]
        /// The entries with the same name as the one in `slots`: a list can hold a name as a host and as a domain.
        private let further: [UInt32: [UInt32]]
        private let ipv4: [NetworkTable<UInt32>]
        private let ipv6: [NetworkTable<UInt128>]
        let hasRepeats: Bool

        init(_ entries: ListEntries) {
            var names = 0
            var addresses = AddressCollector()
            for index in 0..<entries.count {
                let kind = entries.kind(at: index)
                if kind.isName { names += 1 } else { addresses.add(UInt32(index), entries.value(at: index), kind) }
            }
            var size = 0
            if names > 0 {
                size = 8
                while size * 3 / 4 < names { size *= 2 }
            }
            var slots = [UInt32](repeating: 0, count: size)
            var further: [UInt32: [UInt32]] = [:]
            var repeats = false
            if names > 0 {
                for index in 0..<entries.count where entries.kind(at: index).isName {
                    entries.withValue(at: index) { value in
                        var place = ListEntryLookup.hash(value) & (size - 1)
                        while slots[place] != 0 {
                            let first = slots[place] - 1
                            if Self.same(value, entries, Int(first)) {
                                if !repeats {
                                    let known = [first] + (further[first] ?? [])
                                    repeats = known.contains { entries.kind(at: Int($0)) == entries.kind(at: index) }
                                }
                                further[first, default: []].append(UInt32(index))
                                return
                            }
                            place = (place + 1) & (size - 1)
                        }
                        slots[place] = UInt32(index) + 1
                    }
                }
            }
            self.slots = slots
            self.further = further
            (ipv4, ipv6) = (addresses.ipv4.tables, addresses.ipv6.tables)
            hasRepeats = repeats || ipv4.contains(where: \.hasRepeats) || ipv6.contains(where: \.hasRepeats)
        }

        private static func same(_ value: UnsafeRawBufferPointer, _ entries: ListEntries, _ index: Int) -> Bool {
            entries.withValue(at: index) { $0.count == value.count && memcmp($0.baseAddress, value.baseAddress, value.count) == 0 }
        }
        /// The first name entry with this value.
        private func first(_ value: UnsafeRawBufferPointer, hash: Int, in entries: ListEntries) -> UInt32? {
            guard !slots.isEmpty, !value.isEmpty else { return nil }
            var place = hash & (slots.count - 1)
            while slots[place] != 0 {
                if Self.same(value, entries, Int(slots[place] - 1)) { return slots[place] - 1 }
                place = (place + 1) & (slots.count - 1)
            }
            return nil
        }

        func collect(_ name: ListNameQuery, in entries: ListEntries, from start: Int, into found: inout Set<Int>) {
            guard !slots.isEmpty else { return }
            name.bytes.withUnsafeBytes { bytes in
                for suffix in name.suffixes {
                    guard let first = first(UnsafeRawBufferPointer(rebasing: bytes[suffix.start...]), hash: suffix.hash, in: entries) else { continue }
                    found.insert(start + Int(first))
                    for other in further[first] ?? [] { found.insert(start + Int(other)) }
                }
            }
        }
        func names(equalTo name: String, in entries: ListEntries) -> [Int] {
            var name = name
            let first = name.withUTF8 { first(UnsafeRawBufferPointer($0), hash: ListEntryLookup.hash(UnsafeRawBufferPointer($0)), in: entries) }
            return first.map { [Int($0)] + (further[$0] ?? []).map(Int.init) } ?? []
        }
        func collect(_ address: IPAddress, from start: Int, into found: inout Set<Int>) {
            if address.bytes.count == 4 {
                guard !ipv4.isEmpty else { return }
                let bits = UInt32(address.bytes)
                for table in ipv4 { table.collect(bits, from: start, into: &found) }
            } else {
                guard !ipv6.isEmpty else { return }
                let bits = UInt128(address.bytes)
                for table in ipv6 { table.collect(bits, from: start, into: &found) }
            }
        }
    }
}

private extension FixedWidthInteger {
    /// The address as a number, so that networks are compared in one step.
    init(_ bytes: [UInt8]) { self = bytes.reduce(0) { $0 << 8 | Self(truncatingIfNeeded: $1) } }
}

/// The networks of one prefix length, sorted. An address lies in at most one of them, however many entries name it.
private struct NetworkTable<Bits: FixedWidthInteger & Sendable>: Sendable {
    private let mask: Bits
    private let bases: [Bits]
    private let entries: [UInt32]

    init(prefix: Int, _ networks: [(base: Bits, entry: UInt32)]) {
        mask = prefix == 0 ? 0 : ~0 << Bits(Bits.bitWidth - prefix)
        let sorted = networks.map { [mask] in ($0.base & mask, $0.entry) }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        bases = sorted.map(\.0)
        entries = sorted.map(\.1)
    }
    var hasRepeats: Bool { zip(bases, bases.dropFirst()).contains { $0 == $1 } }

    func collect(_ address: Bits, from start: Int, into found: inout Set<Int>) {
        let wanted = address & mask
        var (low, high) = (0, bases.count)
        while low < high {
            let middle = (low + high) / 2
            if bases[middle] < wanted { low = middle + 1 } else { high = middle }
        }
        while low < bases.count, bases[low] == wanted {
            found.insert(start + Int(entries[low]))
            low += 1
        }
    }
}

/// The address entries of a list by prefix length.
private struct AddressCollector {
    struct Family<Bits: FixedWidthInteger & Sendable> {
        private var byPrefix: [Int: [(base: Bits, entry: UInt32)]] = [:]
        mutating func add(_ entry: UInt32, _ bytes: [UInt8], _ prefix: Int) { byPrefix[prefix, default: []].append((Bits(bytes), entry)) }
        var tables: [NetworkTable<Bits>] { byPrefix.sorted { $0.key < $1.key }.map { NetworkTable(prefix: $0.key, $0.value) } }
    }
    var ipv4 = Family<UInt32>()
    var ipv6 = Family<UInt128>()

    mutating func add(_ entry: UInt32, _ value: String, _ kind: ListEntry.Kind) {
        guard let (address, prefix) = ListEntry.network(value, kind) else { return }
        if address.bytes.count == 4 { ipv4.add(entry, address.bytes, prefix) } else { ipv6.add(entry, address.bytes, prefix) }
    }
}

extension ListEntries {
    /// How many names a blocklist with these entries blocks: the switched-on ones, less those the group leaves out.
    func blockingNames(besides disabled: CompiledPolicy.DisabledEntries?) -> Int {
        func blocks(_ index: Int) -> Bool { position(at: index) != .off && kind(at: index).isName }
        let left = [(ListEntry.Kind.host, disabled?.hosts ?? []), (.domain, disabled?.domains ?? [])].reduce(0) { count, off in
            count + off.1.reduce(0) { $0 + names(equalTo: $1).count { blocks($0) && kind(at: $0) == off.0 } }
        }
        return (0..<count).count(where: blocks) - left
    }
}
