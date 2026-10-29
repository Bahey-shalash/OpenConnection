import XCTest
@testable import GeoLookup

final class GzipTests: GeoTestCase {
    private func decode(_ gz: Data, chunk: Int) throws -> Data {
        let decoder = GzipStreamDecoder()
        var out = Data()
        var index = 0
        while index < gz.count {
            let end = min(gz.count, index + chunk)
            try gz.subdata(in: index..<end).withUnsafeBytes { try decoder.process($0) { out.append(contentsOf: $0) } }
            index = end
        }
        try decoder.finish()
        return out
    }
    func testRoundTripWithAwkwardChunking() throws {
        let text = String((0..<30_000).map { _ in "abcdefghij,\(Int.random(in: 0...9999))\n" }.joined())
        let gz = try Fixture.gzip(text)
        for chunk in [1, 5, 11, 4096, gz.count] { XCTAssertEqual(try decode(gz, chunk: chunk), Data(text.utf8), "chunk \(chunk)") }
    }
    func testEmptyContent() throws {
        XCTAssertEqual(try decode(try Fixture.gzip(""), chunk: 3), Data())
    }
    func testNotGzipAndTruncationAndCorruption() throws {
        XCTAssertThrowsError(try decode(Data("hello world, not gzip".utf8), chunk: 100))
        let gz = try Fixture.gzip(String(repeating: "line of text\n", count: 5000))
        XCTAssertThrowsError(try decode(gz.prefix(gz.count - 3), chunk: 100)) { XCTAssertEqual($0 as? GeoError, .invalidArchive("truncated gzip stream")) }
        var badCRC = gz
        badCRC[badCRC.count - 8] ^= 1
        XCTAssertThrowsError(try decode(badCRC, chunk: 100)) { XCTAssertEqual($0 as? GeoError, .invalidArchive("CRC-32 mismatch")) }
        var badSize = gz
        badSize[badSize.count - 1] ^= 1
        XCTAssertThrowsError(try decode(badSize, chunk: 100))
        XCTAssertThrowsError(try decode(gz + Data([1, 2, 3]), chunk: 100))
        var damaged = gz
        damaged[gz.count / 2] ^= 0xFF
        XCTAssertThrowsError(try decode(damaged, chunk: 100))
    }
    func testBuildDatabaseFromGzipFile() throws {
        let dir = try Fixture.temporaryDirectory()
        let archive = dir.appendingPathComponent("a.csv.gz")
        let output = dir.appendingPathComponent("a.ocgeo")
        try Fixture.gzip(Fixture.small).write(to: archive)
        let meta = try GeoArchive.buildDatabase(
            fromGzipCSV: archive, sourceURL: "https://download.db-ip.com/free/dbip-city-lite-2026-10.csv.gz", datasetMonth: "2026-10",
            builtAt: Date(timeIntervalSince1970: 1_790_000_000), to: output)
        XCTAssertEqual(meta.sourceSHA256, try GeoArchive.sha256(of: archive))
        XCTAssertEqual(try GeoDatabase(contentsOf: output).lookup("8.8.8.8")?.countryCode, "US")
    }
    func testSourceRules() {
        XCTAssertEqual(GeoSource.downloadURL(month: "2026-10")?.absoluteString, "https://download.db-ip.com/free/dbip-city-lite-2026-10.csv.gz")
        for bad in ["2026-13", "2026-00", "202610", "abcd-10", "2026-1", "../../x"] { XCTAssertNil(GeoSource.downloadURL(month: bad), bad) }
        XCTAssertTrue(GeoSource.isAllowedDownload(URL(string: "https://download.db-ip.com/free/x.csv.gz")!))
        for bad in [
            "http://download.db-ip.com/x", "https://evil.example/download.db-ip.com", "https://download.db-ip.com.evil.example/x",
            "https://user@download.db-ip.com/x", "https://download.db-ip.com:8443/x", "file:///etc/passwd"
        ] {
            XCTAssertFalse(GeoSource.isAllowedDownload(URL(string: bad)!), bad)
        }
    }
}
