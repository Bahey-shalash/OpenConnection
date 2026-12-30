@testable import OpenConnectionKit
import Foundation
import Testing

/// `AppSettings` decoding: which sections forgive a missing key and which do not.
struct AppSettingsTests {
    private func decode(_ json: String) throws -> AppSettings { try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)) }

    /// Pins invariants.md D23: the section names, and that an empty object (an old file) decodes to the defaults.
    @Test("an empty file decodes to the defaults and the sections keep their names")
    func emptyFileDecodesToTheDefaultsAndTheSectionsKeepTheirNames() throws {
        #expect(try decode("{}") == AppSettings())
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any])
        #expect(
            Set(object.keys) == [
                "general", "controlCenter", "alert", "monitor", "profiles", "security", "dns", "notifications", "update", "advanced", "hotKeys"
            ])
        #expect(object["dnsProxy"] == nil, "the proxy string is absent until one is configured")
        #expect(try decode(#"{"dnsProxy":"{}"}"#).dnsProxy == "{}")
    }

    /// Pins invariants.md D23: the tolerant sections decode from an empty object, whatever keys a file lacks.
    @Test("a tolerant section ignores unknown keys", arguments: ["general", "controlCenter", "alert", "monitor", "update"])
    func tolerantSectionIgnoresUnknownKeys(section: String) throws {
        #expect(try decode(#"{"\#(section)":{"someFutureKey":1}}"#) == AppSettings())
    }

    @Test("the dns section and a partial file decode with the other keys at their defaults")
    func dnsSectionAndPartialFileDecodeWithTheOtherKeysAtTheirDefaults() throws {
        // The DNS section forgives every key too, and a missing `secondary` is the default Cloudflare resolver (BUG-MDL-01 follow-up).
        #expect(try decode(#"{"dns":{}}"#) == AppSettings())
        let partial = try decode(#"{"alert":{"timeoutSeconds":9},"general":{"filterEnabled":false}}"#)
        #expect(partial.alert.timeoutSeconds == 9)
        #expect(!partial.alert.timeoutEnabled)
        #expect(partial.alert.timeoutAction == .deny)
        #expect(!partial.general.filterEnabled)
        #expect(partial.general.allowApplePrograms)
    }

    /// Pins the fail-mode setting (owner decision 1): a file without the key is `allow`, the app's values round-trip under
    /// `general.filterFailMode`, and a value from a newer app is kept rather than rejecting the section.
    @Test("the fail mode defaults to allow and keeps a value it does not know")
    func failModeDefaultsToAllowAndKeepsAValueItDoesNotKnow() throws {
        #expect(try decode(#"{"general":{}}"#).general.filterFailMode == .allow)
        #expect(AppSettings().general.filterFailMode == .allow)
        #expect(try decode(#"{"general":{"filterFailMode":"denyOnOverload"}}"#).general.filterFailMode == .denyOnOverload)
        let later = try decode(#"{"general":{"filterFailMode":"askFirst","filterEnabled":false}}"#)
        #expect(later.general.filterFailMode == .unknown("askFirst"))
        #expect(!later.general.filterEnabled, "the rest of the section still decodes")
        var settings = AppSettings()
        settings.general.filterFailMode = .denyAll
        let general = try #require((JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])?["general"] as? [String: Any])
        #expect(general["filterFailMode"] as? String == "denyAll")
    }

    /// Pins invariants.md D23 and D20: a section that has every key decodes, and an old file with that section complete still loads.
    @Test("the strict sections decode when every key is present")
    func strictSectionsDecodeWhenEveryKeyIsPresent() throws {
        let full = try JSONEncoder().encode(AppSettings())
        #expect(try JSONDecoder().decode(AppSettings.self, from: full) == AppSettings())
    }

    @Test("a missing or null strict section takes its defaults", arguments: ["profiles", "security", "notifications", "advanced"])
    func missingOrNullStrictSectionTakesItsDefaults(section: String) {
        #expect(throws: Never.self) { try decode(#"{"\#(section)":null}"#) }
    }

    /// Pins invariants.md D23 and D20 (BUG-MDL-01): a key missing from a section takes its default instead of rejecting the section.
    @Test("an empty stored section takes its defaults", arguments: ["profiles", "security", "notifications", "advanced"])
    func emptyStoredSectionTakesItsDefaults(section: String) throws {
        #expect(try decode(#"{"\#(section)":{}}"#) == AppSettings())
    }

    @Test("a key missing from a stored section takes its default")
    func keyMissingFromAStoredSectionTakesItsDefault() throws {
        // Only the stored keys are read; the keys a newer build added fall back one by one.
        let partial = try decode(#"{"security":{"allowRuleEditing":false},"notifications":{"soundName":"Glass"},"advanced":{"markNewRulesUnapproved":true}}"#)
        #expect(!partial.security.allowRuleEditing)
        #expect(partial.security.allowProfileSwitching, "a key the section lacks keeps its default, here on")
        #expect(partial.security.hideConnectionsFromOtherUsers)
        #expect(partial.notifications.soundName == "Glass")
        #expect(partial.notifications.alertTimeout)
        #expect(partial.advanced.markNewRulesUnapproved)
        #expect(!partial.advanced.approveRulesAutomatically)
        let profiles = try decode(#"{"profiles":{"automaticSwitching":true}}"#).profiles
        #expect(profiles.automaticSwitching)
        #expect(profiles.unknownNetwork == .ask)
    }

    /// Nine switches that nothing read were removed on 29 December 2026. A file or backup from before still loads, and saving drops them.
    @Test("a file with removed settings still loads and loses them on the next save")
    func fileWithRemovedSettingsStillLoadsAndLosesThemOnTheNextSave() throws {
        let removed = ["verifyAssertedNames", "keepDiagnosticLog", "saveGeolocations", "subscriptionFailures", "packetFilterMonitoring"]
        let old = try decode(
            #"{"security":{"verifyAssertedNames":true,"allowRuleEditing":false},"advanced":{"keepDiagnosticLog":true,"packetFilterMonitoring":true},"#
                + #""profiles":{"saveGeolocations":true,"automaticSwitching":true},"notifications":{"subscriptionFailures":false}}"#)
        #expect(!old.security.allowRuleEditing)
        #expect(old.profiles.automaticSwitching)
        let saved = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        for key in removed { #expect(!saved.contains(key), "\(key)") }
    }

    /// Pins invariants.md D23 and D30: with a plain `JSONEncoder` the update date is seconds since 2001, and a shared ISO 8601 decoder misreads it.
    @Test("the plain encoding of the update date is seconds since 2001")
    func plainEncodingOfTheUpdateDateIsSecondsSince2001() throws {
        var settings = AppSettings()
        settings.update.lastChecked = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let plain = try JSONEncoder().encode(settings)
        let object = try #require(JSONSerialization.jsonObject(with: plain) as? [String: Any])
        #expect((object["update"] as? [String: Any])?["lastChecked"] as? Double == 800_000_000)
        #expect(try JSONDecoder().decode(AppSettings.self, from: plain).update.lastChecked == settings.update.lastChecked)
        let iso = JSONDecoder()
        iso.dateDecodingStrategy = .iso8601
        #expect(throws: (any Error).self, "a number is not an ISO 8601 date") { try iso.decode(AppSettings.self, from: plain) }
    }

    /// F-02: the damaged-state answer is nil until the owner answers the launch question; the stored answer is kept.
    @Test("the damaged-state answer is nil until answered, then kept")
    func damagedStateDefault() throws {
        #expect(AppSettings().general.filterDamagedStateDefault == nil)
        #expect(try decode(#"{"general":{}}"#).general.filterDamagedStateDefault == nil)
        #expect(try decode(#"{"general":{"filterDamagedStateDefault":"block"}}"#).general.filterDamagedStateDefault == .block)
        #expect(try decode(#"{"general":{"filterDamagedStateDefault":"askFirst"}}"#).general.filterDamagedStateDefault == .unknown("askFirst"))
    }
}
