import CryptoKit
import FileSystemPort
import Foundation
import PolicyCore
import PolicyService
import PolicyWire

/// What preflight read and checked: the stored configuration and the policy it projects, the keys derived for the
/// statistics and for the import of the old connection history and, with application change protection, the stored code requirements.
struct HostInputs: Sendable {
    let configurationStore: EncryptedConfigurationStore
    let stored: StoredConfiguration
    let policy: Policy
    /// The key of the retired history archive, still derived for its one-time import (`LegacyHistoryImport`).
    let historyKey: SymmetricKey
    let trafficKey: SymmetricKey
    /// nil when application change protection is switched off.
    let requirements: CodeRequirementStore?
}

/// The first stage of `DaemonRuntime.prepare`: everything that validates or loads before the host builds anything. It checks that every
/// file and directory the host will use is safe storage, loads the encrypted configuration and its key, derives the history and statistics
/// keys, and loads the code requirements. The old history archive is only checked as storage here: wiring imports it, and one that
/// cannot be read no longer stops the host. A failure here leaves nothing built.
struct HostPreflight {
    let settings: DaemonSettings
    let features: HostFeatures
    let environment: HostEnvironment
    let keys: any ConfigurationKeyProvider

    func run() async throws -> HostInputs {
        let boundary = LocalStorageBoundary(fileSystem: environment.fileSystem)
        try validateStorage(boundary)
        let (store, stored) = try await loadConfiguration()
        let policy = try DaemonRuntime.effectivePolicy(configuration: stored.configuration, activeProfileID: settings.activeProfileID)
        let master = try keys.key(for: settings.keyIdentifier)
        let historyKey = try HistoryKeyDerivation.derive(master: master, keyIdentifier: settings.keyIdentifier)
        let trafficKey = try TrafficKeyDerivation.derive(master: master, keyIdentifier: settings.keyIdentifier)
        return HostInputs(
            configurationStore: store, stored: stored, policy: policy, historyKey: historyKey, trafficKey: trafficKey,
            requirements: try await loadRequirements())
    }

    /// The configuration file must exist; the other files may not yet. The statistics and subscription directories are checked whether or not
    /// they are used; a feature checks its own storage only when it is on.
    private func validateStorage(_ boundary: LocalStorageBoundary) throws {
        func file(_ path: String, required: Bool = false) throws { try boundary.validateFile(URL(fileURLWithPath: path), required: required) }
        try file(settings.configurationPath, required: true)
        try file(settings.resolvedStatePath)
        if let counter = settings.generationCounterPath { try file(counter) }
        try file(settings.historyPath)
        try file(settings.resolvedSettingsPath)
        try boundary.validateDirectory(URL(fileURLWithPath: settings.resolvedTrafficStatsPath))
        try boundary.validateDirectory(URL(fileURLWithPath: settings.resolvedSubscriptionsPath))
        if features.applicationChangeProtection { try file(settings.resolvedCodeRequirementsPath) }
        for feature in HostFeatureCatalog.enabled(features) { try feature.validateStorage(settings: settings, boundary: boundary) }
    }

    /// The stored configuration, which must be under the key identifier the settings name and must itself be valid.
    private func loadConfiguration() async throws -> (EncryptedConfigurationStore, StoredConfiguration) {
        let store = EncryptedConfigurationStore(url: URL(fileURLWithPath: settings.configurationPath), keys: keys)
        guard let stored = try await store.loadOrRestore() else { throw DaemonHostError.configurationMissing }
        if stored.repairs.previousVersion {
            Log.error(.config, "The configuration was damaged, so the version before it is in force (revision \(stored.revision))")
        }
        if !stored.repairs.emptiedLists.isEmpty {
            Log.error(
                .config, "Damaged blocklists were left out; online lists are put back from their last version",
                detail: stored.repairs.emptiedLists.joined(separator: ", "))
        }
        guard stored.keyIdentifier == settings.resolvedConfigurationKeyIdentifier else {
            throw DaemonHostError.invalidSettings("Configuration key identifier differs from explicit daemon settings")
        }
        try stored.configuration.validate()
        return (store, stored)
    }

    private func loadRequirements() async throws -> CodeRequirementStore? {
        guard features.applicationChangeProtection else { return nil }
        let file = EncryptedSettingsStore(
            url: URL(fileURLWithPath: settings.resolvedCodeRequirementsPath), keys: keys, keyIdentifier: settings.resolvedConfigurationKeyIdentifier,
            format: CodeRequirementStore.format, maximumBytes: CodeRequirementStore.maximumFileBytes)
        return try await CodeRequirementStore(file: file)
    }
}
