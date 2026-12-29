import Foundation
import SharedTestSupport
import Testing

@testable import DaemonHost

/// The shape of the daemon settings file (invariants.md D16) beyond the two golden files: a decoded file encodes back to the same
/// bytes, an absent optional key stays absent, a wrongly typed value stops decoding, every validation rule keeps its message, and each
/// default resolves as before. These hold the file's keys and rules still while `DaemonSettings` is grouped into nested values.
extension DaemonSettingsTests {
    private func goldenObject(
        _ name: String = "settings-current.json", filePath: String = #filePath, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> [String: Any] {
        let data = try GoldenFile.read("Settings", name, filePath: filePath, sourceLocation: sourceLocation)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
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
    @Test("the current golden decodes and encodes back to the same bytes")
    func currentGoldenRoundTripsByteForByte() throws {
        let golden = try GoldenFile.read("Settings", "settings-current.json")
        let decoded = try JSONDecoder().decode(DaemonSettings.self, from: golden)
        #expect(try encode(decoded) == golden)
    }

    /// Pins invariants.md D16: a key a file leaves out is not written back, so an old file stays an old file.
    @Test("an absent optional key is not written back")
    func absentOptionalKeyIsNotWrittenBack() throws {
        let old = try goldenObject("settings-without-geo-keys.json")
        let written = try #require(JSONSerialization.jsonObject(with: try encode(try decode(old))) as? [String: Any])
        #expect(Set(written.keys) == Set(old.keys))
    }

    /// Pins invariants.md D16: an optional key set to `null` reads as absent.
    @Test("a null optional key reads as absent")
    func nullOptionalKeyReadsAsAbsent() throws {
        var object = try goldenObject("settings-without-geo-keys.json")
        object["geoEnabled"] = NSNull()
        object["cliBundleIdentifier"] = NSNull()
        let decoded = try decode(object)
        #expect(decoded.geoEnabled == nil)
        #expect(decoded.cliBundleIdentifier == nil)
        #expect(decoded.agentBundleIdentifiers == [decoded.agentBundleIdentifier])
    }

    private struct WrongValue: Sendable, CustomTestStringConvertible {
        var key: String
        var value: any Sendable
        var testDescription: String { key }
    }

    private static let wrongValues: [WrongValue] = [
        WrongValue(key: "geoEnabled", value: "yes"), WrongValue(key: "expiryIntervalSeconds", value: "1"),
        WrongValue(key: "configurationWriterUserIDs", value: "501"), WrongValue(key: "providerTeam", value: 7)
    ]

    /// Pins invariants.md D16: a value of the wrong type, for a required or an optional key, stops decoding instead of falling back.
    @Test("a wrongly typed value stops decoding", arguments: wrongValues)
    private func wronglyTypedValueStopsDecoding(wrong: WrongValue) throws {
        var object = try goldenObject()
        object[wrong.key] = wrong.value
        #expect(throws: (any Error).self, "\(wrong.key)") { try decode(object) }
    }

    /// Pins invariants.md D16: a key this version does not know is ignored, so a newer file still loads.
    @Test("an unknown key is ignored")
    func unknownKeyIsIgnored() throws {
        var object = try goldenObject()
        object["somethingFromTheFuture"] = true
        #expect(throws: Never.self) { try decode(object).validate() }
    }

    private struct Refusal: Sendable, CustomTestStringConvertible {
        var name: String
        var change: @Sendable (inout [String: Any]) -> Void
        var message: String?
        var testDescription: String { name }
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

    /// Pins invariants.md D16 and D57: each rule of `validate` refuses what it refused, with the message it gave. A change that stops the
    /// file from decoding at all is refused earlier, which is as good.
    @Test("each validation rule refuses what it refused, with its message", arguments: refusals)
    private func validationRuleRefusesWhatItRefusedWithItsMessage(refusal: Refusal) throws {
        #expect(throws: Never.self) { try decode(try goldenObject()).validate() }
        var object = try goldenObject()
        refusal.change(&object)
        guard let settings = try? decode(object) else { return }
        let error = #expect(throws: (any Error).self, "\(refusal.name)") { try settings.validate() }
        guard let message = refusal.message else { return }
        #expect(error as? DaemonHostError == .invalidSettings(message), "\(refusal.name)")
    }

    /// Pins invariants.md D16: the limits themselves are allowed (an expiry of 1 and 60, a save interval of 1 and 3600).
    @Test(
        "the interval limits are inclusive",
        arguments: [("expiryIntervalSeconds", 1), ("expiryIntervalSeconds", 60), ("historySaveIntervalSeconds", 1), ("historySaveIntervalSeconds", 3600)])
    private func intervalLimitsAreInclusive(key: String, value: Int) throws {
        var object = try goldenObject()
        object[key] = value
        #expect(throws: Never.self, "\(key) \(value)") { try decode(object).validate() }
    }

    /// Pins invariants.md D16: with no optional key, each location sits next to the file it derives from, each key name falls back to
    /// the first, the expiry interval is 1 s and the agent pin lists the app alone.
    @Test("with no optional key each location sits next to the file it derives from")
    func withNoOptionalKeyEachLocationSitsNextToTheFileItDerivesFrom() throws {
        let settings = try decode(try goldenObject("settings-without-geo-keys.json"))
        let base = "/Library/Application Support/OpenConnection"
        #expect(settings.resolvedSettingsPath == base + "/configuration.enc.settings")
        #expect(settings.resolvedStatePath == base + "/configuration.enc.state")
        #expect(settings.resolvedCodeRequirementsPath == base + "/configuration.enc.coderequirements")
        #expect(settings.resolvedAccessLogPath == base + "/configuration.enc.access")
        #expect(settings.resolvedSubscriptionsPath == base + "/configuration.enc.subscriptions")
        #expect(settings.resolvedGeoPath == base + "/configuration.enc.geo")
        #expect(settings.resolvedTrafficStatsPath == base + "/history.enc.traffic")
        #expect(settings.resolvedConfigurationKeyIdentifier == "configuration-v1")
        #expect(settings.resolvedConfigurationKeychainAccount == "master-v1")
        #expect(settings.resolvedExpiryInterval == 1)
        #expect(settings.agentBundleIdentifiers == ["local.openconnection.app"])
        #expect(settings.subscriptionsEnabled == nil)
        #expect(settings.networkDiscoveryEnabled == nil)
        #expect(settings.applicationChangeProtection == nil)
        #expect(settings.configurationWriterUserIDs == nil)
    }

    /// Pins invariants.md D16: a path or key name the file gives wins over its default.
    @Test("a path or key name the file gives wins over its default")
    func pathOrKeyNameTheFileGivesWinsOverItsDefault() throws {
        let settings = try decode(try goldenObject())
        #expect(settings.resolvedSettingsPath == "/Library/Application Support/OpenConnection/settings.enc")
        #expect(settings.resolvedStatePath == "/Library/Application Support/OpenConnection/state.enc")
        #expect(settings.resolvedCodeRequirementsPath == "/Library/Application Support/OpenConnection/requirements.enc")
        #expect(settings.resolvedGeoPath == "/Library/Application Support/OpenConnection/geo")
        #expect(settings.resolvedConfigurationKeychainAccount == "configuration-v1")
        #expect(settings.agentBundleIdentifiers == ["local.openconnection.app", "local.openconnection.cli"])
    }
}
