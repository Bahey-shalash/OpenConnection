import FileSystemPort
import Foundation
import SharedTestSupport
import Testing

@testable import DaemonHost

/// Pins the daemon settings file (`settings.json`, invariants.md D16): its key names, which keys are optional, the defaults of
/// an old file without the newer keys, and the 64 KiB limit. The committed files are `Tests/Golden/Settings/*.json`.
struct DaemonSettingsGoldenTests {
    private let scratch = ScratchFolder("daemon-settings-golden")
    private let topic = "Settings"

    private func currentSettings() -> DaemonSettings {
        DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.filter",
            agentTeam: "A1B2C3D4E5", agentBundleIdentifier: "local.openconnection.app",
            providerMachService: "local.openconnection.policy.provider", agentMachService: "local.openconnection.policy.agent",
            configurationPath: "/Library/Application Support/OpenConnection/configuration.enc",
            historyPath: "/Library/Application Support/OpenConnection/history.enc",
            keychainAccount: "master-v1", keyIdentifier: "configuration-v1", activeProfileID: "home", historySaveIntervalSeconds: 60,
            settingsPath: "/Library/Application Support/OpenConnection/settings.enc",
            trafficStatsPath: "/Library/Application Support/OpenConnection/history.enc.traffic",
            subscriptionsPath: "/Library/Application Support/OpenConnection/subscriptions",
            subscriptionsEnabled: true, configurationWriterUserIDs: [501], expiryIntervalSeconds: 1,
            statePath: "/Library/Application Support/OpenConnection/state.enc",
            generationCounterPath: "/Library/Application Support/OpenConnection-counter/generation",
            generationCounterKeychainAccount: "traffic-generation-v1", networkDiscoveryEnabled: true,
            configurationKeyIdentifier: "configuration-v1", configurationKeychainAccount: "configuration-v1",
            applicationChangeProtection: true, codeRequirementsPath: "/Library/Application Support/OpenConnection/requirements.enc",
            lifecycleMachService: "local.openconnection.policy.lifecycle", lifecycleTeam: "A1B2C3D4E5",
            lifecycleBundleIdentifier: "local.openconnection.endpointsecurity", cliBundleIdentifier: "local.openconnection.cli",
            geoEnabled: true, geoUpdatesEnabled: false,
            geoPath: "/Library/Application Support/OpenConnection/geo",
            geoSeedPath: "/Applications/OpenConnection.app/Contents/Library/LaunchServices/geoip.ocgeo")
    }

    private func encode(_ settings: DaemonSettings) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(settings)
    }

    private func writeSettings(_ bytes: Data) throws -> URL {
        let file = try scratch.privateDirectory().appendingPathComponent("settings.json")
        try bytes.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }

    /// Pins invariants.md D16: the current key names and values decode to the expected settings, which validate.
    @Test("the current golden decodes into the expected settings")
    func currentGoldenDecodesIntoTheExpectedSettings() throws {
        let golden = try GoldenFile.data(topic, "settings-current.json", record: { try encode(currentSettings()) })
        let decoded = try JSONDecoder().decode(DaemonSettings.self, from: golden)
        #expect(decoded.providerTeam == "A1B2C3D4E5")
        #expect(decoded.providerBundleIdentifier == "local.openconnection.filter")
        #expect(decoded.agentBundleIdentifier == "local.openconnection.app")
        #expect(decoded.providerMachService == "local.openconnection.policy.provider")
        #expect(decoded.agentMachService == "local.openconnection.policy.agent")
        #expect(decoded.configurationPath == "/Library/Application Support/OpenConnection/configuration.enc")
        #expect(decoded.historyPath == "/Library/Application Support/OpenConnection/history.enc")
        #expect(decoded.keychainAccount == "master-v1")
        #expect(decoded.keyIdentifier == "configuration-v1")
        #expect(decoded.activeProfileID == "home")
        #expect(decoded.historySaveIntervalSeconds == 60)
        #expect(decoded.configurationWriterUserIDs == [501])
        #expect(decoded.expiryIntervalSeconds == 1)
        #expect(decoded.generationCounterKeychainAccount == "traffic-generation-v1")
        #expect(decoded.configurationKeychainAccount == "configuration-v1")
        #expect(decoded.lifecycleBundleIdentifier == "local.openconnection.endpointsecurity")
        #expect(decoded.cliBundleIdentifier == "local.openconnection.cli")
        #expect(decoded.geoEnabled == true)
        #expect(decoded.geoUpdatesEnabled == false)
        #expect(decoded.geoSeedPath == "/Applications/OpenConnection.app/Contents/Library/LaunchServices/geoip.ocgeo")
        #expect(decoded.agentBundleIdentifiers == ["local.openconnection.app", "local.openconnection.cli"])
        #expect(throws: Never.self) { try decoded.validate() }
    }

    /// Pins invariants.md D16: encoding the expected settings reproduces the committed golden bytes (sorted keys, pretty printed).
    @Test("the expected settings encode to the golden bytes")
    func expectedSettingsEncodeToTheGoldenBytes() throws {
        let golden = try GoldenFile.data(topic, "settings-current.json", record: { try encode(currentSettings()) })
        #expect(try encode(currentSettings()) == golden)
    }

    /// Pins invariants.md D16: a file without the geolocation keys (written before 27 October 2026) still loads. Locations are on
    /// and updates are off, so the daemon never contacts the download host of its own accord.
    @Test("an old file without geolocation keys keeps locations on and updates off")
    func oldFileWithoutGeolocationKeysKeepsLocationsOnAndUpdatesOff() throws {
        let golden = try GoldenFile.read(topic, "settings-without-geo-keys.json")
        let decoded = try JSONDecoder().decode(DaemonSettings.self, from: golden)
        #expect(decoded.geoEnabled == nil)
        #expect(decoded.geoUpdatesEnabled == nil, "an absent key stays nil; the daemon reads nil as off")
        #expect(decoded.geoPath == nil)
        #expect(decoded.geoSeedPath == nil)
        #expect((decoded.geoEnabled ?? true) == true)
        #expect((decoded.geoUpdatesEnabled ?? false) == false)
        #expect(decoded.resolvedGeoPath == "/Library/Application Support/OpenConnection/configuration.enc.geo")
        #expect(throws: Never.self) { try decoded.validate() }
    }

    /// Pins invariants.md D16: the required keys have no default, so a file without one stops decoding.
    @Test("a file without a required key stops decoding")
    func fileWithoutARequiredKeyStopsDecoding() throws {
        var object = try JSONSerialization.jsonObject(with: try GoldenFile.read(topic, "settings-without-geo-keys.json"))
        var dictionary = try #require(object as? [String: Any])
        dictionary.removeValue(forKey: "historySaveIntervalSeconds")
        object = dictionary
        #expect(throws: (any Error).self) { try JSONDecoder().decode(DaemonSettings.self, from: JSONSerialization.data(withJSONObject: object)) }
    }

    /// Pins invariants.md D16: the settings file is read only when it is at most 65,536 bytes.
    @Test("the settings file is read only up to 65536 bytes")
    func settingsFileIsReadOnlyUpTo65536Bytes() throws {
        let golden = try GoldenFile.read(topic, "settings-without-geo-keys.json")
        let padding = 65_536 - golden.count
        #expect(padding > 0)
        let atLimit = golden + Data(repeating: 0x20, count: padding)
        #expect(atLimit.count == 65_536)
        #expect(throws: Never.self) { try DaemonSettings.load(from: try writeSettings(atLimit), fileSystem: LiveFileSystem()) }
        let overLimit = atLimit + Data(" ".utf8)
        #expect(throws: DaemonHostError.invalidSettings("Settings file too large")) {
            try DaemonSettings.load(from: try writeSettings(overLimit), fileSystem: LiveFileSystem())
        }
    }
}
