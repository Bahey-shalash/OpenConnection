import Foundation
import XCTest

/// Pins the daemon settings template that the app ships (invariants.md D17): its values, its keys and the team placeholder.
/// The template is generated, so the team fields may carry the team of the last `--team` run; they must match each other and be
/// either the placeholder or a team ID.
final class DaemonSettingsTemplateTests: XCTestCase {
    /// Every key the daemon's settings file may carry (invariants.md D16). A template key outside this set would stop the daemon.
    private let settingsKeys: Set<String> = [
        "providerTeam", "providerBundleIdentifier", "agentTeam", "agentBundleIdentifier", "providerMachService", "agentMachService",
        "configurationPath", "historyPath", "keychainAccount", "keyIdentifier", "historySaveIntervalSeconds", "activeProfileID",
        "settingsPath", "trafficStatsPath", "subscriptionsPath", "subscriptionsEnabled", "configurationWriterUserIDs", "expiryIntervalSeconds",
        "statePath", "generationCounterPath", "generationCounterKeychainAccount", "networkDiscoveryEnabled", "configurationKeyIdentifier",
        "configurationKeychainAccount", "applicationChangeProtection", "codeRequirementsPath", "lifecycleMachService", "lifecycleTeam",
        "lifecycleBundleIdentifier", "cliBundleIdentifier", "geoEnabled", "geoUpdatesEnabled", "geoPath", "geoSeedPath"
    ]

    private func template(_ signing: GoldenFile.Signing = .development) throws -> [String: Any] {
        let data = try GoldenFile.deployment("Config/DaemonSettings.template.json", signing: signing)
        let object = try JSONSerialization.jsonObject(with: data)
        return try XCTUnwrap(object as? [String: Any])
    }

    /// Pins invariants.md D17: the template names the three roles, their bundle identifiers and Mach services, the CLI identity, the
    /// stores and the Keychain item, with the values the installer and the launchd job depend on.
    func testTemplateValuesAreTheShippedOnes() throws {
        let t = try template()
        XCTAssertEqual(t["providerBundleIdentifier"] as? String, "local.openconnection.filter")
        XCTAssertEqual(t["providerMachService"] as? String, "local.openconnection.policy.provider")
        XCTAssertEqual(t["agentBundleIdentifier"] as? String, "local.openconnection.app")
        XCTAssertEqual(t["agentMachService"] as? String, "local.openconnection.policy.agent")
        XCTAssertEqual(t["cliBundleIdentifier"] as? String, "local.openconnection.cli")
        XCTAssertEqual(t["lifecycleBundleIdentifier"] as? String, "local.openconnection.endpointsecurity")
        XCTAssertEqual(t["lifecycleMachService"] as? String, "local.openconnection.policy.lifecycle")
        XCTAssertEqual(t["configurationPath"] as? String, "/Library/Application Support/OpenConnection/configuration.enc")
        XCTAssertEqual(t["historyPath"] as? String, "/Library/Application Support/OpenConnection/history.enc")
        XCTAssertEqual(t["keychainAccount"] as? String, "master-v1")
        XCTAssertEqual(t["keyIdentifier"] as? String, "configuration-v1")
        XCTAssertEqual(t["historySaveIntervalSeconds"] as? Int, 60)
        XCTAssertEqual(t["geoPath"] as? String, "/Library/Application Support/OpenConnection/geo")
        XCTAssertEqual(t["geoSeedPath"] as? String, "/Applications/OpenConnection.app/Contents/Library/LaunchServices/geoip.ocgeo")
        XCTAssertEqual(t["geoEnabled"] as? Bool, true)
        XCTAssertEqual(t["geoUpdatesEnabled"] as? Bool, false, "the template keeps the daemon from contacting the download host")
    }

    /// Pins invariants.md D17: every template key is one the settings file accepts, and the template carries neither the writer list nor
    /// a generation-counter key (the defaults of an installed file).
    func testTemplateKeysAreKnownAndNoOptionalAuthorityIsPresent() throws {
        let keys = Set(try template().keys)
        XCTAssertTrue(keys.isSubset(of: settingsKeys.union(["_note"])), "\(keys.subtracting(settingsKeys))")
        XCTAssertFalse(keys.contains("configurationWriterUserIDs"))
        XCTAssertFalse(keys.contains { $0.lowercased().contains("generation") })
    }

    /// Pins invariants.md D17 and D54: the three team fields carry the `--team` value, or the placeholder `XXXXXXXXXX` when no team is
    /// given.
    func testTeamFieldsCarryTheGivenTeamOrThePlaceholder() throws {
        for (signing, expected) in [(GoldenFile.Signing.development, GoldenFile.developmentTeam), (.developerID, "XXXXXXXXXX")] {
            let t = try template(signing)
            let teams = [t["providerTeam"] as? String, t["agentTeam"] as? String, t["lifecycleTeam"] as? String]
            XCTAssertEqual(teams, [expected, expected, expected], signing.rawValue)
        }
    }

    /// Pins invariants.md D17: the template's Mach service names are the three names of the launchd job (D57).
    func testTemplateMachServicesMatchTheLaunchdJob() throws {
        let t = try template()
        let job = try GoldenFile.plist("Config/local.openconnection.policy.plist")
        let services = Set((job["MachServices"] as? [String: Any] ?? [:]).keys)
        let names = [t["providerMachService"] as? String, t["agentMachService"] as? String, t["lifecycleMachService"] as? String].compactMap { $0 }
        XCTAssertEqual(services, Set(names))
        XCTAssertEqual(names.count, 3)
    }
}
