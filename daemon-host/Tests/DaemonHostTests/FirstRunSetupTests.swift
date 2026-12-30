import CryptoKit
import FileSystemPort
import Foundation
import PolicyCore
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
import SharedTestSupport
import Testing
import TrafficStatsTestSupport

@testable import DaemonHost

/// A Keychain that starts empty, or with one key, and keeps what is added.
private final class EmptyKeychain: KeychainReadBackend, KeychainKeyCreating, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Data?
    private var additions = 0
    /// What reading answers in place of the stored key.
    private let failure: KeyProviderError?
    init(key: Data? = nil, failure: KeyProviderError? = nil) {
        stored = key
        self.failure = failure
    }
    var key: Data? { lock.withLock { stored } }
    var added: Int { lock.withLock { additions } }
    func read(_ request: KeychainReadRequest) throws -> Data {
        if let failure { throw failure }
        guard let key else { throw KeyProviderError.missingItem }
        return key
    }
    func add(_ key: Data, account: String) throws {
        lock.withLock {
            stored = key
            additions += 1
        }
    }
}

struct FirstRunSetupTests {
    private let scratch = ScratchFolder("first-run")
    private let token = Data(repeating: 1, count: 32)

    private static let ownSignature = FakeCode.developer(identifier: "local.openconnection.daemon", team: "A1B2C3D4E5")

    private func setup(_ keychain: EmptyKeychain, signature: FakeCode = ownSignature) -> FirstRunSetup {
        let signing = FakeCodeSigning()
        signing.register(signature, auditToken: token)
        return FirstRunSetup(
            fileSystem: LiveFileSystem(), codeSigning: signing, keychain: keychain, creator: keychain,
            programFolder: URL(fileURLWithPath: "/Applications/OpenConnection.app/Contents/Library/LaunchServices"))
    }
    private func keys(_ keychain: EmptyKeychain) throws -> KeychainKeyProvider {
        try KeychainKeyProvider(account: "master-v1", keyIdentifier: "configuration-v1", backend: keychain)
    }
    private func names(_ folder: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

    @Test("a new Mac gets a folder, a key, an empty configuration and settings the service starts from")
    func aNewMacGetsAllItNeeds() async throws {
        let folder = try scratch.privateDirectory().appendingPathComponent("OpenConnection")
        let file = folder.appendingPathComponent("settings.json")
        let keychain = EmptyKeychain()
        #expect(try await setup(keychain).runIfNeeded(settingsFile: file, auditToken: token))
        #expect(try names(folder) == ["configuration.enc", "configuration.enc.copy", "settings.json"])
        #expect(try LiveFileSystem().attributes(folder).mode == 0o700)
        #expect(try LiveFileSystem().attributes(file).mode == 0o600)
        #expect(keychain.key?.count == 32)

        let settings = try DaemonSettings.load(from: file, fileSystem: LiveFileSystem())
        #expect(settings.providerTeam == "A1B2C3D4E5" && settings.agentTeam == "A1B2C3D4E5")
        #expect(settings.generationCounterPath == folder.path + "/statistics.generation", "outside the statistics folder")
        #expect(settings.geoSeedPath == "/Applications/OpenConnection.app/Contents/Library/LaunchServices/geoip.ocgeo")
        let stored = try await EncryptedConfigurationStore(url: URL(fileURLWithPath: settings.configurationPath), keys: try keys(keychain)).load()
        #expect(stored?.configuration.policy.mode == .silentAllow, "a new filter must not make connections wait")
        let runtime = try await DaemonRuntime.prepare(settings: settings, keys: try keys(keychain), environment: .quiet())
        _ = runtime
    }

    /// The settings file and the configuration are gone, the key and the configuration's previous version are not: those are the user's rules.
    @Test("a first start puts the previous version of a missing configuration back instead of writing an empty one")
    func aFirstStartPutsThePreviousVersionBack() async throws {
        let folder = try scratch.privateDirectory()
        let keychain = EmptyKeychain(key: Data(repeating: 7, count: 32))
        let url = folder.appendingPathComponent("configuration.enc")
        let store = EncryptedConfigurationStore(url: url, keys: try keys(keychain))
        let rules = Configuration(policy: Policy(rules: [Rule(id: "mine", action: .deny)]))
        for revision in [nil, 1] as [UInt64?] { _ = try await store.save(rules, keyIdentifier: "configuration-v1", expectedRevision: revision) }
        try FileManager.default.removeItem(at: url)
        #expect(try await setup(keychain).runIfNeeded(settingsFile: folder.appendingPathComponent("settings.json"), auditToken: token))
        #expect(try await store.load()?.configuration.policy.rules.map(\.id) == ["mine"])
    }

    /// Pins invariants.md D17: the values every new installation gets. `verify.py` compares them with the plists of the built app.
    @Test("the settings of a new installation carry the shipped values and no optional authority")
    func theSettingsOfANewInstallationCarryTheShippedValues() throws {
        let settings = FirstRunSetup.settings(
            team: "A1B2C3D4E5", folder: FirstRunSetup.dataFolder, programFolder: URL(fileURLWithPath: "/Applications/App.app/Services"))
        let written = try #require(JSONSerialization.jsonObject(with: try FirstRunSetup.encoded(settings)) as? [String: Any])
        let folder = "/Library/Application Support/OpenConnection"
        let expected: [String: any Sendable & Equatable] = [
            "providerTeam": "A1B2C3D4E5", "providerBundleIdentifier": "local.openconnection.filter",
            "providerMachService": "local.openconnection.policy.provider", "agentTeam": "A1B2C3D4E5", "agentBundleIdentifier": "local.openconnection.app",
            "agentMachService": "local.openconnection.policy.agent", "cliBundleIdentifier": "local.openconnection.cli", "lifecycleTeam": "A1B2C3D4E5",
            "lifecycleBundleIdentifier": "local.openconnection.endpointsecurity", "lifecycleMachService": "local.openconnection.policy.lifecycle",
            "configurationPath": folder + "/configuration.enc", "historyPath": folder + "/history.enc", "keychainAccount": "master-v1",
            "keyIdentifier": "configuration-v1", "historySaveIntervalSeconds": 60, "generationCounterPath": folder + "/statistics.generation",
            "geoEnabled": true, "geoUpdatesEnabled": false, "geoPath": folder + "/geo", "geoSeedPath": "/Applications/App.app/Services/geoip.ocgeo"
        ]
        #expect(Set(written.keys) == Set(expected.keys), "in particular no configurationWriterUserIDs: the administrators of the Mac are the writers")
        #expect(NSDictionary(dictionary: written).isEqual(to: expected))
    }

    /// The job in the app's bundle names the settings, and they decide who is let in. Another file must not get a released daemon to let others in.
    @Test("a distribution build works with the one settings file only")
    func aDistributionBuildTakesTheOneSettingsFile() throws {
        let fixed = "/Library/Application Support/OpenConnection/settings.json"
        #expect(FirstRunSetup.mayUse(settingsAt: fixed, developmentBuild: false))
        let others = [
            "/tmp/settings.json", "/Library/Application Support/OpenConnection/other.json", "/Library/Application Support/OpenConnection/../settings.json",
            "/Library/Application Support/OpenConnection/./settings.json", fixed + "/", ""
        ]
        for path in others {
            #expect(!FirstRunSetup.mayUse(settingsAt: path, developmentBuild: false), "\(path)")
            #expect(FirstRunSetup.mayUse(settingsAt: path, developmentBuild: true), "\(path)")
        }
    }

    @Test("with a settings file nothing is looked at or changed")
    func withASettingsFileNothingIsChanged() async throws {
        let folder = try scratch.privateDirectory()
        let file = folder.appendingPathComponent("settings.json")
        try Data("damaged".utf8).write(to: file)
        let keychain = EmptyKeychain()
        #expect(try await !setup(keychain, signature: .adHoc(identifier: "x")).runIfNeeded(settingsFile: file, auditToken: token))
        #expect(try Data(contentsOf: file) == Data("damaged".utf8))
        #expect(try names(folder) == ["settings.json"])
        #expect(keychain.added == 0)
    }

    @Test("a setup that was interrupted goes on with the key and configuration it had made")
    func anInterruptedSetupGoesOn() async throws {
        let folder = try scratch.privateDirectory()
        let file = folder.appendingPathComponent("settings.json")
        let keychain = EmptyKeychain()
        try await setup(keychain).runIfNeeded(settingsFile: file, auditToken: token)
        let configuration = try Data(contentsOf: folder.appendingPathComponent("configuration.enc"))
        let key = keychain.key
        try FileManager.default.removeItem(at: file)
        #expect(try await setup(keychain).runIfNeeded(settingsFile: file, auditToken: token))
        #expect(try Data(contentsOf: folder.appendingPathComponent("configuration.enc")) == configuration)
        #expect(keychain.key == key)
        #expect(keychain.added == 1)
        // Stopped between the key and the configuration.
        for name in try names(folder) { try FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        #expect(try await setup(keychain).runIfNeeded(settingsFile: file, auditToken: token))
        #expect(try names(folder) == ["configuration.enc", "configuration.enc.copy", "settings.json"])
        #expect(keychain.added == 1)
    }

    @Test("encrypted files without their key are left alone, and no new key is made", arguments: ["configuration.enc", "state.enc"])
    func encryptedFilesWithoutTheirKeyAreLeftAlone(name: String) async throws {
        let folder = try scratch.privateDirectory()
        try Data("sealed".utf8).write(to: folder.appendingPathComponent(name))
        let keychain = EmptyKeychain()
        await #expect(throws: FirstRunSetup.SetupError.keyMissing(folder: folder.path)) {
            try await setup(keychain).runIfNeeded(settingsFile: folder.appendingPathComponent("settings.json"), auditToken: token)
        }
        #expect(try names(folder) == [name])
        #expect(keychain.added == 0)
    }

    @Test("a Keychain that refuses to answer is not taken for one without a key")
    func aRefusingKeychainStopsTheSetup() async throws {
        let folder = try scratch.privateDirectory()
        let keychain = EmptyKeychain(failure: .accessDenied)
        await #expect(throws: KeyProviderError.accessDenied) {
            try await setup(keychain).runIfNeeded(settingsFile: folder.appendingPathComponent("settings.json"), auditToken: token)
        }
        #expect(keychain.added == 0)
        #expect(try names(folder).isEmpty)
    }

    @Test(
        "a program without a team's valid signature sets nothing up",
        arguments: [
            FakeCode.adHoc(identifier: "x"), .unsigned(path: "/x"), .apple(identifier: "x"),
            .developer(identifier: "x", team: "A1B2C3D4E5").failing(with: -67061)
        ])
    func aProgramWithoutATeamSetsNothingUp(signature: FakeCode) async throws {
        let folder = try scratch.privateDirectory().appendingPathComponent("OpenConnection")
        let keychain = EmptyKeychain()
        await #expect(throws: FirstRunSetup.SetupError.notSignedByATeam) {
            try await setup(keychain, signature: signature).runIfNeeded(settingsFile: folder.appendingPathComponent("settings.json"), auditToken: token)
        }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(keychain.added == 0)
    }

    @Test("a folder others may write to is refused")
    func aFolderOthersMayWriteToIsRefused() async throws {
        let folder = try scratch.privateDirectory()
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: folder.path)
        let keychain = EmptyKeychain()
        await #expect(throws: DaemonHostError.self) {
            try await setup(keychain).runIfNeeded(settingsFile: folder.appendingPathComponent("settings.json"), auditToken: token)
        }
        #expect(keychain.added == 0)
        #expect(try names(folder).isEmpty)
    }
}
