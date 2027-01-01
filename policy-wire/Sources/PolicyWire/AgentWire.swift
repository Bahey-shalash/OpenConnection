import Foundation
import Security
import PolicyCore

// The agent role (the app and the command line tool): its protocol, the principal, prompts and decisions, and the code pin
// that both ends of every role set on their connection. Original design.

public enum PeerPinError: Error { case invalidIdentifier, invalidHash, invalidRequirement(OSStatus) }

/// Pins an installed product identity. Arbitrary requirement strings are not accepted from clients.
public struct PeerCodePin: Sendable {
    public let requirement: String
    public static func developer(team: String, bundleIdentifier: String) throws -> Self {
        try developer(team: team, bundleIdentifiers: [bundleIdentifier])
    }
    /// One team, several products of it (the app and the command line tool shipped inside it). Each identifier is matched exactly.
    public static func developer(team: String, bundleIdentifiers: [String]) throws -> Self {
        let teamBytes = Array(team.utf8)
        guard teamBytes.count == 10, teamBytes.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }), !bundleIdentifiers.isEmpty,
            bundleIdentifiers.allSatisfy({
                !$0.isEmpty && $0.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46].contains($0) })
            })
        else { throw PeerPinError.invalidIdentifier }
        let identifiers = bundleIdentifiers.map { "identifier \"\($0)\"" }
        let clause = identifiers.count == 1 ? identifiers[0] : "(" + identifiers.joined(separator: " or ") + ")"
        return try Self(validating: "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and \(clause)")
    }
    /// Exact executable pin, useful for self-contained development transport tests.
    /// Production install/update must replace pins atomically with authenticated installation state.
    public static func codeDirectoryHash(_ hash: Data) throws -> Self {
        guard hash.count == 20 else { throw PeerPinError.invalidHash }
        return try Self(validating: "cdhash H\"\(hash.map { String(format: "%02x", $0) }.joined())\"")
    }
    private init(validating value: String) throws {
        var parsed: SecRequirement?
        let status = SecRequirementCreateWithString(value as CFString, SecCSFlags(), &parsed)
        guard status == errSecSuccess, parsed != nil else { throw PeerPinError.invalidRequirement(status) }
        requirement = value
    }
}

/// The agent role: the app and the command line tool. Every payload, both ways, is JSON built with `WireCoding`.
@objc public protocol AgentRPC {
    func history(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    func hide(flowID: String, withReply reply: @escaping @Sendable (Bool) -> Void)
    func prompts(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    func respond(token: String, action: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)

    // Added 27 October 2026. Failures come back in the
    // String slot as `ServiceReplyError` wire codes. What each call needs is one table, `AgentOperation.authority`: reads need
    // the pinned agent connection, writes also a configuration writer or an opening setting (see `ServiceAuthorization`).

    /// `PromptReply` -> `PromptReplyResult`. With a rule: validated, stored, then the answer is applied.
    func respondWithRule(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `ConfigurationRevisions` (cheap to poll for changes).
    func configurationRevisions(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `ConfigurationSnapshot`. With `includeBlocklistRules` false, blocklist group entries are left out.
    func configuration(includeBlocklistRules: Bool, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `ConfigurationChange` -> `ConfigurationChangeResult`.
    func updateConfiguration(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `SettingsSnapshot`, with whether the caller is a configuration writer.
    func settings(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `SettingsChange` -> `ConfigurationRevisions`.
    func updateSettings(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `TrafficTopQuery` -> `[TrafficRank]` (the caller's own traffic only).
    func trafficTop(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `TrafficSeriesQuery` -> `[TrafficSeriesPoint]`.
    func trafficSeries(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `TrafficConnectionsQuery` -> `[TrafficConnectionRow]`.
    func trafficConnections(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `TrafficOverview`.
    func trafficOverview(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `[RuleUsageEntry]` for all rules: merged over users for an administrator, the caller's own usage for a standard user.
    func ruleUsage(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `HideRequest` -> `HideResult`. Hides the caller's own connections in the monitor statistics and the history.
    func hideConnections(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)

    // Added 28 October 2026.

    /// `PromptCancelRequest` -> `PromptCancelResult`. Cancels one waiting prompt whose process the service has seen end
    /// (vendor action 3), optionally with the user's other ended prompts of the same executable. A prompt of a running
    /// process is refused with `invalid:process-running`. Needs no writer rights: it stores nothing.
    func cancelPrompt(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `PromptCancelResult`. Cancels every waiting prompt of the caller whose process has ended.
    func cancelTerminatedPrompts(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `[SubscriptionInfo]` (all subscriptions with their status). `unavailable` when the host has no scheduler.
    func subscriptions(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `SubscriptionDescriptor` -> `SubscriptionInfo`. A write: needs an administrator, or "Allow Global Rule Editing".
    func addSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `SubscriptionRemoval` -> `ConfigurationRevisions` (after the optional rule deletion).
    func removeSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `SubscriptionActivation` -> `SubscriptionInfo`. Enable or disable the schedule.
    func setSubscriptionActive(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `SubscriptionUpdateRequest` -> `SubscriptionUpdateResult`. Update now.
    func updateSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `ActiveProfileState` (saved across restarts).
    func activeProfile(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `ActiveProfileChange` -> `ActiveProfileState`.
    func setActiveProfile(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `NetworkStatus` (the last network seen by discovery and what it did).
    func networkStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `FilterVerificationStatus`.
    func filterVerification(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Registers this connection for `AgentChangeReceiver.serviceDidChange`. The client must export an `AgentChangeReceiver`
    /// object on the same connection. Replies with the current `ChangeNotification` (sequence 0).
    func subscribeToChanges(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    func unsubscribeFromChanges(withReply reply: @escaping @Sendable (Bool) -> Void)
    /// -> `TrafficStoreStatus`: "ok", "rollback-detected" (an older copy of the statistics was restored; queries answer
    /// `invalid:statistics-rollback-detected` and recording is paused) or "unavailable".
    func trafficStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void)

    // Added 27 October 2026 (application change protection, re-encryption, logging).

    /// -> `[CodeRequirementRecord]`: the requirements stored for executables. `unavailable` without an identity guard.
    func codeRequirements(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `IdentityChangeReply` -> `IdentityChangeResult`. Answers the code-signature issue sub-panel of a prompt whose `identityChange`
    /// is set: accept the modification, deny any connection, or disable the identity check. Cancel needs no call.
    func resolveIdentityChange(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `CodeRequirementRemoval` -> `[CodeRequirementRecord]` (the remaining ones). Administrator.
    func removeCodeRequirement(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `RecryptRequest` -> `RecryptResult`. Administrator only.
    func recryptConfiguration(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `[LogCategoryInfo]`. Administrator only.
    func logCategories(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `LogCategoryChange` -> `[LogCategoryInfo]` (the new state). Administrator only. Unknown names answer `invalid:Unknown log category`.
    func setLogCategory(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)

    // Added 27 October 2026 (DNS dashboard and log, world map). `@objc optional`, so existing conformers (test fakes) keep compiling; the
    // service implements all of them. Clients call them as `proxy.dnsMetrics?(...)`.

    /// -> `DNSMetricsSnapshot`: the latest metrics the DNS proxy reported (the dashboard cards).
    @objc optional func dnsMetrics(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `DNSLogFilter` -> `DNSLogResult`; `limit` 1...1000. Entries of other users are left out unless the caller is an administrator,
    /// asked for them, and "Hide my connections from other users" is off. A call also keeps log production on for two minutes.
    @objc optional func dnsLog(payload: Data, limit: Int, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `DNSSubscription` -> `DNSSubscriptionReply`. Registers this connection for `AgentChangeReceiver.dnsDidUpdate`. Log entries are
    /// only produced while some client is subscribed to the log (or recently asked); nothing is stored beyond the in-memory ring.
    @objc optional func subscribeToDNS(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    @objc optional func unsubscribeFromDNS(withReply reply: @escaping @Sendable (Bool) -> Void)
    /// `TrafficGeoSummaryQuery` -> `TrafficGeoSummary`: connections and bytes per country or place over a window, for the world map.
    @objc optional func trafficGeoSummary(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)

    // Added 28 October 2026, optional for the same reason.

    /// `SubscriptionScheduleChange` -> `SubscriptionInfo`. Change how often the list is fetched (0: only when asked). A write, like
    /// `setSubscriptionActive`.
    @objc optional func setSubscriptionSchedule(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)

    // Added 30 October 2026 (the one history store), optional for the same reason.

    /// `TrafficDestinationsQuery` -> `[TrafficDestinationRow]`: which program talked to which server, kept for good. Authorized like
    /// `trafficConnections`.
    @objc optional func trafficDestinations(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `EraseHistoryRequest` -> `EraseHistoryResult`. Deletes the recorded history of every user and commits that before it replies.
    /// A write for writers only, like `updateSettings`.
    @objc optional func eraseHistory(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `TrafficStoreStatus`. Keeps the restored statistics after a rollback was detected; does nothing when none was. A writer's call.
    @objc optional func acceptStatisticsRollback(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `SubscriptionStoreStatus`. Whether the online list store had to be set aside.
    @objc optional func subscriptionStoreStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void)

    // Added 29 December 2026, optional for the same reason.

    /// `ExplainRequest` -> `ExplainReply`. Which rule decides about a program and a server now, and what would without it. A read.
    @objc optional func explain(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `TrafficNewActivityQuery` -> `TrafficNewActivity`. What the caller's programs did for the first time. A read.
    @objc optional func trafficNewActivity(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `[ProgramAccessEntry]`, latest first. What programs other than the app did or tried. For writers, and for the app only.
    @objc optional func programAccessLog(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `RuleProposal` -> `RuleProposalResult`. Suggests a rule for the caller's own user. It is off until the owner allows it in the app.
    @objc optional func proposeRule(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)

    // Added 30 December 2026, optional for the same reason.

    /// -> `RemovalNotice`. When macOS stops the service within the time the notice names, the service deletes its folder and its keys as it
    /// ends. Until then nothing changes, and `false` takes the word back. For writers, and for the app only.
    @objc optional func setErasesOnRemoval(_ erases: Bool, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `FocusChange` -> `FocusStatus`. What the caller's own user picked for the Focus that is on. One that is not newer than the last changes
    /// nothing. The profile also needs what `setActiveProfile` needs; without it only the rest is taken. For the app only.
    @objc optional func setFocus(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `FocusStatus` of the caller's own user.
    @objc optional func focusStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `[Prompt]`: the questions held during a Focus that nothing answers meanwhile, oldest first, and forgets them. Empty while the Focus
    /// still holds questions. Their connections were refused, so they are reviewed with a rule and never with `respond`.
    @objc optional func takeHeldQuestions(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `BlocklistEntriesRequest` -> `BlocklistEntriesPage`. The entries that `configuration(includeBlocklistRules: false)` leaves out, list by
    /// list and in pages, because a long list does not fit one reply. A read, like `configuration`.
    @objc optional func blocklistEntries(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)

    // Added 1 January 2027, optional for the same reason.

    /// `SeenProgramsQuery` -> `SeenProgramsReply`. How the caller's programs were recognised when they connected, for naming them in a rule.
    @objc optional func seenPrograms(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
}

/// How long the service remembers that its data is to go with it. 0 when it is not to.
public struct RemovalNotice: Codable, Equatable, Sendable {
    public var seconds: Double
    public init(seconds: Double) { self.seconds = seconds }
}

public struct AgentPrincipal: Codable, Equatable, Sendable {
    public let userID: UInt32
    public let sessionID: String
    /// Construct only from an authenticated platform connection, never a decoded caller claim.
    public init(userID: UInt32, sessionID: String) {
        self.userID = userID
        self.sessionID = sessionID
    }
}
public struct Prompt: Codable, Sendable {
    public let token: UUID
    public let flow: Flow
    public let principal: AgentPrincipal
    public let ruleID: String?
    public let hideFromMonitor: Bool
    public var policyEvidence: Decision? = nil
    /// True once the service has seen the connecting process end (decided from the flow's audit-token identity). Such a
    /// prompt can be cancelled. nil in prompts from older services.
    public var processEnded: Bool? = nil
    /// Set when the flow was sent to the alert because a stored code requirement is not satisfied (spec row 21). The alert
    /// then shows the code-signature issue sub-panel instead of the reply buttons. An allow reply is refused while it is set.
    public var identityChange: IdentityChange? = nil
    /// The socket owner's parent processes, nearest first (pid and kernel path, at most 8, ending at launchd when reached), gathered by the
    /// service from the kernel when the prompt was raised. nil when unavailable and in prompts from older services.
    public var ancestry: [ProcessAncestor]? = nil
    /// How many equal connection attempts of the process wait for this one answer. nil for a single one and from older services.
    public var attempts: Int? = nil
    public init(
        token: UUID, flow: Flow, principal: AgentPrincipal, ruleID: String?, hideFromMonitor: Bool, policyEvidence: Decision? = nil, processEnded: Bool? = nil,
        identityChange: IdentityChange? = nil, ancestry: [ProcessAncestor]? = nil
    ) {
        self.token = token
        self.flow = flow
        self.principal = principal
        self.ruleID = ruleID
        self.hideFromMonitor = hideFromMonitor
        self.policyEvidence = policyEvidence
        self.processEnded = processEnded
        self.identityChange = identityChange
        self.ancestry = ancestry
    }
}
public struct ServiceDecision: Codable, Sendable {
    public let flowID: String
    public let action: Action
    public let ruleID: String?
    public let reason: String
    public let hideFromMonitor: Bool
    public var policyEvidence: Decision? = nil
    public init(flowID: String, action: Action, ruleID: String?, reason: String, hideFromMonitor: Bool, policyEvidence: Decision? = nil) {
        self.flowID = flowID
        self.action = action
        self.ruleID = ruleID
        self.reason = reason
        self.hideFromMonitor = hideFromMonitor
        self.policyEvidence = policyEvidence
    }
}

extension AgentPrincipal: Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(userID)
        hasher.combine(sessionID)
    }
}

/// One parent process of a prompt's socket owner.
public struct ProcessAncestor: Codable, Equatable, Sendable {
    public var pid: Int32
    /// Executable path from the kernel (`proc_pidpath`); nil when the kernel would not say.
    public var path: String?
    public init(pid: Int32, path: String?) {
        self.pid = pid
        self.path = path
    }
}
