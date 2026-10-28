import XCTest
@testable import GeoLookup

final class DatabaseTests: GeoTestCase {
    func testLookupsAndBoundaries() throws {
        let db = try Fixture.database()
        XCTAssertEqual(
            db.lookup("8.8.8.8"),
            GeoLocation(countryCode: "US", continentCode: "NA", region: "California", city: "Mountain View", latitude: 37.386, longitude: -122.0838))
        XCTAssertEqual(db.lookup("8.8.8.0")?.city, "Mountain View")
        XCTAssertEqual(db.lookup("8.8.8.255")?.city, "Mountain View")
        XCTAssertNil(db.lookup("8.8.9.0"), "gap between ranges")
        XCTAssertNil(db.lookup("8.8.7.255"))
        XCTAssertEqual(db.lookup("1.0.0.255")?.region, "Queensland")
        XCTAssertEqual(db.lookup("1.0.1.0")?.region, "Fujian")
        XCTAssertEqual(db.lookup("1.0.3.255")?.countryCode, "CN")
        XCTAssertNil(db.lookup("1.0.4.0"))
        XCTAssertNil(db.lookup("0.0.0.0"), "ZZ is unknown")
        XCTAssertNil(db.lookup("255.255.255.255"))
        XCTAssertEqual(db.lookup(ipv4: 0x08080808)?.countryCode, "US")
    }
    func testQuotedCityAndMissingCoordinates() throws {
        let db = try Fixture.database()
        XCTAssertEqual(db.lookup("9.0.0.1")?.city, "Quote \"Q\", Comma")
        XCTAssertEqual(db.lookup("9.0.0.1")?.latitude ?? 0, 46.9219, accuracy: 1e-6)
        XCTAssertEqual(db.lookup("9.0.0.1")?.longitude ?? 0, 7.16595, accuracy: 1e-6)
        let country = db.lookup("10.0.0.7")
        XCTAssertEqual(country?.countryCode, "US")
        XCTAssertNil(country?.city)
        XCTAssertNil(country?.region)
        XCTAssertNil(country?.latitude)
        XCTAssertNil(country?.longitude)
    }
    func testIPv6AndMappedAddresses() throws {
        let db = try Fixture.database()
        XCTAssertEqual(db.lookup("2001:db8::1")?.city, "Frankfurt")
        XCTAssertEqual(db.lookup("2001:db8:ffff:ffff:ffff:ffff:ffff:ffff")?.countryCode, "DE")
        XCTAssertNil(db.lookup("2001:db7::1"))
        XCTAssertNil(db.lookup("::1"), "ZZ range")
        XCTAssertEqual(db.lookup("::ffff:8.8.8.8")?.city, "Mountain View")
        XCTAssertEqual(db.lookup("::FFFF:8.8.8.8")?.city, "Mountain View")
        XCTAssertNil(db.lookup("::ffff:8.8.9.9"))
    }
    func testIPv6PrefixTruncationLaterRangeWinsTheSharedPrefix() throws {
        let db = try Fixture.database()
        // 2001:db9:1:5:: splits across two ranges inside one /64; the lookup works on the prefix, so the later range owns that /64.
        XCTAssertEqual(db.lookup("2001:db9:1:4:ffff::")?.city, "Shibuya")
        XCTAssertEqual(db.lookup("2001:db9:1:5:1::")?.city, "Shinjuku")
        XCTAssertEqual(db.lookup("2001:db9:1:6::")?.city, "Shinjuku")
        XCTAssertEqual(db.lookup("2001:db9::1")?.city, "Tokyo")
    }
    func testInvalidAddressesAnswerNil() throws {
        let db = try Fixture.database()
        for text in ["", "abc", "8.8.8", "8.8.8.256", "1.2.3.4.5", "::g", "[::1]", String(repeating: "1", count: 100), "8.8.8.8 ", "08.8.8.8x"] {
            XCTAssertNil(db.lookup(text), text)
        }
    }
    func testMetadataRoundTripAndCounts() throws {
        let (data, meta) = try Fixture.build(Fixture.small)
        let db = try GeoDatabase(data: data)
        XCTAssertEqual(db.metadata, meta)
        XCTAssertEqual(db.metadata.licence, GeoSource.licence)
        XCTAssertEqual(db.metadata.attribution, "IP Geolocation by DB-IP")
        XCTAssertEqual(db.metadata.datasetMonth, "2026-10")
        XCTAssertEqual(db.metadata.sourceSHA256.count, 64)
        XCTAssertEqual(db.datasetDate, Date(timeIntervalSince1970: 1_790_812_800))  // 2026-10-01T00:00:00Z
        XCTAssertEqual(db.ipv4Ranges, meta.ipv4Ranges)
        XCTAssertGreaterThan(db.ipv4Ranges, 0)
        let report = try db.validateDeeply()
        XCTAssertEqual(report.places, db.placeCount)
    }
    func testChunkingDoesNotChangeTheFile() throws {
        let whole = try Fixture.build(Fixture.small, chunk: 1 << 20).0
        for chunk in [1, 3, 17, 64] { XCTAssertEqual(try Fixture.build(Fixture.small, chunk: chunk).0, whole, "chunk \(chunk)") }
    }
    func testCRLFAndBlankLinesAndMissingFinalNewline() throws {
        let csv = "1.0.0.0,1.0.0.255,OC,AU,Queensland,Brisbane,-27.4767,153.017\r\n\r\n2.0.0.0,2.0.0.255,EU,FR,,Paris,48.85,2.35"
        let db = try Fixture.database(csv)
        XCTAssertEqual(db.lookup("2.0.0.9")?.city, "Paris")
        XCTAssertEqual(db.lookup("1.0.0.9")?.city, "Brisbane")
    }
    func testManyBlocksEveryRangeFound() throws {
        let csv = Fixture.synthetic(count: 1000, places: 7)
        let db = try Fixture.database(csv)
        XCTAssertGreaterThan(db.ipv4Ranges, 1000)  // ranges plus the gaps between them
        for i in stride(from: 0, to: 1000, by: 1) {
            let start = UInt32(16_777_216 + i * 512)
            XCTAssertEqual(db.lookup(ipv4: start)?.city, "City\(i % 7)", "start \(i)")
            XCTAssertEqual(db.lookup(ipv4: start + 255)?.city, "City\(i % 7)")
            XCTAssertNil(db.lookup(ipv4: start + 256), "gap after \(i)")
            XCTAssertNil(db.lookup(ipv4: start + 511))
            let hi = UInt64(0x2001_0000_0000_0000) + UInt64(i) * 0x10000
            XCTAssertEqual(db.lookup(ipv6High: hi)?.city, "Town\(i % 7)")
            XCTAssertEqual(db.lookup(ipv6High: hi + 0xff)?.city, "Town\(i % 7)")
            XCTAssertNil(db.lookup(ipv6High: hi + 0x100))
        }
        try db.validateDeeply()
    }
    func testBuilderRejectsBadInput() throws {
        func fails(_ csv: String, _ file: StaticString = #filePath, _ line: UInt = #line) {
            XCTAssertThrowsError(try Fixture.build(csv), file: file, line: line)
        }
        fails("")
        fails("1.0.0.0,1.0.0.255,OC,AU,Q,C,1,2,extra\n")
        fails("1.0.0.0,1.0.0.255,OC,AU\n")
        fails("x,1.0.0.255,OC,AU,Q,C,1,2\n")
        fails("1.0.0.0,1.0.0.255,oc,au,Q,C,1,2\n")
        fails("1.0.0.0,1.0.0.255,OC,AU,Q,C,95,2\n")
        fails("1.0.0.0,1.0.0.255,OC,AU,Q,C,1,181\n")
        fails("1.0.0.0,1.0.0.255,OC,AU,Q,C,abc,2\n")
        fails("1.0.0.0,1.0.0.255,OC,AU,\"Q,C,1,2\n")
        fails("1.0.0.255,1.0.0.0,OC,AU,Q,C,1,2\n")
        fails("2.0.0.0,2.0.0.255,OC,AU,Q,C,1,2\n1.0.0.0,1.0.0.255,OC,AU,Q,C,1,2\n")
        fails("1.0.0.0,1.0.0.255,OC,AU,Q,C,1,2\n1.0.0.128,1.0.1.255,OC,AU,Q,C,1,2\n")
        fails("1.0.0.0,1.0.0.255,OC,AU,Q,C,1,2\n1.0.0.0,1.0.0.255,OC,AU,Q,C,1,2\n")
        fails("::,::ff,OC,AU,Q,C,1,2\n1.0.0.0,1.0.0.255,OC,AU,Q,C,1,2\n")  // IPv4 after IPv6
        // BUG-GEO-01: the second IPv6 range starts inside the first one (the shared last /64 is the only tolerance).
        fails(
            "2001:db8::,2001:db8:0:ff:ffff:ffff:ffff:ffff,EU,DE,Hesse,Frankfurt,1,2\n"
                + "2001:db8:0:80::,2001:db8:1:ffff:ffff:ffff:ffff:ffff,EU,DE,Hesse,Frankfurt,1,2\n")
        fails("1.0.0.0,::1,OC,AU,Q,C,1,2\n")
        fails(String(repeating: "a", count: 5000) + "\n")
    }
    func testIPv6RangesMayShareTheirBoundarySlash64() throws {
        let csv =
            "2001:db8::,2001:db8:0:5:7fff:ffff:ffff:ffff,EU,DE,Hesse,Frankfurt,1,2\n"
            + "2001:db8:0:5:8000::,2001:db8:0:ffff:ffff:ffff:ffff:ffff,EU,DE,Hesse,Bonn,1,2\n"
        _ = try Fixture.build(csv)
    }
    func testCoordinateParsing() {
        func parse(_ text: String, _ limit: Int32 = 90) -> Int32? { GeoDatabaseBuilder.parseCoordinate(Array(text.utf8)[...], limit: limit) }
        XCTAssertEqual(parse("-27.4767"), -27_476_700)
        XCTAssertEqual(parse("7.16595"), 7_165_950)
        XCTAssertEqual(parse("0"), 0)
        XCTAssertEqual(parse("89.9999999"), 90_000_000)  // rounds up to the limit
        XCTAssertEqual(parse("12.3456789"), 12_345_679)
        XCTAssertEqual(parse("90"), 90_000_000)
        XCTAssertNil(parse("90.000001"))
        XCTAssertNil(parse(""))
        XCTAssertNil(parse("-"))
        XCTAssertNil(parse("1e5"))
        XCTAssertNil(parse("1.2.3"))
        XCTAssertNil(parse("."))
        XCTAssertEqual(parse("-179.5", 180), -179_500_000)
    }
    func testLongStringsAreTruncatedOnCharacterBoundaries() throws {
        let city = String(repeating: "é", count: 200)  // 400 bytes
        let db = try Fixture.database("1.0.0.0,1.0.0.255,EU,FR,,\(city),1,2\n")
        let got = try XCTUnwrap(db.lookup("1.0.0.1")?.city)
        XCTAssertLessThanOrEqual(got.utf8.count, 255)
        XCTAssertTrue(got.allSatisfy { $0 == "é" })
        XCTAssertGreaterThan(got.count, 100)
    }
}
