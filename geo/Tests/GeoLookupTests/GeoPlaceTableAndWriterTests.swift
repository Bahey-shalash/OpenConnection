import CryptoKit
import FileSystemPort
import XCTest

@testable import GeoLookup

/// The place tables and the file writer, each driven without the CSV reader or the builder.
final class GeoPlaceTableAndWriterTests: GeoTestCase {
    private func row(
        line: Int = 1, continent: String = "EU", country: String = "CH", region: String = "Fribourg", city: String = "Bern",
        coordinates: (Int32, Int32)? = (46_000_000, 7_000_000)
    ) -> DBIPRow {
        DBIPRow(
            line: line, start: .v4(0), end: .v4(1), continent: Array(continent.utf8)[...], country: Array(country.utf8)[...],
            region: Array(region.utf8)[...], city: Array(city.utf8)[...], coordinates: coordinates.map { (latitude: $0.0, longitude: $0.1) })
    }

    func testEqualPlacesShareOneEntryAndReferencesStartAtOne() throws {
        var table = GeoPlaceTable()
        let first = try table.reference(for: row())
        XCTAssertEqual(first, 1)
        XCTAssertEqual(try table.reference(for: row(line: 2)), 1)
        XCTAssertEqual(try table.reference(for: row(city: "Zurich")), 2)
        XCTAssertEqual(table.places.count, 2)
        XCTAssertEqual(table.countries.count, 1)
        XCTAssertEqual(table.regions.count, 1)
        XCTAssertEqual(table.strings, [8] + Array("Fribourg".utf8) + [4] + Array("Bern".utf8) + [6] + Array("Zurich".utf8))
    }

    func testZeroZeroMeansNoCoordinatesAndAnEmptyRegionOrCityMeansNone() throws {
        var table = GeoPlaceTable()
        _ = try table.reference(for: row(region: "", city: "", coordinates: (0, 0)))
        let place = try XCTUnwrap(table.places.first)
        XCTAssertEqual(place.region, GeoFormat.noRegion)
        XCTAssertEqual(place.city, GeoFormat.noString)
        XCTAssertEqual(place.latitude, GeoFormat.noCoordinate)
        XCTAssertEqual(place.longitude, GeoFormat.noCoordinate)
        XCTAssertTrue(table.strings.isEmpty)
    }

    func testBadCodesAndCoordinatesAreRejectedWithTheirLine() {
        var table = GeoPlaceTable()
        XCTAssertThrowsError(try table.reference(for: row(line: 7, country: "ch"))) {
            XCTAssertEqual($0 as? GeoError, .invalidInput("line 7: bad country or continent code"))
        }
        XCTAssertThrowsError(try table.reference(for: row(line: 9, coordinates: nil))) {
            XCTAssertEqual($0 as? GeoError, .invalidInput("line 9: bad coordinates"))
        }
    }

    func testALongNameIsCutOnACharacterBoundary() throws {
        var table = GeoPlaceTable()
        _ = try table.reference(for: row(region: "", city: String(repeating: "a", count: 254) + "é"))
        XCTAssertEqual(table.strings.first, 254, "the two bytes of the last character do not fit, so none of it is kept")
    }

    /// Both outputs are the same bytes: the in-memory file and the streamed one, which is how the updater writes.
    func testTheStreamedFileIsTheInMemoryFile() throws {
        let metadata = Fixture.metadata()
        let builder = GeoDatabaseBuilder(metadata: metadata)
        try builder.append(Data(Fixture.small.utf8))
        let memory = try builder.finish()
        let again = GeoDatabaseBuilder(metadata: metadata)
        try again.append(Data(Fixture.small.utf8))
        let url = try Fixture.temporaryDirectory().appendingPathComponent("w.ocgeo")
        let meta = try again.finish(writingTo: url)
        XCTAssertEqual(try Data(contentsOf: url), memory.file)
        XCTAssertEqual(meta, memory.metadata)
        XCTAssertEqual(memory.file.suffix(GeoFormat.trailerSize), Data(SHA256.hash(data: memory.file.dropLast(GeoFormat.trailerSize))))
    }

    func testFirstOfMonthIsMidnightUTCAndAnythingElseIsZero() {
        XCTAssertEqual(OCGeoWriter.firstOfMonth("2026-10"), 1_790_812_800)
        XCTAssertEqual(OCGeoWriter.firstOfMonth("2026"), 0)
        XCTAssertEqual(OCGeoWriter.firstOfMonth("x-y"), 0)
    }
}
