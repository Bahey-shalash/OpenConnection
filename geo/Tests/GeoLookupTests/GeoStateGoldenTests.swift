import XCTest

@testable import GeoLookup

/// Golden `geo-state.json`: pretty, sorted keys, no escaped slashes, ISO 8601 dates.
final class GeoStateGoldenTests: GeoTestCase {
    private let topic = "GeoState"
    private let fileName = "geo-state.json"

    private func record(_ month: String, _ installedAt: Double) -> GeoInstallRecord {
        GeoInstallRecord(
            datasetMonth: month, sourceURL: "https://download.db-ip.com/free/dbip-city-lite-\(month).csv.gz",
            sourceSHA256: String(repeating: "ab", count: 32), fileSHA256: String(repeating: "cd", count: 32),
            installedAt: Date(timeIntervalSince1970: installedAt), ipv4Ranges: 12, ipv6Ranges: 7)
    }

    /// Pins invariants.md D47: writing a fixed state produces the committed bytes.
    func testWritingMatchesTheCommittedFile() throws {
        let store = try GeoDatabaseStore(directory: try Fixture.temporaryDirectory())
        try store.updateState {
            $0.installed = record("2026-10", 1_790_000_000)
            $0.previous = record("2026-09", 1_787_000_000)
            $0.lastAttemptAt = Date(timeIntervalSince1970: 1_790_100_000)
            $0.lastSuccessAt = Date(timeIntervalSince1970: 1_790_000_000)
            $0.lastFailureAt = Date(timeIntervalSince1970: 1_789_000_000)
            $0.lastFailure = "download refused"
        }
        let written = try Data(contentsOf: store.stateURL)
        try GoldenFile.record(written, topic, fileName)
        XCTAssertEqual(written, try GoldenFile.read(topic, fileName))
        let mode = try FileManager.default.attributesOfItem(atPath: store.stateURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    /// Pins invariants.md D47: the committed file decodes to the expected state through the store.
    func testCommittedFileDecodes() throws {
        let directory = try Fixture.temporaryDirectory()
        let store = try GeoDatabaseStore(directory: directory)
        try GoldenFile.read(topic, fileName).write(to: store.stateURL)
        let state = store.state()
        XCTAssertEqual(state.installed, record("2026-10", 1_790_000_000))
        XCTAssertEqual(state.previous, record("2026-09", 1_787_000_000))
        XCTAssertEqual(state.lastAttemptAt, Date(timeIntervalSince1970: 1_790_100_000))
        XCTAssertEqual(state.lastSuccessAt, Date(timeIntervalSince1970: 1_790_000_000))
        XCTAssertEqual(state.lastFailureAt, Date(timeIntervalSince1970: 1_789_000_000))
        XCTAssertEqual(state.lastFailure, "download refused")
        let text = String(decoding: try GoldenFile.read(topic, fileName), as: UTF8.self)
        XCTAssertTrue(text.contains("\"sourceURL\" : \"https://download.db-ip.com/"), "slashes are not escaped")
        XCTAssertTrue(text.contains("\"installedAt\" : \"2026-"), "dates are ISO 8601 text")
    }

    /// Pins invariants.md D47: the file names of the current and previous database and of the state.
    func testFileNames() throws {
        let store = try GeoDatabaseStore(directory: try Fixture.temporaryDirectory())
        XCTAssertEqual(store.currentURL.lastPathComponent, "geoip.ocgeo")
        XCTAssertEqual(store.previousURL.lastPathComponent, "geoip.ocgeo.previous")
        XCTAssertEqual(store.stateURL.lastPathComponent, "geo-state.json")
    }
}
