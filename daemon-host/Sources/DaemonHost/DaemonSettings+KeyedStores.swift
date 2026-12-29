import FileSystemPort
import Foundation
import PolicyCore
import PolicyService

/// The stores that a re-encryption moves together with the configuration, all under the configuration's key.
extension DaemonSettings {
    func settingsStore(keys: any ConfigurationKeyProvider) -> EncryptedSettingsStore {
        store(resolvedSettingsPath, keys, format: EncryptedSettingsStore.settingsFormat)
    }
    func stateStore(keys: any ConfigurationKeyProvider) -> EncryptedSettingsStore {
        store(resolvedStatePath, keys, format: EncryptedSettingsStore.stateFormat)
    }
    func codeRequirementStore(keys: any ConfigurationKeyProvider) -> EncryptedSettingsStore {
        EncryptedSettingsStore(
            url: URL(fileURLWithPath: resolvedCodeRequirementsPath), keys: keys, keyIdentifier: resolvedConfigurationKeyIdentifier,
            format: CodeRequirementStore.format, maximumBytes: CodeRequirementStore.maximumFileBytes)
    }
    private func store(_ path: String, _ keys: any ConfigurationKeyProvider, format: String) -> EncryptedSettingsStore {
        EncryptedSettingsStore(url: URL(fileURLWithPath: path), keys: keys, keyIdentifier: resolvedConfigurationKeyIdentifier, format: format)
    }

    /// The same settings with the configuration under `identifier`. A rotated key's Keychain account has the name of its identifier; the
    /// first key keeps the account it always had, so going back to it takes the two names out.
    func withConfigurationKey(_ identifier: String) -> DaemonSettings {
        guard identifier != resolvedConfigurationKeyIdentifier else { return self }
        let rotated = identifier == keyIdentifier ? nil : identifier
        return DaemonSettings(
            pins: pins, lifecycle: lifecycle, locations: locations,
            keyNames: KeyNames(
                keychainAccount: keychainAccount, keyIdentifier: keyIdentifier, configurationKeyIdentifier: rotated,
                configurationKeychainAccount: rotated, generationCounterKeychainAccount: generationCounterKeychainAccount),
            switches: switches, intervals: intervals, activeProfileID: activeProfileID, configurationWriterUserIDs: configurationWriterUserIDs)
    }

    /// Records the configuration's key in the settings file at `url` (atomic replace, same permissions), so a restart opens the stores. The
    /// other values of the file stay as they are, and the new content is validated before it replaces the file.
    public static func recordConfigurationKey(_ identifier: String, in url: URL, fileSystem: any FileSystem) throws {
        guard KeychainKeyProvider.validToken(identifier) else { throw KeyProviderError.invalidIdentifier }
        guard var object = try JSONSerialization.jsonObject(with: fileSystem.read(url)) as? [String: Any] else {
            throw DaemonHostError.invalidSettings("Settings file is not an object")
        }
        let rotated = identifier == object["keyIdentifier"] as? String ? nil : identifier
        object["configurationKeyIdentifier"] = rotated
        object["configurationKeychainAccount"] = rotated
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try JSONDecoder().decode(DaemonSettings.self, from: data).validate()
        try fileSystem.replace(url, with: data, mode: try fileSystem.attributes(url).mode, durable: true)
    }
}
