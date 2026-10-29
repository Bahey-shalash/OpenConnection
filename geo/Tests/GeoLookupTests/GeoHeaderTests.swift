import XCTest

@testable import GeoLookup

/// The header is one value that the writer serializes and the reader parses.
final class GeoHeaderTests: GeoTestCase {
    private func committed() throws -> Data { try GoldenFile.read("GeoDatabase", "small.ocgeo") }

    /// Parsing the committed file and serializing the result reproduces the file's first 208 bytes (the reserved count aside, which is 0).
    func testParsingTheCommittedFileAndSerializingItGivesTheSameBytes() throws {
        let data = try committed()
        let header = try GeoHeader(parsing: data)
        XCTAssertEqual(header.bytes(), Array(data.prefix(GeoFormat.headerSize)))
        XCTAssertEqual(header.datasetSeconds, 1_790_812_800)
        XCTAssertEqual(header.builtSeconds, 1_790_000_000)
        XCTAssertEqual(header.sectionOffsets.first, GeoFormat.headerSize)
        XCTAssertEqual(header.sectionOffsets.last.map { $0 + header.sectionLengths.last! } ?? 0, data.count - GeoFormat.trailerSize)
    }

    func testCountsAndSectionLengthsOfTheCommittedFileMatchTheDatabaseReadFromIt() throws {
        let data = try committed()
        let header = try GeoHeader(parsing: data)
        let database = try GeoDatabase(data: data)
        XCTAssertEqual(header.counts.countries, database.countryCount)
        XCTAssertEqual(header.counts.regions, database.regionCount)
        XCTAssertEqual(header.counts.places, database.placeCount)
        XCTAssertEqual(header.counts.ipv4Ranges, database.ipv4Ranges)
        XCTAssertEqual(header.counts.ipv6Ranges, database.ipv6Ranges)
    }

    func testAHeaderBuiltFromValuesRoundTripsThroughTheParser() throws {
        let counts = GeoHeader.Counts(countries: 1, regions: 0, places: 1, ipv4Ranges: 1, ipv6Ranges: 1, ipv4Blocks: 1, ipv6Blocks: 1)
        let lengths = [10, 4, 0, 5, 16, 8, 2, 16, 2]
        let header = GeoHeader(datasetSeconds: -5, builtSeconds: 7, sectionLengths: lengths, counts: counts)
        let body = Data(repeating: 0, count: lengths.reduce(0, +))
        let file = Data(header.bytes()) + body + Data(repeating: 0, count: GeoFormat.trailerSize)
        XCTAssertEqual(try GeoHeader(parsing: file), header)
    }

    func testTheParserNamesWhatIsWrong() throws {
        let good = try committed()
        func parse(_ edit: (inout Data) -> Void) -> GeoError? {
            var data = good
            edit(&data)
            do {
                _ = try GeoHeader(parsing: data)
                return nil
            } catch { return error as? GeoError }
        }
        XCTAssertEqual(parse { $0 = $0.prefix(100) }, .notADatabase)
        XCTAssertEqual(parse { $0[0] = 0x58 }, .notADatabase)
        XCTAssertEqual(parse { $0[8] = 2 }, .unsupportedVersion(2))
        XCTAssertEqual(parse { $0[12] = 0 }, .corrupt("header size"))
        XCTAssertEqual(parse { $0[32] ^= 1 }, .corrupt("section 0"))
        XCTAssertEqual(parse { $0.append(0) }, .corrupt("trailing bytes"))
        XCTAssertEqual(parse { $0[176] ^= 1 }, .corrupt("section sizes"))
        XCTAssertEqual(parse { $0[179] = 0xFF }, .corrupt("count"))
    }
}
