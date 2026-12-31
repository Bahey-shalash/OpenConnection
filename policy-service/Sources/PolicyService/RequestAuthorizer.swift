import Foundation
import GroupMembershipPort
import PolicyCore
import PolicyWire

/// Who is asking, as far as the service can tell from the kernel-checked connection. An agent caller is a writer or a user
/// (`ConfigurationWriters`); the service's own work (schedulers, start-up, subscription refreshes) is `.internal`, which passes
/// every check. Every authorized method takes one of these: there is no default that skips the checks (SRP-SVC-07).
public struct ConfigurationActor: Equatable, Sendable {
    public enum Standing: Equatable, Sendable {
        /// The service itself, never a connection.
        case `internal`
        /// A configuration writer (`ConfigurationWriters`).
        case writer
        /// Any other pinned user: may read, answer and cancel their own prompts and change their own rules.
        case user
    }
    public let standing: Standing
    /// The caller's kernel-checked user ID; nil for `.internal`.
    public let userID: UInt32?
    public let origin: ClientOrigin
    /// A pinned agent caller. `isAdministrator` means a configuration writer.
    public init(userID: UInt32, isAdministrator: Bool, origin: ClientOrigin = .direct) {
        standing = isAdministrator ? .writer : .user
        self.userID = userID
        self.origin = origin
    }
    private init(internalCall: Void) {
        standing = .internal
        userID = nil
        origin = .direct
    }
    /// The service's own calls.
    public static let `internal` = ConfigurationActor(internalCall: ())
    /// A writer or the service itself: what the table's `.writer` requirement accepts.
    public var isAdministrator: Bool { standing != .user }
}

/// Who may change the configuration (owner decision 2). The daemon builds it from `DaemonSettings.configurationWriterUserIDs`.
public enum ConfigurationWriters: Sendable {
    /// The users the daemon settings list.
    case listed(Set<UInt32>)
    /// No list: the members of the macOS `admin` group (`ServiceAuthorization.administratorGroup`), asked through the port.
    case administratorGroup(any GroupMembership)

    /// A list when the settings name one, else the `admin` group.
    public init(listed: [UInt32]?, membership: any GroupMembership) {
        self = listed.map { .listed(Set($0)) } ?? .administratorGroup(membership)
    }
    /// A user the directory cannot resolve is not a writer.
    public func includes(_ userID: UInt32) -> Bool {
        switch self {
        case .listed(let users): users.contains(userID)
        case .administratorGroup(let membership): membership.isMember(userID: userID, ofGroup: ServiceAuthorization.administratorGroup) == true
        }
    }
}

/// Answers the authorization table (`AgentOperation.authority`, `ConfigurationOperation.requirement`) for one caller against the
/// enforced settings: the one place the service decides whether a caller may perform an operation (SRP-SVC-06). The agent
/// endpoint and the configuration service both ask it; the prompt owner is checked by the coordinator and the flow owner by the
/// provider session. A refusal is `ServiceError.unauthorized` (`unauthorized` on the wire).
public struct RequestAuthorizer: Sendable {
    public let settings: ServiceSettings
    /// The time a permission's end is held against: the service's own clock.
    private let now: Date
    public init(settings: ServiceSettings, now: Date) {
        self.settings = settings
        self.now = now
    }

    /// The origin gate and the operation's own requirement. A `.ruleOwnership` operation checks its rules, and what each operation asks of
    /// its origin, with `authorize(_:existing:as:)` or `authorizeReply(rule:as:)`.
    public func authorize(_ operation: AgentOperation, as actor: ConfigurationActor) throws {
        try authorizeOrigin(of: operation, as: actor)
        guard permits(operation.authority.requirement, actor) else { throw ServiceError.unauthorized }
    }

    /// The origin gate alone. The endpoint asks it before every call, so an operation without a check of its own has this one.
    func authorizeOrigin(of operation: AgentOperation, as actor: ConfigurationActor) throws {
        switch operation.authority.originCheck {
        case .none, .recorded, .eachOperation: break
        case .app: guard actor.origin == .direct else { throw ServiceError.unauthorized }
        case .access(let access): try requireAccess([access], actor)
        }
    }

    /// An `updateConfiguration` change: every operation's origin and rights. A rule operation checks the rule as sent and the saved
    /// rule with the same ID (`existing`), so a rule cannot be taken over by sending it with a new owner.
    public func authorize(_ operations: [ConfigurationOperation], existing: (String) -> Rule?, as actor: ConfigurationActor) throws {
        try authorize(.updateConfiguration, as: actor)
        for operation in operations {
            try requireAccess(operation.programAccess, actor)
            let allowed: Bool
            switch operation {
            case .upsertRule(let rule): allowed = mayEdit(rule, actor) && (existing(rule.id).map { mayEdit($0, actor) } ?? true)
            case .deleteRule(let id), .setRuleEnabled(let id, _): allowed = existing(id).map { mayEdit($0, actor) } ?? true
            default: allowed = permits(operation.requirement, actor)
            }
            guard allowed else { throw ServiceError.unauthorized }
        }
    }

    /// What a change makes of the configuration as a whole, under the settings in force or, when they are what changes, under `proposed`. A
    /// program that may change rules or settings needs a permission of its own for a change that lets more through (`ProtectionState`), and a
    /// person who is no administrator leaves what is an administrator's to change as it was, however the change is written.
    func authorizeEffect(
        from current: (configuration: Configuration, inputs: ProfileInputs), to next: (configuration: Configuration, inputs: ProfileInputs),
        proposed: ServiceSettings? = nil, as actor: ConfigurationActor
    ) throws {
        guard actor.isAdministrator || !touchesWhatIsAdministrators(from: current.configuration, to: next.configuration, actor) else {
            throw ServiceError.unauthorized
        }
        guard actor.origin != .direct else { return }
        // For everybody: with a Focus the profile of the Mac is not the one of each person, and a choice by hand is for all of them.
        let (old, new) = (current.inputs.assignment, next.inputs.assignment)
        let people: [UInt32?] = [nil] + Set(old.people.keys).union(new.people.keys).map(Optional.some)
        let changes = Set(people.map { [old.profile(for: $0), new.profile(for: $0)] } + [[old.everyoneElse, new.everyoneElse]])
        for change in changes {
            let before = try ProtectionState(current.configuration, activeProfileID: change[0], settings: settings, at: now)
            let after = try ProtectionState(next.configuration, activeProfileID: change[1], settings: proposed ?? settings, at: now)
            if after.opensMore(than: before) { try requireAccess([.reduceProtection], actor) }
        }
    }

    /// The mode, the profiles, and the rules that this person may not change one by one: another person's and those in a group. "Allow Global Rule
    /// Editing" reaches neither.
    private func touchesWhatIsAdministrators(from old: Configuration, to new: Configuration, _ actor: ConfigurationActor) -> Bool {
        func reserved(_ configuration: Configuration) -> [String: Rule] {
            let rules = configuration.policy.rules.individual.filter { $0.userID != nil && !mayEdit($0, actor) }
            return Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        return (old.policy.mode ?? .interactive) != (new.policy.mode ?? .interactive) || old.profiles != new.profiles || reserved(old) != reserved(new)
    }

    /// A new online list. A blocklist can only deny; a list of rules can allow anything, now or in a later version.
    func authorizeSubscription(_ kind: SubscriptionKindWire, as actor: ConfigurationActor) throws {
        try authorize(.addSubscription, as: actor)
        if kind != .blocklist { try requireAccess([.reduceProtection], actor) }
    }

    /// New settings. A program that may change settings still cannot give programs more than they have, have questions answer themselves,
    /// suggest rules or show other people's connections, and needs a permission of its own for a change that lets more through
    /// (`ServiceSettings.opensProgramAccess`, `answersMoreQuestions`, `plantsSuggestions`, `showsOtherUsers`, `reducesProtection`).
    func authorizeSettings(_ proposed: ServiceSettings, as actor: ConfigurationActor) throws {
        try authorize(.updateSettings, as: actor)
        let forTheAppAlone =
            proposed.opensProgramAccess(beyond: settings) || proposed.answersMoreQuestions(than: settings)
            || proposed.plantsSuggestions(beyond: settings) || proposed.showsOtherUsers(beyond: settings)
        guard actor.origin == .direct || !forTheAppAlone else { throw ServiceError.unauthorized }
        if proposed.reducesProtection(of: settings) { try requireAccess([.reduceProtection], actor) }
    }

    /// A prompt reply (`respondWithRule`), from the app alone. A lasting rule also needs what any stored rule needs. A `once` rule stores
    /// nothing, so it needs no more than the bare answer.
    public func authorizeReply(rule: Rule?, as actor: ConfigurationActor) throws {
        try authorize(.respondWithRule, as: actor)
        if let rule, rule.lifetime?.kind != .once, !mayEdit(rule, actor) { throw ServiceError.unauthorized }
    }

    /// An answer to the code-signature panel: the origin, then what the action needs. "Deny Any Connection" goes on to store its
    /// rule as a reply (`authorizeReply`).
    public func authorizeIdentityChange(_ action: IdentityChangeAction, as actor: ConfigurationActor) throws {
        try authorize(.resolveIdentityChange, as: actor)
        guard permits(action.requirement, actor) else { throw ServiceError.unauthorized }
    }

    /// Whether the caller may change or store `rule` (`ServiceAuthorization.ruleRequirement`).
    public func mayEdit(_ rule: Rule, _ actor: ConfigurationActor) -> Bool {
        permits(ServiceAuthorization.ruleRequirement(rule, callerUserID: actor.userID), actor)
    }

    /// Whether the caller may see other users' rows (connections, DNS entries, rule counts).
    public func mayShowOtherUsers(_ actor: ConfigurationActor) -> Bool {
        ServiceAuthorization.mayShowOtherUsers(isWriter: actor.isAdministrator, settings: settings)
    }

    private func requireAccess(_ access: Set<ProgramAccess>, _ actor: ConfigurationActor) throws {
        guard access.isSubset(of: settings.programAccess(of: actor.origin, at: now)) else { throw ServiceError.unauthorized }
    }
    /// The requirements the authorizer itself decides. The prompt and flow owners are checked where the prompt and the flow live.
    private func permits(_ requirement: AuthorityRequirement, _ actor: ConfigurationActor) -> Bool {
        switch requirement {
        case .boundConnection, .ownPrompt, .ownFlow, .ruleOwnership: true
        case .writer: actor.isAdministrator
        case .writerOr(let permission): actor.isAdministrator || permission.isGranted(by: settings)
        }
    }
}
