import PolicyWire
import Testing
@testable import OpenConnectionKit

/// The words on a pin of the map.
struct GeoPlaceTextTests {
    @Test("a pin says how many connections it has, with the denied ones in the row", .shippedCatalogue())
    func pinSaysHowManyConnectionsItHas() {
        let one = GeoMapFakes.place("Berlin", connections: 1)
        let many = GeoMapFakes.place("Paris", connections: 3, denied: 2)
        #expect(GeoPlaceText.connections(one) == "1 connection")
        #expect(GeoPlaceText.connections(many) == "3 connections")
        #expect(GeoPlaceText.help(many, bytes: "1.2 MB") == "Title Paris: 3 connections, 1.2 MB")
        #expect(GeoPlaceText.accessibilityLabel(one, bytes: "5 KB") == "Title Berlin, 1 connection, 5 KB")
        #expect(GeoPlaceText.accessibilityLabel(many, bytes: "5 KB") == "Title Paris, 3 connections, 2 blocked, 5 KB", "the ring is only a colour")
        #expect(GeoPlaceText.rowDetail(one) == "1 connection")
        #expect(GeoPlaceText.rowDetail(many) == "3 connections, 2 blocked")
        #expect(GeoPlaceText.pillCaption(many) == "Paris")
        var noCity = GeoMapFakes.place("x")
        noCity.location = TrafficLocation(kind: .located, countryCode: "XX", latitude: 1, longitude: 2)
        #expect(GeoPlaceText.pillCaption(noCity) == "Title x", "the title when the place has no city")
    }
}
