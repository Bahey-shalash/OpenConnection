import CryptoKit
import FileSystemPort
import Foundation
import Security
import LocalAuthentication
import TrafficStats

// Anti-rollback counters for the statistics store, kept outside its data directory. Original design.
//
// `TrafficStats` records the highest generation it committed in a `GenerationCounterStore` and refuses an older store.
// A counter inside the data directory is restored together with it by a whole-directory restore, so the daemon supplies
// one that lives elsewhere. Two options, chosen by daemon settings:
//  - `generationCounterKeychainAccount`: `ProtectedGenerationCounter` over `KeychainGenerationBackend`. Best, but the item
//    must be provisioned (an installer creates it with the daemon as the only permitted app); nothing here does that.
//  - `generationCounterPath`: the monitor package's `FileGenerationCounter` at a path outside the statistics directory,
//    for example below a root-owned folder that backup tools skip. Weaker: a copied-back older counter file is accepted.

/// Raw storage for one small value. The Keychain is one implementation; tests use a fake.
public protocol GenerationValueBackend: Sendable {
    func read() throws -> Data?
    func write(_ data: Data) throws
}

public final class InMemoryGenerationBackend: GenerationValueBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?
    public init(_ value: Data? = nil) { self.value = value }
    public func read() throws -> Data? { lock.withLock { value } }
    public func write(_ data: Data) throws { lock.withLock { value = data } }
}

/// Stores the generation as magic, 8 little-endian bytes and an HMAC-SHA256 under a key derived from the statistics key,
/// so a damaged or hand-edited value is noticed (`TrafficStatsError.corrupt`) instead of being read as a generation. The
/// MAC does not stop replay of an older valid value; where the value lives is what does that.
public struct ProtectedGenerationCounter: GenerationCounterStore {
    static let magic = Array("OCGEN001".utf8)
    private let backend: any GenerationValueBackend
    private let macKey: SymmetricKey
    public init(backend: any GenerationValueBackend, key: SymmetricKey) {
        self.backend = backend
        macKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: Data("openconnection.daemon.traffic-generation".utf8), outputByteCount: 32)
    }
    public func load() throws -> UInt64? {
        guard let data = try backend.read() else { return nil }
        let bytes = [UInt8](data)
        guard bytes.count == 48, Array(bytes[0..<8]) == Self.magic else { throw TrafficStatsError.corrupt("generation counter") }
        let expected = Array(HMAC<SHA256>.authenticationCode(for: bytes[0..<16], using: macKey))
        var diff: UInt8 = 0
        for i in 0..<32 { diff |= expected[i] ^ bytes[16 + i] }
        guard diff == 0 else { throw TrafficStatsError.corrupt("generation counter authentication") }
        var value: UInt64 = 0
        for i in 0..<8 { value |= UInt64(bytes[8 + i]) << UInt64(8 * i) }
        return value
    }
    public func store(_ generation: UInt64) throws {
        var body = Self.magic
        for i in 0..<8 { body.append(UInt8((generation >> UInt64(8 * i)) & 0xff)) }
        try backend.write(Data(body + Array(HMAC<SHA256>.authenticationCode(for: body, using: macKey))))
    }
}

/// One generic-password item. Unlike the read-only configuration key provider this one writes, because the counter changes;
/// it never touches any other item, never synchronizes, never shows authentication UI. It creates the item on the first
/// write when none exists: a deployment that wants stricter ACLs creates the item first. Not exercised by the tests (it
/// needs a real Keychain and signing); `ProtectedGenerationCounter` is tested against a fake backend.
public struct KeychainGenerationBackend: GenerationValueBackend {
    public static let service = "local.openconnection.daemon.traffic-generation"
    public let account: String
    public init(account: String) { self.account = account }
    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]
    }
    public func read() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        let context = LAContext()
        context.interactionNotAllowed = true
        request[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw TrafficStatsError.io("generation counter keychain read") }
        return data
    }
    public func write(_ data: Data) throws {
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw TrafficStatsError.io("generation counter keychain update") }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw TrafficStatsError.io("generation counter keychain add") }
    }
}

enum GenerationProtectionFactory {
    /// Keychain account first, then a file outside the statistics directory, else the monitor package's in-directory default.
    static func make(settings: DaemonSettings, key: SymmetricKey, override: (any GenerationCounterStore)?, fileSystem: any FileSystem) -> GenerationProtection {
        if let override { return .custom(override) }
        if let account = settings.generationCounterKeychainAccount {
            return .custom(ProtectedGenerationCounter(backend: KeychainGenerationBackend(account: account), key: key))
        }
        if let path = settings.generationCounterPath {
            return .custom(FileGenerationCounter(url: URL(fileURLWithPath: path), key: key, fileSystem: fileSystem))
        }
        return .directoryFile
    }
}
