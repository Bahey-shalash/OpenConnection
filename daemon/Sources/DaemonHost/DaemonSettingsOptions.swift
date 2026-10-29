import Foundation

extension DaemonSettings {
    /// The Keychain accounts and key identifiers. The key for the configuration, settings, state and code-requirement stores can be rotated on
    /// its own (`recryptConfiguration`): `configurationKeyIdentifier` and `configurationKeychainAccount` name the rotated key and its Keychain
    /// account. Without them `keyIdentifier` and `keychainAccount` serve every store. History and statistics keep deriving their keys from
    /// `keyIdentifier`.
    public struct KeyNames: Sendable {
        public let keychainAccount: String
        public let keyIdentifier: String
        public let configurationKeyIdentifier: String?
        public let configurationKeychainAccount: String?
        /// Keychain account of the statistics anti-rollback counter; it wins over `generationCounterPath`.
        public let generationCounterKeychainAccount: String?

        public init(
            keychainAccount: String, keyIdentifier: String, configurationKeyIdentifier: String? = nil, configurationKeychainAccount: String? = nil,
            generationCounterKeychainAccount: String? = nil
        ) {
            self.keychainAccount = keychainAccount
            self.keyIdentifier = keyIdentifier
            self.configurationKeyIdentifier = configurationKeyIdentifier
            self.configurationKeychainAccount = configurationKeychainAccount
            self.generationCounterKeychainAccount = generationCounterKeychainAccount
        }

        public var resolvedConfigurationKeyIdentifier: String { configurationKeyIdentifier ?? keyIdentifier }
        public var resolvedConfigurationKeychainAccount: String { configurationKeychainAccount ?? keychainAccount }

        /// The counter's account is a non-empty name of at most 128 bytes, the rotated key names are tokens, and the main account and
        /// identifier build a key provider.
        func validate() throws {
            if let account = generationCounterKeychainAccount {
                guard !account.isEmpty, account.utf8.count <= 128, !account.contains("\0") else {
                    throw DaemonHostError.invalidSettings("Invalid generation counter Keychain account")
                }
            }
            if let id = configurationKeyIdentifier {
                guard KeychainKeyProvider.validToken(id) else { throw DaemonHostError.invalidSettings("Invalid configuration key identifier") }
            }
            if let account = configurationKeychainAccount {
                guard KeychainKeyProvider.validToken(account) else { throw DaemonHostError.invalidSettings("Invalid configuration Keychain account") }
            }
            _ = try KeychainKeyProvider(account: keychainAccount, keyIdentifier: keyIdentifier, backend: UnusedKeychainBackend())
        }

        init(decoding container: KeyedDecodingContainer<DaemonSettings.Field>) throws {
            keychainAccount = try container.decode(String.self, forKey: .keychainAccount)
            keyIdentifier = try container.decode(String.self, forKey: .keyIdentifier)
            configurationKeyIdentifier = try container.decodeIfPresent(String.self, forKey: .configurationKeyIdentifier)
            configurationKeychainAccount = try container.decodeIfPresent(String.self, forKey: .configurationKeychainAccount)
            generationCounterKeychainAccount = try container.decodeIfPresent(String.self, forKey: .generationCounterKeychainAccount)
        }

        func encode(into container: inout KeyedEncodingContainer<DaemonSettings.Field>) throws {
            try container.encode(keychainAccount, forKey: .keychainAccount)
            try container.encode(keyIdentifier, forKey: .keyIdentifier)
            try container.encodeIfPresent(configurationKeyIdentifier, forKey: .configurationKeyIdentifier)
            try container.encodeIfPresent(configurationKeychainAccount, forKey: .configurationKeychainAccount)
            try container.encodeIfPresent(generationCounterKeychainAccount, forKey: .generationCounterKeychainAccount)
        }
    }

    /// The switches of the optional parts of the host. A switch the file leaves out takes the default `HostFeatures` gives it: everything is
    /// on except geolocation updates, so the daemon never reaches a server of its own accord.
    public struct Switches: Sendable {
        /// false turns the subscription scheduler off.
        public let subscriptionsEnabled: Bool?
        /// false turns network discovery (automatic profile switching) off.
        public let networkDiscoveryEnabled: Bool?
        /// false turns application change protection (stored code requirements) off.
        public let applicationChangeProtection: Bool?
        /// false turns locations off.
        public let geoEnabled: Bool?
        /// true lets the daemon download a newer geolocation database from the DB-IP host; false keeps the installed file.
        public let geoUpdatesEnabled: Bool?

        public init(
            subscriptionsEnabled: Bool? = nil, networkDiscoveryEnabled: Bool? = nil, applicationChangeProtection: Bool? = nil,
            geoEnabled: Bool? = nil, geoUpdatesEnabled: Bool? = nil
        ) {
            self.subscriptionsEnabled = subscriptionsEnabled
            self.networkDiscoveryEnabled = networkDiscoveryEnabled
            self.applicationChangeProtection = applicationChangeProtection
            self.geoEnabled = geoEnabled
            self.geoUpdatesEnabled = geoUpdatesEnabled
        }

        init(decoding container: KeyedDecodingContainer<DaemonSettings.Field>) throws {
            subscriptionsEnabled = try container.decodeIfPresent(Bool.self, forKey: .subscriptionsEnabled)
            networkDiscoveryEnabled = try container.decodeIfPresent(Bool.self, forKey: .networkDiscoveryEnabled)
            applicationChangeProtection = try container.decodeIfPresent(Bool.self, forKey: .applicationChangeProtection)
            geoEnabled = try container.decodeIfPresent(Bool.self, forKey: .geoEnabled)
            geoUpdatesEnabled = try container.decodeIfPresent(Bool.self, forKey: .geoUpdatesEnabled)
        }

        func encode(into container: inout KeyedEncodingContainer<DaemonSettings.Field>) throws {
            try container.encodeIfPresent(subscriptionsEnabled, forKey: .subscriptionsEnabled)
            try container.encodeIfPresent(networkDiscoveryEnabled, forKey: .networkDiscoveryEnabled)
            try container.encodeIfPresent(applicationChangeProtection, forKey: .applicationChangeProtection)
            try container.encodeIfPresent(geoEnabled, forKey: .geoEnabled)
            try container.encodeIfPresent(geoUpdatesEnabled, forKey: .geoUpdatesEnabled)
        }
    }

    /// How often the host does its periodic work.
    public struct Intervals: Sendable {
        /// Seconds between history checkpoints, `HostPolicy.historySaveIntervalRange`.
        public let historySaveIntervalSeconds: UInt32
        /// How often prompt deadlines are checked without any RPC, `HostPolicy.expiryIntervalRange`, default 1.
        public let expiryIntervalSeconds: UInt32?

        public init(historySaveIntervalSeconds: UInt32 = 30, expiryIntervalSeconds: UInt32? = nil) {
            self.historySaveIntervalSeconds = historySaveIntervalSeconds
            self.expiryIntervalSeconds = expiryIntervalSeconds
        }

        public var resolvedExpiryInterval: TimeInterval { TimeInterval(expiryIntervalSeconds ?? 1) }

        func validate() throws {
            guard expiryIntervalSeconds.map({ HostPolicy.expiryIntervalRange.contains($0) }) ?? true else {
                throw DaemonHostError.invalidSettings("Expiry interval must be 1...60 seconds")
            }
            guard HostPolicy.historySaveIntervalRange.contains(historySaveIntervalSeconds) else {
                throw DaemonHostError.invalidSettings("History save interval must be 1...3600 seconds")
            }
        }

        init(decoding container: KeyedDecodingContainer<DaemonSettings.Field>) throws {
            historySaveIntervalSeconds = try container.decode(UInt32.self, forKey: .historySaveIntervalSeconds)
            expiryIntervalSeconds = try container.decodeIfPresent(UInt32.self, forKey: .expiryIntervalSeconds)
        }

        func encode(into container: inout KeyedEncodingContainer<DaemonSettings.Field>) throws {
            try container.encode(historySaveIntervalSeconds, forKey: .historySaveIntervalSeconds)
            try container.encodeIfPresent(expiryIntervalSeconds, forKey: .expiryIntervalSeconds)
        }
    }
}

struct UnusedKeychainBackend: KeychainReadBackend { func read(_ request: KeychainReadRequest) throws -> Data { throw KeyProviderError.accessDenied } }
