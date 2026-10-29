import Foundation

/// The 208-byte header of an `.ocgeo` file (layout in `GeoFormat`), as one value that the reader parses and the writer serializes, so
/// the two cannot drift apart. The nine sections follow the header back to back, so only their lengths are stored; offsets are derived.
struct GeoHeader: Equatable {
    /// How many entries each table and index holds. The header stores them as u32 after the section table, then one reserved u32 (0).
    struct Counts: Equatable {
        var countries: Int
        var regions: Int
        var places: Int
        var ipv4Ranges: Int
        var ipv6Ranges: Int
        var ipv4Blocks: Int
        var ipv6Blocks: Int
    }
    /// First day of the dataset month, Unix seconds.
    var datasetSeconds: Int64
    /// Build time, Unix seconds.
    var builtSeconds: Int64
    /// Byte length of each section, in `GeoFormat.Section` order.
    var sectionLengths: [Int]
    var counts: Counts

    private static let sectionTableOffset = 32
    private static let sectionEntrySize = 16
    private static let countsOffset = 176
    private static let countSize = 4
    private static let maximumCount = 100_000_000

    init(datasetSeconds: Int64, builtSeconds: Int64, sectionLengths: [Int], counts: Counts) {
        precondition(sectionLengths.count == GeoFormat.sectionCount, "one length per section")
        self.datasetSeconds = datasetSeconds
        self.builtSeconds = builtSeconds
        self.sectionLengths = sectionLengths
        self.counts = counts
    }

    /// Byte offset of each section: the first starts after the header, every other right after the one before.
    var sectionOffsets: [Int] {
        var offset = GeoFormat.headerSize
        return sectionLengths.map { length in
            defer { offset += length }
            return offset
        }
    }

    /// Reads and checks the header of a whole file (its trailer included). Throws `notADatabase` for a wrong magic or a file that is too
    /// short, `unsupportedVersion`, `truncated` and `corrupt` for a header that contradicts the file's size or its own counts. The
    /// checksum and the metadata are the caller's to check.
    init(parsing data: Data) throws {
        guard data.count >= GeoFormat.headerSize + GeoFormat.trailerSize else { throw GeoError.notADatabase }
        guard Array(data.prefix(8)) == GeoFormat.magic else { throw GeoError.notADatabase }
        guard let version = data.geoU32(8) else { throw GeoError.truncated }
        guard version == GeoFormat.version else { throw GeoError.unsupportedVersion(version) }
        guard data.geoU32(12) == UInt32(GeoFormat.headerSize) else { throw GeoError.corrupt("header size") }
        guard let datasetSeconds = data.geoU64(16), let builtSeconds = data.geoU64(24) else { throw GeoError.truncated }
        let bodyEnd = data.count - GeoFormat.trailerSize
        var lengths: [Int] = []
        var cursor = GeoFormat.headerSize
        for index in 0..<GeoFormat.sectionCount {
            let entry = Self.sectionTableOffset + index * Self.sectionEntrySize
            guard let offset = data.geoU64(entry), let length = data.geoU64(entry + 8),
                offset <= UInt64(bodyEnd), length <= UInt64(bodyEnd), Int(offset) == cursor, Int(offset) + Int(length) <= bodyEnd
            else { throw GeoError.corrupt("section \(index)") }
            lengths.append(Int(length))
            cursor = Int(offset) + Int(length)
        }
        guard cursor == bodyEnd else { throw GeoError.corrupt("trailing bytes") }
        func count(_ index: Int) throws -> Int {
            guard let value = data.geoU32(Self.countsOffset + index * Self.countSize), value <= Self.maximumCount else { throw GeoError.corrupt("count") }
            return Int(value)
        }
        let counts = Counts(
            countries: try count(0), regions: try count(1), places: try count(2), ipv4Ranges: try count(3), ipv6Ranges: try count(4),
            ipv4Blocks: try count(5), ipv6Blocks: try count(6))
        try Self.checkSizes(lengths: lengths, counts: counts)
        self.init(datasetSeconds: Int64(bitPattern: datasetSeconds), builtSeconds: Int64(bitPattern: builtSeconds), sectionLengths: lengths, counts: counts)
    }

    /// The counts must agree with the section lengths and with each other.
    private static func checkSizes(lengths: [Int], counts: Counts) throws {
        let block = GeoFormat.blockEntries
        guard lengths[GeoFormat.Section.countries.rawValue] == counts.countries * GeoFormat.countrySize,
            lengths[GeoFormat.Section.regions.rawValue] == counts.regions * GeoFormat.regionSize,
            lengths[GeoFormat.Section.places.rawValue] == counts.places * GeoFormat.placeSize,
            counts.ipv4Blocks == (counts.ipv4Ranges + block - 1) / block, counts.ipv6Blocks == (counts.ipv6Ranges + block - 1) / block,
            lengths[GeoFormat.Section.v4Index.rawValue] == counts.ipv4Blocks * GeoFormat.v4IndexEntry,
            lengths[GeoFormat.Section.v6Index.rawValue] == counts.ipv6Blocks * GeoFormat.v6IndexEntry,
            counts.countries <= 0xFFFF, counts.regions < 0xFFFF
        else { throw GeoError.corrupt("section sizes") }
    }

    /// The `GeoFormat.headerSize` bytes of the header, as they are written at the start of the file.
    func bytes() -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(GeoFormat.headerSize)
        out += GeoFormat.magic
        out.geoAppend(GeoFormat.version)
        out.geoAppend(UInt32(GeoFormat.headerSize))
        out.geoAppend(datasetSeconds)
        out.geoAppend(builtSeconds)
        for (offset, length) in zip(sectionOffsets, sectionLengths) {
            out.geoAppend(UInt64(offset))
            out.geoAppend(UInt64(length))
        }
        for value in [
            counts.countries, counts.regions, counts.places, counts.ipv4Ranges, counts.ipv6Ranges, counts.ipv4Blocks, counts.ipv6Blocks, 0
        ] {
            out.geoAppend(UInt32(value))
        }
        precondition(out.count == GeoFormat.headerSize)
        return out
    }
}
