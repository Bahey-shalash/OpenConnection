import Foundation
import Testing

/// Pins the daemon settings template that the app ships (invariants.md D17): its values, its keys and the team placeholder.
/// The template is generated, so the team fields may carry the team of the last `--team` run; they must match each other and be
/// either the placeholder or a team ID.
struct DaemonSettingsTemplateTests {
    /// Every key the daemon's settings file may carry (invariants.md D16). A template key outside this set would stop the daemon.
    private let settingsKeys: Set<String> = [
        "providerTeam", "providerBundleIdentifier", "agentTeam", "agentBundleIdentifier", "providerMachService", "agentMachService",
        "configurationPath", "historyPath", "keychainAccount", "keyIdentifier", "historySaveIntervalSeconds", "activeProfileID",
        "settingsPath", "trafficStatsPath", "subscriptionsPath", "subscriptionsEnabled", "configurationWriterUserIDs", "expiryIntervalSeconds",
        "statePath", "generationCounterPath", "generationCounterKeychainAccount", "networkDiscoveryEnabled", "configurationKeyIdentifier",
        "configurationKeychainAccount", "applicationChangeProtection", "codeRequirementsPath", "lifecycleMachService", "lifecycleTeam",
        "lifecycleBundleIdentifier", "cliBundleIdentifier", "geoEnabled", "geoUpdatesEnabled", "geoPath", "geoSeedPath"
    ]

    private func template(_ signing: DeploymentFiles.Signing = .development) throws -> [String: Any] {
        let data = try DeploymentFiles.deployment("Config/DaemonSettings.template.json", signing: signing)
        let object = try JSONSerialization.jsonObject(with: data)
        return try #require(object as? [String: Any])
    }

    /// Pins invariants.md D17: the template names the three roles, their bundle identifiers and Mach services, the CLI identity, the
    /// stores and the Keychain item, with the values the installer and the launchd job depend on.
    @Test("the template carries the shipped values")
    func templateCarriesTheShippedValues() throws {
        let t = try template()
        #expect(t["providerBundleIdentifier"] as? String == "local.openconnection.filter")
        #expect(t["providerMachService"] as? String == "local.openconnection.policy.provider")
        #expect(t["agentBundleIdentifier"] as? String == "local.openconnection.app")
        #expect(t["agentMachService"] as? String == "local.openconnection.policy.agent")
        #expect(t["cliBundleIdentifier"] as? String == "local.openconnection.cli")
        #expect(t["lifecycleBundleIdentifier"] as? String == "local.openconnection.endpointsecurity")
        #expect(t["lifecycleMachService"] as? String == "local.openconnection.policy.lifecycle")
        #expect(t["configurationPath"] as? String == "/Library/Application Support/OpenConnection/configuration.enc")
        #expect(t["historyPath"] as? String == "/Library/Application Support/OpenConnection/history.enc")
        #expect(t["keychainAccount"] as? String == "master-v1")
        #expect(t["keyIdentifier"] as? String == "configuration-v1")
        #expect(t["historySaveIntervalSeconds"] as? Int == 60)
        #expect(t["geoPath"] as? String == "/Library/Application Support/OpenConnection/geo")
        #expect(t["geoSeedPath"] as? String == "/Applications/OpenConnection.app/Contents/Library/LaunchServices/geoip.ocgeo")
        #expect(t["geoEnabled"] as? Bool == true)
        #expect(t["geoUpdatesEnabled"] as? Bool == false, "the template keeps the daemon from contacting the download host")
    }

    /// Pins invariants.md D17: every template key is one the settings file accepts, and the template carries neither the writer list nor
    /// a generation-counter key (the defaults of an installed file).
    @Test("every template key is one the settings file accepts and no optional authority is present")
    func templateKeysAreKnownAndNoOptionalAuthorityIsPresent() throws {
        let keys = Set(try template().keys)
        #expect(keys.isSubset(of: settingsKeys.union(["_note"])), "\(keys.subtracting(settingsKeys))")
        #expect(!keys.contains("configurationWriterUserIDs"))
        #expect(!keys.contains { $0.lowercased().contains("generation") })
    }

    /// Pins invariants.md D17 and D54: the three team fields carry the `--team` value, or the placeholder `XXXXXXXXXX` when no team is
    /// given.
    @Test(
        "the three team fields carry the given team or the placeholder",
        arguments: [(DeploymentFiles.Signing.development, DeploymentFiles.developmentTeam), (.developerID, "XXXXXXXXXX")])
    func teamFieldsCarryTheGivenTeamOrThePlaceholder(signing: DeploymentFiles.Signing, expected: String) throws {
        let t = try template(signing)
        let teams = [t["providerTeam"] as? String, t["agentTeam"] as? String, t["lifecycleTeam"] as? String]
        #expect(teams == [expected, expected, expected], "\(signing.rawValue)")
    }

    /// Pins invariants.md D17: the template's Mach service names are the three names of the launchd job (D57).
    @Test("the template's Mach services are the three of the launchd job")
    func templateMachServicesMatchTheLaunchdJob() throws {
        let t = try template()
        let job = try DeploymentFiles.plist("Config/local.openconnection.policy.plist")
        let services = Set((job["MachServices"] as? [String: Any] ?? [:]).keys)
        let names = [t["providerMachService"] as? String, t["agentMachService"] as? String, t["lifecycleMachService"] as? String].compactMap { $0 }
        #expect(services == Set(names))
        #expect(names.count == 3)
    }
}
