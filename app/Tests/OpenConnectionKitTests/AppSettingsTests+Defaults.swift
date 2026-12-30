import Foundation
import PolicyCore
import Testing
@testable import OpenConnectionKit

extension AppSettingsTests {
    @Test("the default lifetime round-trips as the vendor menu tag", arguments: LifetimeOption.settingsOptions)
    func defaultLifetimeRoundTripsAsTheVendorMenuTag(option: LifetimeOption) throws {
        var s = AppSettings.Alert()
        s.defaultLifetime = option
        let data = try JSONEncoder().encode(s)
        #expect(try JSONDecoder().decode(AppSettings.Alert.self, from: data).defaultLifetime == option)
    }

    @Test("an old name decodes and an unknown name takes the default lifetime")
    func oldNameDecodesAndAnUnknownNameTakesTheDefaultLifetime() throws {
        let legacy = try JSONDecoder().decode(AppSettings.Alert.self, from: Data(#"{"defaultLifetime":"tenMinutes"}"#.utf8))
        #expect(legacy.defaultLifetime == .duration(600))
        let unknown = try JSONDecoder().decode(AppSettings.Alert.self, from: Data(#"{"defaultLifetime":"someday"}"#.utf8))
        #expect(unknown.defaultLifetime == AppSettings.Alert().defaultLifetime)
    }

    @Test("settings without an update interval still decode")
    func settingsWithoutAnUpdateIntervalStillDecode() throws {
        let u = try JSONDecoder().decode(AppSettings.Update.self, from: Data(#"{"automaticChecks":false,"channel":"beta"}"#.utf8))
        #expect(!u.automaticChecks)
        #expect(u.channel == .beta)
        #expect(u.interval == 86_400)
    }
}

extension AppSettingsTests {
    @Test("settings saved before the octopus get it, with the easy click")
    func settingsSavedBeforeTheOctopusGetIt() throws {
        let decoded = try JSONDecoder().decode(AppSettings.ControlCenter.self, from: Data(#"{"numericRates":false}"#.utf8))
        #expect(decoded.contents == .octopus && decoded.clickSwitchesProtection)
    }

    @Test("settings of the removed widgets are read past")
    func settingsOfTheRemovedWidgetsAreReadPast() throws {
        let old = #"{"flashOnBlocked":false,"ratesAboveChart":"automatic","recentlyDeniedExpanded":true,"widgets":[{"kind":"denied","size":"small"}]}"#
        let decoded = try JSONDecoder().decode(AppSettings.ControlCenter.self, from: Data(old.utf8))
        #expect(!decoded.flashOnBlocked)
    }
}

extension AppSettingsTests {
    @Test("a My Location set by hand is kept and bad values are dropped")
    func myLocationSetByHandIsKeptAndBadValuesAreDropped() throws {
        var settings = AppSettings.Monitor()
        settings.myLocation = .init(latitude: 46.52, longitude: 6.57, name: "Lausanne")
        let back = try JSONDecoder().decode(AppSettings.Monitor.self, from: JSONEncoder().encode(settings))
        #expect(back.myLocation?.name == "Lausanne")
        let bad = try JSONDecoder().decode(AppSettings.Monitor.self, from: Data(#"{"myLocation":{"latitude":123,"longitude":0,"name":"x"}}"#.utf8))
        #expect(bad.myLocation == nil)
        #expect(try JSONDecoder().decode(AppSettings.Monitor.self, from: Data("{}".utf8)).myLocation == nil)
    }
}
