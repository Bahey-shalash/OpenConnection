import Foundation
import PolicyCore

/// Who may call what (SRP-SVC-06): one table for the three listener roles. The service's `RequestAuthorizer` answers it against
/// the enforced settings, and the command line tool's `restrictions` reports from it, so neither keeps its own copy of the rules.
///
/// Every operation needs a bound connection first: the role's code pin accepted the peer, and each message arrives on a
/// connection with the same kernel-checked user and audit session as the one that opened it (invariants.md X02, X06). Each role
/// has its own pin, Mach service and exported interface, so a peer of one role cannot reach another role's operations (X01).
public enum ServiceRole: String, CaseIterable, Sendable { case agent, provider, lifecycle }

/// What a caller must hold for one operation, on top of a bound connection.
public enum AuthorityRequirement: Equatable, Sendable {
    /// Nothing more. Reads return the caller's own rows; other users' rows follow `ServiceAuthorization.mayShowOtherUsers`.
    case boundConnection
    /// The caller's own prompt: the principal that raised it is the caller's.
    case ownPrompt
    /// A flow this provider connection admitted (invariants.md X34).
    case ownFlow
    /// What the rules involved need (`ConfigurationOperation.requirement`, `ServiceAuthorization.ruleRequirement`). A change is
    /// checked operation by operation.
    case ruleOwnership
    /// A configuration writer, or any caller while the setting is on.
    case writerOr(AuthorityPermission)
    /// A configuration writer: a user in the daemon settings' `configurationWriterUserIDs`, or, when they list none, a member of
    /// the macOS `admin` group (owner decision 2).
    case writer
}

/// A setting that opens an operation to callers who are not writers.
public enum AuthorityPermission: String, CaseIterable, Sendable {
    /// "Allow Global Rule Editing" (`allowGlobalRuleEditing`).
    case globalRuleEditing
    /// "Allow profile switching" (`allowProfileSwitching`).
    case profileSwitching

    public func isGranted(by settings: ServiceSettings) -> Bool {
        switch self {
        case .globalRuleEditing: settings.allowGlobalRuleEditing
        case .profileSwitching: settings.allowProfileSwitching
        }
    }
}

/// Whether "Allow access via Terminal" and "Allow GUI scripting" apply to an operation.
public enum OriginCheck: String, Sendable {
    /// Reads and bare prompt answers: available to every origin (invariants.md F32, X25).
    case none
    /// Every call of the operation.
    case always
    /// Only when the request carries a rule (a prompt reply with a rule, even a `once` one that stores nothing).
    case whenCarryingARule
}

/// One row of the table.
public struct OperationAuthority: Equatable, Sendable {
    public let requirement: AuthorityRequirement
    public let originCheck: OriginCheck
    public init(_ requirement: AuthorityRequirement, origin: OriginCheck = .none) {
        self.requirement = requirement
        self.originCheck = origin
    }
}

/// Every `AgentRPC` call, named as the Swift method (`ServiceAuthorizationTests` checks the list against the protocol).
public enum AgentOperation: String, CaseIterable, Sendable {
    case history, hide, prompts, respond, respondWithRule, configurationRevisions, configuration, updateConfiguration, settings, updateSettings
    case trafficTop, trafficSeries, trafficConnections, trafficOverview, ruleUsage, hideConnections, cancelPrompt, cancelTerminatedPrompts
    case subscriptions, addSubscription, removeSubscription, setSubscriptionActive, updateSubscription, setSubscriptionSchedule
    case activeProfile, setActiveProfile, networkStatus, filterVerification, subscribeToChanges, unsubscribeFromChanges, trafficStatus
    case codeRequirements, resolveIdentityChange, removeCodeRequirement, recryptConfiguration, logCategories, setLogCategory
    case dnsMetrics, dnsLog, subscribeToDNS, unsubscribeFromDNS, trafficGeoSummary, trafficDestinations, eraseHistory
    case acceptStatisticsRollback, subscriptionStoreStatus, explain, trafficNewActivity

    public var authority: OperationAuthority {
        switch self {
        case .history, .prompts, .configurationRevisions, .configuration, .settings, .trafficTop, .trafficSeries, .trafficConnections, .trafficOverview,
            .ruleUsage, .subscriptions, .activeProfile, .networkStatus, .filterVerification, .subscribeToChanges, .unsubscribeFromChanges,
            .trafficStatus, .codeRequirements, .dnsMetrics, .dnsLog, .subscribeToDNS, .unsubscribeFromDNS, .trafficGeoSummary, .trafficDestinations,
            .subscriptionStoreStatus, .explain, .trafficNewActivity:
            OperationAuthority(.boundConnection)
        // Hiding changes only the caller's own view of its own rows.
        case .hide, .hideConnections: OperationAuthority(.boundConnection)
        case .respond, .cancelPrompt, .cancelTerminatedPrompts: OperationAuthority(.ownPrompt)
        // A bare answer is the owner's; a reply with a rule also follows the rule's requirement (`ruleRequirement`).
        case .respondWithRule: OperationAuthority(.ownPrompt, origin: .whenCarryingARule)
        case .updateConfiguration: OperationAuthority(.ruleOwnership, origin: .always)
        // The reply's action decides the rest (`IdentityChangeAction.requirement`).
        case .resolveIdentityChange: OperationAuthority(.ownPrompt, origin: .always)
        // Subscriptions are global rule groups.
        case .addSubscription, .removeSubscription, .setSubscriptionActive, .updateSubscription, .setSubscriptionSchedule, .removeCodeRequirement:
            OperationAuthority(.writerOr(.globalRuleEditing), origin: .always)
        case .setActiveProfile: OperationAuthority(.writerOr(.profileSwitching), origin: .always)
        case .updateSettings, .recryptConfiguration, .logCategories, .setLogCategory, .eraseHistory, .acceptStatisticsRollback:
            OperationAuthority(.writer, origin: .always)
        }
    }
}

/// Every `ProviderRPC` call. The filter and the DNS proxy are the provider role.
public enum ProviderOperation: String, CaseIterable, Sendable {
    case ready, report, evaluate, poll, retire, observeDNS, activeDNSProfile, sendDNSMetrics, sendDNSLogEntries, dnsProxySettings, dnsBlockDecisions
    case filterAvailability, flowsToEnd

    public var authority: OperationAuthority {
        switch self {
        case .report, .poll, .retire: OperationAuthority(.ownFlow)
        // `filterAvailability` only reads the fail mode; changing it is `AgentOperation.updateSettings`, a writer's call.
        case .ready, .evaluate, .observeDNS, .activeDNSProfile, .sendDNSMetrics, .sendDNSLogEntries, .dnsProxySettings, .dnsBlockDecisions,
            .filterAvailability, .flowsToEnd:
            OperationAuthority(.boundConnection)
        }
    }
}

/// Every `LifecycleRPC` call. The Endpoint Security extension is the lifecycle role.
public enum LifecycleOperation: String, CaseIterable, Sendable {
    case ready, report

    public var authority: OperationAuthority { OperationAuthority(.boundConnection) }
}

extension ConfigurationOperation {
    /// What one operation of an `updateConfiguration` change needs. A rule operation needs what its rules need
    /// (`ServiceAuthorization.ruleRequirement`), checked for the rule as sent and for the rule it replaces.
    public var requirement: AuthorityRequirement {
        switch self {
        case .upsertRule, .deleteRule, .setRuleEnabled: .ruleOwnership
        case .upsertGroup, .deleteGroup, .replaceNameList, .replaceConfiguration: .writerOr(.globalRuleEditing)
        case .upsertProfile, .deleteProfile, .setOperationMode: .writer
        case .setActiveProfile: .writerOr(.profileSwitching)
        }
    }
}

extension IdentityChangeAction {
    /// What one answer to the alert's code-signature panel needs, on top of the caller's own prompt. Accepting a modification or
    /// disabling the check changes machine-wide trust data; "Deny Any Connection" stores a deny rule, the caller's own unless the
    /// caller is a writer, so it needs what that rule needs.
    public var requirement: AuthorityRequirement {
        switch self {
        case .acceptModification, .disableIdentityCheck: .writerOr(.globalRuleEditing)
        case .denyAnyConnection: .ruleOwnership
        }
    }
}

public enum ServiceAuthorization {
    /// The macOS group whose members are the configuration writers when the daemon settings list none (owner decision 2).
    public static let administratorGroup = "admin"

    /// What changing (or storing) `rule` needs from a caller with user ID `userID`: a rule of the caller's own that belongs to no
    /// group needs nothing more; a rule for everyone (no `userID`) needs a writer or "Allow Global Rule Editing"; another user's
    /// rule and a rule in a group need a writer.
    public static func ruleRequirement(_ rule: Rule, callerUserID: UInt32?) -> AuthorityRequirement {
        guard let owner = rule.userID else { return .writerOr(.globalRuleEditing) }
        return owner == callerUserID && rule.groupID == nil ? .boundConnection : .writer
    }

    /// Whether the settings let a client of this origin make the operations that check the origin.
    public static func originPermitted(_ origin: ClientOrigin, by settings: ServiceSettings) -> Bool {
        switch origin {
        case .direct: true
        case .terminal: settings.allowTerminalAccess
        case .guiScripting: settings.allowGUIScripting
        }
    }

    /// Whether a caller may see other users' connections, DNS entries and rule counts: a writer, and only while "Hide my
    /// connections from other users" is off. Every per-user read uses this one rule.
    public static func mayShowOtherUsers(isWriter: Bool, settings: ServiceSettings) -> Bool { isWriter && !settings.hideConnectionsFromOtherUsers }
}
