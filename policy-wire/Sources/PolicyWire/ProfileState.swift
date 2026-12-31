import Foundation
import PolicyCore

// Active profile, network observations and the encrypted state they are saved in. Original design.

public enum ActiveProfileSource: String, Codable, Sendable {
    /// Nothing saved yet; the host's starting profile (or none).
    case startup
    /// Read back from the saved state after a restart.
    case restored
    /// A person (or the app) chose it.
    case manual
    /// Chosen by network discovery.
    case automatic
    /// Chosen by the Focus of the person. Only in replies: the saved state keeps every input on its own.
    case focus
}

public struct ActiveProfileState: Codable, Equatable, Sendable {
    public var profileID: String?
    public var source: ActiveProfileSource
    public var changedAt: Date?
    /// False when the last change could not be written to the encrypted state (the profile is still applied; the
    /// service retries at the next change).
    public var persisted: Bool
    /// True while a choice by hand stands, which goes before the Focus and the network. It ends when another network decides, when this
    /// one decides something else, or with `ActiveProfileChange.release`. nil otherwise and from older services.
    public var chosenByHand: Bool?
    public init(profileID: String?, source: ActiveProfileSource, changedAt: Date? = nil, persisted: Bool = true, chosenByHand: Bool? = nil) {
        self.profileID = profileID
        self.source = source
        self.changedAt = changedAt
        self.persisted = persisted
        self.chosenByHand = chosenByHand
    }
}
/// `setActiveProfile(payload:)`: a choice by hand, nil for no profile.
public struct ActiveProfileChange: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    public var profileID: String?
    /// True takes the choice by hand back, so that the Focus and the network decide again. `profileID` is not looked at then.
    public var releases: Bool?
    public init(profileID: String?) { self.profileID = profileID }
    public static var release: ActiveProfileChange {
        var change = ActiveProfileChange(profileID: nil)
        change.releases = true
        return change
    }
}

/// What network discovery saw. Interface, Wi-Fi name and gateway are reported by the OS adapter; none of it is
/// authenticated by the policy core.
public struct NetworkSnapshot: Codable, Equatable, Sendable {
    /// False while there is no usable route (transient between two networks). Profiles are never switched then.
    public var satisfied: Bool
    public var interfaceName: String?
    public var interfaceKind: NetworkInterfaceKind?
    /// Default gateway, numeric.
    public var gateway: String?
    /// That gateway's hardware address (`aa:bb:cc:dd:ee:ff`), nil when macOS does not tell it.
    public var routerHardwareAddress: String?
    /// True for the first seconds in a network whose router is not identified yet; left out otherwise. The profile that fits so far is on, and
    /// a question about the network can wait.
    public var isSettling: Bool?
    public var ssid: String?
    /// The first of `vpns`, for a version that knows only this one: its server, or else its name.
    public var vpnRemoteHostname: String?
    /// The connected VPNs macOS lists; left out without one.
    public var vpns: [VPNConnection]?
    public var observedAt: Date
    public init(
        satisfied: Bool, interfaceName: String? = nil, interfaceKind: NetworkInterfaceKind? = nil, gateway: String? = nil,
        routerHardwareAddress: String? = nil, isSettling: Bool? = nil, ssid: String? = nil, vpnRemoteHostname: String? = nil, vpns: [VPNConnection]? = nil,
        observedAt: Date
    ) {
        self.satisfied = satisfied
        self.interfaceName = interfaceName
        self.interfaceKind = interfaceKind
        self.gateway = gateway
        self.routerHardwareAddress = routerHardwareAddress
        self.isSettling = isSettling
        self.ssid = ssid
        self.vpnRemoteHostname = vpnRemoteHostname
        self.vpns = vpns
        self.observedAt = observedAt
    }
    /// The matching input for `Configuration.automaticProfile(for:)`. The fingerprint is `gw:<gateway address>`: readable, and enough to tell
    /// two routers of the same SSID apart. The router's hardware address tells two networks with the same gateway address apart.
    public var context: NetworkContext {
        NetworkContext(
            interfaceName: interfaceName, networkFingerprint: gateway.map { "gw:" + $0 }, routerHardwareAddress: routerHardwareAddress, wifiSSID: ssid,
            vpnRemoteHostname: vpnRemoteHostname, vpns: vpns)
    }
}

/// The kind of interface the default route uses.
public enum NetworkInterfaceKind: WireVocabulary {
    case wifi, wired, cellular, loopback, other
    case unknown(String)
    public static let known: [NetworkInterfaceKind] = [.wifi, .wired, .cellular, .loopback, .other]
    public var rawValue: String {
        switch self {
        case .wifi: "wifi"
        case .wired: "wired"
        case .cellular: "cellular"
        case .loopback: "loopback"
        case .other: "other"
        case .unknown(let text): text
        }
    }
}

public enum NetworkSwitchOutcome: String, Codable, Sendable {
    /// A profile matched and was activated.
    case switched
    /// Nothing changed: `matchedProfileID` was active already, or no profile when that is nil, or a Focus or a choice by hand goes first.
    case unchanged
    /// No profile matches, and the unknown-network setting or the answer for this network leaves things alone ("nothing" or "ask").
    /// For "ask" the app shows its new-network alert from `NetworkStatus`.
    case noMatch
    /// No profile matches, and the unknown-network setting or the answer for this network changed the profile: `matchedProfileID` was
    /// activated, or, when that is nil, the active profile was turned off.
    case unknownNetworkProfile
    /// Automatic switching is off; the observation was only recorded.
    case disabled
    /// No usable route; recorded only.
    case offline
}

public struct NetworkStatus: Codable, Equatable, Sendable {
    public var snapshot: NetworkSnapshot?
    public var matchedProfileID: String?
    public var outcome: NetworkSwitchOutcome?
    /// When the network last switched or turned off the profile. A person's choice does not count.
    public var switchedAt: Date?
    public init(snapshot: NetworkSnapshot? = nil, matchedProfileID: String? = nil, outcome: NetworkSwitchOutcome? = nil, switchedAt: Date? = nil) {
        self.snapshot = snapshot
        self.matchedProfileID = matchedProfileID
        self.outcome = outcome
        self.switchedAt = switchedAt
    }
}
