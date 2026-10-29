import Darwin
import FileSystemPort
import Foundation
import PolicyCore
import PolicyWire

public enum DaemonHostError: Error, Equatable { case invalidSettings(String), configurationMissing, unsafePath(String), lifecycle(String) }
public struct DaemonSettings: Codable, Sendable {
    public let providerTeam: String
    public let providerBundleIdentifier: String
    public let agentTeam: String
    public let agentBundleIdentifier: String
    public let providerMachService: String
    public let agentMachService: String
    public let configurationPath: String
    public let historyPath: String
    public let keychainAccount: String
    public let keyIdentifier: String
    public let activeProfileID: String?
    public let historySaveIntervalSeconds: UInt32
    /// Optional locations and switches added 27 October 2026. Old settings files without them keep working.
    /// Defaults sit next to the configuration/history files: `<configurationPath>.settings`, `<historyPath>.traffic`
    /// (a directory with one sub-folder per user) and `<configurationPath>.subscriptions` (a directory).
    public let settingsPath: String?
    public let trafficStatsPath: String?
    public let subscriptionsPath: String?
    /// false turns the subscription scheduler off. Default true.
    public let subscriptionsEnabled: Bool?
    /// User IDs allowed to change the configuration, settings and rules for everyone from the agent (the configuration writers).
    /// nil, the default and what the shipped template leaves out, makes the members of the macOS `admin` group the writers
    /// (owner decision 2); other pinned users may read and answer their own alerts. An empty list makes nobody a writer.
    public let configurationWriterUserIDs: [UInt32]?
    /// How often prompt deadlines are checked without any RPC. 1...60, default 1.
    public let expiryIntervalSeconds: UInt32?
    /// Encrypted file for the active profile and the last network (default `<configurationPath>.state`).
    public let statePath: String?
    /// Where the statistics anti-rollback counter lives. Both optional; with neither the counter sits inside the statistics
    /// directory, which does not catch a whole-directory restore. `generationCounterKeychainAccount` wins over the path.
    /// The path must be outside the statistics directory.
    public let generationCounterPath: String?
    public let generationCounterKeychainAccount: String?
    /// false turns network discovery (automatic profile switching) off. Default true.
    public let networkDiscoveryEnabled: Bool?
    /// Added 28 October 2026. The key for the configuration, settings, state and code-requirement stores can be rotated on its own
    /// (`recryptConfiguration`): these two name the rotated key and its Keychain account. Without them `keyIdentifier` and
    /// `keychainAccount` serve every store, as before. History and statistics keep deriving their keys from `keyIdentifier`.
    public let configurationKeyIdentifier: String?
    public let configurationKeychainAccount: String?
    /// false turns application change protection (stored code requirements) off. Default true.
    public let applicationChangeProtection: Bool?
    /// Encrypted file for the stored code requirements (default `<configurationPath>.coderequirements`).
    public let codeRequirementsPath: String?
    /// Separate pinned role for the Endpoint Security extension's process lifecycle events. All three or none. The Mach service must
    /// also be declared by the launchd job. Without them no lifecycle listener starts and ended-process detection uses SecCode alone.
    public let lifecycleMachService: String?
    public let lifecycleTeam: String?
    public let lifecycleBundleIdentifier: String?
    /// Added 28 October 2026. Second identity the agent listener accepts besides `agentBundleIdentifier`: the command line tool shipped
    /// inside the app (`Contents/Helpers/openconnection`), signed by `agentTeam`. Without it only the app can connect.
    public let cliBundleIdentifier: String?
    /// Every identifier the agent pin accepts.
    public var agentBundleIdentifiers: [String] { [agentBundleIdentifier] + (cliBundleIdentifier.map { [$0] } ?? []) }
    /// Added 27 October 2026. Geolocation database for the world map (DB-IP IP to City Lite, CC BY 4.0). `geoPath` is a directory the daemon
    /// owns (default `<configurationPath>.geo`); it holds the current file, the last good one and the update state. `geoSeedPath` is a database
    /// shipped with the product, copied in when the directory has none. `geoEnabled` false turns locations off; `geoUpdatesEnabled` false keeps
    /// the installed file and never contacts the download host. Default: locations on, updates off, so the daemon never
    /// reaches a server of its own accord.
    public let geoEnabled: Bool?
    public let geoUpdatesEnabled: Bool?
    public let geoPath: String?
    public let geoSeedPath: String?
    public var resolvedGeoPath: String { geoPath ?? configurationPath + ".geo" }
    public var resolvedConfigurationKeyIdentifier: String { configurationKeyIdentifier ?? keyIdentifier }
    public var resolvedConfigurationKeychainAccount: String { configurationKeychainAccount ?? keychainAccount }
    public var resolvedCodeRequirementsPath: String { codeRequirementsPath ?? configurationPath + ".coderequirements" }
    public var resolvedStatePath: String { statePath ?? configurationPath + ".state" }
    public var resolvedSettingsPath: String { settingsPath ?? configurationPath + ".settings" }
    public var resolvedTrafficStatsPath: String { trafficStatsPath ?? historyPath + ".traffic" }
    public var resolvedSubscriptionsPath: String { subscriptionsPath ?? configurationPath + ".subscriptions" }
    public var resolvedExpiryInterval: TimeInterval { TimeInterval(expiryIntervalSeconds ?? 1) }
    public init(
        providerTeam: String, providerBundleIdentifier: String, agentTeam: String, agentBundleIdentifier: String, providerMachService: String,
        agentMachService: String, configurationPath: String, historyPath: String, keychainAccount: String, keyIdentifier: String,
        activeProfileID: String? = nil, historySaveIntervalSeconds: UInt32 = 30,
        settingsPath: String? = nil, trafficStatsPath: String? = nil, subscriptionsPath: String? = nil, subscriptionsEnabled: Bool? = nil,
        configurationWriterUserIDs: [UInt32]? = nil, expiryIntervalSeconds: UInt32? = nil, statePath: String? = nil,
        generationCounterPath: String? = nil, generationCounterKeychainAccount: String? = nil, networkDiscoveryEnabled: Bool? = nil,
        configurationKeyIdentifier: String? = nil, configurationKeychainAccount: String? = nil, applicationChangeProtection: Bool? = nil,
        codeRequirementsPath: String? = nil,
        lifecycleMachService: String? = nil, lifecycleTeam: String? = nil, lifecycleBundleIdentifier: String? = nil, cliBundleIdentifier: String? = nil,
        geoEnabled: Bool? = nil, geoUpdatesEnabled: Bool? = nil, geoPath: String? = nil, geoSeedPath: String? = nil
    ) {
        self.geoEnabled = geoEnabled
        self.geoUpdatesEnabled = geoUpdatesEnabled
        self.geoPath = geoPath
        self.geoSeedPath = geoSeedPath
        self.configurationKeyIdentifier = configurationKeyIdentifier
        self.configurationKeychainAccount = configurationKeychainAccount
        self.applicationChangeProtection = applicationChangeProtection
        self.codeRequirementsPath = codeRequirementsPath
        self.lifecycleMachService = lifecycleMachService
        self.lifecycleTeam = lifecycleTeam
        self.lifecycleBundleIdentifier = lifecycleBundleIdentifier
        self.cliBundleIdentifier = cliBundleIdentifier
        self.statePath = statePath
        self.generationCounterPath = generationCounterPath
        self.generationCounterKeychainAccount = generationCounterKeychainAccount
        self.networkDiscoveryEnabled = networkDiscoveryEnabled
        self.settingsPath = settingsPath
        self.trafficStatsPath = trafficStatsPath
        self.subscriptionsPath = subscriptionsPath
        self.subscriptionsEnabled = subscriptionsEnabled
        self.configurationWriterUserIDs = configurationWriterUserIDs
        self.expiryIntervalSeconds = expiryIntervalSeconds
        self.providerTeam = providerTeam
        self.providerBundleIdentifier = providerBundleIdentifier
        self.agentTeam = agentTeam
        self.agentBundleIdentifier = agentBundleIdentifier
        self.providerMachService = providerMachService
        self.agentMachService = agentMachService
        self.configurationPath = configurationPath
        self.historyPath = historyPath
        self.keychainAccount = keychainAccount
        self.keyIdentifier = keyIdentifier
        self.activeProfileID = activeProfileID
        self.historySaveIntervalSeconds = historySaveIntervalSeconds
    }
    public func validate() throws {
        _ = try PeerCodePin.developer(team: providerTeam, bundleIdentifier: providerBundleIdentifier)
        _ = try PeerCodePin.developer(team: agentTeam, bundleIdentifiers: agentBundleIdentifiers)
        guard !agentBundleIdentifiers.contains(providerBundleIdentifier) else {
            throw DaemonHostError.invalidSettings("Provider and agent bundle pins must be separate")
        }
        if let cli = cliBundleIdentifier {
            guard cli != agentBundleIdentifier, cli != lifecycleBundleIdentifier else {
                throw DaemonHostError.invalidSettings("The command line tool needs its own bundle identifier")
            }
        }
        for label in [providerMachService, agentMachService] {
            guard label.hasPrefix(ServiceNames.namespace), label.utf8.count <= 128,
                label.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46].contains($0) }),
                !label.contains(".."), !label.hasSuffix(".")
            else { throw DaemonHostError.invalidSettings("Mach service labels require exact local.openconnection namespace names") }
        }
        guard providerMachService != agentMachService else { throw DaemonHostError.invalidSettings("Provider and agent Mach services must differ") }
        guard configurationPath.hasPrefix("/"), historyPath.hasPrefix("/"), configurationPath != historyPath, !configurationPath.contains("\0"),
            !historyPath.contains("\0")
        else { throw DaemonHostError.invalidSettings("Distinct absolute configuration/history paths required") }
        let locations = [
            configurationPath, historyPath, resolvedSettingsPath, resolvedStatePath, resolvedTrafficStatsPath, resolvedSubscriptionsPath,
            resolvedCodeRequirementsPath
        ]
        guard locations.allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") }), Set(locations).count == locations.count else {
            throw DaemonHostError.invalidSettings("Configuration, history, settings, traffic and subscription locations must be distinct absolute paths")
        }
        if let path = geoPath {
            guard path.hasPrefix("/"), !path.contains("\0"), !locations.contains(path), !(path + "/").hasPrefix(resolvedTrafficStatsPath + "/"),
                !(path + "/").hasPrefix(resolvedSubscriptionsPath + "/")
            else { throw DaemonHostError.invalidSettings("The geolocation directory must be an absolute path of its own") }
        }
        if let seed = geoSeedPath {
            guard seed.hasPrefix("/"), !seed.contains("\0") else { throw DaemonHostError.invalidSettings("The geolocation seed must be an absolute path") }
        }
        if let path = generationCounterPath {
            guard path.hasPrefix("/"), !path.contains("\0"), !locations.contains(path),
                !(path + "/").hasPrefix(resolvedTrafficStatsPath + "/")
            else { throw DaemonHostError.invalidSettings("The generation counter must be an absolute path outside the statistics directory") }
        }
        if let account = generationCounterKeychainAccount {
            guard !account.isEmpty, account.utf8.count <= 128, !account.contains("\0") else {
                throw DaemonHostError.invalidSettings("Invalid generation counter Keychain account")
            }
        }
        let lifecycle = [lifecycleMachService, lifecycleTeam, lifecycleBundleIdentifier]
        guard lifecycle.allSatisfy({ $0 == nil }) || lifecycle.allSatisfy({ $0 != nil }) else {
            throw DaemonHostError.invalidSettings("The lifecycle Mach service, team and bundle identifier are set together")
        }
        if let service = lifecycleMachService, let team = lifecycleTeam, let bundle = lifecycleBundleIdentifier {
            _ = try PeerCodePin.developer(team: team, bundleIdentifier: bundle)
            guard service.hasPrefix(ServiceNames.namespace), service.utf8.count <= 128,
                service.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46].contains($0) }),
                !service.contains(".."), !service.hasSuffix("."),
                ![providerMachService, agentMachService].contains(service), ![providerBundleIdentifier, agentBundleIdentifier].contains(bundle)
            else { throw DaemonHostError.invalidSettings("The lifecycle role needs its own Mach service and bundle pin") }
        }
        if let id = configurationKeyIdentifier {
            guard KeychainKeyProvider.validToken(id) else { throw DaemonHostError.invalidSettings("Invalid configuration key identifier") }
        }
        if let account = configurationKeychainAccount {
            guard KeychainKeyProvider.validToken(account) else { throw DaemonHostError.invalidSettings("Invalid configuration Keychain account") }
        }
        guard (expiryIntervalSeconds.map { (1...60).contains($0) } ?? true) else {
            throw DaemonHostError.invalidSettings("Expiry interval must be 1...60 seconds")
        }
        guard historySaveIntervalSeconds >= 1 && historySaveIntervalSeconds <= 3600 else {
            throw DaemonHostError.invalidSettings("History save interval must be 1...3600 seconds")
        }
        _ = try KeychainKeyProvider(account: keychainAccount, keyIdentifier: keyIdentifier, backend: UnusedKeychainBackend())
    }
    public static func load(from url: URL, fileSystem: any FileSystem) throws -> DaemonSettings {
        try LocalStorageBoundary(fileSystem: fileSystem).validateFile(url, required: true)
        guard try fileSystem.attributes(url).size <= 65_536 else { throw DaemonHostError.invalidSettings("Settings file too large") }
        let result = try JSONDecoder().decode(Self.self, from: fileSystem.read(url))
        try result.validate()
        return result
    }
}
private struct UnusedKeychainBackend: KeychainReadBackend { func read(_ request: KeychainReadRequest) throws -> Data { throw KeyProviderError.accessDenied } }

/// Protect the immediate file/directory boundary. The installer must provision trusted ancestors.
/// A system daemon must not place its configuration or archives below an untrusted directory.
/// The attributes come from the file-system port, read without following a final symbolic link; the rule itself is `permits`.
public struct LocalStorageBoundary: Sendable {
    private let fileSystem: any FileSystem
    private let effectiveUserID: UInt32

    /// `effectiveUserID` is the user besides root that may own storage: this process's.
    public init(fileSystem: any FileSystem, effectiveUserID: UInt32 = geteuid()) {
        self.fileSystem = fileSystem
        self.effectiveUserID = effectiveUserID
    }

    /// Whether `attributes` describe acceptable storage: a regular file (or, with `directory`, a directory, never a symbolic link),
    /// owned by root or `effectiveUserID`, and writable by neither its group nor others. Pure, so the rule has a table test.
    public static func permits(_ attributes: FileAttributes, directory: Bool, effectiveUserID: UInt32) -> Bool {
        attributes.kind == (directory ? .directory : .regular) && [0, effectiveUserID].contains(attributes.ownerID) && attributes.mode & 0o022 == 0
    }

    public func validateFile(_ url: URL, required: Bool) throws {
        guard url.isFileURL, url.path.hasPrefix("/") else { throw DaemonHostError.unsafePath("Absolute local file required") }
        let parent = url.deletingLastPathComponent()
        try check(try fileSystem.attributes(parent), path: parent.path, directory: true)
        do { try check(try fileSystem.attributes(url), path: url.path, directory: false) } catch FileSystemError.notFound {
            if required { throw DaemonHostError.configurationMissing }
        }
    }
    /// Same boundary for a directory the host owns (traffic statistics, subscriptions): its parent and itself, when present.
    public func validateDirectory(_ url: URL) throws {
        guard url.isFileURL, url.path.hasPrefix("/") else { throw DaemonHostError.unsafePath("Absolute local directory required") }
        let parent = url.deletingLastPathComponent()
        try check(try fileSystem.attributes(parent), path: parent.path, directory: true)
        do { try check(try fileSystem.attributes(url), path: url.path, directory: true) } catch FileSystemError.notFound {}
    }
    private func check(_ attributes: FileAttributes, path: String, directory: Bool) throws {
        guard Self.permits(attributes, directory: directory, effectiveUserID: effectiveUserID) else {
            throw DaemonHostError.unsafePath("Storage must be regular, owner/root controlled, and not group/world writable: \(path)")
        }
    }
}
