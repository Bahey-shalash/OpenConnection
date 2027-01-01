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
    /// A prompt the caller may answer: about a program of the caller's own user, in any session, or, for an administrator, about one of a
    /// macOS service account.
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

/// What an operation asks of a client that is not the signed app (`ClientOrigin`), whoever its user is. The app and the service's own work
/// pass every check.
public enum OriginCheck: Equatable, Sendable {
    /// Open to every pinned client: the state of the service, its rules and settings, and what they would decide.
    case none
    /// Open as well, but the call is written down (`ProgramAccessEntry`).
    case recorded
    /// The app alone. No setting opens it to another program.
    case app
    /// Needs this permission of the automation mode.
    case access(ProgramAccess)
    /// Each operation of the change names its own (`ConfigurationOperation.programAccess`).
    case eachOperation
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
    case acceptStatisticsRollback, subscriptionStoreStatus, explain, trafficNewActivity, programAccessLog, proposeRule
    case setErasesOnRemoval, setFocus, focusStatus, takeHeldQuestions, blocklistEntries, seenPrograms

    public var authority: OperationAuthority {
        switch self {
        case .configurationRevisions, .configuration, .settings, .subscriptions, .activeProfile, .networkStatus, .filterVerification, .subscribeToChanges,
            .unsubscribeFromChanges, .trafficStatus, .codeRequirements, .dnsMetrics, .unsubscribeFromDNS, .subscriptionStoreStatus, .explain,
            .blocklistEntries:
            OperationAuthority(.boundConnection)
        case .history, .trafficTop, .trafficSeries, .trafficConnections, .trafficOverview, .ruleUsage, .dnsLog, .trafficGeoSummary, .trafficDestinations,
            .trafficNewActivity, .seenPrograms:
            OperationAuthority(.boundConnection, origin: .access(.readHistory))
        // Hiding changes only the caller's own view of its own rows. DNS pushes would go on after a permission ended.
        case .hide, .hideConnections, .subscribeToDNS: OperationAuthority(.boundConnection, origin: .app)
        // A prompt asks the person. An answer from a program would let that program decide what it may do.
        case .prompts: OperationAuthority(.boundConnection, origin: .app)
        // The Focus of the caller's own user. macOS tells the app alone; the profile in it is checked as `setActiveProfile`.
        case .setFocus, .focusStatus, .takeHeldQuestions: OperationAuthority(.boundConnection, origin: .app)
        case .respond, .cancelPrompt, .cancelTerminatedPrompts: OperationAuthority(.ownPrompt, origin: .app)
        // A bare answer is the owner's; a reply with a rule also follows the rule's requirement (`ruleRequirement`).
        case .respondWithRule: OperationAuthority(.ownPrompt, origin: .app)
        // The reply's action decides the rest (`IdentityChangeAction.requirement`).
        case .resolveIdentityChange: OperationAuthority(.ownPrompt, origin: .app)
        case .removeCodeRequirement: OperationAuthority(.writerOr(.globalRuleEditing), origin: .app)
        // The end of an uninstall, which is the app's to do.
        case .programAccessLog, .setErasesOnRemoval: OperationAuthority(.writer, origin: .app)
        // The rule is off, belongs to the caller's user and waits for the owner.
        case .proposeRule: OperationAuthority(.boundConnection, origin: .recorded)
        case .updateConfiguration: OperationAuthority(.ruleOwnership, origin: .eachOperation)
        // Subscriptions are global rule groups.
        case .addSubscription, .removeSubscription, .setSubscriptionActive, .updateSubscription, .setSubscriptionSchedule:
            OperationAuthority(.writerOr(.globalRuleEditing), origin: .access(.changeRules))
        case .setActiveProfile: OperationAuthority(.writerOr(.profileSwitching), origin: .access(.changeRules))
        case .updateSettings, .recryptConfiguration, .logCategories, .setLogCategory, .eraseHistory, .acceptStatisticsRollback:
            OperationAuthority(.writer, origin: .access(.changeSettings))
        }
    }
}

/// Every `ProviderRPC` call. The filter and the DNS proxy are the provider role.
public enum ProviderOperation: String, CaseIterable, Sendable {
    case ready, report, evaluate, poll, retire, observeDNS, activeDNSProfile, sendDNSMetrics, sendDNSLogEntries, dnsProxySettings, dnsBlockDecisions
    case filterAvailability, flowsToEnd, nextDNSState

    public var authority: OperationAuthority {
        switch self {
        case .report, .poll, .retire: OperationAuthority(.ownFlow)
        // `filterAvailability` only reads the fail mode; changing it is `AgentOperation.updateSettings`, a writer's call.
        case .ready, .evaluate, .observeDNS, .activeDNSProfile, .sendDNSMetrics, .sendDNSLogEntries, .dnsProxySettings, .dnsBlockDecisions,
            .filterAvailability, .flowsToEnd, .nextDNSState:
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

    /// Whether a caller may see other users' connections, DNS entries and rule counts: a writer, and only while "Hide my
    /// connections from other users" is off. Every per-user read uses this one rule.
    public static func mayShowOtherUsers(isWriter: Bool, settings: ServiceSettings) -> Bool { isWriter && !settings.hideConnectionsFromOtherUsers }
}
