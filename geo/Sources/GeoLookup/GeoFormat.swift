import Foundation

/// File layout of the compact database ("OCGEOIP1"). Original format, little endian throughout.
///
///     header (208 bytes)
///       0   magic "OCGEOIP1"
///       8   u32 format version (1)
///       12  u32 header size (208)
///       16  i64 dataset date (Unix seconds, first day of the dataset month)
///       24  i64 build time
///       32  9 x { u64 offset, u64 length }   sections: meta, countries, regions, strings, places, v4 index, v4 data, v6 index, v6 data
///       176 u32 counts: countries, regions, places, v4 ranges, v6 ranges, v4 blocks, v6 blocks, (1 reserved)
///     sections, in that order
///     trailer: SHA-256 of everything before it
///
/// meta     JSON `GeoMetadata`.
/// country  4 bytes: 2-letter country, 2-letter continent.
/// region   8 bytes: u16 country index, u16 0, u32 string offset.
/// strings  length-prefixed (u8) UTF-8 strings.
/// place    16 bytes: u16 country, u16 region (0xFFFF none), u32 city string offset (0xFFFFFFFF none), i32 latitude e6, i32 longitude e6 (Int32.min none).
/// ranges   sorted, gap free from address 0 to the end of the space. Each range is `start` plus a place reference (0 = no data, else place+1);
///          its end is the next start - 1. Entries are grouped in blocks of 64: the index holds each block's first start and its data offset;
///          block data is LEB128 varints, the first entry as `place` only, the others as `delta` (from the previous start) then `place`.
///          IPv4 keys are the 32-bit address, IPv6 keys the high 64 bits (the network prefix; the low 64 bits never decide a lookup).
enum GeoFormat {
    static let magic = Array("OCGEOIP1".utf8)
    static let version: UInt32 = 1
    static let headerSize = 208
    static let sectionCount = 9
    static let blockEntries = 64
    static let trailerSize = 32
    static let noRegion: UInt16 = 0xFFFF
    static let noString: UInt32 = 0xFFFF_FFFF
    static let noCoordinate = Int32.min
    static let placeSize = 16
    static let countrySize = 4
    static let regionSize = 8
    enum Section: Int { case meta = 0, countries, regions, strings, places, v4Index, v4Data, v6Index, v6Data }
    static let v4IndexEntry = 8, v6IndexEntry = 16
}

public enum GeoError: Error, Equatable, Sendable {
    case notADatabase, unsupportedVersion(UInt32), truncated, corrupt(String), checksumMismatch
    case invalidInput(String), unsorted(line: Int), overlappingRange(line: Int), tooLarge
    case invalidArchive(String), downloadRefused(String), downloadFailed(String), notFound, notPlausible(String)
}

extension Data {
    @inline(__always) func geoU16(_ offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        let base = startIndex + offset
        return UInt16(self[base]) | UInt16(self[base + 1]) << 8
    }
    @inline(__always) func geoU32(_ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        let base = startIndex + offset
        return UInt32(self[base]) | UInt32(self[base + 1]) << 8 | UInt32(self[base + 2]) << 16 | UInt32(self[base + 3]) << 24
    }
    @inline(__always) func geoU64(_ offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= count else { return nil }
        guard let low = geoU32(offset), let high = geoU32(offset + 4) else { return nil }
        return UInt64(low) | UInt64(high) << 32
    }
}

extension Array where Element == UInt8 {
    mutating func geoAppend<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
    mutating func geoAppendVarint(_ value: UInt64) {
        var rest = value
        while rest >= 0x80 {
            append(UInt8(rest & 0x7f) | 0x80)
            rest >>= 7
        }
        append(UInt8(rest))
    }
}

/// LEB128 reader over a bounded window of a `Data`. Never reads outside it.
struct GeoVarintReader {
    let data: Data
    var position: Int
    let end: Int
    mutating func next() -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while position < end, shift <= 63 {
            let byte = data[data.startIndex + position]
            position += 1
            result |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
        return nil
    }
}
