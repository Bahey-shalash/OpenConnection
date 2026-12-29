import Foundation

public struct Profile: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var mode: OperationMode
    public var priority: Int
    public var networks: [NetworkMatch]
    public init(id: String, name: String, mode: OperationMode = .interactive, priority: Int = 0, networks: [NetworkMatch] = []) {
        self.id = id
        self.name = name
        self.mode = mode
        self.priority = priority
        self.networks = networks
    }
}

/// An OS adapter supplies fingerprints; these are not authenticated by the policy core.
public struct NetworkContext: Codable, Sendable {
    public var interfaceName: String?
    public var networkFingerprint: String?
    public var wifiSSID: String?
    public var vpnRemoteHostname: String?
    public init(interfaceName: String? = nil, networkFingerprint: String? = nil, wifiSSID: String? = nil, vpnRemoteHostname: String? = nil) {
        self.interfaceName = interfaceName
        self.networkFingerprint = networkFingerprint
        self.wifiSSID = wifiSSID
        self.vpnRemoteHostname = vpnRemoteHostname
    }
}

public struct NetworkMatch: Codable, Equatable, Sendable {
    public var interfaceName: String?
    public var networkFingerprint: String?
    public var wifiSSID: String?
    public var vpnRemoteHostname: String?
    public init(interfaceName: String? = nil, networkFingerprint: String? = nil, wifiSSID: String? = nil, vpnRemoteHostname: String? = nil) {
        self.interfaceName = interfaceName
        self.networkFingerprint = networkFingerprint
        self.wifiSSID = wifiSSID
        self.vpnRemoteHostname = vpnRemoteHostname
    }
    var specificity: Int { [interfaceName, networkFingerprint, wifiSSID, vpnRemoteHostname].compactMap { $0 }.count }
    func matches(_ context: NetworkContext) -> Bool {
        specificity > 0 && (interfaceName == nil || interfaceName == context.interfaceName)
            && (networkFingerprint == nil || networkFingerprint == context.networkFingerprint) && (wifiSSID == nil || wifiSSID == context.wifiSSID)
            && (vpnRemoteHostname == nil || vpnRemoteHostname?.lowercased() == context.vpnRemoteHostname?.lowercased())
    }
}

/// A configuration that passed `Configuration.validate`, so the steps of one change check it once and hand it on.
public struct ValidatedConfiguration: Sendable {
    public let configuration: Configuration
    fileprivate init(_ configuration: Configuration) { self.configuration = configuration }
}

public struct Configuration: Codable, Sendable {
    public var policy: Policy
    public var profiles: [Profile]
    public init(policy: Policy, profiles: [Profile] = []) {
        self.policy = policy
        self.profiles = profiles
    }

    public func validated() throws -> ValidatedConfiguration {
        try validate()
        return ValidatedConfiguration(self)
    }
    public func validate() throws {
        _ = try PolicyValidator.validate(policy)
        guard Set(profiles.map(\.id)).count == profiles.count else { throw PolicyError.invalid("Duplicate profile ID") }
        for profile in profiles {
            guard !profile.id.isEmpty, !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PolicyError.invalid("Empty profile identity")
            }
            for network in profile.networks {
                guard network.specificity > 0,
                    [network.interfaceName, network.networkFingerprint, network.wifiSSID, network.vpnRemoteHostname].compactMap({ $0 }).allSatisfy({
                        !$0.isEmpty
                    })
                else { throw PolicyError.invalid("Empty profile network matcher") }
            }
        }
        let knownProfiles = Set(profiles.map(\.id))
        for rule in policy.rules {
            if let id = rule.profileID, !knownProfiles.contains(id) { throw PolicyError.invalid("Unknown profile for \(rule.id)") }
        }
    }

    /// Clone-specific deterministic selection: priority, most constrained network match, stable ID.
    public func automaticProfile(for network: NetworkContext) -> Profile? {
        profiles.compactMap { profile -> (Profile, Int)? in
            guard let specificity = profile.networks.filter({ $0.matches(network) }).map(\.specificity).max() else { return nil }
            return (profile, specificity)
        }.sorted { lhs, rhs in
            if lhs.0.priority != rhs.0.priority { return lhs.0.priority > rhs.0.priority }
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.id < rhs.0.id
        }.first?.0
    }

    public func policy(forProfile id: String?) throws -> Policy {
        var result = policy
        if let id {
            guard let profile = profiles.first(where: { $0.id == id }) else { throw PolicyError.invalid("Unknown profile") }
            result.mode = profile.mode
            // Groups switched off for this profile (`RuleGroup.disabledInProfiles`) do not apply while it is active.
            result.groups = result.groups?.map { group in
                var g = group
                if g.isDisabled(inProfile: id) { g.enabled = false }
                return g
            }
        }
        result.groups = result.groups?.map { $0.resolvingExceptions(inProfile: id) }
        return result
    }
}

extension Policy {
    /// The rules one profile evaluates: the unscoped rules and that profile's own (only the unscoped ones for nil), with the scope
    /// cleared, because the engine evaluates one profile at a time and does not look at it.
    public func scoped(toProfile id: String?) -> Policy {
        // Without a scoped rule the rules stay the array they are, shared and not copied: a long blocklist is held once.
        guard rules.contains(where: { $0.profileID != nil }) else { return self }
        var result = self
        result.rules = rules.filter { $0.profileID == nil || $0.profileID == id }.map { rule in
            var scoped = rule
            scoped.profileID = nil
            return scoped
        }
        return result
    }
}
