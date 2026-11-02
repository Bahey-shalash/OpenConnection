import Foundation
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
        s.monitor.showLog = false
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
        #expect(old.monitor.showLog)
    }
}
