import Testing
@testable import OpenConnectionKit

/// The credit the location database requires.
struct GeoAttributionTests {
    @Test("the attribution names the database and its licence")
    func attributionNamesTheDatabaseAndItsLicence() {
        #expect(GeoAttribution.text == "IP Geolocation by DB-IP")
        #expect(GeoAttribution.licenseURL.absoluteString == "https://creativecommons.org/licenses/by/4.0/")
    }
}
