import Foundation
import CryptoKit
import Security
import LocalAuthentication
import PolicyCore

public enum KeyProviderError: Error, Equatable { case invalidIdentifier, missingItem, accessDenied, unexpectedStatus(Int32), invalidKeyLength }
public struct KeychainReadRequest: Sendable, Equatable {
    public let service: String
    public let account: String
    public let denyInteraction: Bool
    public let allowSynchronizable: Bool
}
public protocol KeychainReadBackend: Sendable {
    func read(_ request: KeychainReadRequest) throws -> Data
}

/// Read-only, exact-match lookup for this product's key, which `FirstRunSetup` made.
/// No SecItemAdd/Update/Delete, credential enumeration, or UI/authentication fallback exists.
public struct KeychainKeyProvider: ConfigurationKeyProvider {
    public static let service = "local.openconnection.daemon.configuration"
    public let account: String
    public let keyIdentifier: String
    private let backend: any KeychainReadBackend
    public init(account: String, keyIdentifier: String, backend: any KeychainReadBackend = SecurityKeychainReadBackend()) throws {
        guard Self.validToken(account), Self.validToken(keyIdentifier) else { throw KeyProviderError.invalidIdentifier }
        self.account = account
        self.keyIdentifier = keyIdentifier
        self.backend = backend
    }
    public func key(for identifier: String) throws -> SymmetricKey {
        guard identifier == keyIdentifier else { throw KeyProviderError.invalidIdentifier }
        let bytes = try backend.read(KeychainReadRequest(service: Self.service, account: account, denyInteraction: true, allowSynchronizable: false))
        guard bytes.count == 32 else { throw KeyProviderError.invalidKeyLength }
        return SymmetricKey(data: bytes)
    }
    public static func validToken(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128
            && value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) }
    }
}

/// Key lookup for a host whose configuration stores can be re-encrypted (`recryptConfiguration`). Reads only, exact match, same service and
/// no-interaction rules as `KeychainKeyProvider`. A known identifier maps to its configured account; any other valid identifier is looked up
/// as an account of the same name, so an operator provisions the new key as a Keychain item named after the new identifier before asking for the
/// rotation. Nothing is created or deleted here.
public struct RotatableKeychainKeyProvider: ConfigurationKeyProvider {
    private let known: [String: String]
    private let backend: any KeychainReadBackend
    public init(known: [String: String], backend: any KeychainReadBackend = SecurityKeychainReadBackend()) throws {
        guard !known.isEmpty, known.allSatisfy({ KeychainKeyProvider.validToken($0.key) && KeychainKeyProvider.validToken($0.value) }) else {
            throw KeyProviderError.invalidIdentifier
        }
        self.known = known
        self.backend = backend
    }
    public func key(for identifier: String) throws -> SymmetricKey {
        guard KeychainKeyProvider.validToken(identifier) else { throw KeyProviderError.invalidIdentifier }
        let bytes = try backend.read(
            KeychainReadRequest(
                service: KeychainKeyProvider.service, account: known[identifier] ?? identifier, denyInteraction: true, allowSynchronizable: false))
        guard bytes.count == 32 else { throw KeyProviderError.invalidKeyLength }
        return SymmetricKey(data: bytes)
    }
}

public struct SecurityKeychainReadBackend: KeychainReadBackend {
    public init() {}
    public func read(_ request: KeychainReadRequest) throws -> Data {
        guard request.service == KeychainKeyProvider.service, KeychainKeyProvider.validToken(request.account), request.denyInteraction,
            !request.allowSynchronizable
        else { throw KeyProviderError.invalidIdentifier }
        let context = LAContext()
        context.interactionNotAllowed = true
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: request.service,
            kSecAttrAccount as String: request.account,
            kSecAttrSynchronizable as String: false,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true,
            kSecUseAuthenticationContext as String: context
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { throw KeyProviderError.invalidKeyLength }
            return data
        case errSecItemNotFound: throw KeyProviderError.missingItem
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled: throw KeyProviderError.accessDenied
        default: throw KeyProviderError.unexpectedStatus(status)
        }
    }
}

/// Stores a new key. Apart from the read-only providers, and used by `FirstRunSetup` alone, so nothing that runs later can create one.
public protocol KeychainKeyCreating: Sendable {
    /// Adds the item. An item of that name is an error and stays as it is.
    func add(_ key: Data, account: String) throws
}

/// Adds the key to the daemon's default keychain, which for a launchd daemon is the System keychain. The item trusts the program that adds
/// it, by team, so an updated daemon still reads it and other programs are refused.
public struct SecurityKeychainKeyCreator: KeychainKeyCreating {
    public init() {}
    public func add(_ key: Data, account: String) throws {
        guard key.count == 32 else { throw KeyProviderError.invalidKeyLength }
        guard KeychainKeyProvider.validToken(account) else { throw KeyProviderError.invalidIdentifier }
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KeychainKeyProvider.service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: "OpenConnection",
            kSecAttrSynchronizable as String: false,
            kSecValueData as String: key
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeyProviderError.unexpectedStatus(status) }
    }
}

public enum HistoryKeyDerivation {
    /// Separate AES-GCM key/domain from configuration encryption; deterministic across restarts.
    public static func derive(master: SymmetricKey, keyIdentifier: String) throws -> SymmetricKey {
        guard master.bitCount == 256, KeychainKeyProvider.validToken(keyIdentifier) else { throw KeyProviderError.invalidIdentifier }
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: master, salt: Data("OpenConnection.HistoryKey.v1".utf8), info: Data(keyIdentifier.utf8), outputByteCount: 32)
    }
}

public enum TrafficKeyDerivation {
    /// Third domain-separated key, for the monitor's traffic statistics. Same master, different salt than history.
    public static func derive(master: SymmetricKey, keyIdentifier: String) throws -> SymmetricKey {
        guard master.bitCount == 256, KeychainKeyProvider.validToken(keyIdentifier) else { throw KeyProviderError.invalidIdentifier }
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: master, salt: Data("OpenConnection.TrafficKey.v1".utf8), info: Data(keyIdentifier.utf8), outputByteCount: 32)
    }
}
