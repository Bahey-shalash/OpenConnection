import Foundation
import SharedTestSupport
import Testing

@testable import GeoLookup

/// Golden `geo-state.json`: pretty, sorted keys, no escaped slashes, ISO 8601 dates.
struct GeoStateGoldenTests {
    let scratch = ScratchFolder("geo-state")

    private let topic = "GeoState"

    private let fileName = "geo-state.json"

    private func record(_ month: String, _ installedAt: Double) -> GeoInstallRecord {
        GeoInstallRecord(
            datasetMonth: month, sourceURL: "https://download.db-ip.com/free/dbip-city-lite-\(month).csv.gz",
            sourceSHA256: String(repeating: "ab", count: 32), fileSHA256: String(repeating: "cd", count: 32),
            installedAt: Date(timeIntervalSince1970: installedAt), ipv4Ranges: 12, ipv6Ranges: 7)
    }

    /// Pins invariants.md D47: writing a fixed state produces the committed bytes.
    @Test("writing a fixed state produces the committed bytes")
    func writingMatchesTheCommittedFile() throws {
        let store = try GeoDatabaseStore(directory: try scratch.directory())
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
        #expect(try written == GoldenFile.read(topic, fileName))
        let mode = try FileManager.default.attributesOfItem(atPath: store.stateURL.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    /// Pins invariants.md D47: the committed file decodes to the expected state through the store.
    @Test("the committed file decodes to the expected state")
    func committedFileDecodes() throws {
        let directory = try scratch.directory()
        let store = try GeoDatabaseStore(directory: directory)
        try GoldenFile.read(topic, fileName).write(to: store.stateURL)
        let state = store.state()
        #expect(state.installed == record("2026-10", 1_790_000_000))
        #expect(state.previous == record("2026-09", 1_787_000_000))
        #expect(state.lastAttemptAt == Date(timeIntervalSince1970: 1_790_100_000))
        #expect(state.lastSuccessAt == Date(timeIntervalSince1970: 1_790_000_000))
        #expect(state.lastFailureAt == Date(timeIntervalSince1970: 1_789_000_000))
        #expect(state.lastFailure == "download refused")
        let text = String(decoding: try GoldenFile.read(topic, fileName), as: UTF8.self)
        #expect(text.contains("\"sourceURL\" : \"https://download.db-ip.com/"), "slashes are not escaped")
        #expect(text.contains("\"installedAt\" : \"2026-"), "dates are ISO 8601 text")
    }

    /// Pins invariants.md D47: the file names of the current and previous database and of the state.
    @Test("the store names its current, previous and state files")
    func fileNames() throws {
        let store = try GeoDatabaseStore(directory: try scratch.directory())
        #expect(store.currentURL.lastPathComponent == "geoip.ocgeo")
        #expect(store.previousURL.lastPathComponent == "geoip.ocgeo.previous")
        #expect(store.stateURL.lastPathComponent == "geo-state.json")
    }
}
