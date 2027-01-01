import Clocks
import Foundation
import AgentClient
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary

// MARK: System extension activation (owned by deployment/)

public enum ActivationComponent: String, CaseIterable, Identifiable, Sendable {
    case filterExtension, dnsProxy, policyDaemon
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .filterExtension: tr("Network filter")
        case .dnsProxy: tr("DNS proxy")
        case .policyDaemon: tr("Background service")
        }
    }
    public var summary: String {
        switch self {
        case .filterExtension: tr("Sees every connection and lets it through or stops it.")
        case .dnsProxy: tr("Tells which site a connection goes to, blocks sites by name and can encrypt the lookups.")
        case .policyDaemon: tr("Keeps your rules and applies them, also while this app is closed.")
        }
    }
    /// Whether it can be turned off on its own. The others go together, with Uninstall, so the filter is never left without its service.
    var canTurnOff: Bool { self == .dnsProxy }
}
public enum ActivationState: Equatable, Sendable {
    /// `turnedOff`: the part is on this Mac, but nothing goes through it.
    /// `notAnswering`: macOS lists it as on, but the app or the service cannot reach it.
    case notInstalled, turnedOff, requested, awaitingUserApproval, active, notAnswering, failed(String), unavailable(String)
    public var title: String {
        switch self {
        case .notInstalled: tr("Not installed")
        case .turnedOff: tr("Installed, but turned off")
        case .requested: tr("Request sent")
        case .awaitingUserApproval: tr("Waiting for approval in System Settings")
        case .active: tr("Active")
        case .notAnswering: tr("Not answering")
        case .failed(let m): tr("Failed: %@", m)
        case .unavailable(let m): tr("Unavailable: %@", m)
        }
    }
    public var isActive: Bool { self == .active }
}
/// Whether macOS opens the app when the person logs in. Protection runs without the app, but a question about a connection needs it.
public enum LoginStart: Equatable, Sendable {
    case off, on, awaitingUserApproval
    /// This build cannot be registered (unsigned, or nothing was read yet).
    case unavailable
}
/// Implemented in deployment/ with NEFilterManager, NEDNSProxyManager, OSSystemExtensionManager and SMAppService.
/// This app only calls it on explicit user action.
@MainActor public protocol SystemExtensionActivating: AnyObject {
    func state(of component: ActivationComponent) -> ActivationState
    func activate(_ component: ActivationComponent) async -> ActivationState
    func deactivate(_ component: ActivationComponent) async -> ActivationState
    /// Starts a part again that macOS lists as on but that does not answer.
    func restart(_ component: ActivationComponent) async -> ActivationState
    /// The active profile changed (menu bar, settings, automatic switching or a service push). The DNS proxy applies the
    /// profile's exceptions and resolver. A no-op until the proxy is configured.
    func activeProfileDidChange(_ id: String?)
    /// Hands the DNS settings to the running DNS proxy when it runs with others. A proxy that is off stays off, and settings that are not valid
    /// leave the proxy with the ones it has. Returns whether the proxy is to run with them now; `dnsSettingsAreApplied` says when it does.
    func applyDNSSettings() async -> Bool
    /// Whether the DNS proxy says it runs with the DNS settings as they are now.
    var dnsSettingsAreApplied: Bool { get }
    /// Removes everything OpenConnection installed (configurations, extensions, daemon) in a safe order, whatever the
    /// app currently believes is installed. Returns a status line. `beforeServiceLeaves` runs last before the background service goes, when
    /// nothing else is left; a reason it answers with keeps the service and is part of the status line.
    func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String
    /// Reads what is already installed from the system (after a relaunch nothing is known), so `state(of:)` reflects it.
    func refreshState() async
    /// Opens Login Items & Extensions in System Settings, where macOS asks for the approval of the extensions and of the background service.
    func openApprovalSettings()
    /// What macOS reports now about opening the app at login.
    var loginStart: LoginStart { get }
    /// Asks macOS to open the app at login, or to stop doing so.
    func setOpensAtLogin(_ opens: Bool) async throws
    /// Called when `state(of:)` may answer differently: macOS can finish a request long after `activate` returned, once the user approved it.
    var onStateChange: (@MainActor () -> Void)? { get set }
}
extension SystemExtensionActivating {
    public func restart(_ component: ActivationComponent) async -> ActivationState { await activate(component) }
    public func refreshState() async {}
    public func applyDNSSettings() async -> Bool { true }
    public var dnsSettingsAreApplied: Bool { true }
    public func openApprovalSettings() {}
    public var loginStart: LoginStart { .unavailable }
    public func setOpensAtLogin(_ opens: Bool) async throws {}
    public var onStateChange: (@MainActor () -> Void)? {
        get { nil }
        set {}
    }
}
/// Used until a signed build supplies the real controller. It records requests and never touches the system.
@MainActor public final class StubSystemExtensionActivator: SystemExtensionActivating {
    public private(set) var requests: [(ActivationComponent, Bool)] = []
    public private(set) var profileChanges: [String?] = []
    public func activeProfileDidChange(_ id: String?) { profileChanges.append(id) }
    private let reason: String
    public init(reason: String = tr("this copy of OpenConnection is not signed, so macOS does not let it add its parts.")) { self.reason = reason }
    public func state(of component: ActivationComponent) -> ActivationState { .unavailable(reason) }
    public func activate(_ component: ActivationComponent) async -> ActivationState {
        requests.append((component, true))
        return .unavailable(reason)
    }
    public func deactivate(_ component: ActivationComponent) async -> ActivationState {
        requests.append((component, false))
        return .unavailable(reason)
    }
    public func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String {
        tr("Unavailable: %@", reason)
    }
}

// MARK: Prompts

/// Why a process failed its identity check. Headlines are our own wording.
public struct SignatureIssue: Equatable, Sendable {
    public enum Kind: String, Sendable { case modified, suspicious, wildcardNotApplied }
    public var kind: Kind
    public var detail: String
    public init(kind: Kind, detail: String) {
        self.kind = kind
        self.detail = detail
    }
    public var headline: String {
        switch kind {
        case .modified: tr("This app has changed since you made a rule for it.")
        case .suspicious: tr("This app no longer carries the signature you made a rule for.")
        case .wildcardNotApplied: tr("A rule for any app was not applied to this one.")
        }
    }
}

/// What the service did with an answer from the code-signature panel.
public struct IdentityResolution: Equatable, Sendable {
    public var action: IdentityChangeAction
    /// The flow was finished (a deny, or the normal policy decided).
    public var answered: Bool
    public var answeredAs: Action?
    /// The normal policy still asks: the same prompt, now without the identity change.
    public var next: AlertRequest?
    public var updatedKeys: [String]
    public var removedKeys: [String]
    public var ruleID: String?
    public var ruleError: String?
}

/// Plain-language reasons for a changed identity.
public enum IdentityText {
    public static func issue(_ i: IdentityIssue) -> String {
        switch i {
        case .requirementNotSatisfied: tr("The app no longer carries the signature it had before.")
        case .becameUnsigned: tr("It was signed before and is not signed now.")
        case .becameAdHoc: tr("It was signed by a developer before and is only ad-hoc signed now.")
        case .signatureInvalid: tr("Its signature is damaged or does not match its files.")
        case .leftAppleSigning: tr("It was signed by Apple before and is not now.")
        case .teamChanged: tr("A different developer team signed it.")
        case .identifierChanged: tr("Its signing identifier is different.")
        case .codeHashChanged: tr("Its code is different (a normal update changes it too).")
        case .fileChangedSinceLaunch: tr("The file on disk is not the code that is running.")
        case .couldNotBeChecked: tr("The app could not be checked.")
        }
    }
    public static func hash(_ d: Data?) -> String { d.map { $0.prefix(10).map { String(format: "%02x", $0) }.joined() + ($0.count > 10 ? "…" : "") } ?? "-" }
    public static func kind(_ k: SignatureKind) -> String {
        switch k {
        case .unsigned: tr("Not signed")
        case .adHoc: tr("Ad-hoc")
        case .apple: tr("Apple")
        case .developer: tr("Developer")
        case .otherAnchor: tr("Other certificate")
        case .invalid: tr("Invalid signature")
        case .unknown: tr("Signature could not be checked")
        }
    }
}

/// App-level view of a pending connection decision. Built from `PolicyService.Prompt` or from the simulator.
public struct AlertRequest: Identifiable, Equatable, Sendable {
    public let id: UUID  // prompt token
    public let flowID: String
    public let processPath: String
    public let processCodeID: String?
    public let processTeam: String?
    public let helperPath: String?
    public let helperCodeID: String?
    public let helperTeam: String?
    public let remoteAddress: String
    public let remotePort: UInt16?
    public let transport: Transport
    public let direction: Direction
    public let verifiedHostnames: [String]
    public let assertedHostname: String?
    public let isLocalNetwork: Bool
    public let userID: UInt32
    public let processInstanceID: String?
    public let loginSessionID: String?
    public let bootID: String?
    public let createdAt: Date
    public let evidenceReason: String?
    public let evidenceUnresolved: Bool
    public let limitations: [String]
    public let askRuleID: String?
    /// True for prompts from the service: it fills lifetime tokens (process instance, session, boot) itself.
    public private(set) var serviceFillsTokens: Bool
    /// Set when the process failed its identity check. The alert then offers the signature panel instead of plain Allow and Deny.
    public let signatureIssue: SignatureIssue?
    /// The service's own judgment that the connecting process has exited. nil when it cannot tell.
    public let processEnded: Bool?
    /// The service's account of why a stored signature requirement no longer holds, with old and new identity.
    public let identityChange: IdentityChange?
    /// The socket owner's parent processes, nearest first (LuLu's process tree). nil when the service could not establish it.
    public var ancestry: [ProcessAncestor]? = nil
    /// How many equal attempts of the program wait for this one answer. nil for a single one.
    public var attempts: Int? = nil
    /// Names lookups by any program led to the address, latest first, when the connection itself carries none. To read, never to allow by.
    public var suspectedHostnames: [String] = []
    /// The connection as the service described it, to judge it again when the rules change. nil for a question made here.
    var flow: Flow?
    /// macOS gave the connection up before an answer came. The question stays, and the answer makes a rule for the next try.
    public private(set) var isLate = false
    /// It is late because a Focus kept the question back, not because macOS stopped waiting.
    public private(set) var waitedForFocus = false
    /// This question once nobody waits for its answer any more. A rule then has to name the copy of the program itself.
    func turnedLate(waitedForFocus: Bool = false) -> AlertRequest {
        var late = self
        late.isLate = true
        late.waitedForFocus = waitedForFocus
        late.serviceFillsTokens = false
        late.attempts = nil
        return late
    }
    /// Whether the program asks for the same as in `other`, on another try. A program with another signature is another one, also at the same place.
    func repeats(_ other: AlertRequest) -> Bool {
        processPath == other.processPath && helperPath == other.helperPath && displayHost == other.displayHost && remotePort == other.remotePort
            && transport == other.transport && direction == other.direction && userID == other.userID && signatureIssue == other.signatureIssue
            && processCodeID == other.processCodeID && processTeam == other.processTeam && helperCodeID == other.helperCodeID
            && helperTeam == other.helperTeam
    }
    static func issue(from change: IdentityChange) -> SignatureIssue {
        let reasons = Array(Set(change.subjects.flatMap(\.issues))).sorted { $0.rawValue < $1.rawValue }.map(IdentityText.issue)
        return SignatureIssue(kind: change.severity == .suspicious ? .suspicious : .modified, detail: reasons.joined(separator: " "))
    }
    /// String work only: `URL(fileURLWithPath:)` asks the file system whether the path is a directory, and this runs for every
    /// connection on every poll (it kept the main thread busy with a day of history).
    public var processName: String { AppName.ofProcess(processPath) }
    public var bestName: String? { verifiedHostnames.first }
    public var displayHost: String { bestName ?? remoteAddress }
    /// The program, with the one that connects for it when that is another: "Xcode via git".
    var whoAsks: String { helperPath.map { tr("%@ via %@", processName, AppName.file($0)) } ?? processName }
    /// Who connects to whom, for a notification: the arrow points at the one that is called.
    var route: String { whoAsks + (direction == .incoming ? " ← " : " → ") + displayHost }

    public init(
        id: UUID = UUID(), flowID: String, processPath: String, processCodeID: String? = nil, processTeam: String? = nil, helperPath: String? = nil,
        helperCodeID: String? = nil, helperTeam: String? = nil,
        remoteAddress: String, remotePort: UInt16?, transport: Transport = .tcp, direction: Direction = .outgoing, verifiedHostnames: [String] = [],
        assertedHostname: String? = nil, isLocalNetwork: Bool = false, userID: UInt32 = 501, processInstanceID: String? = nil, loginSessionID: String? = nil,
        bootID: String? = nil, createdAt: Date = .distantPast, evidenceReason: String? = nil, evidenceUnresolved: Bool = false, limitations: [String] = [],
        askRuleID: String? = nil, serviceFillsTokens: Bool = false, signatureIssue: SignatureIssue? = nil, processEnded: Bool? = nil,
        identityChange: IdentityChange? = nil
    ) {
        self.id = id
        self.flowID = flowID
        self.processPath = processPath
        self.processCodeID = processCodeID
        self.processTeam = processTeam
        self.helperPath = helperPath
        self.helperCodeID = helperCodeID
        self.helperTeam = helperTeam
        self.remoteAddress = remoteAddress
        self.remotePort = remotePort
        self.transport = transport
        self.direction = direction
        self.verifiedHostnames = verifiedHostnames
        self.assertedHostname = assertedHostname
        self.isLocalNetwork = isLocalNetwork
        self.userID = userID
        self.processInstanceID = processInstanceID
        self.loginSessionID = loginSessionID
        self.bootID = bootID
        self.createdAt = createdAt
        self.evidenceReason = evidenceReason
        self.evidenceUnresolved = evidenceUnresolved
        self.limitations = limitations
        self.askRuleID = askRuleID
        self.serviceFillsTokens = serviceFillsTokens
        self.signatureIssue = signatureIssue ?? identityChange.map { Self.issue(from: $0) }
        self.processEnded = processEnded
        self.identityChange = identityChange
    }
    public init(prompt: Prompt) {
        let f = prompt.flow
        self.init(
            id: prompt.token, flowID: f.id, processPath: f.process.path, processCodeID: f.process.codeIdentifier, processTeam: f.process.teamIdentifier,
            helperPath: f.helper?.path, helperCodeID: f.helper?.codeIdentifier, helperTeam: f.helper?.teamIdentifier,
            remoteAddress: f.remoteAddress, remotePort: f.servicePort, transport: f.transport, direction: f.direction,
            verifiedHostnames: f.verifiedHostnames ?? [], assertedHostname: f.assertedHostname, isLocalNetwork: f.isLocalNetwork == true, userID: f.userID,
            processInstanceID: f.process.instanceID, loginSessionID: f.loginSessionID, bootID: f.bootID, createdAt: f.timestamp,
            evidenceReason: prompt.policyEvidence?.reason,
            evidenceUnresolved: prompt.policyEvidence.map { $0.selectionStatus == .unresolved || $0.selectionStatus == .ambiguousAttribution } ?? false,
            limitations: prompt.policyEvidence?.limitations ?? [], askRuleID: prompt.ruleID, serviceFillsTokens: true,
            processEnded: prompt.processEnded, identityChange: prompt.identityChange)
        ancestry = prompt.ancestry
        attempts = prompt.attempts
        suspectedHostnames = f.suspectedHostnames ?? []
        flow = f
    }
}

/// What the source did with the rule that came with an answer.
public struct PromptOutcome: Equatable, Sendable {
    public var ruleStored: Bool
    public var ruleID: String?
    public var revision: UInt64?
    public var ruleError: String?
    /// Keys of the code requirements the service stored along with the rule (the program's signature, remembered).
    public var codeRequirementsStored: [String]?
    public init(ruleStored: Bool = false, ruleID: String? = nil, revision: UInt64? = nil, ruleError: String? = nil, codeRequirementsStored: [String]? = nil) {
        self.ruleStored = ruleStored
        self.ruleID = ruleID
        self.revision = revision
        self.ruleError = ruleError
        self.codeRequirementsStored = codeRequirementsStored
    }
}

/// Where alerts come from. `AgentClient` is the real source, `ServicePromptSource` the one of the moment.
public protocol PromptSource: Sendable {
    func fetchRequests() async throws -> [AlertRequest]
    func respond(to request: AlertRequest, action: Action) async throws
    /// True when answering with a rule makes the source store it (the service does). Then the app must not also save it locally.
    func storesRules(for request: AlertRequest) async -> Bool
    func respond(to request: AlertRequest, action: Action, rule: Rule?) async throws -> PromptOutcome
    /// Same, asking the service to remember the program's signature with the rule (`rememberIdentity`).
    func respond(to request: AlertRequest, action: Action, rule: Rule?, rememberIdentity: Bool?) async throws -> PromptOutcome
    func resolveIdentityChange(_ request: AlertRequest, action: IdentityChangeAction) async throws -> IdentityResolution
    /// True when `cancel` reaches the service, which decides itself whether the process has ended.
    func cancelsViaService(_ request: AlertRequest) async -> Bool
    /// Cancels an attempt whose process ended, with the user's other ended attempts of the same executable when asked.
    /// Returns the prompt tokens that were cancelled.
    func cancel(_ request: AlertRequest, includeOthers: Bool) async throws -> [UUID]
    /// Cancels every ended attempt of the user.
    func cancelAllEnded() async throws -> [UUID]
}
extension PromptSource {
    public func respond(to request: AlertRequest, action: Action, rule: Rule?, rememberIdentity: Bool?) async throws -> PromptOutcome {
        try await respond(to: request, action: action, rule: rule)
    }
    public func resolveIdentityChange(_ request: AlertRequest, action: IdentityChangeAction) async throws -> IdentityResolution {
        throw StoreError.invalid(tr("The service does not offer this."))
    }
    public func cancelsViaService(_ request: AlertRequest) async -> Bool { false }
    public func cancel(_ request: AlertRequest, includeOthers: Bool) async throws -> [UUID] { [request.id] }
    public func cancelAllEnded() async throws -> [UUID] { [] }
    public func storesRules(for request: AlertRequest) async -> Bool { false }
    public func respond(to request: AlertRequest, action: Action, rule: Rule?) async throws -> PromptOutcome {
        try await respond(to: request, action: action)
        return PromptOutcome()
    }
}
extension AgentClient: PromptSource {
    public func fetchRequests() async throws -> [AlertRequest] { try await fetchPrompts().map(AlertRequest.init(prompt:)) }
    public func respond(to request: AlertRequest, action: Action) async throws {
        _ = try await respond(token: request.id, action: action)
    }
    public func storesRules(for request: AlertRequest) async -> Bool { true }
    public func cancelsViaService(_ request: AlertRequest) async -> Bool { true }
    public func cancel(_ request: AlertRequest, includeOthers: Bool) async throws -> [UUID] {
        try await cancelPrompt(token: request.id, includeOthers: includeOthers).cancelled
    }
    public func cancelAllEnded() async throws -> [UUID] { try await cancelTerminatedPrompts().cancelled }
    public func respond(to request: AlertRequest, action: Action, rule: Rule?) async throws -> PromptOutcome {
        try await respond(to: request, action: action, rule: rule, rememberIdentity: nil)
    }
    public func respond(to request: AlertRequest, action: Action, rule: Rule?, rememberIdentity: Bool?) async throws -> PromptOutcome {
        let result = try await respondWithRule(token: request.id, action: action, rule: rule, rememberIdentity: rememberIdentity)
        return PromptOutcome(
            ruleStored: result.ruleStored, ruleID: result.ruleID, revision: result.revision, ruleError: result.ruleError,
            codeRequirementsStored: result.codeRequirementsStored)
    }
    public func resolveIdentityChange(_ request: AlertRequest, action: IdentityChangeAction) async throws -> IdentityResolution {
        let r = try await resolveIdentityChange(token: request.id, action: action)
        return IdentityResolution(
            action: action, answered: r.decision != nil, answeredAs: r.decision?.action, next: r.prompt.map(AlertRequest.init(prompt:)),
            updatedKeys: r.records.map(\.key), removedKeys: r.removedKeys, ruleID: r.ruleID, ruleError: r.ruleError)
    }
}

// MARK: History

public protocol HistorySource: Sendable {
    func fetchHistory() async throws -> UserHistorySnapshot
    func hide(flowID: String) async throws
}
extension AgentClient: HistorySource {
    public func hide(flowID: String) async throws { try await hideHistory(flowID: flowID) }
}
// MARK: Optional collaborators with stubs

public protocol SubscriptionFetching: Sendable { func fetch(url: URL) async throws -> Data }
public struct UnavailableSubscriptionFetcher: SubscriptionFetching {
    public init() {}
    public func fetch(url: URL) async throws -> Data {
        throw StoreError.invalid(tr("Lists cannot be downloaded right now, because the background service is not connected. Import a file instead."))
    }
}

// MARK: Service-backed configuration and statistics

/// Configuration and settings store held by the policy service. `AgentClient` implements it over XPC; tests use a fake.
public protocol ConfigurationBackend: Sendable {
    func revisions() async throws -> ConfigurationRevisions
    /// The rules, with the entries of the blocklists that `lists` takes.
    func snapshot(with lists: BlocklistChoice) async throws -> ConfigurationSnapshot
    func apply(_ change: ConfigurationChange) async throws -> ConfigurationChangeResult
    func settingsSnapshot() async throws -> SettingsSnapshot
    func pushSettings(_ change: SettingsChange) async throws -> ConfigurationRevisions
    func ruleUsage() async throws -> [RuleUsageEntry]
    // Optional features. Fakes and older services answer "not supported".
    func activeProfile() async throws -> ActiveProfileState
    func setActiveProfile(_ id: String?) async throws -> ActiveProfileState
    /// The Focus and the network choose the profile again.
    func releaseProfileChoice() async throws -> ActiveProfileState
    func setFocus(_ choice: FocusChoice, at time: TimeInterval) async throws -> FocusStatus
    func focusStatus() async throws -> FocusStatus
    /// The questions held during a Focus; the service forgets them.
    func takeHeldQuestions() async throws -> [Prompt]
    func networkStatus() async throws -> NetworkStatus
    func filterVerification() async throws -> FilterVerificationStatus
    func trafficStatus() async throws -> TrafficStoreStatus
    func subscriptions() async throws -> [SubscriptionInfo]
    func addSubscription(_ descriptor: SubscriptionDescriptor) async throws -> SubscriptionInfo
    func removeSubscription(id: String, deleteRules: Bool) async throws -> ConfigurationRevisions
    func setSubscriptionActive(id: String, active: Bool) async throws -> SubscriptionInfo
    func setSubscriptionSchedule(id: String, seconds: Double) async throws -> SubscriptionInfo
    func updateSubscription(id: String, force: Bool) async throws -> SubscriptionUpdateResult
    func subscribeToChanges() async throws -> ChangeNotification
    func unsubscribeFromChanges() async throws -> Bool
    func codeRequirements() async throws -> [CodeRequirementRecord]
    func removeCodeRequirement(key: String) async throws -> [CodeRequirementRecord]
    func recryptConfiguration(expectedRevision: UInt64, newKeyIdentifier: String) async throws -> RecryptResult
    func logCategories() async throws -> [LogCategoryInfo]
    func setLogCategory(name: String, level: LogLevel) async throws -> [LogCategoryInfo]
    /// Deletes the service's recorded history of every user; the rule usage stays unless asked. A writer's call.
    func eraseHistory(includeRuleUsage: Bool) async throws -> EraseHistoryResult
    /// The service takes its rules, settings, history and keys with it when macOS stops it within the time the answer names. A writer's call.
    func setErasesOnRemoval(_ erases: Bool) async throws -> RemovalNotice
    func acceptStatisticsRollback() async throws -> TrafficStoreStatus
    func subscriptionStoreStatus() async throws -> SubscriptionStoreStatus
    /// Why a connection is allowed, blocked or asked about, by the rules in force now.
    func explain(_ request: ExplainRequest) async throws -> ExplainReply
    /// What programs other than the app did or tried, latest first. For writers.
    func programAccessLog() async throws -> [ProgramAccessEntry]
    /// Where pushed change hints go.
    func setChangeHandler(_ handler: (@Sendable (ChangeNotification) -> Void)?)
}
extension ConfigurationBackend {
    private func unsupported<T>() throws -> T { throw StoreError.invalid(tr("The service does not offer this.")) }
    public func activeProfile() async throws -> ActiveProfileState { try unsupported() }
    public func setActiveProfile(_ id: String?) async throws -> ActiveProfileState { try unsupported() }
    public func releaseProfileChoice() async throws -> ActiveProfileState { try unsupported() }
    public func setFocus(_ choice: FocusChoice, at time: TimeInterval) async throws -> FocusStatus { try unsupported() }
    public func focusStatus() async throws -> FocusStatus { try unsupported() }
    public func takeHeldQuestions() async throws -> [Prompt] { try unsupported() }
    public func networkStatus() async throws -> NetworkStatus { try unsupported() }
    public func filterVerification() async throws -> FilterVerificationStatus { try unsupported() }
    public func trafficStatus() async throws -> TrafficStoreStatus { try unsupported() }
    public func subscriptions() async throws -> [SubscriptionInfo] { try unsupported() }
    public func addSubscription(_ descriptor: SubscriptionDescriptor) async throws -> SubscriptionInfo { try unsupported() }
    public func removeSubscription(id: String, deleteRules: Bool) async throws -> ConfigurationRevisions { try unsupported() }
    public func setSubscriptionActive(id: String, active: Bool) async throws -> SubscriptionInfo { try unsupported() }
    public func setSubscriptionSchedule(id: String, seconds: Double) async throws -> SubscriptionInfo { try unsupported() }
    public func updateSubscription(id: String, force: Bool) async throws -> SubscriptionUpdateResult { try unsupported() }
    public func subscribeToChanges() async throws -> ChangeNotification { try unsupported() }
    public func unsubscribeFromChanges() async throws -> Bool { false }
    public func codeRequirements() async throws -> [CodeRequirementRecord] { try unsupported() }
    public func removeCodeRequirement(key: String) async throws -> [CodeRequirementRecord] { try unsupported() }
    public func recryptConfiguration(expectedRevision: UInt64, newKeyIdentifier: String) async throws -> RecryptResult { try unsupported() }
    public func logCategories() async throws -> [LogCategoryInfo] { try unsupported() }
    public func setLogCategory(name: String, level: LogLevel) async throws -> [LogCategoryInfo] { try unsupported() }
    public func eraseHistory(includeRuleUsage: Bool) async throws -> EraseHistoryResult { try unsupported() }
    public func setErasesOnRemoval(_ erases: Bool) async throws -> RemovalNotice { try unsupported() }
    public func acceptStatisticsRollback() async throws -> TrafficStoreStatus { try unsupported() }
    public func subscriptionStoreStatus() async throws -> SubscriptionStoreStatus { try unsupported() }
    public func explain(_ request: ExplainRequest) async throws -> ExplainReply { try unsupported() }
    public func programAccessLog() async throws -> [ProgramAccessEntry] { try unsupported() }
    public func setChangeHandler(_ handler: (@Sendable (ChangeNotification) -> Void)?) {}
}
extension AgentClient: ConfigurationBackend {
    public func setChangeHandler(_ handler: (@Sendable (ChangeNotification) -> Void)?) { onChange = handler }
    public func revisions() async throws -> ConfigurationRevisions { try await configurationRevisions() }
    public func snapshot(with lists: BlocklistChoice) async throws -> ConfigurationSnapshot { try await configuration(with: lists) }
    public func apply(_ change: ConfigurationChange) async throws -> ConfigurationChangeResult { try await updateConfiguration(change) }
    public func settingsSnapshot() async throws -> SettingsSnapshot { try await settings() }
    public func pushSettings(_ change: SettingsChange) async throws -> ConfigurationRevisions { try await updateSettings(change) }
}

/// Traffic statistics held by the service (the caller's own traffic only).
public protocol TrafficSource: Sendable {
    func overview() async throws -> TrafficOverview
    func connections(_ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow]
    func series(_ query: TrafficSeriesQuery) async throws -> [TrafficSeriesPoint]
    /// What moved most in a time. Sources without the sums use the default, which refuses.
    func top(_ query: TrafficTopQuery) async throws -> [TrafficRank]
    func hide(flowIDs: [String]) async throws -> HideResult
    /// Connections and bytes per place. Sources without locations use the default, which refuses.
    func geoSummary(_ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary
    /// Which program talked to which server, kept for good. Sources without the list use the default, which refuses.
    func destinations(_ query: TrafficDestinationsQuery) async throws -> [TrafficDestinationRow]
    /// What programs did for the first time. Sources without a history use the default, which refuses.
    func newActivity(_ query: TrafficNewActivityQuery) async throws -> TrafficNewActivity
    /// How the filter recognised the programs that connected. Sources without a filter use the default, which refuses.
    func seenPrograms(_ query: SeenProgramsQuery) async throws -> SeenProgramsReply
}
extension TrafficSource {
    public func top(_ query: TrafficTopQuery) async throws -> [TrafficRank] {
        throw StoreError.invalid(tr("The service does not offer this."))
    }
    public func newActivity(_ query: TrafficNewActivityQuery) async throws -> TrafficNewActivity {
        throw StoreError.invalid(tr("The service does not offer this."))
    }
    public func seenPrograms(_ query: SeenProgramsQuery) async throws -> SeenProgramsReply {
        throw StoreError.invalid(tr("The service does not offer this."))
    }
    public func destinations(_ query: TrafficDestinationsQuery) async throws -> [TrafficDestinationRow] {
        throw StoreError.invalid(tr("The service does not offer a list of sites."))
    }
}
extension AgentClient: TrafficSource {
    public func overview() async throws -> TrafficOverview { try await trafficOverview() }
    public func connections(_ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] { try await trafficConnections(query) }
    public func series(_ query: TrafficSeriesQuery) async throws -> [TrafficSeriesPoint] { try await trafficSeries(query) }
    public func top(_ query: TrafficTopQuery) async throws -> [TrafficRank] { try await trafficTop(query) }
    public func hide(flowIDs: [String]) async throws -> HideResult { try await hideConnections(flowIDs: flowIDs) }
    public func geoSummary(_ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary { try await trafficGeoSummary(query) }
    public func destinations(_ query: TrafficDestinationsQuery) async throws -> [TrafficDestinationRow] { try await trafficDestinations(query) }
    public func newActivity(_ query: TrafficNewActivityQuery) async throws -> TrafficNewActivity { try await trafficNewActivity(query) }
}
