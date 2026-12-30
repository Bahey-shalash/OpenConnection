import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionKit

/// What `AppSettings` keeps through encoding and decoding, including files written before a key existed.
extension AppSettingsTests {
    @Test("settings survive an encode and a decode")
    func settingsSurviveAnEncodeAndADecode() throws {
        var s = AppSettings()
        s.alert.timeoutEnabled = true
        s.alert.defaultLifetime = .forever
        s.controlCenter.rateUnit = .bits
        s.dns.enabled = true
        s.monitor.additionalLocalRanges = ["10.8.0.0/16"]
        s.update.lastChecked = Date(timeIntervalSince1970: 1_800_000_000)
        s.profiles.rememberedNetworks.remember(.deactivate, on: NetworkMatch(wifiSSID: "Airport"))
        try s.dns.addException(domain: "Corp.Example.com", plainServer: "192.0.2.53")
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        #expect(try d.decode(AppSettings.self, from: e.encode(s)) == s)
    }

    @Test("the monitor's sort and log settings persist and old files still load")
    func monitorsSortAndLogSettingsPersistAndOldFilesStillLoad() throws {
        var s = AppSettings()
        s.monitor.sort = .denied
        s.monitor.showLog = true
        let e = JSONEncoder()
        let d = JSONDecoder()
        #expect(try d.decode(AppSettings.self, from: e.encode(s)).monitor.sort == .denied)
        // A file written before sort and showLog existed.
        var json = try JSONSerialization.jsonObject(with: e.encode(AppSettings())) as! [String: Any]
        var monitor = json["monitor"] as! [String: Any]
        monitor.removeValue(forKey: "sort")
        monitor.removeValue(forKey: "showLog")
        json["monitor"] = monitor
        let old = try d.decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.monitor.sort == .traffic)
        #expect(!old.monitor.showLog)
    }

    /// Each saved choice replaced by one a newer build could have written. Before, any one of them made the whole file unreadable and the
    /// app started with no rules.
    @Test(
        "a choice this build does not know becomes the default and the rest is kept",
        arguments: [
            ["controlCenter", "rateUnit"],
            ["controlCenter", "menuBarStyle"], ["alert", "timeoutAction"], ["alert", "defaultScope"], ["alert", "portDetail"],
            ["monitor", "hierarchy"], ["monitor", "range"], ["monitor", "sort"], ["monitor", "userScope"], ["profiles", "unknownNetwork"],
            ["update", "channel"]
        ])
    func unknownChoiceBecomesTheDefaultAndTheRestIsKept(path: [String]) throws {
        var saved = AppSettings()
        saved.monitor.additionalLocalRanges = ["10.8.0.0/16"]
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as! [String: Any]
        var pane = json[path[0]] as! [String: Any]
        #expect(pane[path[1]] is String, "the key is a saved choice")
        pane[path[1]] = "fromTheFuture"
        // The list of networks is newer than the choices, and something else in its place costs nothing either.
        if path[0] == "profiles" { pane["rememberedNetworks"] = "fromTheFuture" }
        json[path[0]] = pane
        let read = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(read == saved)
    }

    @Test("the widget settings of an older version are ignored and the rest is read")
    func widgetSettingsOfAnOlderVersionAreIgnored() throws {
        let text =
            #"{"controlCenter":{"widgets":[{"kind":"denied","size":"small"}],"ratesAboveChart":"always","recentlyDeniedExpanded":false,"rateUnit":"bits"}}"#
        let read = try JSONDecoder().decode(AppSettings.self, from: Data(text.utf8))
        #expect(read.controlCenter.rateUnit == .bits)
        #expect(read.controlCenter.menuBarStyle == .symbol, "a missing choice is the calm one")
    }
}
