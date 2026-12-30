import Foundation
import PolicyCore

// Wire types for prompt cancellation, subscription management and filter verification. Original design.

// MARK: Prompt cancellation

/// `cancelPrompt(payload:)`. The prompt's process must already have ended (the service decides that itself).
public struct PromptCancelRequest: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    public var token: UUID
    /// Also cancel the user's other waiting prompts of the same executable whose process has ended too
    /// (the alert's "Cancel All" button). Prompts of processes that still run are never touched.
    public var includeOtherTerminatedOfSameExecutable: Bool
    public init(token: UUID, includeOtherTerminatedOfSameExecutable: Bool = false) {
        self.token = token
        self.includeOtherTerminatedOfSameExecutable = includeOtherTerminatedOfSameExecutable
    }
}
public struct PromptCancelResult: Codable, Equatable, Sendable {
    /// Tokens of the prompts that were cancelled, sorted. Their flows were finished with a deny, source `cancelled`.
    public var cancelled: [UUID]
    public init(cancelled: [UUID]) {
        self.cancelled = cancelled
    }
}

// MARK: Subscriptions

public enum SubscriptionKindWire: String, Codable, Sendable { case blocklist, ruleGroup }
public enum SubscriptionPhaseWire: String, Codable, Sendable { case neverUpdated, upToDate, failing, disabled }

/// What a person configures. Mirrors the subscriptions package without making the service depend on it.
public struct SubscriptionDescriptor: Codable, Equatable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    public var id: String
    public var url: String
    public var kind: SubscriptionKindWire
    /// The rule group that holds the subscription's rules. Created when missing.
    public var groupID: String
    /// Seconds between automatic updates, at least 3600, or 0: updated only on request after the first download.
    public var updateIntervalSeconds: Double
    /// New allow rules arrive disabled so a person can review them.
    public var disableNewAllowRules: Bool
    public var active: Bool
    public init(
        id: String, url: String, kind: SubscriptionKindWire, groupID: String, updateIntervalSeconds: Double = 0, disableNewAllowRules: Bool = true,
        active: Bool = true
    ) {
        self.id = id
        self.url = url
        self.kind = kind
        self.groupID = groupID
        self.updateIntervalSeconds = updateIntervalSeconds
        self.disableNewAllowRules = disableNewAllowRules
        self.active = active
    }
}
/// A subscription and how its last updates went.
public struct SubscriptionStoreStatus: Codable, Equatable, Sendable {
    /// The file name the online list store was set aside under because it could not be read, until a list is added again.
    public var unreadableCopy: String?
    public init(unreadableCopy: String? = nil) { self.unreadableCopy = unreadableCopy }
}

public struct SubscriptionInfo: Codable, Equatable, Sendable {
    public var descriptor: SubscriptionDescriptor
    public var phase: SubscriptionPhaseWire
    public var lastSuccess: Date?
    public var lastError: String?
    public var lastAttempt: Date?
    public var ruleCount: Int
    public var rejectedLineCount: Int
    public var nextDue: Date?
    public var consecutiveFailures: Int
    /// Format-specific counts of the last good parse (Adblock: cosmetic rules ignored, unsupported rules, exceptions;
    /// address lists: IPv4 and IPv6 entries). nil for plain domain lists and rule groups.
    public var parseCounts: [String: Int]?
    /// A few of the names left out because every site under them would be blocked (`co.uk`). `parseCounts["publicSuffixes"]` has their number.
    public var publicSuffixExamples: [String]?
    public init(
        descriptor: SubscriptionDescriptor, phase: SubscriptionPhaseWire, lastSuccess: Date? = nil, lastError: String? = nil, lastAttempt: Date? = nil,
        ruleCount: Int = 0, rejectedLineCount: Int = 0, nextDue: Date? = nil, consecutiveFailures: Int = 0, parseCounts: [String: Int]? = nil,
        publicSuffixExamples: [String]? = nil
    ) {
        self.descriptor = descriptor
        self.phase = phase
        self.lastSuccess = lastSuccess
        self.lastError = lastError
        self.lastAttempt = lastAttempt
        self.ruleCount = ruleCount
        self.rejectedLineCount = rejectedLineCount
        self.nextDue = nextDue
        self.consecutiveFailures = consecutiveFailures
        self.parseCounts = parseCounts
        self.publicSuffixExamples = publicSuffixExamples
    }
}
public struct SubscriptionRemoval: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    public var id: String
    /// Also delete the group and its rules from the configuration. Without it the rules stay as ordinary rules.
    public var deleteRules: Bool
    public init(id: String, deleteRules: Bool = false) {
        self.id = id
        self.deleteRules = deleteRules
    }
}
public struct SubscriptionActivation: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    public var id: String
    public var active: Bool
    public init(id: String, active: Bool) {
        self.id = id
        self.active = active
    }
}
/// A new update schedule for one online list: seconds between automatic updates (at least 3600), or 0 for "only when asked".
public struct SubscriptionScheduleChange: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    public var id: String
    public var updateIntervalSeconds: Double
    public init(id: String, updateIntervalSeconds: Double) {
        self.id = id
        self.updateIntervalSeconds = updateIntervalSeconds
    }
}
public struct SubscriptionUpdateRequest: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    public var id: String
    /// Ignore the schedule and send no cache validators ("update without cache"). Without it the update is only run when due.
    public var force: Bool
    public init(id: String, force: Bool = true) {
        self.id = id
        self.force = force
    }
}
public enum SubscriptionUpdateOutcome: WireVocabulary {
    case updated, notModified, failed, skipped
    case unknown(String)
    public static let known: [SubscriptionUpdateOutcome] = [.updated, .notModified, .failed, .skipped]
    public var rawValue: String {
        switch self {
        case .updated: "updated"
        case .notModified: "notModified"
        case .failed: "failed"
        case .skipped: "skipped"
        case .unknown(let text): text
        }
    }
}
public struct SubscriptionUpdateResult: Codable, Equatable, Sendable {
    public var info: SubscriptionInfo
    public var outcome: SubscriptionUpdateOutcome
    public var detail: String?
    /// The group's rules were written to the live configuration.
    public var applied: Bool
    public var revision: UInt64?
    public var applyError: String?
    public init(
        info: SubscriptionInfo, outcome: SubscriptionUpdateOutcome, detail: String? = nil, applied: Bool, revision: UInt64? = nil, applyError: String? = nil
    ) {
        self.info = info
        self.outcome = outcome
        self.detail = detail
        self.applied = applied
        self.revision = revision
        self.applyError = applyError
    }
}

// MARK: Filter verification

public enum FilterMismatchKind: String, Codable, Sendable {
    /// The provider reported an allow although the service had not allowed the flow. The report was refused.
    case allowedWithoutAllowDecision
    /// The provider reported a deny for a flow the service had allowed. Accepted (a provider may fall back to deny), flagged.
    case deniedAllowedFlow
    /// A report named a flow this provider connection never had admitted. Refused.
    case unknownFlow
}
public struct FilterMismatch: Codable, Equatable, Sendable {
    public var flowID: String
    public var kind: FilterMismatchKind
    /// What the service decided, if it had decided.
    public var decided: Action?
    public var reported: Action
    public var at: Date
    public init(flowID: String, kind: FilterMismatchKind, decided: Action? = nil, reported: Action, at: Date) {
        self.flowID = flowID
        self.kind = kind
        self.decided = decided
        self.reported = reported
        self.at = at
    }
}
public struct FilterVerificationStatus: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var reportsChecked: UInt64
    public var mismatchCount: UInt64
    /// The latest mismatches, newest last, at most 20.
    public var recent: [FilterMismatch]
    /// What the filter reported about flows without a policy decision since the service started (`ProviderRPC.filterAvailability`),
    /// kept whether checking is on or off. nil until the filter first reported (added 29 October 2026; older services leave it out).
    public var availability: FilterAvailabilityTotals?
    /// Whether the network filter and the DNS proxy are connected to the service now. nil from a service that does not report it.
    public var filterConnected: Bool?
    public var dnsProxyConnected: Bool?
    /// The fingerprint of the settings the connected DNS proxy runs with, as it reported them. nil while none is connected or none was reported.
    public var dnsProxySettingsFingerprint: String?
    public init(
        enabled: Bool, reportsChecked: UInt64, mismatchCount: UInt64, recent: [FilterMismatch], availability: FilterAvailabilityTotals? = nil,
        filterConnected: Bool? = nil, dnsProxyConnected: Bool? = nil, dnsProxySettingsFingerprint: String? = nil
    ) {
        self.enabled = enabled
        self.reportsChecked = reportsChecked
        self.mismatchCount = mismatchCount
        self.recent = recent
        self.availability = availability
        self.filterConnected = filterConnected
        self.dnsProxyConnected = dnsProxyConnected
        self.dnsProxySettingsFingerprint = dnsProxySettingsFingerprint
    }
}

/// The sum of the filter's `FilterAvailabilityReport`s since the service started, with the fail mode the service last told it.
public struct FilterAvailabilityTotals: Codable, Equatable, Sendable {
    public var failMode: FilterFailMode
    public var withoutDecision: UInt64
    /// Flows that met a full table in the filter (overload).
    public var overloaded: UInt64
    public var denied: UInt64
    public var lastReportAt: Date?
    /// True while the filter's saved state is damaged and the owner has not answered the launch question (F-02).
    public var savedStatePending: Bool?
    public init(failMode: FilterFailMode, withoutDecision: UInt64 = 0, overloaded: UInt64 = 0, denied: UInt64 = 0, lastReportAt: Date? = nil) {
        self.failMode = failMode
        self.withoutDecision = withoutDecision
        self.overloaded = overloaded
        self.denied = denied
        self.lastReportAt = lastReportAt
    }
}
