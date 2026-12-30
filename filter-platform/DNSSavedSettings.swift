import CryptoKit
import FileSystemPort
import Foundation
import LocalAuthentication
import PolicyWire
import Security

/// The proxy's own copy of the last settings the service gave it, so a start with the service down uses the user's resolver and not cleartext
/// system DNS. The settings hold the resolvers and the exception domains, so nothing is written unencrypted: without a key there is no copy.
protocol DNSSavedSettingsStore: Sendable {
    /// The saved settings, or nil when there are none or they cannot be read. The caller then behaves as on a first start.
    func load() -> [String: Any]?
    func save(_ settings: [String: Any])
}

/// The key of the saved copy.
protocol DNSSavedSettingsKeySource: Sendable {
    func existingKey() -> SymmetricKey?
    /// Makes and keeps a new key in place of any old one, or nil when it cannot be kept.
    func newKey() -> SymmetricKey?
}

/// AES-GCM in one file, mode 0600. A file that does not open reads as no copy and the next save replaces it: the service holds the real settings.
struct EncryptedDNSSavedSettings: DNSSavedSettingsStore {
    private static let context = Data("OpenConnection.DNSSavedSettings.v1".utf8)
    /// The service's reply to `dnsProxySettings` is refused above this size, so a larger file is not one of ours.
    private static let maximumBytes = 2 * ConfigurationWire.maximumSettingsBytes
    let url: URL
    let fileSystem: any FileSystem
    let keys: any DNSSavedSettingsKeySource

    /// Beside the service's own stores; the extension runs as root, unsandboxed.
    static let live = EncryptedDNSSavedSettings(
        url: URL(fileURLWithPath: "/Library/Application Support/OpenConnection/dns-proxy-settings.enc"), fileSystem: LiveFileSystem(),
        keys: KeychainDNSSavedSettingsKey())

    func load() -> [String: Any]? {
        do {
            guard let sealed = try fileSystem.readIfPresent(url), sealed.count <= Self.maximumBytes, let key = keys.existingKey() else { return nil }
            let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key, authenticating: Self.context)
            return try JSONSerialization.jsonObject(with: plain) as? [String: Any]
        } catch {
            Log.error(.dns, "DNS proxy could not read its saved settings", detail: "\(error)")
            return nil
        }
    }

    func save(_ settings: [String: Any]) {
        guard let key = keys.existingKey() ?? keys.newKey() else {
            Log.error(.dns, "DNS proxy has no key for its saved settings, so it keeps no copy")
            return
        }
        do {
            let plain = try JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys])
            guard let sealed = try AES.GCM.seal(plain, using: key, authenticating: Self.context).combined else { return }
            try fileSystem.createDirectory(url.deletingLastPathComponent(), mode: 0o700)
            try fileSystem.replace(url, with: sealed, mode: 0o600, durable: true)
        } catch {
            Log.error(.dns, "DNS proxy could not save a copy of its settings", detail: "\(error)")
        }
    }
}

/// One generic password in the keychain of root, the extension's user. A key that cannot be read or added means no copy; nothing ever asks the user.
struct KeychainDNSSavedSettingsKey: DNSSavedSettingsKeySource {
    private static let service = "local.openconnection.filter.dns-saved-settings"
    private static let account = "key"
    private var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: Self.account]
    }
    private var noPrompt: LAContext {
        let context = LAContext()
        context.interactionNotAllowed = true
        return context
    }

    func existingKey() -> SymmetricKey? {
        var query = item
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        query[kSecUseAuthenticationContext as String] = noPrompt
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data, data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    func newKey() -> SymmetricKey? {
        let key = SymmetricKey(size: .bits256)
        var old = item
        old[kSecUseAuthenticationContext as String] = noPrompt
        SecItemDelete(old as CFDictionary)
        var new = item
        new[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        new[kSecUseAuthenticationContext as String] = noPrompt
        let status = SecItemAdd(new as CFDictionary, nil)
        guard status == errSecSuccess else {
            Log.error(.dns, "DNS proxy could not keep a key for its saved settings", detail: "status \(status)")
            return nil
        }
        return key
    }
}
