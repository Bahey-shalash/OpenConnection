import Foundation
import CryptoKit
import Darwin

/// Read-only view of a compact database file. The file is untrusted input: every offset is bounds-checked at load, every
/// lookup reads inside validated windows, and a damaged entry answers "no location" instead of trapping.
public final class GeoDatabase: @unchecked Sendable {
    public let metadata: GeoMetadata
    public let datasetDate: Date
    public let countryCount: Int, regionCount: Int, placeCount: Int
    public let ipv4Ranges: Int, ipv6Ranges: Int
    public let byteCount: Int
    /// SHA-256 (hex) of the file's content before the trailer, as stored in it.
    public let contentSHA256: String

    let data: Data  // internal for the memory tests
    private let sections: [(offset: Int, length: Int)]
    private let v4Blocks: Int, v6Blocks: Int

    /// - Parameter verifyChecksum: recompute the trailer hash (reads the whole file; about 0.1 s for 50 MB). The hash runs over a separate
    ///   streamed read, so no mapped page of the database is touched by it and none stays resident afterwards.
    public convenience init(contentsOf url: URL, verifyChecksum: Bool = true) throws {
        // Mapped, so a large file is paged in on demand instead of copied; lookups read the mapping in place and nothing is copied to the heap.
        try self.init(data: try Data(contentsOf: url, options: .alwaysMapped), verifyChecksum: false)
        if verifyChecksum { try verifyFile(url) }
    }

    /// Hashes the file in 1 MiB reads and compares with the trailer (`checksumMismatch` when they differ).
    func verifyFile(_ url: URL) throws {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw GeoError.truncated }
        defer { try? handle.close() }
        var hasher = SHA256()
        var remaining = byteCount - GeoFormat.trailerSize
        while remaining > 0 {
            let chunk = try autoreleasepool { try handle.read(upToCount: Swift.min(remaining, 1 << 20)) }
            guard let chunk, !chunk.isEmpty else { throw GeoError.truncated }
            hasher.update(data: chunk)
            remaining -= chunk.count
        }
        guard Data(hasher.finalize()) == Data(data.suffix(GeoFormat.trailerSize)) else { throw GeoError.checksumMismatch }
    }

    public init(data: Data, verifyChecksum: Bool = true) throws {
        // Indices must start at zero. A whole buffer (a mapped file, usually 50 MB) already does; copying it would put it on the heap.
        let data = data.startIndex == 0 ? data : Data(data)
        guard data.count >= GeoFormat.headerSize + GeoFormat.trailerSize else { throw GeoError.notADatabase }
        guard Array(data.prefix(8)) == GeoFormat.magic else { throw GeoError.notADatabase }
        guard let version = data.geoU32(8) else { throw GeoError.truncated }
        guard version == GeoFormat.version else { throw GeoError.unsupportedVersion(version) }
        guard data.geoU32(12) == UInt32(GeoFormat.headerSize) else { throw GeoError.corrupt("header size") }
        guard let datasetSeconds = data.geoU64(16), let builtSeconds = data.geoU64(24) else { throw GeoError.truncated }
        let bodyEnd = data.count - GeoFormat.trailerSize
        var found: [(offset: Int, length: Int)] = []
        var cursor = GeoFormat.headerSize
        for index in 0..<GeoFormat.sectionCount {
            guard let offset = data.geoU64(32 + index * 16), let length = data.geoU64(40 + index * 16),
                offset <= UInt64(bodyEnd), length <= UInt64(bodyEnd), Int(offset) == cursor, Int(offset) + Int(length) <= bodyEnd
            else { throw GeoError.corrupt("section \(index)") }
            found.append((Int(offset), Int(length)))
            cursor = Int(offset) + Int(length)
        }
        guard cursor == bodyEnd else { throw GeoError.corrupt("trailing bytes") }
        func count(_ i: Int) throws -> Int {
            guard let value = data.geoU32(176 + i * 4), value <= 100_000_000 else { throw GeoError.corrupt("count") }
            return Int(value)
        }
        let countries = try count(0)
        let regions = try count(1)
        let places = try count(2)
        let v4 = try count(3)
        let v6 = try count(4)
        let blocks4 = try count(5)
        let blocks6 = try count(6)
        let block = GeoFormat.blockEntries
        guard found[GeoFormat.Section.countries.rawValue].length == countries * GeoFormat.countrySize,
            found[GeoFormat.Section.regions.rawValue].length == regions * GeoFormat.regionSize,
            found[GeoFormat.Section.places.rawValue].length == places * GeoFormat.placeSize,
            blocks4 == (v4 + block - 1) / block, blocks6 == (v6 + block - 1) / block,
            found[GeoFormat.Section.v4Index.rawValue].length == blocks4 * GeoFormat.v4IndexEntry,
            found[GeoFormat.Section.v6Index.rawValue].length == blocks6 * GeoFormat.v6IndexEntry,
            countries <= 0xFFFF, regions < 0xFFFF
        else { throw GeoError.corrupt("section sizes") }
        let trailer = data.suffix(GeoFormat.trailerSize)
        contentSHA256 = trailer.map { String(format: "%02x", $0) }.joined()
        if verifyChecksum {
            guard Data(SHA256.hash(data: data.prefix(bodyEnd))) == Data(trailer) else { throw GeoError.checksumMismatch }
        }
        let metaRange = found[GeoFormat.Section.meta.rawValue]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard metaRange.length > 0, metaRange.length <= 65_536,
            let meta = try? decoder.decode(GeoMetadata.self, from: data.subdata(in: metaRange.offset..<(metaRange.offset + metaRange.length)))
        else { throw GeoError.corrupt("metadata") }
        self.metadata = meta
        self.data = data
        self.sections = found
        self.countryCount = countries
        self.regionCount = regions
        self.placeCount = places
        self.ipv4Ranges = v4
        self.ipv6Ranges = v6
        self.v4Blocks = blocks4
        self.v6Blocks = blocks6
        self.byteCount = data.count
        self.datasetDate = Date(timeIntervalSince1970: TimeInterval(Int64(bitPattern: datasetSeconds)))
        _ = builtSeconds
    }

    // MARK: Lookup

    /// Location of a textual IPv4 or IPv6 address (IPv4-mapped IPv6 addresses count as IPv4). nil when the address is
    /// invalid, has no entry, or the source marks it unknown.
    public func lookup(_ address: String) -> GeoLocation? {
        guard let parsed = GeoAddress.parse(address) else { return nil }
        switch parsed {
        case .v4(let value): return lookup(ipv4: value)
        case .v6(let high): return lookup(ipv6High: high)
        }
    }

    public func lookup(ipv4 key: UInt32) -> GeoLocation? {
        guard
            let place = findPlace(
                index: .v4Index, data: .v4Data, blocks: v4Blocks, total: ipv4Ranges, indexEntry: GeoFormat.v4IndexEntry, key: UInt64(key),
                max: UInt64(UInt32.max))
        else { return nil }
        return location(place: place)
    }

    /// `high` is the first 64 bits of the address.
    public func lookup(ipv6High key: UInt64) -> GeoLocation? {
        guard
            let place = findPlace(
                index: .v6Index, data: .v6Data, blocks: v6Blocks, total: ipv6Ranges, indexEntry: GeoFormat.v6IndexEntry, key: key, max: UInt64.max)
        else { return nil }
        return location(place: place)
    }

    /// Returns the place reference of the range holding `key` (0 = none), or nil when the data is unreadable.
    private func findPlace(index: GeoFormat.Section, data section: GeoFormat.Section, blocks: Int, total: Int, indexEntry: Int, key: UInt64, max: UInt64)
        -> Int?
    {
        guard blocks > 0 else { return nil }
        let indexRange = sections[index.rawValue]
        let dataRange = sections[section.rawValue]
        func firstStart(_ block: Int) -> UInt64? {
            indexEntry == 8 ? data.geoU32(indexRange.offset + block * 8).map(UInt64.init) : data.geoU64(indexRange.offset + block * 16)
        }
        func dataOffset(_ block: Int) -> Int? { data.geoU32(indexRange.offset + block * indexEntry + (indexEntry == 8 ? 4 : 8)).map(Int.init) }
        // Last block whose first start is <= key.
        var low = 0
        var high = blocks - 1
        guard let first = firstStart(0), first <= key else { return nil }
        while low < high {
            let mid = (low + high + 1) / 2
            guard let start = firstStart(mid) else { return nil }
            if start <= key { low = mid } else { high = mid - 1 }
        }
        guard let blockStart = firstStart(low), let begin = dataOffset(low) else { return nil }
        let end = low + 1 < blocks ? (dataOffset(low + 1) ?? dataRange.length) : dataRange.length
        guard begin <= end, end <= dataRange.length else { return nil }
        let entries = Swift.min(GeoFormat.blockEntries, total - low * GeoFormat.blockEntries)
        var reader = GeoVarintReader(data: data, position: dataRange.offset + begin, end: dataRange.offset + end)
        guard var place = reader.next() else { return nil }
        var current = blockStart
        var seen = 1
        while seen < entries {
            guard let delta = reader.next(), let next = reader.next(), delta > 0, current <= max - delta else { return nil }
            let start = current + delta
            if start > key { break }
            current = start
            place = next
            seen += 1
        }
        return Int(clamping: place)
    }

    private func location(place reference: Int) -> GeoLocation? {
        guard reference > 0 else { return nil }
        return place(at: reference - 1)
    }

    private enum Decoded { case location(GeoLocation), unknown, damaged }

    /// The place with this index, or nil when it is unknown ("ZZ") or damaged.
    func place(at index: Int) -> GeoLocation? {
        if case .location(let value) = decode(place: index) { return value }
        return nil
    }

    private func decode(place index: Int) -> Decoded {
        guard index >= 0, index < placeCount else { return .damaged }
        let base = sections[GeoFormat.Section.places.rawValue].offset + index * GeoFormat.placeSize
        guard let country = data.geoU16(base), let region = data.geoU16(base + 2), let city = data.geoU32(base + 4),
            let latitude = data.geoU32(base + 8), let longitude = data.geoU32(base + 12), Int(country) < countryCount
        else { return .damaged }
        let countryBase = sections[GeoFormat.Section.countries.rawValue].offset + Int(country) * GeoFormat.countrySize
        guard let code = ascii(at: countryBase, count: 2), let continent = ascii(at: countryBase + 2, count: 2) else { return .damaged }
        var regionName: String?
        if region != GeoFormat.noRegion {
            guard Int(region) < regionCount,
                let offset = data.geoU32(sections[GeoFormat.Section.regions.rawValue].offset + Int(region) * GeoFormat.regionSize + 4),
                let name = string(at: offset)
            else { return .damaged }
            regionName = name
        }
        var cityName: String?
        if city != GeoFormat.noString {
            guard let name = string(at: city) else { return .damaged }
            cityName = name
        }
        if code == "ZZ" { return .unknown }
        let lat = Int32(bitPattern: latitude)
        let lon = Int32(bitPattern: longitude)
        let hasCoordinates = lat != GeoFormat.noCoordinate && lon != GeoFormat.noCoordinate
        return .location(
            GeoLocation(
                countryCode: code, continentCode: continent, region: regionName, city: cityName,
                latitude: hasCoordinates ? Double(lat) / 1_000_000 : nil, longitude: hasCoordinates ? Double(lon) / 1_000_000 : nil))
    }

    private func ascii(at offset: Int, count: Int) -> String? {
        guard offset >= 0, offset + count <= data.count else { return nil }
        let bytes = data[(data.startIndex + offset)..<(data.startIndex + offset + count)]
        guard bytes.allSatisfy({ (65...90).contains($0) }) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func string(at offset: UInt32) -> String? {
        let range = sections[GeoFormat.Section.strings.rawValue]
        let start = Int(offset)
        guard start < range.length else { return nil }
        let length = Int(data[data.startIndex + range.offset + start])
        guard start + 1 + length <= range.length else { return nil }
        let begin = data.startIndex + range.offset + start + 1
        return String(decoding: data[begin..<(begin + length)], as: UTF8.self)
    }

    // MARK: Deep validation

    public struct ValidationReport: Equatable, Sendable {
        public var ipv4Ranges: Int, ipv6Ranges: Int, places: Int
        public var locatedPlaces: Int
    }

    /// Walks every place and every range entry. Run it on a file that is about to be installed, not on every start.
    @discardableResult
    public func validateDeeply() throws -> ValidationReport {
        var located = 0
        for index in 0..<placeCount {
            switch decode(place: index) {
            case .location: located += 1
            case .unknown: break
            case .damaged: throw GeoError.corrupt("place \(index)")
            }
        }
        try validateRanges(index: .v4Index, data: .v4Data, blocks: v4Blocks, total: ipv4Ranges, indexEntry: GeoFormat.v4IndexEntry, max: UInt64(UInt32.max))
        try validateRanges(index: .v6Index, data: .v6Data, blocks: v6Blocks, total: ipv6Ranges, indexEntry: GeoFormat.v6IndexEntry, max: UInt64.max)
        return ValidationReport(ipv4Ranges: ipv4Ranges, ipv6Ranges: ipv6Ranges, places: placeCount, locatedPlaces: located)
    }
    private func validateRanges(index: GeoFormat.Section, data section: GeoFormat.Section, blocks: Int, total: Int, indexEntry: Int, max: UInt64) throws {
        let indexRange = sections[index.rawValue]
        let dataRange = sections[section.rawValue]
        var previousBlockStart: UInt64?
        for block in 0..<blocks {
            guard let start = indexEntry == 8 ? data.geoU32(indexRange.offset + block * 8).map(UInt64.init) : data.geoU64(indexRange.offset + block * 16),
                let begin = data.geoU32(indexRange.offset + block * indexEntry + (indexEntry == 8 ? 4 : 8)).map(Int.init)
            else { throw GeoError.corrupt("index") }
            if block == 0 { guard start == 0 else { throw GeoError.corrupt("first range does not start at 0") } }
            if let previous = previousBlockStart { guard start > previous else { throw GeoError.corrupt("index order") } }
            previousBlockStart = start
            let end =
                block + 1 < blocks
                ? (data.geoU32(indexRange.offset + (block + 1) * indexEntry + (indexEntry == 8 ? 4 : 8)).map(Int.init) ?? -1) : dataRange.length
            guard begin <= end, end <= dataRange.length else { throw GeoError.corrupt("block bounds") }
            var reader = GeoVarintReader(data: data, position: dataRange.offset + begin, end: dataRange.offset + end)
            guard let first = reader.next(), first <= UInt64(placeCount) else { throw GeoError.corrupt("place reference") }
            var current = start
            for _ in 1..<Swift.min(GeoFormat.blockEntries, total - block * GeoFormat.blockEntries) {
                guard let delta = reader.next(), let place = reader.next(), delta > 0, current <= max - delta, place <= UInt64(placeCount) else {
                    throw GeoError.corrupt("range entry")
                }
                current += delta
            }
            if reader.position != reader.end { throw GeoError.corrupt("block length") }
            if block + 1 < blocks {
                guard
                    let next = indexEntry == 8
                        ? data.geoU32(indexRange.offset + (block + 1) * 8).map(UInt64.init) : data.geoU64(indexRange.offset + (block + 1) * 16), next > current
                else { throw GeoError.corrupt("block order") }
            }
        }
    }
}

/// Textual IP parsing for lookups.
enum GeoAddress {
    case v4(UInt32), v6(UInt64)
    static func parse(_ text: String) -> GeoAddress? {
        guard !text.isEmpty, text.utf8.count <= 64 else { return nil }
        var v4 = in_addr()
        var v6 = in6_addr()
        if text.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 { return .v4(UInt32(bigEndian: v4.s_addr)) }
        if text.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 {
            let bytes = withUnsafeBytes(of: &v6) { Array($0) }
            if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff {
                return .v4(UInt32(bytes[12]) << 24 | UInt32(bytes[13]) << 16 | UInt32(bytes[14]) << 8 | UInt32(bytes[15]))
            }
            var high: UInt64 = 0
            for i in 0..<8 { high = high << 8 | UInt64(bytes[i]) }
            return .v6(high)
        }
        return nil
    }
}
