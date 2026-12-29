import FileSystemPort
import Foundation
import PolicyCore

/// First-run provisioning: writes the initial encrypted configuration that `DaemonRuntime.prepare` requires.
///
/// The configuration is empty and in Silent Allow mode with the filter on. Until the user adds rules and switches to Alert mode, no flow
/// waits for a prompt, so installing the filter cannot stall the machine's connections. The key is read with the same pre-provisioned
/// key provider the daemon uses; nothing here creates or stores keys, and an existing configuration is never replaced. One whose file is gone
/// but whose previous version is there counts as existing, and is put back.
public enum ConfigurationInitializer {
    public enum InitializationError: Error, Equatable { case configurationExists }

    public static func initialConfiguration() -> Configuration {
        Configuration(policy: Policy(rules: [], mode: .silentAllow, filterEnabled: true))
    }

    /// Returns the stored revision.
    @discardableResult
    public static func initialize(settings: DaemonSettings, keys: any ConfigurationKeyProvider, fileSystem: any FileSystem) async throws -> UInt64 {
        try settings.validate()
        let url = URL(fileURLWithPath: settings.configurationPath)
        try LocalStorageBoundary(fileSystem: fileSystem).validateFile(url, required: false)
        let store = EncryptedConfigurationStore(url: url, keys: keys)
        guard try await store.loadOrRestore() == nil else { throw InitializationError.configurationExists }
        let configuration = initialConfiguration()
        try configuration.validate()
        return try await store.save(configuration, keyIdentifier: settings.resolvedConfigurationKeyIdentifier, expectedRevision: nil)
    }
}
