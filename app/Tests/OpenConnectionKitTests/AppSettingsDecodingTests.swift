import XCTest
@testable import OpenConnectionKit

/// `AppSettings` decoding: which sections forgive a missing key and which do not.
final class AppSettingsDecodingTests: XCTestCase {
    private func decode(_ json: String) throws -> AppSettings { try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)) }

    /// Pins invariants.md D23: the section names, and that an empty object (an old file) decodes to the defaults.
    func testAnEmptyFileDecodesToTheDefaultsAndTheSectionsKeepTheirNames() throws {
        XCTAssertEqual(try decode("{}"), AppSettings())
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any])
        XCTAssertEqual(
            Set(object.keys),
            ["general", "controlCenter", "alert", "monitor", "profiles", "security", "dns", "notifications", "update", "advanced", "hotKeys"])
        XCTAssertNil(object["dnsProxy"], "the proxy string is absent until one is configured")
        XCTAssertEqual(try decode(#"{"dnsProxy":"{}"}"#).dnsProxy, "{}")
    }

    /// Pins invariants.md D23: the tolerant sections decode from an empty object, whatever keys a file lacks.
    func testTheTolerantSectionsDecodeFromAnEmptyObjectAndIgnoreUnknownKeys() throws {
        for section in ["general", "controlCenter", "alert", "monitor", "update"] {
            XCTAssertEqual(try decode(#"{"\#(section)":{"someFutureKey":1}}"#), AppSettings(), section)
        }
        // The DNS section forgives every key too, and a missing `secondary` is the default Cloudflare resolver (BUG-MDL-01 follow-up).
        XCTAssertEqual(try decode(#"{"dns":{}}"#), AppSettings())
        let partial = try decode(#"{"alert":{"timeoutSeconds":9},"general":{"filterEnabled":false}}"#)
        XCTAssertEqual(partial.alert.timeoutSeconds, 9)
        XCTAssertFalse(partial.alert.timeoutEnabled)
        XCTAssertEqual(partial.alert.timeoutAction, .deny)
        XCTAssertFalse(partial.general.filterEnabled)
        XCTAssertTrue(partial.general.allowApplePrograms)
    }

    /// Pins invariants.md D23 and D20: a section that has every key decodes, and an old file with that section complete still loads.
    func testTheStrictSectionsDecodeWhenEveryKeyIsPresent() throws {
        let full = try JSONEncoder().encode(AppSettings())
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: full), AppSettings())
        for section in ["profiles", "security", "notifications", "advanced"] {
            XCTAssertNoThrow(try decode(#"{"\#(section)":null}"#), "a missing or null section takes its defaults: \(section)")
        }
    }

    /// Pins invariants.md D23 and D20 (BUG-MDL-01): a key missing from a section takes its default instead of rejecting the section.
    func testAKeyMissingFromAStoredSectionTakesItsDefault() throws {
        for section in ["profiles", "security", "notifications", "advanced"] {
            XCTAssertEqual(try decode(#"{"\#(section)":{}}"#), AppSettings(), section)
        }
        // Only the stored keys are read; the keys a newer build added fall back one by one.
        let partial = try decode(#"{"security":{"allowRuleEditing":false},"notifications":{"soundName":"Glass"},"advanced":{"keepDiagnosticLog":true}}"#)
        XCTAssertFalse(partial.security.allowRuleEditing)
        XCTAssertTrue(partial.security.allowProfileSwitching, "a key the section lacks keeps its default, here on")
        XCTAssertTrue(partial.security.hideConnectionsFromOtherUsers)
        XCTAssertEqual(partial.notifications.soundName, "Glass")
        XCTAssertTrue(partial.notifications.alertTimeout)
        XCTAssertTrue(partial.advanced.keepDiagnosticLog)
        XCTAssertFalse(partial.advanced.approveRulesAutomatically)
        let profiles = try decode(#"{"profiles":{"automaticSwitching":true}}"#).profiles
        XCTAssertTrue(profiles.automaticSwitching)
        XCTAssertEqual(profiles.unknownNetwork, .ask)
    }

    /// Pins invariants.md D23 and D30: with a plain `JSONEncoder` the update date is seconds since 2001, and a shared ISO 8601 decoder misreads it.
    func testThePlainEncodingOfTheUpdateDateIsSecondsSince2001() throws {
        var settings = AppSettings()
        settings.update.lastChecked = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let plain = try JSONEncoder().encode(settings)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: plain) as? [String: Any])
        XCTAssertEqual((object["update"] as? [String: Any])?["lastChecked"] as? Double, 800_000_000)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: plain).update.lastChecked, settings.update.lastChecked)
        let iso = JSONDecoder()
        iso.dateDecodingStrategy = .iso8601
        XCTAssertThrowsError(try iso.decode(AppSettings.self, from: plain), "a number is not an ISO 8601 date")
    }
}
