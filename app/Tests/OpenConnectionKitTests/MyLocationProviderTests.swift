import Testing
@testable import OpenConnectionKit

/// My Location: a place set by hand wins, else the time zone. Nothing is looked up on the network.
@MainActor struct MyLocationProviderTests {
    @Test("the time zone is used until a place is set by hand")
    func timeZoneIsUsedUntilAPlaceIsSetByHand() {
        let p = MyLocationProvider()
        p.refresh()
        #expect(p.fix.source == .timeZone)
        p.manual = { AppSettings.ManualLocation(latitude: 1, longitude: 2, name: "Here") }
        p.refresh()
        #expect(p.fix == .init(latitude: 1, longitude: 2, name: "Here", source: .manual))
        p.manual = { nil }
        p.refresh()
        #expect(p.fix.source == .timeZone)
    }

    /// Pins invariants.md U13: a place set by hand is used only when its latitude and longitude are in range.
    @Test("an invalid place set by hand is ignored")
    func invalidPlaceSetByHandIsIgnored() {
        let provider = MyLocationProvider()
        provider.manual = { AppSettings.ManualLocation(latitude: 95, longitude: 10, name: "Nowhere") }
        provider.refresh()
        #expect(provider.fix.source == .timeZone)
        provider.manual = { AppSettings.ManualLocation(latitude: 10, longitude: -181, name: "Nowhere") }
        provider.refresh()
        #expect(provider.fix.source == .timeZone)
        provider.manual = { AppSettings.ManualLocation(latitude: -90, longitude: 180, name: "Edge") }
        provider.refresh()
        #expect(provider.fix.source == .manual, "the range limits themselves are valid")
        #expect(!AppSettings.ManualLocation(latitude: .nan, longitude: 0, name: "x").isValid)
        #expect(!AppSettings.ManualLocation(latitude: 0, longitude: .infinity, name: "x").isValid)
    }
}
