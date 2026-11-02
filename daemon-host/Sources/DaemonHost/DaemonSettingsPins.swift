import Foundation
import PolicyCore
import PolicyWire

extension DaemonSettings {
    /// The peers the daemon trusts: the filter (provider) and the app (agent), each pinned by team and bundle identifier, the command line
    /// tool inside the app, and the Mach service each role is reached on.
    public struct Pins: Sendable {
        public let providerTeam: String
        public let providerBundleIdentifier: String
        public let agentTeam: String
        public let agentBundleIdentifier: String
        public let providerMachService: String
        public let agentMachService: String
        /// Second identity the agent listener accepts besides `agentBundleIdentifier`: the command line tool shipped inside the app
        /// (`Contents/Helpers/openconnection`), signed by `agentTeam`. Without it only the app can connect.
        public let cliBundleIdentifier: String?

        public init(
            providerTeam: String, providerBundleIdentifier: String, agentTeam: String, agentBundleIdentifier: String, providerMachService: String,
            agentMachService: String, cliBundleIdentifier: String? = nil
        ) {
            self.providerTeam = providerTeam
            self.providerBundleIdentifier = providerBundleIdentifier
            self.agentTeam = agentTeam
            self.agentBundleIdentifier = agentBundleIdentifier
            self.providerMachService = providerMachService
            self.agentMachService = agentMachService
            self.cliBundleIdentifier = cliBundleIdentifier
        }

        /// Every identifier the agent pin accepts.
        public var agentBundleIdentifiers: [String] { [agentBundleIdentifier] + (cliBundleIdentifier.map { [$0] } ?? []) }

        /// The two pins are well formed and separate, the command line tool has an identifier of its own (also apart from the lifecycle
        /// role's), and the two Mach services are valid and differ.
        func validate(lifecycleBundleIdentifier: String?) throws {
            _ = try PeerCodePin.developer(team: providerTeam, bundleIdentifier: providerBundleIdentifier)
            _ = try PeerCodePin.developer(team: agentTeam, bundleIdentifiers: agentBundleIdentifiers)
            guard !agentBundleIdentifiers.contains(providerBundleIdentifier) else {
                throw DaemonHostError.invalidSettings("Provider and agent bundle pins must be separate")
            }
            if let cli = cliBundleIdentifier {
                guard cli != agentBundleIdentifier, cli != lifecycleBundleIdentifier else {
                    throw DaemonHostError.invalidSettings("The command line tool needs its own bundle identifier")
                }
            }
            for label in [providerMachService, agentMachService] {
                guard MachServiceLabel.isValid(label) else {
                    throw DaemonHostError.invalidSettings("Mach service labels require exact local.openconnection namespace names")
                }
            }
            guard providerMachService != agentMachService else { throw DaemonHostError.invalidSettings("Provider and agent Mach services must differ") }
        }

        init(decoding container: KeyedDecodingContainer<DaemonSettings.Field>) throws {
            providerTeam = try container.decode(String.self, forKey: .providerTeam)
            providerBundleIdentifier = try container.decode(String.self, forKey: .providerBundleIdentifier)
            agentTeam = try container.decode(String.self, forKey: .agentTeam)
            agentBundleIdentifier = try container.decode(String.self, forKey: .agentBundleIdentifier)
            providerMachService = try container.decode(String.self, forKey: .providerMachService)
            agentMachService = try container.decode(String.self, forKey: .agentMachService)
            cliBundleIdentifier = try container.decodeIfPresent(String.self, forKey: .cliBundleIdentifier)
        }

        func encode(into container: inout KeyedEncodingContainer<DaemonSettings.Field>) throws {
            try container.encode(providerTeam, forKey: .providerTeam)
            try container.encode(providerBundleIdentifier, forKey: .providerBundleIdentifier)
            try container.encode(agentTeam, forKey: .agentTeam)
            try container.encode(agentBundleIdentifier, forKey: .agentBundleIdentifier)
            try container.encode(providerMachService, forKey: .providerMachService)
            try container.encode(agentMachService, forKey: .agentMachService)
            try container.encodeIfPresent(cliBundleIdentifier, forKey: .cliBundleIdentifier)
        }
    }

    /// The Endpoint Security extension's own pinned role for process lifecycle events. All three values or none. The Mach service must also
    /// be declared by the launchd job. Without them no lifecycle listener starts and ended-process detection uses SecCode alone.
    public struct LifecyclePin: Sendable {
        public let machService: String?
        public let team: String?
        public let bundleIdentifier: String?

        public init(machService: String? = nil, team: String? = nil, bundleIdentifier: String? = nil) {
            self.machService = machService
            self.team = team
            self.bundleIdentifier = bundleIdentifier
        }

        /// All three values, when the role is configured.
        public var configured: (service: String, team: String, bundle: String)? {
            guard let machService, let team, let bundleIdentifier else { return nil }
            return (machService, team, bundleIdentifier)
        }

        /// The three values are set together; when they are, the pin is well formed and the role has its own Mach service and bundle,
        /// apart from the provider's and the agent's.
        func validate(against pins: Pins) throws {
            let values = [machService, team, bundleIdentifier]
            guard values.allSatisfy({ $0 == nil }) || values.allSatisfy({ $0 != nil }) else {
                throw DaemonHostError.invalidSettings("The lifecycle Mach service, team and bundle identifier are set together")
            }
            guard let (service, team, bundle) = configured else { return }
            _ = try PeerCodePin.developer(team: team, bundleIdentifier: bundle)
            guard MachServiceLabel.isValid(service), ![pins.providerMachService, pins.agentMachService].contains(service),
                ![pins.providerBundleIdentifier, pins.agentBundleIdentifier].contains(bundle)
            else { throw DaemonHostError.invalidSettings("The lifecycle role needs its own Mach service and bundle pin") }
        }

        init(decoding container: KeyedDecodingContainer<DaemonSettings.Field>) throws {
            machService = try container.decodeIfPresent(String.self, forKey: .lifecycleMachService)
            team = try container.decodeIfPresent(String.self, forKey: .lifecycleTeam)
            bundleIdentifier = try container.decodeIfPresent(String.self, forKey: .lifecycleBundleIdentifier)
        }

        func encode(into container: inout KeyedEncodingContainer<DaemonSettings.Field>) throws {
            try container.encodeIfPresent(machService, forKey: .lifecycleMachService)
            try container.encodeIfPresent(team, forKey: .lifecycleTeam)
            try container.encodeIfPresent(bundleIdentifier, forKey: .lifecycleBundleIdentifier)
        }
    }
}

/// The rule for the name of a Mach service the daemon accepts: inside the `local.openconnection.` namespace, ASCII letters, digits, `-` and
/// `.` only, at most 128 bytes, no `..` and no trailing dot. One rule for the provider, agent and lifecycle roles.
enum MachServiceLabel {
    static func isValid(_ label: String) -> Bool {
        label.hasPrefix(ServiceNames.namespace) && label.utf8.count <= HostPolicy.machServiceLabelByteLimit
            && label.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46].contains($0) })
            && !label.contains("..") && !label.hasSuffix(".")
    }
}
