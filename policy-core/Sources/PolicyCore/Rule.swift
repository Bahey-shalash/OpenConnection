import Foundation

/// One rule. A blocklist makes one of these per name, so only what such an entry needs is stored inline (`Rule` was 344 bytes with every
/// property, for 150,000 names 50 MB); the rest is in `RuleDetails`, which a list entry does without.
public struct Rule: Codable, Equatable, Sendable {
    public var id: String
    public var action: Action
    public var enabled: Bool?
    public var priority: Int?
    public var groupID: String?
    public var destination: Destination?
    /// Empty or one element: an array is the standard library's copy-on-write storage, and an empty one allocates nothing.
    private var details: [RuleDetails] = []

    public init(id: String, action: Action, priority: Int = 0, destination: Destination? = nil) {
        self.id = id
        self.action = action
        self.priority = priority
        self.destination = destination
    }

    // MARK: coding: one flat object, each property under its own name

    private enum CodingKeys: CodingKey { case id, action, enabled, priority, groupID, destination }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        action = try container.decode(Action.self, forKey: .action)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled)
        priority = try container.decodeIfPresent(Int.self, forKey: .priority)
        groupID = try container.decodeIfPresent(String.self, forKey: .groupID)
        destination = try container.decodeIfPresent(Destination.self, forKey: .destination)
        if try RuleDetails.isPresent(in: decoder) { details = [try RuleDetails(from: decoder)] }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(action, forKey: .action)
        try container.encodeIfPresent(enabled, forKey: .enabled)
        try container.encodeIfPresent(priority, forKey: .priority)
        try container.encodeIfPresent(groupID, forKey: .groupID)
        try container.encodeIfPresent(destination, forKey: .destination)
        if !details.isEmpty { try details[0].encode(to: encoder) }
    }

    // MARK: the details

    /// Whether any property below may be set.
    var hasDetails: Bool { !details.isEmpty }

    private mutating func change(clearing: Bool, _ edit: (inout RuleDetails) -> Void) {
        if details.isEmpty {
            if clearing { return }
            details = [RuleDetails()]
        }
        edit(&details[0])
    }
    public var process: IdentityPattern? {
        get { details.isEmpty ? nil : details[0].process }
        set { change(clearing: newValue == nil) { $0.process = newValue } }
    }
    public var helper: IdentityPattern? {
        get { details.isEmpty ? nil : details[0].helper }
        set { change(clearing: newValue == nil) { $0.helper = newValue } }
    }
    public var profileID: String? {
        get { details.isEmpty ? nil : details[0].profileID }
        set { change(clearing: newValue == nil) { $0.profileID = newValue } }
    }
    public var userID: UInt32? {
        get { details.isEmpty ? nil : details[0].userID }
        set { change(clearing: newValue == nil) { $0.userID = newValue } }
    }
    public var direction: Direction? {
        get { details.isEmpty ? nil : details[0].direction }
        set { change(clearing: newValue == nil) { $0.direction = newValue } }
    }
    public var transport: Transport? {
        get { details.isEmpty ? nil : details[0].transport }
        set { change(clearing: newValue == nil) { $0.transport = newValue } }
    }
    public var protocolNumber: UInt32? {
        get { details.isEmpty ? nil : details[0].protocolNumber }
        set { change(clearing: newValue == nil) { $0.protocolNumber = newValue } }
    }
    public var notes: String? {
        get { details.isEmpty ? nil : details[0].notes }
        set { change(clearing: newValue == nil) { $0.notes = newValue } }
    }
    public var requiresLocalIdentityBaseline: Bool? {
        get { details.isEmpty ? nil : details[0].requiresLocalIdentityBaseline }
        set { change(clearing: newValue == nil) { $0.requiresLocalIdentityBaseline = newValue } }
    }
    public var ports: [PortRange]? {
        get { details.isEmpty ? nil : details[0].ports }
        set { change(clearing: newValue == nil) { $0.ports = newValue } }
    }
    public var lifetime: Lifetime? {
        get { details.isEmpty ? nil : details[0].lifetime }
        set { change(clearing: newValue == nil) { $0.lifetime = newValue } }
    }
    /// Legacy presentation flags. Each one behaves like a separate presentation rule with this rule's own
    /// criteria and no notification condition (spec rows 1 and 20): it fires whenever this rule matches,
    /// whether or not this rule wins the filter decision.
    public var hideFromMonitor: Bool? {
        get { details.isEmpty ? nil : details[0].hideFromMonitor }
        set { change(clearing: newValue == nil) { $0.hideFromMonitor = newValue } }
    }
    public var notify: Bool? {
        get { details.isEmpty ? nil : details[0].notify }
        set { change(clearing: newValue == nil) { $0.notify = newValue } }
    }
    public var playSound: Bool? {
        get { details.isEmpty ? nil : details[0].playSound }
        set { change(clearing: newValue == nil) { $0.playSound = newValue } }
    }
    /// When set, this rule belongs to the hide, notify or sound matcher instead of the filter matcher and
    /// `action` is ignored (spec rows 1, 2 and 20).
    public var presentation: PresentationKind? {
        get { details.isEmpty ? nil : details[0].presentation }
        set { change(clearing: newValue == nil) { $0.presentation = newValue } }
    }
    /// Review flag only (spec rows 1 and 23, Medium-high): the matcher never reads it, so unapproved rules and
    /// unapproved blocklist entries still match and block.
    public var isApproved: Bool? {
        get { details.isEmpty ? nil : details[0].isApproved }
        set { change(clearing: newValue == nil) { $0.isApproved = newValue } }
    }
    /// A rule whose target is a BPF expression (spec row 22, High). It belongs to a separate path and is excluded
    /// from the filter, hide and notify matchers. The `.lsrules` importer does not create these (it skips `bpf` rules).
    public var bpfTarget: Bool? {
        get { details.isEmpty ? nil : details[0].bpfTarget }
        set { change(clearing: newValue == nil) { $0.bpfTarget = newValue } }
    }
    /// Only for notify and sound rules. nil means always.
    public var notificationCondition: NotificationCondition? {
        get { details.isEmpty ? nil : details[0].notificationCondition }
        set { change(clearing: newValue == nil) { $0.notificationCondition = newValue } }
    }
}

/// The properties of a `Rule` that a blocklist entry does not have. `Rule` documents them and is the only way to them.
private struct RuleDetails: Codable, Equatable, Sendable {
    var process: IdentityPattern?
    var helper: IdentityPattern?
    var profileID: String?
    var userID: UInt32?
    var direction: Direction?
    var transport: Transport?
    var protocolNumber: UInt32?
    var notes: String?
    var requiresLocalIdentityBaseline: Bool?
    var ports: [PortRange]?
    var lifetime: Lifetime?
    var hideFromMonitor: Bool?
    var notify: Bool?
    var playSound: Bool?
    var presentation: PresentationKind?
    var isApproved: Bool?
    var bpfTarget: Bool?
    var notificationCondition: NotificationCondition?

    /// Whether the rule has any of these, so that one without them needs no storage.
    static func isPresent(in decoder: any Decoder) throws -> Bool { try !decoder.container(keyedBy: CodingKeys.self).allKeys.isEmpty }
}
