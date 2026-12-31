import Foundation
import SharedTestSupport
import Testing

@testable import GeoLookup

struct GeoDatabaseTests {
    let scratch = ScratchFolder("geo-database")

    @Test("a lookup answers inside a range and nothing at its boundaries")
    func lookupsAndBoundaries() throws {
        let db = try Fixture.database()
        #expect(
            db.lookup("8.8.8.8")
                == GeoLocation(countryCode: "US", continentCode: "NA", region: "California", city: "Mountain View", latitude: 37.386, longitude: -122.0838))
        #expect(db.lookup("8.8.8.0")?.city == "Mountain View")
        #expect(db.lookup("8.8.8.255")?.city == "Mountain View")
        #expect(db.lookup("8.8.9.0") == nil, "gap between ranges")
        #expect(db.lookup("8.8.7.255") == nil)
        #expect(db.lookup("1.0.0.255")?.region == "Queensland")
        #expect(db.lookup("1.0.1.0")?.region == "Fujian")
        #expect(db.lookup("1.0.3.255")?.countryCode == "CN")
        #expect(db.lookup("1.0.4.0") == nil)
        #expect(db.lookup("0.0.0.0") == nil, "ZZ is unknown")
        #expect(db.lookup("255.255.255.255") == nil)
        #expect(db.lookup(ipv4: 0x08080808)?.countryCode == "US")
    }

    @Test("a quoted city survives and a missing coordinate answers nil")
    func quotedCityAndMissingCoordinates() throws {
        let db = try Fixture.database()
        #expect(db.lookup("9.0.0.1")?.city == "Quote \"Q\", Comma")
        #expect(abs((db.lookup("9.0.0.1")?.latitude ?? 0) - 46.9219) <= 1e-6)
        #expect(abs((db.lookup("9.0.0.1")?.longitude ?? 0) - 7.16595) <= 1e-6)
        let country = db.lookup("10.0.0.7")
        #expect(country?.countryCode == "US")
        #expect(country?.city == nil)
        #expect(country?.region == nil)
        #expect(country?.latitude == nil)
        #expect(country?.longitude == nil)
    }

    @Test("IPv6 and IPv4-mapped addresses are looked up")
    func ipv6AndMappedAddresses() throws {
        let db = try Fixture.database()
        #expect(db.lookup("2001:db8::1")?.city == "Frankfurt")
        #expect(db.lookup("2001:db8:ffff:ffff:ffff:ffff:ffff:ffff")?.countryCode == "DE")
        #expect(db.lookup("2001:db7::1") == nil)
        #expect(db.lookup("::1") == nil, "ZZ range")
        #expect(db.lookup("::ffff:8.8.8.8")?.city == "Mountain View")
        #expect(db.lookup("::FFFF:8.8.8.8")?.city == "Mountain View")
        #expect(db.lookup("::ffff:8.8.9.9") == nil)
    }

    @Test("an IPv4 server reached through the NAT64 prefix is where its IPv4 address is")
    func nat64AddressesAreLookedUpAsIPv4() throws {
        let db = try Fixture.database()
        #expect(db.lookup("64:ff9b::808:808")?.city == "Mountain View")
        #expect(db.lookup("64:ff9b::8.8.8.8")?.city == "Mountain View")
        #expect(db.lookup("64:ff9b:1::808:808") == nil, "only the well-known prefix says that the last bytes are an IPv4 address")
    }

    @Test("where two IPv6 ranges share a /64 the later one wins it")
    func ipv6PrefixTruncationLaterRangeWinsTheSharedPrefix() throws {
        let db = try Fixture.database()
        // 2001:db9:1:5:: splits across two ranges inside one /64; the lookup works on the prefix, so the later range owns that /64.
        #expect(db.lookup("2001:db9:1:4:ffff::")?.city == "Shibuya")
        #expect(db.lookup("2001:db9:1:5:1::")?.city == "Shinjuku")
        #expect(db.lookup("2001:db9:1:6::")?.city == "Shinjuku")
        #expect(db.lookup("2001:db9::1")?.city == "Tokyo")
    }

    @Test(
        "an address that is not an IP address answers nil",
        arguments: ["", "abc", "8.8.8", "8.8.8.256", "1.2.3.4.5", "::g", "[::1]", String(repeating: "1", count: 100), "8.8.8.8 ", "08.8.8.8x"])
    func invalidAddressAnswersNil(text: String) throws {
        #expect(try Fixture.database().lookup(text) == nil)
    }

    @Test("the metadata and range counts survive a round trip")
    func metadataRoundTripAndCounts() throws {
        let (data, meta) = try Fixture.build(Fixture.small)
        let db = try GeoDatabase(data: data)
        #expect(db.metadata == meta)
        #expect(db.metadata.licence == GeoSource.licence)
        #expect(db.metadata.attribution == "IP Geolocation by DB-IP")
        #expect(db.metadata.datasetMonth == "2026-10")
        #expect(db.metadata.sourceSHA256.count == 64)
        #expect(db.datasetDate == Date(timeIntervalSince1970: 1_790_812_800))  // 2026-10-01T00:00:00Z
        #expect(db.ipv4Ranges == meta.ipv4Ranges)
        #expect(db.ipv4Ranges > 0)
        let report = try db.validateDeeply()
        #expect(report.places == db.placeCount)
    }

    @Test("every range of a large database is found")
    func manyBlocksEveryRangeFound() throws {
        let csv = Fixture.synthetic(count: 1000, places: 7)
        let db = try Fixture.database(csv)
        #expect(db.ipv4Ranges > 1000)  // ranges plus the gaps between them
        for i in stride(from: 0, to: 1000, by: 1) {
            let start = UInt32(16_777_216 + i * 512)
            #expect(db.lookup(ipv4: start)?.city == "City\(i % 7)", "start \(i)")
            #expect(db.lookup(ipv4: start + 255)?.city == "City\(i % 7)")
            #expect(db.lookup(ipv4: start + 256) == nil, "gap after \(i)")
            #expect(db.lookup(ipv4: start + 511) == nil)
            let hi = UInt64(0x2001_0000_0000_0000) + UInt64(i) * 0x10000
            #expect(db.lookup(ipv6High: hi)?.city == "Town\(i % 7)")
            #expect(db.lookup(ipv6High: hi + 0xff)?.city == "Town\(i % 7)")
            #expect(db.lookup(ipv6High: hi + 0x100) == nil)
        }
        try db.validateDeeply()
    }
}
