import FileSystemPort
import Foundation
import PolicyWire
import Security

/// Deletes one item of the daemon's default keychain. Apart from the providers that read and create keys, and used by `InstalledData` alone.
public protocol KeychainItemRemoving: Sendable {
    /// Removes the item. One that is not there is not an error.
    func remove(service: String, account: String) throws
}

public struct SecurityKeychainItemRemover: KeychainItemRemoving {
    public init() {}
    public func remove(service: String, account: String) throws {
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
        var status = SecItemDelete(item as CFDictionary)
        if status == errSecInvalidOwnerEdit { status = removeForeign(item) }
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeyProviderError.unexpectedStatus(status) }
    }
    /// `SecItemDelete` leaves an item alone that another program made, also for root: the DNS proxy made the key of its saved settings. The file
    /// keychain's own call has no such rule (macOS 27.3), and nothing newer replaces it for a system keychain.
    private func removeForeign(_ item: [String: Any]) -> OSStatus {
        var query = item
        query[kSecReturnRef as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        guard status == errSecSuccess, let found, CFGetTypeID(found) == SecKeychainItemGetTypeID() else { return status }
        return SecKeychainItemDelete(unsafeDowncast(found, to: SecKeychainItem.self))
    }
}

/// What this product keeps on the Mac outside the app's bundle and the person's own folder: one folder and its keys. `FirstRunSetup` made it,
/// and this takes it away again when the owner uninstalls and wants nothing left (`DataRemovalOrder`).
public struct InstalledData: Sendable {
    public enum RemovalError: Error, Equatable {
        /// The path does not lead to a real folder, so it is not followed.
        case notAFolder(String)
    }
    /// The key the DNS proxy keeps for its saved settings, whose file is in the same folder (`keychain.dnsSavedSettingsService` of
    /// deployment/identities.json).
    static let dnsSavedSettingsKey = (service: "local.openconnection.filter.dns-saved-settings", account: "key")

    private let folder: URL
    private let fileSystem: any FileSystem
    private let keychain: any KeychainItemRemoving

    public init(folder: URL = FirstRunSetup.dataFolder, fileSystem: any FileSystem, keychain: any KeychainItemRemoving) {
        self.folder = folder
        self.fileSystem = fileSystem
        self.keychain = keychain
    }

    /// The folder first. When it cannot go the keys stay with it: files without their key would keep a later installation from starting, while a
    /// key without files does no harm.
    public func remove(settings: DaemonSettings) throws {
        do {
            guard try fileSystem.attributes(folder).kind == .directory else { throw RemovalError.notAFolder(folder.path) }
            try fileSystem.remove(folder)
        } catch FileSystemError.notFound {}
        for account in Set([settings.keychainAccount, settings.resolvedConfigurationKeychainAccount]) {
            try keychain.remove(service: KeychainKeyProvider.service, account: account)
        }
        if let account = settings.generationCounterKeychainAccount {
            try keychain.remove(service: KeychainGenerationBackend.service, account: account)
        }
        try keychain.remove(service: Self.dnsSavedSettingsKey.service, account: Self.dnsSavedSettingsKey.account)
    }
}
