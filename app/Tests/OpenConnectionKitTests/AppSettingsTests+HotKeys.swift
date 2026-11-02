import Foundation
import Testing
@testable import OpenConnectionKit

extension AppSettingsTests {
    @Test("saved shortcuts round-trip and old files load")
    func savedShortcutsRoundTripAndOldFilesLoad() throws {
        var s = AppSettings()
        s.hotKeys.controlCenter = HotKeyCombo(keyCode: 8, modifiers: HotKeyFakes.commandOption)
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).hotKeys.controlCenter == s.hotKeys.controlCenter)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any])
        json.removeValue(forKey: "hotKeys")
        json["general"] = ["filterEnabled": false]
        var cc = try #require(json["controlCenter"] as? [String: Any])
        cc.removeValue(forKey: "widgets")
        json["controlCenter"] = cc
        let old = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.hotKeys.controlCenter == nil)
        #expect(!old.general.filterEnabled)
        #expect(!old.general.welcomeShown)
        #expect(old.controlCenter.widgets == DashboardWidget.defaultArrangement)
    }
}
