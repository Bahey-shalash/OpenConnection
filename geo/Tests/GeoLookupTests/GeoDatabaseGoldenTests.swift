import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import GeoLookup

/// Golden `.ocgeo` file built from `Fixture.small` and `Fixture.metadata()`. The reader must keep opening it.
struct GeoDatabaseGoldenTests {
    let scratch = ScratchFolder("geo-golden")

    private let topic = "GeoDatabase"

    private let fileName = "small.ocgeo"

    private func committed() throws -> Data { try GoldenFile.read(topic, fileName) }

    /// Pins invariants.md D46: building the fixed input reproduces the committed file byte for byte.
    @Test("the builder reproduces the committed file byte for byte")
    func builderReproducesTheCommittedFile() throws {
        let built = try Fixture.build(Fixture.small).0
        try GoldenFile.record(built, topic, fileName)
        #expect(try built == committed())
    }

    /// Pins invariants.md D46: header layout (magic, version 1, header size 208, dates, contiguous sections, SHA-256 trailer).
    @Test("the committed file's header, sections and trailer have the pinned layout")
    func headerSectionsAndTrailer() throws {
        let data = try committed()
        #expect(Array(data.prefix(8)) == Array("OCGEOIP1".utf8))
        #expect(data.geoU32(8) == 1)
        #expect(data.geoU32(12) == 208)
        #expect(data.geoU64(16) == 1_790_812_800, "dataset date: 2026-10-01 UTC")
        #expect(data.geoU64(24) == 1_790_000_000, "build time")
        var expectedOffset: UInt64 = 208
        var sections: [(offset: Int, length: Int)] = []
        for index in 0..<9 {
            let offset = try #require(data.geoU64(32 + index * 16))
            let length = try #require(data.geoU64(40 + index * 16))
            #expect(offset == expectedOffset, "section \(index) follows the previous one")
            expectedOffset += length
            sections.append((Int(offset), Int(length)))
        }
        #expect(Int(expectedOffset) + 32 == data.count)
        #expect(data.suffix(32) == Data(SHA256.hash(data: data.prefix(data.count - 32))))
        #expect(sections[0].length <= 65_536)
        // Countries are 4 bytes (country, continent); the first fixture country sorts first among the ones present.
        #expect(sections[1].length % 4 == 0)
        #expect(sections[4].length % 16 == 0)
    }

    /// Pins invariants.md D46: the metadata section is `GeoMetadata` JSON with these keys and the licence attribution text.
    @Test("the committed file's metadata section carries the pinned keys and licence text")
    func metadataSection() throws {
        let data = try committed()
        let offset = try #require(data.geoU64(32))
        let length = try #require(data.geoU64(40))
        let json = data.subdata(in: Int(offset)..<Int(offset + length))
        let object = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])
        #expect(
            Set(object.keys) == [
                "databaseName", "sourceURL", "sourceFileName", "sourceSHA256", "datasetMonth", "licence", "licenceURL", "attribution",
                "attributionURL", "builtAt", "ipv4Ranges", "ipv6Ranges", "places"
            ])
        #expect(object["databaseName"] as? String == "DB-IP IP to City Lite")
        #expect(object["attribution"] as? String == "IP Geolocation by DB-IP")
        #expect(object["attributionURL"] as? String == "https://db-ip.com")
        #expect(object["licence"] as? String == "Creative Commons Attribution 4.0 International (CC BY 4.0)")
        #expect(object["datasetMonth"] as? String == "2026-10")
        #expect(object["builtAt"] as? String != nil, "builtAt is ISO 8601 text")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(GeoMetadata.self, from: json).builtAt == Date(timeIntervalSince1970: 1_790_000_000))
    }

    /// Pins invariants.md D46: the committed file opens from disk with the checksum verified, validates deeply and answers lookups.
    @Test("the committed file opens from disk and answers lookups")
    func committedFileOpensAndAnswersLookups() throws {
        let url = try scratch.directory().appendingPathComponent("golden.ocgeo")
        try committed().write(to: url)
        let database = try GeoDatabase(contentsOf: url)
        _ = try database.validateDeeply()
        #expect(database.metadata.datasetMonth == "2026-10")
        #expect(database.ipv4Ranges == database.metadata.ipv4Ranges)
        #expect(database.ipv6Ranges == database.metadata.ipv6Ranges)
        #expect(database.lookup("8.8.8.8")?.city == "Mountain View")
        #expect(database.lookup("8.8.8.8")?.countryCode == "US")
        #expect(database.lookup("9.0.0.1")?.city == "Quote \"Q\", Comma")
        #expect(database.lookup("2001:db8::1")?.city == "Frankfurt")
        #expect(database.lookup("8.8.9.0") == nil)
    }
}
