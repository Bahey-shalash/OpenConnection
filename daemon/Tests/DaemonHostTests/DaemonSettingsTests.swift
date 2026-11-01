import Foundation
import SharedTestSupport
import Testing

@testable import DaemonHost

/// The daemon settings file (`settings.json`, invariants.md D16, D57): what validation refuses, which keys are optional, what each
/// default resolves to and how the Mach service names and pinned roles are checked. Topics sit in the extensions
/// (`+Shape`, `+Locations`, `+MachServices`); the committed files are pinned by `DaemonSettingsGoldenTests`.
struct DaemonSettingsTests {
    let scratch = ScratchFolder("daemon-settings")

    func settings(_ directory: URL, profile: String? = nil, service: String = "local.openconnection.provider") -> DaemonSettings {
        DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.provider", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.agent", providerMachService: service, agentMachService: "local.openconnection.agent",
            configurationPath: directory.appendingPathComponent("configuration.enc").path, historyPath: directory.appendingPathComponent("history.enc").path,
            keychainAccount: "master-v1", keyIdentifier: "configuration-v1", activeProfileID: profile)
    }

    /// Settings decoded from the keys a file would hold, so a test can add the optional ones it needs.
    func options(_ folder: URL, extra: ((inout [String: Any]) -> Void)? = nil) throws -> DaemonSettings {
        var json: [String: Any] = [
            "providerTeam": "A1B2C3D4E5", "providerBundleIdentifier": "local.openconnection.provider", "agentTeam": "A1B2C3D4E5",
            "agentBundleIdentifier": "local.openconnection.agent",
            "providerMachService": "local.openconnection.provider", "agentMachService": "local.openconnection.agent",
            "configurationPath": folder.appendingPathComponent("configuration.enc").path, "historyPath": folder.appendingPathComponent("history.enc").path,
            "keychainAccount": "master-v1", "keyIdentifier": "configuration-v1", "historySaveIntervalSeconds": 30
        ]
        extra?(&json)
        return try JSONDecoder().decode(DaemonSettings.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test("settings are refused when a role is unpinned or the roles collide")
    func settingsAreRefusedWhenARoleIsUnpinnedOrTheRolesCollide() throws {
        let folder = try scratch.privateDirectory()
        #expect(throws: Never.self) { try settings(folder).validate() }
        #expect(throws: (any Error).self) { try settings(folder, service: "arbitrary.other-product").validate() }
        let invalid = DaemonSettings(
            providerTeam: "*", providerBundleIdentifier: "*", agentTeam: "A1B2C3D4E5", agentBundleIdentifier: "local.agent",
            providerMachService: "local.openconnection.p", agentMachService: "local.openconnection.a", configurationPath: "/tmp/c", historyPath: "/tmp/h",
            keychainAccount: "v1", keyIdentifier: "v1")
        #expect(throws: (any Error).self) { try invalid.validate() }
    }

    @Test("optional settings keep old files working and validate")
    func optionalSettingsKeepOldFilesWorkingAndValidate() throws {
        let folder = try scratch.privateDirectory()
        let old = """
            {"providerTeam":"A1B2C3D4E5","providerBundleIdentifier":"local.openconnection.provider","agentTeam":"A1B2C3D4E5",\
            "agentBundleIdentifier":"local.openconnection.agent",
             "providerMachService":"local.openconnection.provider","agentMachService":"local.openconnection.agent",\
            "configurationPath":"\(folder.path)/c.enc","historyPath":"\(folder.path)/h.enc",
             "keychainAccount":"a","keyIdentifier":"k","historySaveIntervalSeconds":30}
            """
        let decoded = try JSONDecoder().decode(DaemonSettings.self, from: Data(old.utf8))
        try decoded.validate()
        #expect(decoded.resolvedSettingsPath == folder.path + "/c.enc.settings")
        #expect(decoded.resolvedTrafficStatsPath == folder.path + "/h.enc.traffic")
        #expect(decoded.resolvedSubscriptionsPath == folder.path + "/c.enc.subscriptions")
        #expect(decoded.resolvedExpiryInterval == 1)
        var s = settings(folder)
        #expect(throws: Never.self) { try s.validate() }
        s = DaemonSettings(
            providerTeam: s.providerTeam, providerBundleIdentifier: s.providerBundleIdentifier, agentTeam: s.agentTeam,
            agentBundleIdentifier: s.agentBundleIdentifier,
            providerMachService: s.providerMachService, agentMachService: s.agentMachService, configurationPath: s.configurationPath,
            historyPath: s.historyPath,
            keychainAccount: s.keychainAccount, keyIdentifier: s.keyIdentifier, settingsPath: s.historyPath)
        #expect(throws: (any Error).self, "settings must not share a path with history") { try s.validate() }
        s = DaemonSettings(
            providerTeam: s.providerTeam, providerBundleIdentifier: s.providerBundleIdentifier, agentTeam: s.agentTeam,
            agentBundleIdentifier: s.agentBundleIdentifier,
            providerMachService: s.providerMachService, agentMachService: s.agentMachService, configurationPath: s.configurationPath,
            historyPath: s.historyPath,
            keychainAccount: s.keychainAccount, keyIdentifier: s.keyIdentifier, expiryIntervalSeconds: 0)
        #expect(throws: (any Error).self) { try s.validate() }
    }

    @Test("the command line tool is a second agent identity of its own")
    func commandLineToolIsASecondAgentIdentityOfItsOwn() throws {
        let folder = try scratch.privateDirectory()
        let plain = try options(folder)
        #expect(plain.cliBundleIdentifier == nil)
        #expect(plain.agentBundleIdentifiers == [plain.agentBundleIdentifier])
        let cli = try options(folder, extra: { $0["cliBundleIdentifier"] = "local.openconnection.cli" })
        #expect(throws: Never.self) { try cli.validate() }
        #expect(cli.agentBundleIdentifiers == [cli.agentBundleIdentifier, "local.openconnection.cli"])
        let sameAsApp = try options(folder, extra: { $0["cliBundleIdentifier"] = $0["agentBundleIdentifier"] })
        #expect(throws: (any Error).self) { try sameAsApp.validate() }
        let sameAsProvider = try options(folder, extra: { $0["cliBundleIdentifier"] = $0["providerBundleIdentifier"] })
        #expect(throws: (any Error).self, "the filter's identity must never be accepted as an agent") { try sameAsProvider.validate() }
        let injected = try options(folder, extra: { $0["cliBundleIdentifier"] = "x\" or true" })
        #expect(throws: (any Error).self) { try injected.validate() }
    }
}
