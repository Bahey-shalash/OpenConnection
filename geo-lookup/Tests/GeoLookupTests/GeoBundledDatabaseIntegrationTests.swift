import Foundation
import SharedTestSupport
import Testing

@testable import GeoLookup

/// Reads the downloaded database in `geo-lookup/Data`, found from this file. It is not part of source archives, so the suite runs only where
/// the file is present.
@Suite(.tags(.integration), .enabled(if: FileManager.default.fileExists(atPath: BundledDatabase.url.path), "geo-lookup/Data/geoip.ocgeo is not present"))
struct GeoBundledDatabaseIntegrationTests {
    @Test("the bundled database carries its licence, covers the world and answers known addresses")
    func bundledDatabaseSpotChecks() throws {
        let db = try GeoDatabase(contentsOf: BundledDatabase.url)
        #expect(db.metadata.licence == GeoSource.licence)
        #expect(db.metadata.attribution == GeoSource.attribution)
        #expect(db.metadata.sourceURL.hasPrefix("https://download.db-ip.com/free/dbip-city-lite-"))
        #expect(db.ipv4Ranges > 3_000_000)
        #expect(db.ipv6Ranges > 3_000_000)
        #expect(db.lookup("8.8.8.8")?.countryCode == "US")
        #expect(db.lookup("1.1.1.1")?.countryCode == "AU")
        #expect(db.lookup("2606:4700:4700::1111")?.countryCode != nil)
        #expect(db.lookup("0.0.0.0") == nil)
        let located = db.lookup("8.8.8.8")
        #expect(located?.latitude != nil)
        #expect(located?.longitude != nil)
        let started = Date()
        var found = 0
        for i in 0..<100_000 { if db.lookup(ipv4: UInt32(truncatingIfNeeded: i &* 42_949) &+ 16_777_216) != nil { found += 1 } }
        #expect(found > 10_000)
        print("bundled lookups: 100000 in \(Date().timeIntervalSince(started)) s")
    }
}

private enum BundledDatabase {
    static let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Data/geoip.ocgeo")
}
