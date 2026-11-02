import Foundation

/// Streaming range encoder for one address family. Keys are the 32-bit address (IPv4) or the high 64 bits (IPv6).
struct GeoRangeEncoder<Key: FixedWidthInteger & UnsignedInteger> {
    var data: [UInt8] = []
    var index: [(start: Key, offset: UInt32)] = []
    private(set) var entries = 0
    private var pending: (start: Key, place: UInt32)?
    private var lastEnd: Key?
    private var lastEmitted: Key?
    /// IPv6 prefixes are truncated to 64 bits, so a later range may start inside the previous one's last /64.
    let truncating: Bool
    init(truncating: Bool) { self.truncating = truncating }

    private mutating func emit(start: Key, place: UInt32) {
        if entries % GeoFormat.blockEntries == 0 {
            index.append((start, UInt32(data.count)))
        } else if let previous = lastEmitted {
            data.geoAppendVarint(UInt64(start - previous))
        }
        data.geoAppendVarint(UInt64(place))
        lastEmitted = start
        entries += 1
    }

    /// `place` is 0 for "no data" or place index + 1. Ranges must arrive in ascending order.
    mutating func add(start: Key, end: Key, place: UInt32, line: Int) throws {
        guard end >= start else { throw GeoError.invalidInput("range end before start at line \(line)") }
        if let held = pending {
            if start == held.start {
                guard truncating else { throw GeoError.overlappingRange(line: line) }
                pending = (start, place)
                lastEnd = end
                return
            }
            guard start > held.start else { throw GeoError.unsorted(line: line) }
            // IPv6 keys are the high 64 bits, so a range may start in the /64 where the previous one ended (`start == previousEnd`), no earlier.
            if let previousEnd = lastEnd, truncating ? start < previousEnd : start <= previousEnd { throw GeoError.overlappingRange(line: line) }
            emit(start: held.start, place: held.place)
        }
        if let previousEnd = lastEnd {
            if previousEnd < Key.max, start > previousEnd + 1 { emit(start: previousEnd + 1, place: 0) }
        } else if start > 0 {
            emit(start: 0, place: 0)
        }
        pending = (start, place)
        lastEnd = end
    }

    mutating func finish() {
        if let held = pending {
            emit(start: held.start, place: held.place)
            pending = nil
        }
        if let end = lastEnd, end < Key.max { emit(start: end + 1, place: 0) }
        if entries == 0 { emit(start: 0, place: 0) }
        lastEnd = Key.max
    }
}
