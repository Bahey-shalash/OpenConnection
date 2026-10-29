import CryptoKit
import FileSystemPort
import Foundation

/// Serializes finished encoders and place tables as an `.ocgeo` file: the metadata JSON, the nine sections, the `GeoHeader` in front and
/// the SHA-256 trailer behind. It knows the file layout and nothing about the CSV the data came from.
struct OCGeoWriter {
    let places: GeoPlaceTable
    let ipv4: GeoRangeEncoder<UInt32>
    let ipv6: GeoRangeEncoder<UInt64>
    /// The source facts; the range and place counts are filled in when the file is laid out.
    let metadata: GeoMetadata
    /// Largest piece hashed and written at once when streaming to a file.
    private static let writeBlock = 1 << 22

    /// Everything but the trailer: the header and the nine sections in file order, and the metadata with its counts filled in.
    private func layout() throws -> (header: [UInt8], sections: [[UInt8]], metadata: GeoMetadata) {
        var meta = metadata
        meta.ipv4Ranges = ipv4.entries
        meta.ipv6Ranges = ipv6.entries
        meta.places = places.places.count
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let sections = [Array(try encoder.encode(meta)), countryBytes(), regionBytes(), places.strings, placeBytes()] + rangeSections()
        let header = GeoHeader(
            datasetSeconds: Self.firstOfMonth(meta.datasetMonth), builtSeconds: Int64(meta.builtAt.timeIntervalSince1970),
            sectionLengths: sections.map(\.count),
            counts: GeoHeader.Counts(
                countries: places.countries.count, regions: places.regions.count, places: places.places.count, ipv4Ranges: ipv4.entries,
                ipv6Ranges: ipv6.entries, ipv4Blocks: ipv4.index.count, ipv6Blocks: ipv6.index.count))
        return (header.bytes(), sections, meta)
    }

    private func countryBytes() -> [UInt8] {
        var bytes: [UInt8] = []
        for country in places.countries {
            bytes += country.code
            bytes += country.continent
        }
        return bytes
    }

    private func regionBytes() -> [UInt8] {
        var bytes: [UInt8] = []
        for region in places.regions {
            bytes.geoAppend(region.country)
            bytes.geoAppend(UInt16(0))
            bytes.geoAppend(region.name)
        }
        return bytes
    }

    private func placeBytes() -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(places.places.count * GeoFormat.placeSize)
        for place in places.places {
            bytes.geoAppend(place.country)
            bytes.geoAppend(place.region)
            bytes.geoAppend(place.city)
            bytes.geoAppend(place.latitude)
            bytes.geoAppend(place.longitude)
        }
        return bytes
    }

    /// The four range sections: IPv4 index and data, then IPv6 index and data.
    private func rangeSections() -> [[UInt8]] {
        var v4Index: [UInt8] = []
        var v6Index: [UInt8] = []
        for entry in ipv4.index {
            v4Index.geoAppend(entry.start)
            v4Index.geoAppend(entry.offset)
        }
        for entry in ipv6.index {
            v6Index.geoAppend(entry.start)
            v6Index.geoAppend(entry.offset)
            v6Index.geoAppend(UInt32(0))
        }
        return [v4Index, ipv4.data, v6Index, ipv6.data]
    }

    /// The complete file in memory.
    func file() throws -> (file: Data, metadata: GeoMetadata) {
        let (header, sections, meta) = try layout()
        var out = header
        out.reserveCapacity(header.count + sections.reduce(0) { $0 + $1.count } + GeoFormat.trailerSize)
        for section in sections { out += section }
        out += SHA256.hash(data: out)
        return (Data(out), meta)
    }

    /// Writes the complete file to `url` through `FileSystem.replace` (a temporary file in the same folder, synced, then renamed), hashing as
    /// it goes. The result is the same file `file()` returns, but the 50 MB file is never assembled in memory, neither as one array nor as a
    /// `Data` copy of it: the monthly update runs inside the daemon, and those two copies were about 100 MB of its peak. The file has mode
    /// 0644 (the updater tightens it to 0600 when it installs it).
    func write(to url: URL, fileSystem: any FileSystem) throws -> GeoMetadata {
        let (header, sections, meta) = try layout()
        try fileSystem.replace(url, mode: 0o644, durable: true) { sink in
            var hasher = SHA256()
            func put(_ bytes: [UInt8]) throws {
                try bytes.withUnsafeBytes { raw in
                    var offset = 0
                    while offset < raw.count {
                        let piece = UnsafeRawBufferPointer(rebasing: raw[offset..<Swift.min(raw.count, offset + Self.writeBlock)])
                        hasher.update(bufferPointer: piece)
                        try sink.write(piece)
                        offset += piece.count
                    }
                }
            }
            try put(header)
            for section in sections { try put(section) }
            try sink.write(Data(hasher.finalize()))
        }
        return meta
    }

    /// Unix seconds of the first day of a "YYYY-MM" month in UTC; 0 for text that is not a month.
    static func firstOfMonth(_ month: String) -> Int64 {
        let parts = month.split(separator: "-")
        guard parts.count == 2, let year = Int(parts[0]), let m = Int(parts[1]) else { return 0 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return Int64(calendar.date(from: DateComponents(year: year, month: m, day: 1))?.timeIntervalSince1970 ?? 0)
    }
}
