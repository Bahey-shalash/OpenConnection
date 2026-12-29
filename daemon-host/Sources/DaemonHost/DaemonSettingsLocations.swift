import Foundation

extension DaemonSettings {
    /// Where the daemon keeps its files. Each optional location defaults to a name next to the configuration or history file:
    /// `<configurationPath>.settings`, `.state`, `.coderequirements`, `.access`, `.subscriptions` and `.geo`, and `<historyPath>.traffic` (a directory
    /// with one sub-folder per user).
    public struct Locations: Sendable {
        public let configurationPath: String
        public let historyPath: String
        public let settingsPath: String?
        public let trafficStatsPath: String?
        public let subscriptionsPath: String?
        /// Encrypted file for the active profile and the last network.
        public let statePath: String?
        /// Encrypted file for the stored code requirements.
        public let codeRequirementsPath: String?
        /// Where the statistics anti-rollback counter lives, outside the statistics directory. With neither this nor
        /// `generationCounterKeychainAccount` the counter sits inside the statistics directory, which does not catch a whole-directory restore.
        public let generationCounterPath: String?
        /// A directory the daemon owns for the geolocation database: the current file, the last good one and the update state.
        public let geoPath: String?
        /// A database shipped with the product, copied in when the geolocation directory has none.
        public let geoSeedPath: String?

        public init(
            configurationPath: String, historyPath: String, settingsPath: String? = nil, trafficStatsPath: String? = nil,
            subscriptionsPath: String? = nil, statePath: String? = nil, codeRequirementsPath: String? = nil, generationCounterPath: String? = nil,
            geoPath: String? = nil, geoSeedPath: String? = nil
        ) {
            self.configurationPath = configurationPath
            self.historyPath = historyPath
            self.settingsPath = settingsPath
            self.trafficStatsPath = trafficStatsPath
            self.subscriptionsPath = subscriptionsPath
            self.statePath = statePath
            self.codeRequirementsPath = codeRequirementsPath
            self.generationCounterPath = generationCounterPath
            self.geoPath = geoPath
            self.geoSeedPath = geoSeedPath
        }

        public var resolvedGeoPath: String { geoPath ?? configurationPath + ".geo" }
        public var resolvedCodeRequirementsPath: String { codeRequirementsPath ?? configurationPath + ".coderequirements" }
        public var resolvedStatePath: String { statePath ?? configurationPath + ".state" }
        /// The record of what programs other than the app did.
        public var resolvedAccessLogPath: String { configurationPath + ".access" }
        public var resolvedSettingsPath: String { settingsPath ?? configurationPath + ".settings" }
        public var resolvedTrafficStatsPath: String { trafficStatsPath ?? historyPath + ".traffic" }
        public var resolvedSubscriptionsPath: String { subscriptionsPath ?? configurationPath + ".subscriptions" }

        /// Every path is absolute and free of NUL bytes; the configuration, history and each derived location are distinct; the geolocation
        /// directory has a place of its own, outside the statistics and subscription directories; the generation counter is outside the
        /// statistics directory; the geolocation seed is absolute.
        func validate() throws {
            guard configurationPath.hasPrefix("/"), historyPath.hasPrefix("/"), configurationPath != historyPath, !configurationPath.contains("\0"),
                !historyPath.contains("\0")
            else { throw DaemonHostError.invalidSettings("Distinct absolute configuration/history paths required") }
            let distinct = [
                configurationPath, historyPath, resolvedSettingsPath, resolvedStatePath, resolvedTrafficStatsPath, resolvedSubscriptionsPath,
                resolvedCodeRequirementsPath, resolvedAccessLogPath
            ]
            guard distinct.allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") }), Set(distinct).count == distinct.count else {
                throw DaemonHostError.invalidSettings("Configuration, history, settings, traffic and subscription locations must be distinct absolute paths")
            }
            if let path = geoPath {
                guard path.hasPrefix("/"), !path.contains("\0"), !distinct.contains(path), !(path + "/").hasPrefix(resolvedTrafficStatsPath + "/"),
                    !(path + "/").hasPrefix(resolvedSubscriptionsPath + "/")
                else { throw DaemonHostError.invalidSettings("The geolocation directory must be an absolute path of its own") }
            }
            if let seed = geoSeedPath {
                guard seed.hasPrefix("/"), !seed.contains("\0") else { throw DaemonHostError.invalidSettings("The geolocation seed must be an absolute path") }
            }
            if let path = generationCounterPath {
                guard path.hasPrefix("/"), !path.contains("\0"), !distinct.contains(path), !(path + "/").hasPrefix(resolvedTrafficStatsPath + "/")
                else { throw DaemonHostError.invalidSettings("The generation counter must be an absolute path outside the statistics directory") }
            }
        }

        init(decoding container: KeyedDecodingContainer<DaemonSettings.Field>) throws {
            configurationPath = try container.decode(String.self, forKey: .configurationPath)
            historyPath = try container.decode(String.self, forKey: .historyPath)
            settingsPath = try container.decodeIfPresent(String.self, forKey: .settingsPath)
            trafficStatsPath = try container.decodeIfPresent(String.self, forKey: .trafficStatsPath)
            subscriptionsPath = try container.decodeIfPresent(String.self, forKey: .subscriptionsPath)
            statePath = try container.decodeIfPresent(String.self, forKey: .statePath)
            codeRequirementsPath = try container.decodeIfPresent(String.self, forKey: .codeRequirementsPath)
            generationCounterPath = try container.decodeIfPresent(String.self, forKey: .generationCounterPath)
            geoPath = try container.decodeIfPresent(String.self, forKey: .geoPath)
            geoSeedPath = try container.decodeIfPresent(String.self, forKey: .geoSeedPath)
        }

        func encode(into container: inout KeyedEncodingContainer<DaemonSettings.Field>) throws {
            try container.encode(configurationPath, forKey: .configurationPath)
            try container.encode(historyPath, forKey: .historyPath)
            try container.encodeIfPresent(settingsPath, forKey: .settingsPath)
            try container.encodeIfPresent(trafficStatsPath, forKey: .trafficStatsPath)
            try container.encodeIfPresent(subscriptionsPath, forKey: .subscriptionsPath)
            try container.encodeIfPresent(statePath, forKey: .statePath)
            try container.encodeIfPresent(codeRequirementsPath, forKey: .codeRequirementsPath)
            try container.encodeIfPresent(generationCounterPath, forKey: .generationCounterPath)
            try container.encodeIfPresent(geoPath, forKey: .geoPath)
            try container.encodeIfPresent(geoSeedPath, forKey: .geoSeedPath)
        }
    }
}
