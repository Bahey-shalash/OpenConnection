import Foundation
import XCTest
import FileSystemPort
@testable import DaemonHost

/// Pins the daemon settings file (`settings.json`, invariants.md D16): its key names, which keys are optional, the defaults of
/// an old file without the newer keys, and the 64 KiB limit.
final class DaemonSettingsGoldenTests: XCTestCase {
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
        let folder = URL(fileURLWithPath: "/private/tmp/daemon-settings-golden-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        TestDirectoryCleanup.track(folder)
        let file = folder.appendingPathComponent("settings.json")
        try bytes.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }

    /// Pins invariants.md D16: the current key names and values decode to the expected settings, which validate.
    func testCurrentGoldenDecodesIntoTheExpectedSettings() throws {
        let golden = try GoldenFile.load("Settings/settings-current.json", recording: try encode(currentSettings()))
        let decoded = try JSONDecoder().decode(DaemonSettings.self, from: golden)
        XCTAssertEqual(decoded.providerTeam, "A1B2C3D4E5")
        XCTAssertEqual(decoded.providerBundleIdentifier, "local.openconnection.filter")
        XCTAssertEqual(decoded.agentBundleIdentifier, "local.openconnection.app")
        XCTAssertEqual(decoded.providerMachService, "local.openconnection.policy.provider")
        XCTAssertEqual(decoded.agentMachService, "local.openconnection.policy.agent")
        XCTAssertEqual(decoded.configurationPath, "/Library/Application Support/OpenConnection/configuration.enc")
        XCTAssertEqual(decoded.historyPath, "/Library/Application Support/OpenConnection/history.enc")
        XCTAssertEqual(decoded.keychainAccount, "master-v1")
        XCTAssertEqual(decoded.keyIdentifier, "configuration-v1")
        XCTAssertEqual(decoded.activeProfileID, "home")
        XCTAssertEqual(decoded.historySaveIntervalSeconds, 60)
        XCTAssertEqual(decoded.configurationWriterUserIDs, [501])
        XCTAssertEqual(decoded.expiryIntervalSeconds, 1)
        XCTAssertEqual(decoded.generationCounterKeychainAccount, "traffic-generation-v1")
        XCTAssertEqual(decoded.configurationKeychainAccount, "configuration-v1")
        XCTAssertEqual(decoded.lifecycleBundleIdentifier, "local.openconnection.endpointsecurity")
        XCTAssertEqual(decoded.cliBundleIdentifier, "local.openconnection.cli")
        XCTAssertEqual(decoded.geoEnabled, true)
        XCTAssertEqual(decoded.geoUpdatesEnabled, false)
        XCTAssertEqual(decoded.geoSeedPath, "/Applications/OpenConnection.app/Contents/Library/LaunchServices/geoip.ocgeo")
        XCTAssertEqual(decoded.agentBundleIdentifiers, ["local.openconnection.app", "local.openconnection.cli"])
        XCTAssertNoThrow(try decoded.validate())
    }

    /// Pins invariants.md D16: encoding the expected settings reproduces the committed golden bytes (sorted keys, pretty printed).
    func testExpectedSettingsEncodeToTheGoldenBytes() throws {
        let golden = try GoldenFile.load("Settings/settings-current.json", recording: try encode(currentSettings()))
        XCTAssertEqual(try encode(currentSettings()), golden)
    }

    /// Pins invariants.md D16: a file without the geolocation keys (written before 27 October 2026) still loads. Locations are on
    /// and updates are off, so the daemon never contacts the download host of its own accord.
    func testOldFileWithoutGeoKeysKeepsLocationsOnAndUpdatesOff() throws {
        let golden = try GoldenFile.load("Settings/settings-without-geo-keys.json", recording: nil)
        let decoded = try JSONDecoder().decode(DaemonSettings.self, from: golden)
        XCTAssertNil(decoded.geoEnabled)
        XCTAssertNil(decoded.geoUpdatesEnabled, "an absent key stays nil; the daemon reads nil as off")
        XCTAssertNil(decoded.geoPath)
        XCTAssertNil(decoded.geoSeedPath)
        XCTAssertEqual(decoded.geoEnabled ?? true, true)
        XCTAssertEqual(decoded.geoUpdatesEnabled ?? false, false)
        XCTAssertEqual(decoded.resolvedGeoPath, "/Library/Application Support/OpenConnection/configuration.enc.geo")
        XCTAssertNoThrow(try decoded.validate())
    }

    /// Pins invariants.md D16: the required keys have no default, so a file without one stops decoding.
    func testMissingRequiredKeyStopsDecoding() throws {
        var object = try JSONSerialization.jsonObject(with: try GoldenFile.load("Settings/settings-without-geo-keys.json", recording: nil))
        var dictionary = try XCTUnwrap(object as? [String: Any])
        dictionary.removeValue(forKey: "historySaveIntervalSeconds")
        object = dictionary
        XCTAssertThrowsError(try JSONDecoder().decode(DaemonSettings.self, from: JSONSerialization.data(withJSONObject: object)))
    }

    /// Pins invariants.md D16: the settings file is read only when it is at most 65,536 bytes.
    func testSettingsFileIsLimitedTo65536Bytes() throws {
        let golden = try GoldenFile.load("Settings/settings-without-geo-keys.json", recording: nil)
        let padding = 65_536 - golden.count
        XCTAssertGreaterThan(padding, 0)
        let atLimit = golden + Data(repeating: 0x20, count: padding)
        XCTAssertEqual(atLimit.count, 65_536)
        XCTAssertNoThrow(try DaemonSettings.load(from: try writeSettings(atLimit), fileSystem: LiveFileSystem()))
        let overLimit = atLimit + Data(" ".utf8)
        XCTAssertThrowsError(try DaemonSettings.load(from: try writeSettings(overLimit), fileSystem: LiveFileSystem())) {
            XCTAssertEqual($0 as? DaemonHostError, .invalidSettings("Settings file too large"))
        }
    }
}
