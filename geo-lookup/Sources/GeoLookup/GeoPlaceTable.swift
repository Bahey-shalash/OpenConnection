import Foundation

/// The country, region, string and place tables of a database under construction. Each place is stored once however many ranges use it,
/// and every table hands out the same index for the same value. It knows the table limits and the rules for a row's codes and
/// coordinates, and nothing about the CSV text or the file layout.
struct GeoPlaceTable {
    /// One distinct place: indices into the other tables and micro-degree coordinates.
    struct Place: Hashable {
        var country: UInt16
        var region: UInt16
        var city: UInt32
        var latitude: Int32
        var longitude: Int32
    }
    private(set) var countries: [(code: [UInt8], continent: [UInt8])] = []
    private(set) var regions: [(country: UInt16, name: UInt32)] = []
    /// Length-prefixed (u8) UTF-8 strings, back to back; a string's index is its offset here.
    private(set) var strings: [UInt8] = []
    private(set) var places: [Place] = []
    private var countryIndex: [UInt32: UInt16] = [:]
    private var regionIndex: [UInt64: UInt16] = [:]
    private var stringIndex: [String: UInt32] = [:]
    private var placeIndex: [Place: UInt32] = [:]
    private static let maximumStringBytes = 255
    private static let maximumCountries = 0xFFFE
    private static let maximumRegions = 0xFFFE
    private static let maximumPlaces = 0x00FF_FFFF
    /// A string's offset is a u32, and the highest one stands for "no string".
    private let maximumStringTableBytes: Int

    /// - Parameter maximumStringTableBytes: lower than the format allows only in a test.
    init(maximumStringTableBytes: Int = Int(GeoFormat.noString)) { self.maximumStringTableBytes = maximumStringTableBytes }

    /// The place reference of a row: 0 is never returned, so a range's reference is the place index + 1.
    mutating func reference(for row: DBIPRow) throws -> UInt32 {
        let country = try countryID(for: row)
        let region = try regionID(row.region, country: country)
        let city = row.city.isEmpty ? GeoFormat.noString : try intern(String(decoding: row.city, as: UTF8.self))
        guard let coordinates = row.coordinates else { throw GeoError.invalidInput("line \(row.line): bad coordinates") }
        // The source writes 0,0 for "no coordinates" (unknown ranges); a real (0,0) is open sea.
        let none = coordinates.latitude == 0 && coordinates.longitude == 0
        let place = Place(
            country: country, region: region, city: city, latitude: none ? GeoFormat.noCoordinate : coordinates.latitude,
            longitude: none ? GeoFormat.noCoordinate : coordinates.longitude)
        if let known = placeIndex[place] { return known + 1 }
        guard places.count < Self.maximumPlaces else { throw GeoError.tooLarge }
        let id = UInt32(places.count)
        placeIndex[place] = id
        places.append(place)
        return id + 1
    }

    private mutating func countryID(for row: DBIPRow) throws -> UInt16 {
        let country = row.country
        let continent = row.continent
        guard country.count == 2, continent.count == 2, country.allSatisfy({ (65...90).contains($0) }), continent.allSatisfy({ (65...90).contains($0) }) else {
            throw GeoError.invalidInput("line \(row.line): bad country or continent code")
        }
        let key =
            UInt32(country[country.startIndex]) << 24 | UInt32(country[country.startIndex + 1]) << 16 | UInt32(continent[continent.startIndex]) << 8
            | UInt32(continent[continent.startIndex + 1])
        if let known = countryIndex[key] { return known }
        guard countries.count < Self.maximumCountries else { throw GeoError.tooLarge }
        let id = UInt16(countries.count)
        countryIndex[key] = id
        countries.append((Array(country), Array(continent)))
        return id
    }

    private mutating func regionID(_ name: ArraySlice<UInt8>, country: UInt16) throws -> UInt16 {
        if name.isEmpty { return GeoFormat.noRegion }
        let nameOffset = try intern(String(decoding: name, as: UTF8.self))
        let key = UInt64(country) << 32 | UInt64(nameOffset)
        if let known = regionIndex[key] { return known }
        guard regions.count < Self.maximumRegions else { throw GeoError.tooLarge }
        let id = UInt16(regions.count)
        regionIndex[key] = id
        regions.append((country, nameOffset))
        return id
    }

    private mutating func intern(_ text: String) throws -> UInt32 {
        if let known = stringIndex[text] { return known }
        var bytes = Array(text.utf8)
        if bytes.count > Self.maximumStringBytes {
            bytes = Array(bytes.prefix(Self.maximumStringBytes))
            while let last = bytes.last, last & 0xC0 == 0x80 { bytes.removeLast() }  // never cut a UTF-8 sequence
            if let last = bytes.last, last >= 0xC0 { bytes.removeLast() }
        }
        guard strings.count + 1 + bytes.count <= maximumStringTableBytes else { throw GeoError.tooLarge }
        let offset = UInt32(strings.count)
        strings.append(UInt8(bytes.count))
        strings.append(contentsOf: bytes)
        stringIndex[text] = offset
        return offset
    }
}
