import Foundation
import SharedTestSupport
import Testing

@testable import GeoLookup

/// The header is one value that the writer serializes and the reader parses.
struct GeoHeaderTests {
    private func committed() throws -> Data { try GoldenFile.read("GeoDatabase", "small.ocgeo") }

    /// Parsing the committed file and serializing the result reproduces the file's first 208 bytes (the reserved count aside, which is 0).
    @Test("parsing the committed file and serializing it gives the same bytes")
    func parsingTheCommittedFileAndSerializingItGivesTheSameBytes() throws {
        let data = try committed()
        let header = try GeoHeader(parsing: data)
        #expect(header.bytes() == Array(data.prefix(GeoFormat.headerSize)))
        #expect(header.datasetSeconds == 1_790_812_800)
        #expect(header.builtSeconds == 1_790_000_000)
        #expect(header.sectionOffsets.first == GeoFormat.headerSize)
        #expect(header.sectionOffsets.last.map { $0 + header.sectionLengths.last! } ?? 0 == data.count - GeoFormat.trailerSize)
    }

    @Test("counts and section lengths of the committed file match the database read from it")
    func countsAndSectionLengthsOfTheCommittedFileMatchTheDatabaseReadFromIt() throws {
        let data = try committed()
        let header = try GeoHeader(parsing: data)
        let database = try GeoDatabase(data: data)
        #expect(header.counts.countries == database.countryCount)
        #expect(header.counts.regions == database.regionCount)
        #expect(header.counts.places == database.placeCount)
        #expect(header.counts.ipv4Ranges == database.ipv4Ranges)
        #expect(header.counts.ipv6Ranges == database.ipv6Ranges)
    }

    @Test("a header built from values round trips through the parser")
    func aHeaderBuiltFromValuesRoundTripsThroughTheParser() throws {
        let counts = GeoHeader.Counts(countries: 1, regions: 0, places: 1, ipv4Ranges: 1, ipv6Ranges: 1, ipv4Blocks: 1, ipv6Blocks: 1)
        let lengths = [10, 4, 0, 5, 16, 8, 2, 16, 2]
        let header = GeoHeader(datasetSeconds: -5, builtSeconds: 7, sectionLengths: lengths, counts: counts)
        let body = Data(repeating: 0, count: lengths.reduce(0, +))
        let file = Data(header.bytes()) + body + Data(repeating: 0, count: GeoFormat.trailerSize)
        #expect(try GeoHeader(parsing: file) == header)
    }

    @Test("the parser names what is wrong")
    func theParserNamesWhatIsWrong() throws {
        let good = try committed()
        func parse(_ edit: (inout Data) -> Void) -> GeoError? {
            var data = good
            edit(&data)
            do {
                _ = try GeoHeader(parsing: data)
                return nil
            } catch { return error as? GeoError }
        }
        #expect(parse { $0 = $0.prefix(100) } == .notADatabase)
        #expect(parse { $0[0] = 0x58 } == .notADatabase)
        #expect(parse { $0[8] = 2 } == .unsupportedVersion(2))
        #expect(parse { $0[12] = 0 } == .corrupt("header size"))
        #expect(parse { $0[32] ^= 1 } == .corrupt("section 0"))
        #expect(parse { $0.append(0) } == .corrupt("trailing bytes"))
        #expect(parse { $0[176] ^= 1 } == .corrupt("section sizes"))
        #expect(parse { $0[179] = 0xFF } == .corrupt("count"))
    }
}
