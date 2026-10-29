import Foundation
import XCTest
@testable import DaemonHost

/// Pins the shape of the daemon settings file (invariants.md D16) beyond the two golden files: a decoded file encodes back to the same
/// bytes, an absent optional key stays absent, a wrongly typed value stops decoding, every validation rule keeps its message, and each
/// default resolves as before. These hold the file's keys and rules still while `DaemonSettings` is grouped into nested values.
final class DaemonSettingsShapeTests: XCTestCase {
    private func goldenObject(_ name: String = "settings-current.json") throws -> [String: Any] {
        let data = try GoldenFile.load("Settings/\(name)", recording: nil)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func decode(_ object: [String: Any]) throws -> DaemonSettings {
        try JSONDecoder().decode(DaemonSettings.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func encode(_ settings: DaemonSettings) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(settings)
    }

    /// Pins invariants.md D16: decoding the committed file and encoding it again gives the same bytes, so no key is renamed, dropped or added.
    func testTheCurrentGoldenRoundTripsByteForByte() throws {
        let golden = try GoldenFile.load("Settings/settings-current.json", recording: nil)
        let decoded = try JSONDecoder().decode(DaemonSettings.self, from: golden)
        XCTAssertEqual(try encode(decoded), golden)
    }

    /// Pins invariants.md D16: a key a file leaves out is not written back, so an old file stays an old file.
    func testAbsentOptionalKeysAreNotWritten() throws {
        let old = try goldenObject("settings-without-geo-keys.json")
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: try encode(try decode(old))) as? [String: Any])
        XCTAssertEqual(Set(written.keys), Set(old.keys))
    }

    /// Pins invariants.md D16: an optional key set to `null` reads as absent.
    func testANullOptionalKeyReadsAsAbsent() throws {
        var object = try goldenObject("settings-without-geo-keys.json")
        object["geoEnabled"] = NSNull()
        object["cliBundleIdentifier"] = NSNull()
        let decoded = try decode(object)
        XCTAssertNil(decoded.geoEnabled)
        XCTAssertNil(decoded.cliBundleIdentifier)
        XCTAssertEqual(decoded.agentBundleIdentifiers, [decoded.agentBundleIdentifier])
    }

    /// Pins invariants.md D16: a value of the wrong type, for a required or an optional key, stops decoding instead of falling back.
    func testAWronglyTypedValueStopsDecoding() throws {
        let wrong: [(String, Any)] = [("geoEnabled", "yes"), ("expiryIntervalSeconds", "1"), ("configurationWriterUserIDs", "501"), ("providerTeam", 7)]
        for (key, value) in wrong {
            var object = try goldenObject()
            object[key] = value
            XCTAssertThrowsError(try decode(object), key)
        }
    }

    /// Pins invariants.md D16: a key this version does not know is ignored, so a newer file still loads.
    func testAnUnknownKeyIsIgnored() throws {
        var object = try goldenObject()
        object["somethingFromTheFuture"] = true
        XCTAssertNoThrow(try decode(object).validate())
    }

    private struct Refusal {
        var name: String
        var change: @Sendable (inout [String: Any]) -> Void
        var message: String?
    }

    private static let refusals: [Refusal] = [
        Refusal(
            name: "provider and agent share a bundle identifier", change: { $0["agentBundleIdentifier"] = $0["providerBundleIdentifier"] },
            message: "Provider and agent bundle pins must be separate"),
        Refusal(name: "the command line tool is the app", change: { $0["cliBundleIdentifier"] = $0["agentBundleIdentifier"] }, message: nil),
        Refusal(
            name: "the command line tool is the lifecycle role", change: { $0["cliBundleIdentifier"] = $0["lifecycleBundleIdentifier"] },
            message: "The command line tool needs its own bundle identifier"),
        Refusal(name: "a provider team that is not a team", change: { $0["providerTeam"] = "*" }, message: nil),
        Refusal(
            name: "a Mach label outside the namespace", change: { $0["providerMachService"] = "other.service" },
            message: "Mach service labels require exact local.openconnection namespace names"),
        Refusal(
            name: "an agent label with a double dot", change: { $0["agentMachService"] = "local.openconnection..agent" },
            message: "Mach service labels require exact local.openconnection namespace names"),
        Refusal(
            name: "provider and agent share a Mach service", change: { $0["agentMachService"] = $0["providerMachService"] },
            message: "Provider and agent Mach services must differ"),
        Refusal(
            name: "a relative configuration path", change: { $0["configurationPath"] = "relative/configuration.enc" },
            message: "Distinct absolute configuration/history paths required"),
        Refusal(
            name: "history at the configuration path", change: { $0["historyPath"] = $0["configurationPath"] },
            message: "Distinct absolute configuration/history paths required"),
        Refusal(
            name: "a NUL in the history path", change: { $0["historyPath"] = "/tmp/history\0.enc" },
            message: "Distinct absolute configuration/history paths required"),
        Refusal(
            name: "settings at the history path", change: { $0["settingsPath"] = $0["historyPath"] },
            message: "Configuration, history, settings, traffic and subscription locations must be distinct absolute paths"),
        Refusal(
            name: "a relative state path", change: { $0["statePath"] = "state.enc" },
            message: "Configuration, history, settings, traffic and subscription locations must be distinct absolute paths"),
        Refusal(
            name: "geolocation at the state path", change: { $0["geoPath"] = $0["statePath"] },
            message: "The geolocation directory must be an absolute path of its own"),
        Refusal(
            name: "geolocation inside the statistics directory", change: { $0["geoPath"] = "\($0["trafficStatsPath"] as! String)/geo" },
            message: "The geolocation directory must be an absolute path of its own"),
        Refusal(
            name: "a relative geolocation seed", change: { $0["geoSeedPath"] = "geoip.ocgeo" },
            message: "The geolocation seed must be an absolute path"),
        Refusal(
            name: "the generation counter inside the statistics directory",
            change: { $0["generationCounterPath"] = "\($0["trafficStatsPath"] as! String)/generation" },
            message: "The generation counter must be an absolute path outside the statistics directory"),
        Refusal(
            name: "an empty generation counter account", change: { $0["generationCounterKeychainAccount"] = "" },
            message: "Invalid generation counter Keychain account"),
        Refusal(
            name: "a lifecycle role without its team", change: { $0.removeValue(forKey: "lifecycleTeam") },
            message: "The lifecycle Mach service, team and bundle identifier are set together"),
        Refusal(
            name: "a lifecycle service shared with the agent", change: { $0["lifecycleMachService"] = $0["agentMachService"] },
            message: "The lifecycle role needs its own Mach service and bundle pin"),
        Refusal(
            name: "a lifecycle bundle shared with the provider", change: { $0["lifecycleBundleIdentifier"] = $0["providerBundleIdentifier"] },
            message: "The lifecycle role needs its own Mach service and bundle pin"),
        Refusal(
            name: "a configuration key identifier with a space", change: { $0["configurationKeyIdentifier"] = "configuration v2" },
            message: "Invalid configuration key identifier"),
        Refusal(
            name: "a configuration Keychain account with a slash", change: { $0["configurationKeychainAccount"] = "a/b" },
            message: "Invalid configuration Keychain account"),
        Refusal(name: "an expiry interval of 0", change: { $0["expiryIntervalSeconds"] = 0 }, message: "Expiry interval must be 1...60 seconds"),
        Refusal(name: "an expiry interval of 61", change: { $0["expiryIntervalSeconds"] = 61 }, message: "Expiry interval must be 1...60 seconds"),
        Refusal(
            name: "a history save interval of 0", change: { $0["historySaveIntervalSeconds"] = 0 },
            message: "History save interval must be 1...3600 seconds"),
        Refusal(
            name: "a history save interval of 3601", change: { $0["historySaveIntervalSeconds"] = 3601 },
            message: "History save interval must be 1...3600 seconds"),
        Refusal(name: "a Keychain account that is not a token", change: { $0["keychainAccount"] = "credential/other" }, message: nil)
    ]

    /// Pins invariants.md D16 and D57: each rule of `validate` refuses what it refused, with the message it gave.
    func testEveryValidationRuleKeepsItsMessage() throws {
        XCTAssertNoThrow(try decode(try goldenObject()).validate())
        for refusal in Self.refusals {
            var object = try goldenObject()
            refusal.change(&object)
            let settings: DaemonSettings
            do { settings = try decode(object) } catch { continue }
            XCTAssertThrowsError(try settings.validate(), refusal.name) { error in
                guard let message = refusal.message else { return }
                XCTAssertEqual(error as? DaemonHostError, .invalidSettings(message), refusal.name)
            }
        }
    }

    /// Pins invariants.md D16: the limits themselves are allowed (an expiry of 1 and 60, a save interval of 1 and 3600).
    func testTheIntervalLimitsAreInclusive() throws {
        for (key, values) in [("expiryIntervalSeconds", [1, 60]), ("historySaveIntervalSeconds", [1, 3600])] {
            for value in values {
                var object = try goldenObject()
                object[key] = value
                XCTAssertNoThrow(try decode(object).validate(), "\(key) \(value)")
            }
        }
    }

    /// Pins invariants.md D16: with no optional key, each location sits next to the file it derives from, each key name falls back to
    /// the first, the expiry interval is 1 s and the agent pin lists the app alone.
    func testDefaultsResolveFromTheRequiredKeys() throws {
        let settings = try decode(try goldenObject("settings-without-geo-keys.json"))
        let base = "/Library/Application Support/OpenConnection"
        XCTAssertEqual(settings.resolvedSettingsPath, base + "/configuration.enc.settings")
        XCTAssertEqual(settings.resolvedStatePath, base + "/configuration.enc.state")
        XCTAssertEqual(settings.resolvedCodeRequirementsPath, base + "/configuration.enc.coderequirements")
        XCTAssertEqual(settings.resolvedSubscriptionsPath, base + "/configuration.enc.subscriptions")
        XCTAssertEqual(settings.resolvedGeoPath, base + "/configuration.enc.geo")
        XCTAssertEqual(settings.resolvedTrafficStatsPath, base + "/history.enc.traffic")
        XCTAssertEqual(settings.resolvedConfigurationKeyIdentifier, "configuration-v1")
        XCTAssertEqual(settings.resolvedConfigurationKeychainAccount, "master-v1")
        XCTAssertEqual(settings.resolvedExpiryInterval, 1)
        XCTAssertEqual(settings.agentBundleIdentifiers, ["local.openconnection.app"])
        XCTAssertNil(settings.subscriptionsEnabled)
        XCTAssertNil(settings.networkDiscoveryEnabled)
        XCTAssertNil(settings.applicationChangeProtection)
        XCTAssertNil(settings.configurationWriterUserIDs)
    }

    /// Pins invariants.md D16: a path or key name the file gives wins over its default.
    func testGivenValuesWinOverDefaults() throws {
        let settings = try decode(try goldenObject())
        XCTAssertEqual(settings.resolvedSettingsPath, "/Library/Application Support/OpenConnection/settings.enc")
        XCTAssertEqual(settings.resolvedStatePath, "/Library/Application Support/OpenConnection/state.enc")
        XCTAssertEqual(settings.resolvedCodeRequirementsPath, "/Library/Application Support/OpenConnection/requirements.enc")
        XCTAssertEqual(settings.resolvedGeoPath, "/Library/Application Support/OpenConnection/geo")
        XCTAssertEqual(settings.resolvedConfigurationKeychainAccount, "configuration-v1")
        XCTAssertEqual(settings.agentBundleIdentifiers, ["local.openconnection.app", "local.openconnection.cli"])
    }
}
