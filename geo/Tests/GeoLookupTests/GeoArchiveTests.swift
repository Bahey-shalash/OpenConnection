import Foundation
import SharedTestSupport
import Testing

@testable import GeoLookup

struct GeoArchiveTests {
    let scratch = ScratchFolder("geo-archive")

    @Test("a database is built from a gzip file and records the archive's hash")
    func buildDatabaseFromGzipFile() throws {
        let dir = try scratch.directory()
        let archive = dir.appendingPathComponent("a.csv.gz")
        let output = dir.appendingPathComponent("a.ocgeo")
        try Fixture.gzip(Fixture.small).write(to: archive)
        let meta = try GeoArchive.buildDatabase(
            fromGzipCSV: archive, sourceURL: "https://download.db-ip.com/free/dbip-city-lite-2026-10.csv.gz", datasetMonth: "2026-10",
            builtAt: Date(timeIntervalSince1970: 1_790_000_000), to: output)
        #expect(try meta.sourceSHA256 == GeoArchive.sha256(of: archive))
        #expect(try GeoDatabase(contentsOf: output).lookup("8.8.8.8")?.countryCode == "US")
    }
}
