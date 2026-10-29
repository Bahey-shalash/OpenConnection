import FileSystemPort
import Foundation

public enum DaemonHostError: Error, Equatable { case invalidSettings(String), configurationMissing, unsafePath(String), lifecycle(String) }

/// The daemon's settings file (`settings.json`, invariants.md D16): who the daemon trusts, where it keeps its files, which key names it
/// uses, which optional parts run and how often it works. The file is one flat JSON object; in memory its keys sit in the groups that
/// validate them (`Pins`, `LifecyclePin`, `Locations`, `KeyNames`, `Switches`, `Intervals`), and every key still reads as a property here.
/// An old file without the newer optional keys keeps working.
public struct DaemonSettings: Sendable {
    public let pins: Pins
    public let lifecycle: LifecyclePin
    public let locations: Locations
    public let keyNames: KeyNames
    public let switches: Switches
    public let intervals: Intervals
    public let activeProfileID: String?
    /// User IDs allowed to change the configuration, settings and rules for everyone from the agent (the configuration writers).
    /// nil, the default and what the shipped template leaves out, makes the members of the macOS `admin` group the writers
    /// (owner decision 2); other pinned users may read and answer their own alerts. An empty list makes nobody a writer.
    public let configurationWriterUserIDs: [UInt32]?

    public init(
        pins: Pins, lifecycle: LifecyclePin = LifecyclePin(), locations: Locations, keyNames: KeyNames, switches: Switches = Switches(),
        intervals: Intervals = Intervals(), activeProfileID: String? = nil, configurationWriterUserIDs: [UInt32]? = nil
    ) {
        self.pins = pins
        self.lifecycle = lifecycle
        self.locations = locations
        self.keyNames = keyNames
        self.switches = switches
        self.intervals = intervals
        self.activeProfileID = activeProfileID
        self.configurationWriterUserIDs = configurationWriterUserIDs
    }

    /// The settings from every key of the file, flat, as the file spells them.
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
        self.init(
            pins: Pins(
                providerTeam: providerTeam, providerBundleIdentifier: providerBundleIdentifier, agentTeam: agentTeam,
                agentBundleIdentifier: agentBundleIdentifier, providerMachService: providerMachService, agentMachService: agentMachService,
                cliBundleIdentifier: cliBundleIdentifier),
            lifecycle: LifecyclePin(machService: lifecycleMachService, team: lifecycleTeam, bundleIdentifier: lifecycleBundleIdentifier),
            locations: Locations(
                configurationPath: configurationPath, historyPath: historyPath, settingsPath: settingsPath, trafficStatsPath: trafficStatsPath,
                subscriptionsPath: subscriptionsPath, statePath: statePath, codeRequirementsPath: codeRequirementsPath,
                generationCounterPath: generationCounterPath, geoPath: geoPath, geoSeedPath: geoSeedPath),
            keyNames: KeyNames(
                keychainAccount: keychainAccount, keyIdentifier: keyIdentifier, configurationKeyIdentifier: configurationKeyIdentifier,
                configurationKeychainAccount: configurationKeychainAccount, generationCounterKeychainAccount: generationCounterKeychainAccount),
            switches: Switches(
                subscriptionsEnabled: subscriptionsEnabled, networkDiscoveryEnabled: networkDiscoveryEnabled,
                applicationChangeProtection: applicationChangeProtection, geoEnabled: geoEnabled, geoUpdatesEnabled: geoUpdatesEnabled),
            intervals: Intervals(historySaveIntervalSeconds: historySaveIntervalSeconds, expiryIntervalSeconds: expiryIntervalSeconds),
            activeProfileID: activeProfileID, configurationWriterUserIDs: configurationWriterUserIDs)
    }

    /// Each group in turn: pins, locations, the lifecycle role, the intervals, the key names.
    public func validate() throws {
        try pins.validate(lifecycleBundleIdentifier: lifecycle.bundleIdentifier)
        try locations.validate()
        try lifecycle.validate(against: pins)
        try intervals.validate()
        try keyNames.validate()
    }

    public static func load(from url: URL, fileSystem: any FileSystem) throws -> DaemonSettings {
        try LocalStorageBoundary(fileSystem: fileSystem).validateFile(url, required: true)
        guard try fileSystem.attributes(url).size <= HostPolicy.settingsFileLimit else { throw DaemonHostError.invalidSettings("Settings file too large") }
        let result = try JSONDecoder().decode(Self.self, from: fileSystem.read(url))
        try result.validate()
        return result
    }
}

/// The keys of the settings file, flat. The groups read and write their own keys through this one list, so the file's shape is stated once.
extension DaemonSettings: Codable {
    enum Field: String, CodingKey {
        case providerTeam, providerBundleIdentifier, agentTeam, agentBundleIdentifier, providerMachService, agentMachService
        case configurationPath, historyPath, keychainAccount, keyIdentifier, activeProfileID, historySaveIntervalSeconds
        case settingsPath, trafficStatsPath, subscriptionsPath, subscriptionsEnabled, configurationWriterUserIDs, expiryIntervalSeconds
        case statePath, generationCounterPath, generationCounterKeychainAccount, networkDiscoveryEnabled
        case configurationKeyIdentifier, configurationKeychainAccount, applicationChangeProtection, codeRequirementsPath
        case lifecycleMachService, lifecycleTeam, lifecycleBundleIdentifier, cliBundleIdentifier
        case geoEnabled, geoUpdatesEnabled, geoPath, geoSeedPath
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Field.self)
        pins = try Pins(decoding: container)
        lifecycle = try LifecyclePin(decoding: container)
        locations = try Locations(decoding: container)
        keyNames = try KeyNames(decoding: container)
        switches = try Switches(decoding: container)
        intervals = try Intervals(decoding: container)
        activeProfileID = try container.decodeIfPresent(String.self, forKey: .activeProfileID)
        configurationWriterUserIDs = try container.decodeIfPresent([UInt32].self, forKey: .configurationWriterUserIDs)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Field.self)
        try pins.encode(into: &container)
        try lifecycle.encode(into: &container)
        try locations.encode(into: &container)
        try keyNames.encode(into: &container)
        try switches.encode(into: &container)
        try intervals.encode(into: &container)
        try container.encodeIfPresent(activeProfileID, forKey: .activeProfileID)
        try container.encodeIfPresent(configurationWriterUserIDs, forKey: .configurationWriterUserIDs)
    }
}
