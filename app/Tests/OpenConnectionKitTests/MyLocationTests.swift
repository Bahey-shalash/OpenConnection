import Foundation
import Testing
@testable import OpenConnectionKit

/// Where the map takes this Mac to be when nobody has said.
struct MyLocationTests {
    @Test("the region setting does not put a Mac on another continent than its time zone")
    func theRegionSettingDoesNotMoveAMacToAnotherContinent() throws {
        // English for the United States is a common choice of language far from there.
        let belgrade = try #require(TimeZone(identifier: "Europe/Belgrade"))
        let abroad = MyLocation.current(timeZone: belgrade, region: "US")
        #expect(abs(abroad.longitude - 15) <= 30, "\(abroad)")
        let indiana = try #require(TimeZone(identifier: "America/Indiana/Indianapolis"))
        #expect(MyLocation.current(timeZone: indiana, region: "US").city == "Washington", "a region that fits the time zone still counts")
        let urumqi = try #require(TimeZone(identifier: "Asia/Urumqi"))
        #expect(MyLocation.current(timeZone: urumqi, region: "CN").city == "Beijing")
    }
}
