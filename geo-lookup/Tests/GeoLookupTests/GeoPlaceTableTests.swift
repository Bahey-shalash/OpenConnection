import Foundation
import Testing

@testable import GeoLookup

/// The place tables, driven without the CSV reader or the builder.
struct GeoPlaceTableTests {
    private func row(
        line: Int = 1, continent: String = "EU", country: String = "CH", region: String = "Fribourg", city: String = "Bern",
        coordinates: (Int32, Int32)? = (46_000_000, 7_000_000)
    ) -> DBIPRow {
        DBIPRow(
            line: line, start: .v4(0), end: .v4(1), continent: Array(continent.utf8)[...], country: Array(country.utf8)[...],
            region: Array(region.utf8)[...], city: Array(city.utf8)[...], coordinates: coordinates.map { (latitude: $0.0, longitude: $0.1) })
    }

    @Test("equal places share one entry and references start at one")
    func equalPlacesShareOneEntryAndReferencesStartAtOne() throws {
        var table = GeoPlaceTable()
        let first = try table.reference(for: row())
        #expect(first == 1)
        #expect(try table.reference(for: row(line: 2)) == 1)
        #expect(try table.reference(for: row(city: "Zurich")) == 2)
        #expect(table.places.count == 2)
        #expect(table.countries.count == 1)
        #expect(table.regions.count == 1)
        #expect(table.strings == [8] + Array("Fribourg".utf8) + [4] + Array("Bern".utf8) + [6] + Array("Zurich".utf8))
    }

    @Test("a zero latitude and longitude mean no coordinates, and an empty region or city means none")
    func zeroZeroMeansNoCoordinatesAndAnEmptyRegionOrCityMeansNone() throws {
        var table = GeoPlaceTable()
        _ = try table.reference(for: row(region: "", city: "", coordinates: (0, 0)))
        let place = try #require(table.places.first)
        #expect(place.region == GeoFormat.noRegion)
        #expect(place.city == GeoFormat.noString)
        #expect(place.latitude == GeoFormat.noCoordinate)
        #expect(place.longitude == GeoFormat.noCoordinate)
        #expect(table.strings.isEmpty)
    }

    @Test("bad codes and coordinates are rejected with their line")
    func badCodesAndCoordinatesAreRejectedWithTheirLine() {
        var table = GeoPlaceTable()
        #expect(throws: GeoError.invalidInput("line 7: bad country or continent code")) { try table.reference(for: row(line: 7, country: "ch")) }
        #expect(throws: GeoError.invalidInput("line 9: bad coordinates")) { try table.reference(for: row(line: 9, coordinates: nil)) }
    }

    /// Past the format's 4 GB the offset of a string trapped. The limit is lowered here, because no test can fill the real one.
    @Test("a name that no longer fits the string table is refused, and a known one is still found")
    func fullStringTableIsRefused() throws {
        var table = GeoPlaceTable(maximumStringTableBytes: 10)
        _ = try table.reference(for: row(region: "", city: "Bern"))
        _ = try table.reference(for: row(region: "", city: "Jena"))
        #expect(throws: GeoError.tooLarge) { try table.reference(for: row(region: "", city: "Z")) }
        #expect(throws: GeoError.tooLarge) { try table.reference(for: row(region: "Z", city: "")) }
        #expect(try table.reference(for: row(region: "", city: "Bern")) == 1)
    }

    @Test("a long name is cut on a character boundary")
    func aLongNameIsCutOnACharacterBoundary() throws {
        var table = GeoPlaceTable()
        _ = try table.reference(for: row(region: "", city: String(repeating: "a", count: 254) + "é"))
        #expect(table.strings.first == 254, "the two bytes of the last character do not fit, so none of it is kept")
    }
}
