import Foundation
import CryptoKit
import Darwin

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

/// Turns the DB-IP "IP to City Lite" CSV (`start,end,continent,country,region,city,latitude,longitude`, no header) into the
/// compact file. Feed it bytes in any chunking, then `finish`. The CSV may use quoted fields with doubled quotes.
public final class GeoDatabaseBuilder {
    private struct PlaceKey: Hashable {
        var country: UInt16
        var region: UInt16
        var city: UInt32
        var latitude: Int32
        var longitude: Int32
    }
    private var line: [UInt8] = []
    private var lineNumber = 0
    private var v4 = GeoRangeEncoder<UInt32>(truncating: false)
    private var v6 = GeoRangeEncoder<UInt64>(truncating: true)
    private var sawV6 = false
    private var countryIndex: [UInt32: UInt16] = [:]
    private var countries: [(code: [UInt8], continent: [UInt8])] = []
    private var regionIndex: [UInt64: UInt16] = [:]
    private var regions: [(country: UInt16, name: UInt32)] = []
    private var strings: [UInt8] = []
    private var stringIndex: [String: UInt32] = [:]
    private var placeIndex: [PlaceKey: UInt32] = [:]
    private var places: [PlaceKey] = []
    private let metadata: GeoMetadata
    private var finished = false
    /// Largest accepted line; DB-IP's are under 200 bytes.
    private static let maximumLine = 4096

    /// `metadata` carries the source facts; the range and place counts are filled in by `finish`.
    public init(metadata: GeoMetadata) { self.metadata = metadata }

    public func append(_ chunk: Data) throws { try chunk.withUnsafeBytes { try append($0) } }

    public func append(_ chunk: UnsafeRawBufferPointer) throws {
        precondition(!finished, "builder already finished")
        for byte in chunk {
            if byte == 10 {
                try consume()
                line.removeAll(keepingCapacity: true)
            } else {
                line.append(byte)
                if line.count > Self.maximumLine { throw GeoError.invalidInput("line \(lineNumber + 1) is too long") }
            }
        }
    }

    // MARK: Row handling

    private func consume() throws {
        lineNumber += 1
        if line.last == 13 { line.removeLast() }
        if line.isEmpty { return }
        let fields = try Self.split(line, lineNumber)
        guard fields.count == 8 else { throw GeoError.invalidInput("line \(lineNumber): expected 8 fields") }
        guard let start = GeoAddress.parseBytes(fields[0]), let end = GeoAddress.parseBytes(fields[1]) else {
            throw GeoError.invalidInput("line \(lineNumber): bad address")
        }
        let place = try placeReference(continent: fields[2], country: fields[3], region: fields[4], city: fields[5], latitude: fields[6], longitude: fields[7])
        switch (start, end) {
        case (.v4(let s), .v4(let e)):
            guard !sawV6 else { throw GeoError.unsorted(line: lineNumber) }
            try v4.add(start: s, end: e, place: place, line: lineNumber)
        case (.v6(let s), .v6(let e)):
            if !sawV6 {
                v4.finish()
                sawV6 = true
            }
            try v6.add(start: s.high, end: e.high, place: place, line: lineNumber)
        default: throw GeoError.invalidInput("line \(lineNumber): mixed address families")
        }
    }

    private func intern(_ text: String) -> UInt32 {
        if let known = stringIndex[text] { return known }
        var bytes = Array(text.utf8)
        if bytes.count > 255 {
            bytes = Array(bytes.prefix(255))
            while let last = bytes.last, last & 0xC0 == 0x80 { bytes.removeLast() }  // never cut a UTF-8 sequence
            if let last = bytes.last, last >= 0xC0 { bytes.removeLast() }
        }
        let offset = UInt32(strings.count)
        strings.append(UInt8(bytes.count))
        strings.append(contentsOf: bytes)
        stringIndex[text] = offset
        return offset
    }

    private func placeReference(
        continent: ArraySlice<UInt8>, country: ArraySlice<UInt8>, region: ArraySlice<UInt8>, city: ArraySlice<UInt8>, latitude: ArraySlice<UInt8>,
        longitude: ArraySlice<UInt8>
    ) throws -> UInt32 {
        guard country.count == 2, continent.count == 2, country.allSatisfy({ (65...90).contains($0) }), continent.allSatisfy({ (65...90).contains($0) }) else {
            throw GeoError.invalidInput("line \(lineNumber): bad country or continent code")
        }
        let countryKey =
            UInt32(country[country.startIndex]) << 24 | UInt32(country[country.startIndex + 1]) << 16 | UInt32(continent[continent.startIndex]) << 8
            | UInt32(continent[continent.startIndex + 1])
        let countryID: UInt16
        if let known = countryIndex[countryKey] {
            countryID = known
        } else {
            guard countries.count < 0xFFFE else { throw GeoError.tooLarge }
            countryID = UInt16(countries.count)
            countryIndex[countryKey] = countryID
            countries.append((Array(country), Array(continent)))
        }
        var regionID = GeoFormat.noRegion
        if !region.isEmpty {
            let name = String(decoding: region, as: UTF8.self)
            let nameOffset = intern(name)
            let key = UInt64(countryID) << 32 | UInt64(nameOffset)
            if let known = regionIndex[key] {
                regionID = known
            } else {
                guard regions.count < 0xFFFE else { throw GeoError.tooLarge }
                regionID = UInt16(regions.count)
                regionIndex[key] = regionID
                regions.append((countryID, nameOffset))
            }
        }
        let cityOffset = city.isEmpty ? GeoFormat.noString : intern(String(decoding: city, as: UTF8.self))
        guard let lat = Self.parseCoordinate(latitude, limit: 90), let lon = Self.parseCoordinate(longitude, limit: 180) else {
            throw GeoError.invalidInput("line \(lineNumber): bad coordinates")
        }
        // The source writes 0,0 for "no coordinates" (unknown ranges); a real (0,0) is open sea.
        let none = lat == 0 && lon == 0
        let key = PlaceKey(
            country: countryID, region: regionID, city: cityOffset, latitude: none ? GeoFormat.noCoordinate : lat,
            longitude: none ? GeoFormat.noCoordinate : lon)
        if let known = placeIndex[key] { return known + 1 }
        guard places.count < 0x00FF_FFFF else { throw GeoError.tooLarge }
        let id = UInt32(places.count)
        placeIndex[key] = id
        places.append(key)
        return id + 1
    }

    /// Decimal degrees to micro-degrees, rounded; rejects non-numbers and out-of-range values.
    static func parseCoordinate(_ text: ArraySlice<UInt8>, limit: Int32) -> Int32? {
        var index = text.startIndex
        guard index < text.endIndex else { return nil }
        var negative = false
        if text[index] == 45 {
            negative = true
            index += 1
        } else if text[index] == 43 {
            index += 1
        }
        var whole: Int64 = 0
        var digits = 0
        while index < text.endIndex, (48...57).contains(text[index]) {
            whole = whole * 10 + Int64(text[index] - 48)
            index += 1
            digits += 1
            if whole > 1000 { return nil }
        }
        var fraction: Int64 = 0
        var scale = 0
        if index < text.endIndex, text[index] == 46 {
            index += 1
            var roundUp = false
            while index < text.endIndex, (48...57).contains(text[index]) {
                if scale < 6 {
                    fraction = fraction * 10 + Int64(text[index] - 48)
                    scale += 1
                } else if scale == 6 {
                    roundUp = text[index] >= 53
                    scale += 1
                }
                index += 1
                digits += 1
            }
            if roundUp { fraction += 1 }
            while scale < 6 {
                fraction *= 10
                scale += 1
            }
        }
        guard index == text.endIndex, digits > 0 else { return nil }
        let micro = whole * 1_000_000 + fraction
        guard micro <= Int64(limit) * 1_000_000 else { return nil }
        return Int32(negative ? -micro : micro)
    }

    /// CSV record to fields. Handles quoted fields and `""` inside them.
    static func split(_ line: [UInt8], _ number: Int) throws -> [ArraySlice<UInt8>] {
        var fields: [ArraySlice<UInt8>] = []
        var current: [UInt8] = []
        var quoted = false
        var fieldStarted = false
        var i = 0
        while i < line.count {
            let byte = line[i]
            if quoted {
                if byte == 34 {
                    if i + 1 < line.count, line[i + 1] == 34 {
                        current.append(34)
                        i += 1
                    } else {
                        quoted = false
                    }
                } else {
                    current.append(byte)
                }
            } else if byte == 34, !fieldStarted || current.isEmpty {
                quoted = true
                fieldStarted = true
            } else if byte == 44 {
                fields.append(current[...])
                current = []
                fieldStarted = false
            } else {
                current.append(byte)
                fieldStarted = true
            }
            i += 1
        }
        guard !quoted else { throw GeoError.invalidInput("line \(number): unterminated quote") }
        fields.append(current[...])
        return fields
    }

    // MARK: Output

    /// Finishes the encoders and returns the complete file.
    public func finish() throws -> (file: Data, metadata: GeoMetadata) {
        let (header, sections, meta) = try layout()
        var out = header
        out.reserveCapacity(header.count + sections.reduce(0) { $0 + $1.count } + GeoFormat.trailerSize)
        for section in sections { out += section }
        out += SHA256.hash(data: out)
        return (Data(out), meta)
    }

    /// Finishes the encoders and writes the complete file to `url` (temporary file in the same folder, then a rename), hashing as it goes.
    /// The result is the same file `finish()` returns, but the 50 MB file is never assembled in memory, neither as one array nor as a
    /// `Data` copy of it: the monthly update runs inside the daemon, and those two copies were about 100 MB of its peak.
    public func finish(writingTo url: URL) throws -> GeoMetadata {
        let (header, sections, meta) = try layout()
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else { throw GeoError.downloadFailed("output file could not be created") }
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            var hasher = SHA256()
            func put(_ bytes: [UInt8]) throws {
                try bytes.withUnsafeBytes { raw in
                    var offset = 0
                    while offset < raw.count {
                        let piece = UnsafeRawBufferPointer(rebasing: raw[offset..<Swift.min(raw.count, offset + (1 << 22))])
                        hasher.update(bufferPointer: piece)
                        try handle.write(
                            contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: piece.baseAddress!), count: piece.count, deallocator: .none))
                        offset += piece.count
                    }
                }
            }
            try put(header)
            for section in sections { try put(section) }
            try handle.write(contentsOf: Data(hasher.finalize()))
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        guard rename(temporary.path, url.path) == 0 else {
            try? FileManager.default.removeItem(at: temporary)
            throw GeoError.downloadFailed("output file could not be moved into place")
        }
        return meta
    }

    /// Everything but the trailer: the header and the nine sections, in file order.
    private func layout() throws -> (header: [UInt8], sections: [[UInt8]], metadata: GeoMetadata) {
        precondition(!finished, "builder already finished")
        finished = true
        if !line.isEmpty {
            try consume()
            line.removeAll()
        }
        guard lineNumber > 0 else { throw GeoError.invalidInput("no rows") }
        if !sawV6 { v4.finish() }
        v6.finish()
        var meta = metadata
        meta.ipv4Ranges = v4.entries
        meta.ipv6Ranges = v6.entries
        meta.places = places.count
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let metaBytes = Array(try encoder.encode(meta))

        var countryBytes: [UInt8] = []
        for c in countries {
            countryBytes += c.code
            countryBytes += c.continent
        }
        var regionBytes: [UInt8] = []
        for r in regions {
            regionBytes.geoAppend(r.country)
            regionBytes.geoAppend(UInt16(0))
            regionBytes.geoAppend(r.name)
        }
        var placeBytes: [UInt8] = []
        placeBytes.reserveCapacity(places.count * GeoFormat.placeSize)
        for p in places {
            placeBytes.geoAppend(p.country)
            placeBytes.geoAppend(p.region)
            placeBytes.geoAppend(p.city)
            placeBytes.geoAppend(p.latitude)
            placeBytes.geoAppend(p.longitude)
        }
        var v4Index: [UInt8] = []
        var v6Index: [UInt8] = []
        for entry in v4.index {
            v4Index.geoAppend(entry.start)
            v4Index.geoAppend(entry.offset)
        }
        for entry in v6.index {
            v6Index.geoAppend(entry.start)
            v6Index.geoAppend(entry.offset)
            v6Index.geoAppend(UInt32(0))
        }

        let sections: [[UInt8]] = [metaBytes, countryBytes, regionBytes, strings, placeBytes, v4Index, v4.data, v6Index, v6.data]
        var out: [UInt8] = []
        out.reserveCapacity(GeoFormat.headerSize)
        out += GeoFormat.magic
        out.geoAppend(GeoFormat.version)
        out.geoAppend(UInt32(GeoFormat.headerSize))
        out.geoAppend(Int64(Self.firstOfMonth(meta.datasetMonth)))
        out.geoAppend(Int64(meta.builtAt.timeIntervalSince1970))
        var offset = UInt64(GeoFormat.headerSize)
        for section in sections {
            out.geoAppend(offset)
            out.geoAppend(UInt64(section.count))
            offset += UInt64(section.count)
        }
        for value in [countries.count, regions.count, places.count, v4.entries, v6.entries, v4.index.count, v6.index.count, 0] { out.geoAppend(UInt32(value)) }
        precondition(out.count == GeoFormat.headerSize)
        return (out, sections, meta)
    }

    static func firstOfMonth(_ month: String) -> Int64 {
        let parts = month.split(separator: "-")
        guard parts.count == 2, let year = Int(parts[0]), let m = Int(parts[1]) else { return 0 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return Int64(calendar.date(from: DateComponents(year: year, month: m, day: 1))?.timeIntervalSince1970 ?? 0)
    }
}

extension GeoAddress {
    struct V6 { var high: UInt64 }
    enum Wide { case v4(UInt32), v6(V6) }
    /// Address field of the CSV; IPv6 keeps only the high 64 bits.
    static func parseBytes(_ field: ArraySlice<UInt8>) -> Wide? {
        guard !field.isEmpty, field.count <= 45 else { return nil }
        var c = Array(field.map { CChar(bitPattern: $0) })
        c.append(0)
        var v4 = in_addr()
        var v6 = in6_addr()
        if c.withUnsafeBufferPointer({ inet_pton(AF_INET, $0.baseAddress, &v4) }) == 1 { return .v4(UInt32(bigEndian: v4.s_addr)) }
        if c.withUnsafeBufferPointer({ inet_pton(AF_INET6, $0.baseAddress, &v6) }) == 1 {
            let bytes = withUnsafeBytes(of: &v6) { Array($0) }
            var high: UInt64 = 0
            for i in 0..<8 { high = high << 8 | UInt64(bytes[i]) }
            return .v6(V6(high: high))
        }
        return nil
    }
}
