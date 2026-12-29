import Foundation

/// Every key of the settings file as one property, so a caller reads `settings.providerTeam` without knowing which group holds it.
extension DaemonSettings {
    public var providerTeam: String { pins.providerTeam }
    public var providerBundleIdentifier: String { pins.providerBundleIdentifier }
    public var agentTeam: String { pins.agentTeam }
    public var agentBundleIdentifier: String { pins.agentBundleIdentifier }
    public var providerMachService: String { pins.providerMachService }
    public var agentMachService: String { pins.agentMachService }
    public var cliBundleIdentifier: String? { pins.cliBundleIdentifier }
    public var agentBundleIdentifiers: [String] { pins.agentBundleIdentifiers }

    public var lifecycleMachService: String? { lifecycle.machService }
    public var lifecycleTeam: String? { lifecycle.team }
    public var lifecycleBundleIdentifier: String? { lifecycle.bundleIdentifier }

    public var configurationPath: String { locations.configurationPath }
    public var historyPath: String { locations.historyPath }
    public var settingsPath: String? { locations.settingsPath }
    public var trafficStatsPath: String? { locations.trafficStatsPath }
    public var subscriptionsPath: String? { locations.subscriptionsPath }
    public var statePath: String? { locations.statePath }
    public var codeRequirementsPath: String? { locations.codeRequirementsPath }
    public var generationCounterPath: String? { locations.generationCounterPath }
    public var geoPath: String? { locations.geoPath }
    public var geoSeedPath: String? { locations.geoSeedPath }
    public var resolvedGeoPath: String { locations.resolvedGeoPath }
    public var resolvedCodeRequirementsPath: String { locations.resolvedCodeRequirementsPath }
    public var resolvedStatePath: String { locations.resolvedStatePath }
    public var resolvedAccessLogPath: String { locations.resolvedAccessLogPath }
    public var resolvedSettingsPath: String { locations.resolvedSettingsPath }
    public var resolvedTrafficStatsPath: String { locations.resolvedTrafficStatsPath }
    public var resolvedSubscriptionsPath: String { locations.resolvedSubscriptionsPath }

    public var keychainAccount: String { keyNames.keychainAccount }
    public var keyIdentifier: String { keyNames.keyIdentifier }
    public var configurationKeyIdentifier: String? { keyNames.configurationKeyIdentifier }
    public var configurationKeychainAccount: String? { keyNames.configurationKeychainAccount }
    public var generationCounterKeychainAccount: String? { keyNames.generationCounterKeychainAccount }
    public var resolvedConfigurationKeyIdentifier: String { keyNames.resolvedConfigurationKeyIdentifier }
    public var resolvedConfigurationKeychainAccount: String { keyNames.resolvedConfigurationKeychainAccount }

    public var subscriptionsEnabled: Bool? { switches.subscriptionsEnabled }
    public var networkDiscoveryEnabled: Bool? { switches.networkDiscoveryEnabled }
    public var applicationChangeProtection: Bool? { switches.applicationChangeProtection }
    public var geoEnabled: Bool? { switches.geoEnabled }
    public var geoUpdatesEnabled: Bool? { switches.geoUpdatesEnabled }

    public var historySaveIntervalSeconds: UInt32 { intervals.historySaveIntervalSeconds }
    public var expiryIntervalSeconds: UInt32? { intervals.expiryIntervalSeconds }
    public var resolvedExpiryInterval: TimeInterval { intervals.resolvedExpiryInterval }
}
