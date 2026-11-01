import Foundation

public enum Direction: String, Codable, Sendable { case incoming, outgoing }
public enum Transport: String, Codable, Sendable { case tcp, udp, icmp, other }
public enum Action: String, Codable, Sendable, CaseIterable { case allow, deny, ask }
public enum OperationMode: String, Codable, Sendable, CaseIterable { case interactive, silentAllow, silentDeny }
public enum DestinationKind: String, Codable, Sendable { case any, host, domain, ip, cidr, localNetwork, multicast, broadcast, bonjour }
/// Rule lifetimes. Vendor lifetimes and their stored values are Permanent 0 (`forever`), UntilQuit 1
/// (`untilProcessExit`), UntilExpiryDate 2 (`untilDate`), UntilLogin 3 (`untilLogin`), UntilLogout 4 (`untilLogout`)
/// and UntilRestart 5 (`untilRestart`); see `LifetimeKind.vendorStoredValue`. `untilLogin` is a separate stored value
/// that no vendor menu offers (the menu entry "Until Logout" is stored as 4), so it is kept for imported data but
/// must not be offered for new rules (`LifetimeKind.selectableKinds`, `LifetimeOption`). `once` is a **clone-only**
/// alert-reply feature with no vendor counterpart: the vendor's "Once" creates no rule, and its matcher never
/// reads lifetimes (the daemon removes rules instead).
public enum LifetimeKind: String, Codable, Sendable { case forever, once, untilDate, untilProcessExit, untilLogout, untilRestart, untilLogin }

extension LifetimeKind {
    /// False for `once`, which exists only in this clone.
    public var isVendorLifetime: Bool { self != .once }
}

/// Which application group key a process offers (spec row 13). The adapter derives it from the executable type;
/// an executable of type 2 offers none.
public enum AppGroupKind: String, Codable, Sendable { case macOS, simulator }

/// The state of a stored code requirement (`LSCodeRequirement`) for one process, as reported by the trusted adapter
/// (spec row 21, Medium). A process with no stored requirement has `nil`. This engine never checks signatures itself.
public enum CodeRequirementState: String, Codable, Sendable { case satisfied, unsatisfied }

/// A rule's role. Spec rows 1, 2 and 20: the vendor keeps Allow/Deny/Ask, HideFromMonitor and Notify/PlaySound
/// rules in three separate matchers. `nil` on `Rule.presentation` means an ordinary filter rule.
public enum PresentationKind: String, Codable, Sendable { case hideFromMonitor, notify, playSound }

/// Notify and sound rules only fire for some verdicts (spec row 20, Medium: the meaning of the argument is inferred).
public enum NotificationCondition: String, Codable, Sendable { case always, allowedOnly, deniedOnly }

/// Trusted adapters must supply identity and network facts; claimed names are kept separate.
public struct ProcessIdentity: Codable, Sendable {
    public var path: String
    public var codeIdentifier: String?
    public var teamIdentifier: String?
    public var signatureTrusted: Bool?
    public var instanceID: String?
    public var combinedIdentifier: String? = nil
    /// Application group key offered to rules (`appGroup.macOS` or `appGroup.simulator`). nil offers none.
    public var appGroup: AppGroupKind? = nil
    /// Result of checking this process against a requirement stored for it; nil when none is stored (spec row 21).
    public var storedRequirement: CodeRequirementState? = nil
    public init(path: String, codeIdentifier: String? = nil, teamIdentifier: String? = nil, signatureTrusted: Bool? = nil, instanceID: String? = nil) {
        self.path = path
        self.codeIdentifier = codeIdentifier
        self.teamIdentifier = teamIdentifier
        self.signatureTrusted = signatureTrusted
        self.instanceID = instanceID
    }
}

public struct Flow: Codable, Sendable {
    public var id: String
    public var process: ProcessIdentity
    public var helper: ProcessIdentity?
    public var userID: UInt32
    public var direction: Direction
    public var transport: Transport
    public var remoteAddress: String
    public var remotePort: UInt16?
    public var verifiedHostnames: [String]?
    public var assertedHostname: String?
    public var isLocalNetwork: Bool?
    public var profileID: String?
    public var loginSessionID: String?
    public var bootID: String?
    public var timestamp: Date
    public var localPort: UInt16? = nil
    public var protocolNumber: UInt32? = nil
    /// The name the application connected with (spec row 12). When set it is the only name evaluated.
    /// The adapter must set it only from a source it trusts; this engine does not verify it.
    public var connectName: String? = nil
    /// `timestamp` is what `untilDate` rules are judged against. Every caller passes its own clock's time; there is no default, so
    /// no flow is stamped with the wall clock behind the caller's back.
    public init(
        id: String, process: ProcessIdentity, userID: UInt32, direction: Direction, transport: Transport, remoteAddress: String, remotePort: UInt16? = nil,
        verifiedHostnames: [String]? = nil, profileID: String? = nil, timestamp: Date
    ) {
        self.id = id
        self.process = process
        self.userID = userID
        self.direction = direction
        self.transport = transport
        self.remoteAddress = remoteAddress
        self.remotePort = remotePort
        self.verifiedHostnames = verifiedHostnames
        self.profileID = profileID
        self.timestamp = timestamp
    }
}

public struct IdentityPattern: Codable, Equatable, Sendable {
    public var path: String?
    public var codeIdentifier: String?
    public var teamIdentifier: String?
    public var requireTrustedSignature: Bool?
    public var identifyingProperty: String? = nil
    public init(path: String? = nil, codeIdentifier: String? = nil, teamIdentifier: String? = nil, requireTrustedSignature: Bool? = nil) {
        self.path = path
        self.codeIdentifier = codeIdentifier
        self.teamIdentifier = teamIdentifier
        self.requireTrustedSignature = requireTrustedSignature
    }
}
public struct Destination: Codable, Sendable {
    public var kind: DestinationKind
    public var value: String?
    /// One logical OR endpoint; never split into separate rules to implement a list.
    public var values: [String]? = nil
    public init(_ kind: DestinationKind, _ value: String? = nil) {
        self.kind = kind
        self.value = value
    }
}
public struct PortRange: Codable, Sendable {
    public var lower: UInt16
    public var upper: UInt16
    public init(_ lower: UInt16, _ upper: UInt16? = nil) {
        self.lower = lower
        self.upper = upper ?? lower
    }
}
public struct Lifetime: Codable, Sendable {
    public var kind: LifetimeKind
    public var deadline: Date?
    public var token: String?
    public init(_ kind: LifetimeKind = .forever, deadline: Date? = nil, token: String? = nil) {
        self.kind = kind
        self.deadline = deadline
        self.token = token
    }
}
public struct Rule: Codable, Sendable {
    public var id: String
    public var action: Action
    public var enabled: Bool?
    public var priority: Int?
    public var groupID: String?
    public var profileID: String?
    public var process: IdentityPattern?
    public var helper: IdentityPattern?
    public var userID: UInt32?
    public var direction: Direction?
    public var transport: Transport?
    public var protocolNumber: UInt32? = nil
    public var notes: String? = nil
    public var requiresLocalIdentityBaseline: Bool? = nil
    public var ports: [PortRange]?
    public var destination: Destination?
    public var lifetime: Lifetime?
    /// Legacy presentation flags. Each one behaves like a separate presentation rule with this rule's own
    /// criteria and no notification condition (spec rows 1 and 20): it fires whenever this rule matches,
    /// whether or not this rule wins the filter decision.
    public var hideFromMonitor: Bool?
    public var notify: Bool?
    public var playSound: Bool?
    /// When set, this rule belongs to the hide, notify or sound matcher instead of the filter matcher and
    /// `action` is ignored (spec rows 1, 2 and 20).
    public var presentation: PresentationKind? = nil
    /// Review flag only (spec rows 1 and 23, Medium-high): the matcher never reads it, so unapproved rules and
    /// unapproved blocklist entries still match and block.
    public var isApproved: Bool? = nil
    /// A rule whose target is a BPF expression (spec row 22, High). It belongs to a separate path and is excluded
    /// from the filter, hide and notify matchers. The `.lsrules` importer does not create these (it skips `bpf` rules).
    public var bpfTarget: Bool? = nil
    /// Only for notify and sound rules. nil means always.
    public var notificationCondition: NotificationCondition? = nil
    public init(id: String, action: Action, priority: Int = 0, destination: Destination? = nil) {
        self.id = id
        self.action = action
        self.priority = priority
        self.destination = destination
    }
}
public struct RuleGroup: Codable, Sendable {
    public var id: String
    public var enabled: Bool
    public var isBlocklist: Bool
    /// Display name and description of the group, as carried by the `.lsrules` `name` and `description` keys.
    public var name: String? = nil
    public var descriptionText: String? = nil
    /// Per-list disabled entries for blocklist groups (spec row 9, High for domains and hosts). A disabled
    /// domain is skipped only for that exact suffix: shorter enabled suffixes in the list still block.
    /// Names are compared as lowercase ACE; address ranges as the text used in the rule's destination.
    public var disabledDomains: [String]? = nil
    public var disabledHosts: [String]? = nil
    public var disabledIPRanges: [String]? = nil
    /// Clone addition (not in the vendor model): profiles in which this group does not apply, for example a telemetry blocklist
    /// that a "Work" profile lets through. The group applies in every other profile and when no profile is active.
    public var disabledInProfiles: [String]? = nil
    public init(
        id: String, enabled: Bool = true, isBlocklist: Bool = false, name: String? = nil, descriptionText: String? = nil,
        disabledDomains: [String]? = nil, disabledHosts: [String]? = nil, disabledIPRanges: [String]? = nil
    ) {
        self.id = id
        self.enabled = enabled
        self.isBlocklist = isBlocklist
        self.name = name
        self.descriptionText = descriptionText
        self.disabledDomains = disabledDomains
        self.disabledHosts = disabledHosts
        self.disabledIPRanges = disabledIPRanges
    }
}
public struct Policy: Codable, Sendable {
    public var rules: [Rule]
    public var groups: [RuleGroup]?
    public var mode: OperationMode?
    /// nil or true: filtering is on. False: every flow is allowed and no rule is evaluated (spec row 14).
    public var filterEnabled: Bool? = nil
    /// The user's extra local-network addresses (`additionalLocalnetAddresses`, spec rows 15 and 25). Address, range or CIDR.
    /// They are added to the built-in set: RFC 1918, fd00::/8, link-local, 224.0.0.0/24 and the IPv6 multicast scopes.
    public var localNetworkAddresses: [String]? = nil
    /// Each interface's broadcast address, supplied by the adapter (spec row 25). 255.255.255.255 and 127.255.255.255 are built in.
    public var broadcastAddresses: [String]? = nil
    public init(
        rules: [Rule], groups: [RuleGroup] = [], mode: OperationMode = .interactive, filterEnabled: Bool? = nil,
        localNetworkAddresses: [String]? = nil, broadcastAddresses: [String]? = nil
    ) {
        self.rules = rules
        self.groups = groups
        self.mode = mode
        self.filterEnabled = filterEnabled
        self.localNetworkAddresses = localNetworkAddresses
        self.broadcastAddresses = broadcastAddresses
    }
}
/// Status of this implementation's selection evidence, not a claim of complete vendor parity.
public enum SelectionStatus: String, Codable, Sendable { case mappedComparator, ambiguousAttribution, unresolved, operationMode, filterDisabled }

/// Result category of one filter evaluation (spec rows 12 and 14). `unresolved` is clone-specific.
public enum EvaluationKind: String, Codable, Sendable { case allow, deny, ask, noMatch, unresolved }

public enum DecisionWarning: String, Codable, Sendable {
    /// The per-name results disagreed (spec row 12: `LSContradictoryRuleMatchingResults`); the operation mode decided.
    case contradictoryHostnameResults
    /// A stored code requirement is unsatisfied and `Options.alertOnUnsatisfiedStoredRequirement` routed the flow to an alert (spec row 21).
    case identityRequirementUnsatisfied
}

/// One name's evaluation, kept for attribution and diagnostics (the first entry supplies attribution).
public struct NameResult: Codable, Equatable, Sendable {
    public var name: String?
    public var kind: EvaluationKind
    public var ruleID: String?
}

/// A blocklist hit (spec row 7): reported as a deny with the hit kind and list, not as a user rule.
public struct BlocklistHit: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case host, domain, ip }
    public var kind: Kind
    public var groupID: String?
    public var entry: String?
}
public struct Decision: Codable, Sendable {
    public var flowID: String
    public var action: Action
    public var ruleID: String?
    public var matchingRuleIDs: [String]
    public var reason: String
    public var hideFromMonitor: Bool
    public var notify: Bool
    public var playSound: Bool
    public var selectionStatus: SelectionStatus? = nil
    public var unresolvedRuleIDs: [String]? = nil
    public var limitations: [String]? = nil
    /// Allow rules that required a trusted signature, failed the check and so could not win (spec row 6).
    /// Set only for Ask and no-match results; at most two, best first.
    public var alternateRuleIDs: [String]? = nil
    public var warnings: [DecisionWarning]? = nil
    /// Per-name results, present when a flow was evaluated against more than one name.
    public var nameResults: [NameResult]? = nil
    /// Presentation matchers (spec rows 1 and 20): every matching rule, not a single winner.
    public var hidingRuleIDs: [String]? = nil
    public var notifyingRuleIDs: [String]? = nil
    public var soundRuleIDs: [String]? = nil
    public var blocklistHit: BlocklistHit? = nil
    /// True when no rule decided the flow, so the operation mode did (alert, or Silent Allow / Silent Deny). nil otherwise: a rule matched,
    /// the names disagreed, selection was unresolved or the filter is off. Lets an adapter add its own default (for example "allow Apple programs")
    /// without ever overriding a rule.
    public var noRuleMatched: Bool? = nil
}
