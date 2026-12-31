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
    /// A few of the names the last good parse left out because every site under them would be blocked (`co.uk`); how many lines did is
    /// `parseCounts["publicSuffixes"]`.
    public var publicSuffixExamples: [String]? = nil
    /// The rules of a rule group whose switch is the person's, where that cannot be told from the publisher's version kept as last good,
    /// because both stand the same way. nil when saved before this was noted, or never downloaded.
    public var switchedByUser: [String]? = nil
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
    /// The bookkeeping the list gets on commit. Its next due time is worked out again then, from the schedule the list has by that time.
    let state: SubscriptionState
    /// The rules to keep as the last good version on commit; nil for a 304, which keeps the one on disk.
    let lastGood: RuleList?
    /// The version on disk when a 304 found it in the old form, to be written again on commit: otherwise a list that never changes would be
    /// read the expensive way at every update.
    var oldFormCopy: RuleList? = nil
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
    case incompleteBody(received: Int, announced: Int)
    /// The new version has far fewer entries than the last good one.
    case muchSmaller(entries: Int, previous: Int)
    /// The caller cancelled the fetch. Not a list failure: no backoff, no state change.
    case cancelled

    /// Stored as the list's `lastError` and shown to the person, so each says in plain words what happened.
    public var errorDescription: String? {
        switch self {
        case .insecureURL(let u): return "The list address is not a usable https address: \(u)"
        case .redirectDowngrade(let u): return "Redirect refused, because it did not lead to a secure (https) address: \(u)"
        case .tooManyRedirects: return "The server sent too many redirects"
        case .bodyTooLarge(let l): return "The download exceeds \(l) bytes, the largest list that can be read"
        case .httpStatus(let s): return "The server answered with HTTP status \(s)\(Self.meaning(ofStatus: s))"
        case .timeout: return "The server did not answer in time"
        case .transport(let m): return Self.meaning(ofTransport: m)
        case .unexpectedContent(let m): return "Not a usable list: \(m)"
        case .unexpectedNotModified: return "The server said the list had not changed, although no earlier version was named"
        case .incompleteBody(let received, let announced): return "The download was cut off: \(received) of \(announced) bytes arrived"
        case .muchSmaller(let entries, let previous):
            return "The new version has only \(entries) entries, down from \(previous), so the old one was kept. Update Without Cache (--force) accepts it"
        case .cancelled: return "Cancelled"
        }
    }

    private static func meaning(ofStatus status: Int) -> String {
        switch status {
        case 401, 403: " (access refused)"
        case 404, 410: " (there is no list at this address)"
        case 429: " (the server is asked too often)"
        case 500...599: " (the server has a problem)"
        default: ""
        }
    }

    /// The transport reports the system's error number only (`URLError -1009`); the common ones are put into words.
    private static func meaning(ofTransport detail: String) -> String {
        let words =
            switch detail {
            case "URLError -1009": "This Mac was not connected to the internet"
            case "URLError -1003", "URLError -1006": "The server's name could not be found"
            case "URLError -1004": "No connection to the server could be made"
            case "URLError -1005": "The connection broke before the whole answer arrived"
            case "URLError -1200", "URLError -1201", "URLError -1202", "URLError -1203", "URLError -1204":
                "No secure connection to the server could be made"
            default: "The server could not be reached"
            }
        return "\(words) (\(detail))"
    }
}
