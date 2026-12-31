import CryptoKit
import FileSystemPort
import Foundation
import PolicyCore
import PolicyService
import PolicyWire

/// What preflight read and checked: the stored configuration and the policy it projects, the keys derived for the
/// statistics and for the import of the old connection history and, with application change protection, the stored code requirements.
struct HostInputs: Sendable {
    /// The settings the host goes on with: the ones it was given, or with the configuration key a finished re-encryption moved to.
    let settings: DaemonSettings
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
        let settings = settings.withConfigurationKey(stored.keyIdentifier)
        try await finishRekey(settings)
        try await takeSettingsBack(settings)
        let policy = try DaemonRuntime.effectivePolicy(configuration: stored.configuration, activeProfileID: settings.activeProfileID)
        let master = try keys.key(for: settings.keyIdentifier)
        let historyKey = try HistoryKeyDerivation.derive(master: master, keyIdentifier: settings.keyIdentifier)
        let trafficKey = try TrafficKeyDerivation.derive(master: master, keyIdentifier: settings.keyIdentifier)
        return HostInputs(
            settings: settings, configurationStore: store, stored: stored, policy: policy, historyKey: historyKey, trafficKey: trafficKey,
            requirements: try await loadRequirements(settings))
    }

    /// None of the files has to exist: a missing configuration is reported, or replaced by its previous version, when it is loaded. The
    /// statistics and subscription directories are checked whether or not they are used; a feature checks its own storage only when it is on.
    private func validateStorage(_ boundary: LocalStorageBoundary) throws {
        func file(_ path: String) throws { try boundary.validateFile(URL(fileURLWithPath: path), required: false) }
        try file(settings.configurationPath)
        try file(settings.resolvedStatePath)
        if let counter = settings.generationCounterPath { try file(counter) }
        try file(settings.historyPath)
        try file(settings.resolvedSettingsPath)
        try file(settings.resolvedAccessLogPath)
        try boundary.validateDirectory(URL(fileURLWithPath: settings.resolvedTrafficStatsPath))
        try boundary.validateDirectory(URL(fileURLWithPath: settings.resolvedSubscriptionsPath))
        if features.applicationChangeProtection { try file(settings.resolvedCodeRequirementsPath) }
        for feature in HostFeatureCatalog.enabled(features) { try feature.validateStorage(settings: settings, boundary: boundary) }
    }

    private var plan: StartPlan { environment.starts?.plan ?? StartPlan() }
    private func isProven(_ file: URL) -> Bool { environment.starts?.isProven(file) ?? false }

    /// The stored configuration, which must itself be valid. After several crashes it is the one before the last change, and then one without the
    /// long blocklists (`StartGuard`). The second comes at once when a start that lasted has read both the rules and the settings as they are.
    private func loadConfiguration() async throws -> (EncryptedConfigurationStore, StoredConfiguration) {
        let file = URL(fileURLWithPath: settings.configurationPath)
        let store = EncryptedConfigurationStore(url: file, keys: keys)
        environment.starts?.lookAtAges(of: [file, URL(fileURLWithPath: settings.resolvedSettingsPath)])
        let isProven = isProven(file)
        let leavesOutLists = plan.leavesOutLists || (plan.changesGoBack && isProven && self.isProven(URL(fileURLWithPath: settings.resolvedSettingsPath)))
        if plan.changesGoBack, !isProven, try await store.goBack(unless: { StepBack.opens($0, $1) }) {
            Log.error(.config, "The service crashed several times, so the configuration before the last change is in force")
            environment.starts?.tookBack(rules: true)
        }
        environment.starts?.willRead(file)
        guard let stored = try await store.loadOrRestore(leavingOutLists: leavesOutLists) else { throw DaemonHostError.configurationMissing }
        if stored.repairs.previousVersion {
            Log.error(.config, "The configuration was damaged, so the version before it is in force (revision \(stored.revision))")
        }
        if !stored.repairs.emptiedLists.isEmpty {
            Log.error(
                .config, "Damaged blocklists were left out; online lists are put back from their last version",
                detail: stored.repairs.emptiedLists.joined(separator: ", "))
        }
        if !stored.repairs.pausedLists.isEmpty {
            Log.error(.config, "The service crashed several times, so \(stored.repairs.pausedLists.count) long blocklist(s) are left out until the next start")
        }
        try stored.configuration.validate()
        return (store, stored)
    }

    /// The same step back for the settings. The service's state (the active profile, the last network) and the remembered signatures stay: they
    /// are not what a person edits, and their earlier versions could turn another profile on or trust another program.
    private func takeSettingsBack(_ settings: DaemonSettings) async throws {
        let file = URL(fileURLWithPath: settings.resolvedSettingsPath)
        defer { environment.starts?.willRead(file) }
        guard plan.changesGoBack, !isProven(file),
            try await settings.settingsStore(keys: keys).goBack(unless: { StepBack.keeps(ServiceSettings(json: $0), over: ServiceSettings(json: $1)) })
        else { return }
        Log.error(.config, "The service crashed several times, so the settings before the last change are in force")
        environment.starts?.tookBack(settings: true)
    }

    /// Completes a re-encryption that a crash or a power cut interrupted. The configuration is the first file rewritten and the record of the
    /// key in the daemon's settings the last step, so in between the service could not open its own files again. The key the configuration
    /// is under is the one that counts: whatever is still under another one follows it, and the settings name it from now on.
    private func finishRekey(_ settings: DaemonSettings) async throws {
        let identifier = settings.resolvedConfigurationKeyIdentifier
        var moved: [String] = []
        var stores = [("settings", settings.settingsStore(keys: keys)), ("state", settings.stateStore(keys: keys))]
        if features.applicationChangeProtection { stores.append(("code requirements", settings.codeRequirementStore(keys: keys))) }
        for (name, store) in stores where try await store.finishRekey() { moved.append(name) }
        guard !moved.isEmpty || identifier != self.settings.resolvedConfigurationKeyIdentifier else { return }
        Log.notice(.config, "An interrupted re-encryption was completed", detail: "\(identifier): \(moved.joined(separator: ", "))")
        guard identifier != self.settings.resolvedConfigurationKeyIdentifier, let persist = environment.persistConfigurationKey else { return }
        // The files are consistent, so the host can run; the next start comes back here and tries to record the key again.
        do { try await persist(identifier) } catch {
            Log.error(.config, "The key of the configuration could not be recorded in the service's settings", detail: "\(identifier): \(error)")
        }
    }

    private func loadRequirements(_ settings: DaemonSettings) async throws -> CodeRequirementStore? {
        guard features.applicationChangeProtection else { return nil }
        return try await CodeRequirementStore(file: settings.codeRequirementStore(keys: keys))
    }
}
