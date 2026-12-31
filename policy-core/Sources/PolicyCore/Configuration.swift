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

/// A connected VPN: its name in System Settings and the server it goes to, as far as macOS tells them.
public struct VPNConnection: Codable, Equatable, Sendable {
    public var name: String?
    public var server: String?
    public init(name: String? = nil, server: String? = nil) {
        self.name = name
        self.server = server
    }
    /// What an entry for this VPN holds (`NetworkMatch.vpnRemoteHostname`): the name, or else the server. One without either is known only as a VPN.
    public var label: String { name ?? server ?? NetworkMatch.anyVPN }
}

/// An OS adapter supplies fingerprints; these are not authenticated by the policy core.
public struct NetworkContext: Codable, Sendable {
    public var interfaceName: String?
    /// The router's address, as the adapter writes it. Many routers share one (`192.168.1.1`).
    public var networkFingerprint: String?
    /// The hardware address of that router, which tells it from the others; nil while the adapter does not know it.
    public var routerHardwareAddress: String?
    public var wifiSSID: String?
    public var vpnRemoteHostname: String?
    /// The VPNs that are connected on top of the network. They say nothing about the network itself.
    public var vpns: [VPNConnection]?
    public init(
        interfaceName: String? = nil, networkFingerprint: String? = nil, routerHardwareAddress: String? = nil, wifiSSID: String? = nil,
        vpnRemoteHostname: String? = nil, vpns: [VPNConnection]? = nil
    ) {
        self.interfaceName = interfaceName
        self.networkFingerprint = networkFingerprint
        self.routerHardwareAddress = routerHardwareAddress
        self.wifiSSID = wifiSSID
        self.vpnRemoteHostname = vpnRemoteHostname
        self.vpns = vpns
    }
}

/// A network as a profile, or an answer about a network, remembers it. Everything that is set has to be so.
///
/// Entries from before `routerHardwareAddress` existed know a network without a Wi-Fi name by its router's address alone. They are kept and
/// shown, but no longer match by themselves: the same address is in many homes and cafés, and an entry that may mean another network must not
/// open its profile here. `mayMean` finds them, so the app asks once and completes the entry with the router the person confirmed. An old entry
/// with a Wi-Fi name matches as before, because the name tells the network from others. An older version reads new entries too: it ignores
/// the hardware address and compares the rest.
///
/// An entry can also hold a hardware address that many routers share (`RouterHardwareAddress`), from a version that did not know it for one.
/// The adapter reports such a router without one, so the entry is kept as it is and read as one by the router's address.
public struct NetworkMatch: Codable, Equatable, Sendable {
    public var interfaceName: String?
    public var networkFingerprint: String?
    public var routerHardwareAddress: String?
    public var wifiSSID: String?
    /// The name or the server of a connected VPN, or `anyVPN`. The key keeps the name it had when only the server was meant.
    public var vpnRemoteHostname: String?
    /// Stands for whatever VPN is connected. A plain text, because an older version reads it as a server that is never found, where a field of
    /// its own would leave that version with an entry without any condition.
    public static let anyVPN = "*"
    public init(
        interfaceName: String? = nil, networkFingerprint: String? = nil, routerHardwareAddress: String? = nil, wifiSSID: String? = nil,
        vpnRemoteHostname: String? = nil
    ) {
        self.interfaceName = interfaceName
        self.networkFingerprint = networkFingerprint
        self.routerHardwareAddress = routerHardwareAddress
        self.wifiSSID = wifiSSID
        self.vpnRemoteHostname = vpnRemoteHostname
    }
    private var conditions: [String] { [interfaceName, networkFingerprint, routerHardwareAddress, wifiSSID, vpnRemoteHostname].compactMap { $0 } }
    /// Any VPN is less of a condition than a certain one.
    var specificity: Int { conditions.count * 2 - (vpnRemoteHostname == Self.anyVPN ? 1 : 0) }
    /// Whether it says something, and nothing empty. A router's hardware address goes with its address only: an older version, which does not
    /// know the hardware address, would find an entry without any condition and refuse the whole configuration.
    var isWellFormed: Bool { !conditions.isEmpty && !conditions.contains("") && (routerHardwareAddress == nil || networkFingerprint != nil) }
    /// The hardware address, when it tells the router from others.
    private var router: String? { routerHardwareAddress.flatMap { RouterHardwareAddress.isShared(RouterHardwareAddress.bytes($0)) ? nil : $0 } }
    /// Whether it says too little to match by itself, so that a person has to confirm the network.
    public var knowsOnlyTheRoutersAddress: Bool { networkFingerprint != nil && router == nil && wifiSSID == nil }

    /// A router the adapter does not know the hardware address of yet is not the one an entry names.
    func matches(_ context: NetworkContext) -> Bool { !knowsOnlyTheRoutersAddress && fits(context) }
    /// Whether this is an entry by the router's address alone that fits the network, so that only a person can say whether it means it. False
    /// while the router's hardware address is unknown, because the answer could not be told from the next such network either. For an entry with
    /// a shared hardware address it is the other way round: its router is one the adapter knows no hardware address of, and asking at each join
    /// is all that is left of the person's choice.
    public func mayMean(_ context: NetworkContext) -> Bool {
        knowsOnlyTheRoutersAddress && (context.routerHardwareAddress == nil) == (routerHardwareAddress != nil) && fits(context)
    }
    private func fits(_ context: NetworkContext) -> Bool {
        specificity > 0 && (interfaceName == nil || interfaceName == context.interfaceName)
            && (networkFingerprint == nil || networkFingerprint == context.networkFingerprint)
            && (router == nil || router == context.routerHardwareAddress)
            && (wifiSSID == nil || wifiSSID == context.wifiSSID)
            && (vpnRemoteHostname.map { Self.isConnected($0, in: context) } ?? true)
    }
    private static func isConnected(_ vpn: String, in context: NetworkContext) -> Bool {
        let known = (context.vpns ?? []).flatMap { [$0.name, $0.server] } + [context.vpnRemoteHostname]
        if vpn == anyVPN { return !(context.vpns ?? []).isEmpty || context.vpnRemoteHostname != nil }
        return known.contains { $0?.caseInsensitiveCompare(vpn) == .orderedSame }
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
        var packed = self
        packed.policy.rules.pack()
        try packed.validate()
        return ValidatedConfiguration(packed)
    }
    public func validate() throws {
        _ = try PolicyValidator.validate(policy)
        guard Set(profiles.map(\.id)).count == profiles.count else { throw PolicyError.invalid("Duplicate profile ID") }
        for profile in profiles {
            guard !profile.id.isEmpty, !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PolicyError.invalid("Empty profile identity")
            }
            for network in profile.networks {
                guard network.isWellFormed else { throw PolicyError.invalid("Empty profile network matcher") }
            }
        }
        let knownProfiles = Set(profiles.map(\.id))
        try policy.rules.forEachIndividual { _, rule in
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
        // Without a scoped rule the rules stay the list they are, shared and not copied: a long blocklist is held once.
        guard rules.individual.contains(where: { $0.profileID != nil }) else { return self }
        var result = self
        result.rules = rules.mapIndividual { rule in
            guard rule.profileID == nil || rule.profileID == id else { return nil }
            var scoped = rule
            scoped.profileID = nil
            return scoped
        }
        return result
    }
}
