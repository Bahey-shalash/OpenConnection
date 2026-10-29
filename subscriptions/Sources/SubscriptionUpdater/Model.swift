import Foundation
import PolicyCore

public enum SubscriptionKind: String, Codable, Sendable {
    /// Domain/hosts lists, or a deny-only .lsrules file.
    case blocklist
    /// A remote rule group: a .lsrules JSON document.
    case ruleGroup
}

/// User-visible configuration of one subscription (our design; vendor field names are not claimed).
public struct SubscriptionConfig: Codable, Sendable, Equatable {
    public var id: String
    public var url: String
    public var kind: SubscriptionKind
    public var groupID: String
    /// Seconds between automatic updates, or `manualInterval`: downloaded once when added, then only when asked.
    public var updateInterval: TimeInterval
    public var strategy: RuleImportStrategy
    /// Newly appearing allow rules are imported disabled so a person can review them. Deny rules are untouched.
    public var disableNewAllowRules: Bool
    public var active: Bool

    public static let minimumInterval: TimeInterval = 3600
    /// No automatic updates: the list is fetched when added (retried until that works) and afterwards only on request.
    public static let manualInterval: TimeInterval = 0
    public var updatesAutomatically: Bool { updateInterval != Self.manualInterval }

    public init(
        id: String, url: String, kind: SubscriptionKind, groupID: String, updateInterval: TimeInterval = manualInterval,
        strategy: RuleImportStrategy = .replaceGroup, disableNewAllowRules: Bool = true, active: Bool = true
    ) {
        self.id = id
        self.url = url
        self.kind = kind
        self.groupID = groupID
        self.updateInterval = updateInterval
        self.strategy = strategy
        self.disableNewAllowRules = disableNewAllowRules
        self.active = active
    }

    public func validate() throws {
        guard !id.isEmpty, !groupID.isEmpty else { throw PolicyError.invalid("An online list requires an id and a group id") }
        _ = try BlocklistParser.validateSubscriptionURL(url)
        guard !updatesAutomatically || (updateInterval.isFinite && updateInterval >= Self.minimumInterval) else {
            throw PolicyError.invalid("Update interval must be at least one hour, or manual")
        }
    }
}

/// Mutable bookkeeping persisted per subscription.
public struct SubscriptionState: Codable, Sendable, Equatable {
    public var etag: String?
    public var lastModified: String?
    public var lastAttempt: Date?
    public var lastSuccess: Date?
    public var lastError: String?
    public var consecutiveFailures: Int = 0
    public var ruleCount: Int = 0
    public var rejectedLineCount: Int = 0
    /// Format-specific counts of the last good parse (Adblock: cosmetic rules ignored, unsupported rules, exceptions;
    /// address lists: IPv4/IPv6 entries). nil for plain domain lists and `.lsrules`.
    public var parseCounts: [String: Int]? = nil
    public var nextDue: Date?
    public init() {}
}

public struct SubscriptionRecord: Codable, Sendable, Equatable {
    public var config: SubscriptionConfig
    public var state: SubscriptionState
}

public enum SubscriptionPhase: String, Codable, Sendable { case neverUpdated, upToDate, failing, disabled }

public struct SubscriptionStatus: Codable, Sendable, Equatable {
    public var id: String
    public var phase: SubscriptionPhase
    public var lastSuccess: Date?
    public var lastError: String?
    public var lastAttempt: Date?
    public var ruleCount: Int
    public var nextDue: Date?
    public var consecutiveFailures: Int
}

public enum UpdateOutcome: Sendable, Equatable {
    case updated(ruleCount: Int)
    case notModified
    case failed(String)
    case skipped
}

/// A new version of one list that has been fetched and merged into a policy but not yet recorded as live. The updater hands it out with
/// the result and records it when the caller commits it, after the caller has stored the policy (SRP-SUB-03).
public struct PendingUpdate: Sendable {
    let id: String
    /// The bookkeeping the list gets on commit.
    let state: SubscriptionState
    /// The rules to keep as the last good version on commit; nil for a 304, which keeps the one on disk.
    let lastGood: [Rule]?
}

public struct UpdateResult: Sendable {
    public var policy: Policy
    public var status: SubscriptionStatus
    public var outcome: UpdateOutcome
    /// What to commit once `policy` is stored. Nil when the attempt changed nothing that a commit would record (skipped, failed).
    public var pending: PendingUpdate?

    public init(policy: Policy, status: SubscriptionStatus, outcome: UpdateOutcome, pending: PendingUpdate? = nil) {
        self.policy = policy
        self.status = status
        self.outcome = outcome
        self.pending = pending
    }
}

public enum FetchError: Error, Equatable, LocalizedError, Sendable {
    case insecureURL(String)
    case redirectDowngrade(String)
    case tooManyRedirects
    case bodyTooLarge(limit: Int)
    case httpStatus(Int)
    case timeout
    case transport(String)
    case unexpectedContent(String)
    case unexpectedNotModified
    /// The caller cancelled the fetch. Not a list failure: no backoff, no state change.
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .insecureURL(let u): return "Not an acceptable HTTPS URL: \(u)"
        case .redirectDowngrade(let u): return "Redirect to non-HTTPS or unacceptable URL refused: \(u)"
        case .tooManyRedirects: return "Too many redirects"
        case .bodyTooLarge(let l): return "Response body exceeds \(l) bytes"
        case .httpStatus(let s): return "HTTP status \(s)"
        case .timeout: return "Request timed out"
        case .transport(let m): return "Transport error: \(m)"
        case .unexpectedContent(let m): return "Unexpected content: \(m)"
        case .unexpectedNotModified: return "304 received without a conditional request"
        case .cancelled: return "Cancelled"
        }
    }
}
