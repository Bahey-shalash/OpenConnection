import CryptoKit
import FileSystemPort
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary

/// What a new Mac needs before the service can start: its folder, its key, an empty configuration and its settings file.
///
/// It runs when the settings file does not exist, and only then. The settings file is written last, so a setup that was interrupted goes on
/// where it stopped at the next start. Nothing that exists is replaced: a key, a configuration or a list from an earlier installation stays.
///
/// The settings come from this code and from the team that signed this very process, never from a file in the app bundle: whoever may write to
/// the Applications folder could otherwise tell a root service whom to trust.
public struct FirstRunSetup: Sendable {
    public enum SetupError: Error, Equatable, CustomStringConvertible {
        /// The daemon has no valid signature of a team, so it cannot know which programs belong to it.
        case notSignedByATeam
        /// There are encrypted files but no key for them. A new key would not open them, so it is not made.
        case keyMissing(folder: String)
        /// The key was stored and cannot be read back.
        case keyNotReadable

        public var description: String {
            switch self {
            case .notSignedByATeam: "This program is not signed by a developer team, so it cannot set itself up"
            case .keyMissing(let folder): "The Keychain has no key for the files in \(folder). Restore the key, or move the folder away to start afresh"
            case .keyNotReadable: "The new key could not be read back from the Keychain"
            }
        }
    }

    /// Where the launchd job keeps the settings file (`paths.dataDirectory` of deployment/identities.json).
    public static let dataFolder = URL(fileURLWithPath: "/Library/Application Support/OpenConnection", isDirectory: true)
    /// The settings file the launchd job names, in a folder only root writes.
    public static let settingsFile = dataFolder.appendingPathComponent("settings.json")

    /// Whether this daemon may work with the settings at `path`. The job that names them is in the app's bundle, which an administrator's programs
    /// can write, and the settings decide who is let in, so a distribution build takes the one file and no other. Checking a file
    /// (`--validate-settings`) starts nothing and is not asked about here.
    public static func mayUse(settingsAt path: String, developmentBuild: Bool) -> Bool { developmentBuild || path == settingsFile.path }

    private let fileSystem: any FileSystem
    private let codeSigning: any CodeSigningInspecting
    private let keychain: any KeychainReadBackend
    private let creator: any KeychainKeyCreating
    /// The folder of the daemon's program, where the app ships the first location database.
    private let programFolder: URL

    public init(
        fileSystem: any FileSystem, codeSigning: any CodeSigningInspecting, keychain: any KeychainReadBackend, creator: any KeychainKeyCreating,
        programFolder: URL
    ) {
        self.fileSystem = fileSystem
        self.codeSigning = codeSigning
        self.keychain = keychain
        self.creator = creator
        self.programFolder = programFolder
    }

    /// Sets the service up unless `settingsFile` is there. Returns whether it did. `auditToken` names this process.
    @discardableResult
    public func runIfNeeded(settingsFile: URL, auditToken: Data) async throws -> Bool {
        do {
            _ = try fileSystem.attributes(settingsFile)
            return false
        } catch FileSystemError.notFound {}
        let folder = settingsFile.deletingLastPathComponent()
        let settings = Self.settings(team: try team(auditToken: auditToken), folder: folder, programFolder: programFolder)
        try settings.validate()
        let boundary = LocalStorageBoundary(fileSystem: fileSystem)
        try boundary.validateDirectory(folder)
        try fileSystem.createDirectory(folder, mode: 0o700)
        try boundary.validateDirectory(folder)
        let keys = try KeychainKeyProvider(account: settings.keychainAccount, keyIdentifier: settings.keyIdentifier, backend: keychain)
        try provideKey(keys, folder: folder)
        if !fileSystem.exists(URL(fileURLWithPath: settings.configurationPath)) {
            typealias Failure = ConfigurationInitializer.InitializationError
            do {
                try await ConfigurationInitializer.initialize(settings: settings, keys: keys, fileSystem: fileSystem)
            } catch Failure.configurationExists {
                Log.notice(.config, "First start: the configuration was gone, so its previous version is in force")
            }
        }
        try fileSystem.replace(settingsFile, with: Self.encoded(settings), mode: 0o600, durable: true)
        Log.notice(.config, "First start: the service has set itself up", detail: folder.path)
        return true
    }

    /// The settings of a new installation: every program that may talk to the service is this team's.
    public static func settings(team: String, folder: URL, programFolder: URL) -> DaemonSettings {
        let file = { (name: String) in folder.appendingPathComponent(name).path }
        return DaemonSettings(
            providerTeam: team, providerBundleIdentifier: "local.openconnection.filter", agentTeam: team,
            agentBundleIdentifier: "local.openconnection.app", providerMachService: "local.openconnection.policy.provider",
            agentMachService: "local.openconnection.policy.agent", configurationPath: file("configuration.enc"), historyPath: file("history.enc"),
            keychainAccount: "master-v1", keyIdentifier: "configuration-v1", historySaveIntervalSeconds: 60,
            // Beside the statistics folder, not inside it: putting an old copy of the folder back is then noticed.
            generationCounterPath: file("statistics.generation"),
            lifecycleMachService: "local.openconnection.policy.lifecycle", lifecycleTeam: team,
            lifecycleBundleIdentifier: "local.openconnection.endpointsecurity", cliBundleIdentifier: "local.openconnection.cli",
            geoEnabled: true, geoUpdatesEnabled: false, geoPath: file("geo"),
            geoSeedPath: programFolder.appendingPathComponent("geoip.ocgeo").path)
    }

    public static func encoded(_ settings: DaemonSettings) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(settings)
    }

    /// The team in the valid signature of the running process.
    private func team(auditToken: Data) throws -> String {
        let code = try codeSigning.runningCode(auditToken: auditToken)
        let (information, status) = code.signingInformation()
        guard code.validityStatus(requirement: nil) == 0, status == 0, !information.isAdHoc, let team = information.teamIdentifier, !team.isEmpty else {
            throw SetupError.notSignedByATeam
        }
        return team
    }

    /// Uses the key an earlier installation left, else makes one, unless there are files that need the missing one.
    private func provideKey(_ keys: KeychainKeyProvider, folder: URL) throws {
        do {
            _ = try keys.key(for: keys.keyIdentifier)
            return
        } catch KeyProviderError.missingItem {}
        guard try !fileSystem.list(folder).contains(where: { $0.pathExtension == "enc" }) else { throw SetupError.keyMissing(folder: folder.path) }
        let key = SymmetricKey(size: .bits256)
        try creator.add(key.withUnsafeBytes { Data($0) }, account: keys.account)
        guard try keys.key(for: keys.keyIdentifier) == key else { throw SetupError.keyNotReadable }
    }
}
