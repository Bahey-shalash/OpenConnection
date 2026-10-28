import Foundation

/// A union of inclusive IPv4/IPv6 intervals. Cardinality is computed from exact byte subtraction
/// before conversion to Double, matching the recovered comparator's numeric representation.
struct IPAddressSet {
    struct Interval: Hashable {
        var low: [UInt8]
        var high: [UInt8]
    }
    let intervals: [Interval]
    init(_ specifications: [String]) throws {
        var ranges: [Interval] = []
        guard !specifications.isEmpty else { throw PolicyError.invalid("Empty address set") }
        for raw in specifications {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.contains("/") {
                let parts = value.split(separator: "/", omittingEmptySubsequences: false)
                guard parts.count == 2, let declared = Int(parts[1]), let (address, prefix) = IPAddress.network(String(parts[0]), prefix: declared),
                    prefix >= 0, prefix <= address.bytes.count * 8
                else { throw PolicyError.invalid("Invalid CIDR address set component") }
                var low = address.bytes
                var high = address.bytes
                for bit in prefix..<(address.bytes.count * 8) {
                    let mask: UInt8 = 1 << (7 - bit % 8)
                    low[bit / 8] &= ~mask
                    high[bit / 8] |= mask
                }
                ranges.append(Interval(low: low, high: high))
            } else {
                let parts = value.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                guard (1...2).contains(parts.count), let low = IPAddress(parts[0]), let high = IPAddress(parts.last!), low.bytes.count == high.bytes.count,
                    !high.bytes.lexicographicallyPrecedes(low.bytes)
                else { throw PolicyError.invalid("Invalid address or inclusive address range") }
                ranges.append(Interval(low: low.bytes, high: high.bytes))
            }
        }
        ranges.sort { $0.low.count == $1.low.count ? $0.low.lexicographicallyPrecedes($1.low) : $0.low.count < $1.low.count }
        var union: [Interval] = []
        for range in ranges {
            if let last = union.last, last.low.count == range.low.count,
                !last.high.lexicographicallyPrecedes(range.low) || Self.successor(last.high) == range.low
            {
                if union[union.count - 1].high.lexicographicallyPrecedes(range.high) { union[union.count - 1].high = range.high }
            } else {
                union.append(range)
            }
        }
        intervals = union
    }
    func contains(_ value: String) -> Bool {
        guard let bytes = IPAddress(value)?.bytes else { return false }
        return intervals.contains { $0.low.count == bytes.count && !bytes.lexicographicallyPrecedes($0.low) && !$0.high.lexicographicallyPrecedes(bytes) }
    }
    /// Whether every address of `other` is in this set.
    func covers(_ other: IPAddressSet) -> Bool {
        other.intervals.allSatisfy { inner in
            intervals.contains {
                $0.low.count == inner.low.count && !inner.low.lexicographicallyPrecedes($0.low) && !$0.high.lexicographicallyPrecedes(inner.high)
            }
        }
    }
    var cardinality: Double {
        intervals.reduce(0) { result, interval in
            var bytes = interval.high
            var borrow = 0
            for index in bytes.indices.reversed() {
                let difference = Int(interval.high[index]) - Int(interval.low[index]) - borrow
                bytes[index] = UInt8((difference + 256) % 256)
                borrow = difference < 0 ? 1 : 0
            }
            return result + bytes.reduce(0) { $0 * 256 + Double($1) } + 1
        }
    }
    private static func successor(_ bytes: [UInt8]) -> [UInt8]? {
        var next = bytes
        for index in next.indices.reversed() {
            if next[index] < 255 {
                next[index] += 1
                return next
            }
            next[index] = 0
        }
        return nil
    }
}
