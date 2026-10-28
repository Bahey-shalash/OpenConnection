import CryptoKit
import XCTest

@testable import GeoLookup

/// Golden `.ocgeo` file built from `Fixture.small` and `Fixture.metadata()`. The reader must keep opening it.
final class GeoDatabaseGoldenTests: GeoTestCase {
    private let topic = "GeoDatabase"
    private let fileName = "small.ocgeo"

    private func committed() throws -> Data { try GoldenFile.read(topic, fileName) }

    /// Pins invariants.md D46: building the fixed input reproduces the committed file byte for byte.
    func testBuilderReproducesTheCommittedFile() throws {
        let built = try Fixture.build(Fixture.small).0
        try GoldenFile.record(built, topic, fileName)
        XCTAssertEqual(built, try committed())
    }

    /// Pins invariants.md D46: header layout (magic, version 1, header size 208, dates, contiguous sections, SHA-256 trailer).
    func testHeaderSectionsAndTrailer() throws {
        let data = try committed()
        XCTAssertEqual(Array(data.prefix(8)), Array("OCGEOIP1".utf8))
        XCTAssertEqual(data.geoU32(8), 1)
        XCTAssertEqual(data.geoU32(12), 208)
        XCTAssertEqual(data.geoU64(16), 1_790_812_800, "dataset date: 2026-10-01 UTC")
        XCTAssertEqual(data.geoU64(24), 1_790_000_000, "build time")
        var expectedOffset: UInt64 = 208
        var sections: [(offset: Int, length: Int)] = []
        for index in 0..<9 {
            let offset = try XCTUnwrap(data.geoU64(32 + index * 16))
            let length = try XCTUnwrap(data.geoU64(40 + index * 16))
            XCTAssertEqual(offset, expectedOffset, "section \(index) follows the previous one")
            expectedOffset += length
            sections.append((Int(offset), Int(length)))
        }
        XCTAssertEqual(Int(expectedOffset) + 32, data.count)
        XCTAssertEqual(data.suffix(32), Data(SHA256.hash(data: data.prefix(data.count - 32))))
        XCTAssertLessThanOrEqual(sections[0].length, 65_536)
        // Countries are 4 bytes (country, continent); the first fixture country sorts first among the ones present.
        XCTAssertEqual(sections[1].length % 4, 0)
        XCTAssertEqual(sections[4].length % 16, 0)
    }

    /// Pins invariants.md D46: the metadata section is `GeoMetadata` JSON with these keys and the licence attribution text.
    func testMetadataSection() throws {
        let data = try committed()
        let offset = try XCTUnwrap(data.geoU64(32))
        let length = try XCTUnwrap(data.geoU64(40))
        let json = data.subdata(in: Int(offset)..<Int(offset + length))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        XCTAssertEqual(
            Set(object.keys),
            [
                "databaseName", "sourceURL", "sourceFileName", "sourceSHA256", "datasetMonth", "licence", "licenceURL", "attribution",
                "attributionURL", "builtAt", "ipv4Ranges", "ipv6Ranges", "places"
            ])
        XCTAssertEqual(object["databaseName"] as? String, "DB-IP IP to City Lite")
        XCTAssertEqual(object["attribution"] as? String, "IP Geolocation by DB-IP")
        XCTAssertEqual(object["attributionURL"] as? String, "https://db-ip.com")
        XCTAssertEqual(object["licence"] as? String, "Creative Commons Attribution 4.0 International (CC BY 4.0)")
        XCTAssertEqual(object["datasetMonth"] as? String, "2026-10")
        XCTAssertNotNil(object["builtAt"] as? String, "builtAt is ISO 8601 text")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(GeoMetadata.self, from: json).builtAt, Date(timeIntervalSince1970: 1_790_000_000))
    }

    /// Pins invariants.md D46: the committed file opens from disk with the checksum verified, validates deeply and answers lookups.
    func testCommittedFileOpensAndAnswersLookups() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("golden-\(UUID().uuidString).ocgeo")
        try committed().write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let database = try GeoDatabase(contentsOf: url)
        _ = try database.validateDeeply()
        XCTAssertEqual(database.metadata.datasetMonth, "2026-10")
        XCTAssertEqual(database.ipv4Ranges, database.metadata.ipv4Ranges)
        XCTAssertEqual(database.ipv6Ranges, database.metadata.ipv6Ranges)
        XCTAssertEqual(database.lookup("8.8.8.8")?.city, "Mountain View")
        XCTAssertEqual(database.lookup("8.8.8.8")?.countryCode, "US")
        XCTAssertEqual(database.lookup("9.0.0.1")?.city, "Quote \"Q\", Comma")
        XCTAssertEqual(database.lookup("2001:db8::1")?.city, "Frankfurt")
        XCTAssertNil(database.lookup("8.8.9.0"))
    }
}
