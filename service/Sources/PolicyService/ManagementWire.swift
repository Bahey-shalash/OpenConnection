import Foundation
import PolicyCore

// Wire types and seams for prompt cancellation, subscription management and filter verification. Original design.

// MARK: Prompt cancellation

/// `cancelPrompt(payload:)`. The prompt's process must already have ended (the service decides that itself).
public struct PromptCancelRequest: Codable, Sendable {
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
}

// MARK: Subscriptions

public enum SubscriptionKindWire: String, Codable, Sendable { case blocklist, ruleGroup }
public enum SubscriptionPhaseWire: String, Codable, Sendable { case neverUpdated, upToDate, failing, disabled }

/// What a person configures. Mirrors the subscriptions package without making the service depend on it.
public struct SubscriptionDescriptor: Codable, Equatable, Sendable {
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
    public init(
        descriptor: SubscriptionDescriptor, phase: SubscriptionPhaseWire, lastSuccess: Date? = nil, lastError: String? = nil, lastAttempt: Date? = nil,
        ruleCount: Int = 0, rejectedLineCount: Int = 0, nextDue: Date? = nil, consecutiveFailures: Int = 0, parseCounts: [String: Int]? = nil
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
    }
}
public struct SubscriptionRemoval: Codable, Sendable {
    public var id: String
    /// Also delete the group and its rules from the configuration. Without it the rules stay as ordinary rules.
    public var deleteRules: Bool
    public init(id: String, deleteRules: Bool = false) {
        self.id = id
        self.deleteRules = deleteRules
    }
}
public struct SubscriptionActivation: Codable, Sendable {
    public var id: String
    public var active: Bool
    public init(id: String, active: Bool) {
        self.id = id
        self.active = active
    }
}
/// A new update schedule for one online list: seconds between automatic updates (at least 3600), or 0 for "only when asked".
public struct SubscriptionScheduleChange: Codable, Sendable {
    public var id: String
    public var updateIntervalSeconds: Double
    public init(id: String, updateIntervalSeconds: Double) {
        self.id = id
        self.updateIntervalSeconds = updateIntervalSeconds
    }
}
public struct SubscriptionUpdateRequest: Codable, Sendable {
    public var id: String
    /// Ignore the schedule and send no cache validators ("update without cache"). Without it the update is only run when due.
    public var force: Bool
    public init(id: String, force: Bool = true) {
        self.id = id
        self.force = force
    }
}
public struct SubscriptionUpdateResult: Codable, Equatable, Sendable {
    public var info: SubscriptionInfo
    /// "updated", "notModified", "failed" or "skipped".
    public var outcome: String
    public var detail: String?
    /// The group's rules were written to the live configuration.
    public var applied: Bool
    public var revision: UInt64?
    public var applyError: String?
    public init(info: SubscriptionInfo, outcome: String, detail: String? = nil, applied: Bool, revision: UInt64? = nil, applyError: String? = nil) {
        self.info = info
        self.outcome = outcome
        self.detail = detail
        self.applied = applied
        self.revision = revision
        self.applyError = applyError
    }
}

/// Implemented by the host (the daemon wraps `SubscriptionUpdater` and its scheduler). Errors are
/// `ServiceReplyError` or `PolicyError` (invalid input).
public protocol SubscriptionManaging: Sendable {
    func list() async throws -> [SubscriptionInfo]
    func add(_ descriptor: SubscriptionDescriptor) async throws -> SubscriptionInfo
    func remove(id: String, deleteRules: Bool) async throws
    func setActive(id: String, active: Bool) async throws -> SubscriptionInfo
    func setInterval(id: String, seconds: Double) async throws -> SubscriptionInfo
    func update(id: String, force: Bool) async throws -> SubscriptionUpdateResult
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
}
public struct FilterVerificationStatus: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var reportsChecked: UInt64
    public var mismatchCount: UInt64
    /// The latest mismatches, newest last, at most 20.
    public var recent: [FilterMismatch]
}

/// Cross-checks provider reports against the service's own decisions when the setting is on. It only observes: the
/// refusals that already existed stay, the verifier never turns a refused report into an accepted one.
public final class FilterVerifier: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    private var checked: UInt64 = 0
    private var mismatches: UInt64 = 0
    private var recent: [FilterMismatch] = []
    private var changes: ServiceChangeHub?
    /// One flag per flow and kind, so a provider that repeats a report does not inflate the count.
    private var flagged = Set<String>()
    public init(changes: ServiceChangeHub? = nil) { self.changes = changes }
    public func setChangeHub(_ hub: ServiceChangeHub?) {
        lock.lock()
        changes = hub
        lock.unlock()
    }
    public func setEnabled(_ value: Bool) {
        lock.lock()
        enabled = value
        lock.unlock()
    }
    public var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return enabled
    }
    public var mismatchCount: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return mismatches
    }
    public func status() -> FilterVerificationStatus {
        lock.lock()
        defer { lock.unlock() }
        return FilterVerificationStatus(enabled: enabled, reportsChecked: checked, mismatchCount: mismatches, recent: recent)
    }
    /// One provider report: what the service had decided (nil while pending or unknown) against what was reported.
    func check(flowID: String, admitted: Bool, decided: Action?, reported: Action, at: Date) {
        lock.lock()
        guard enabled else {
            lock.unlock()
            return
        }
        checked += 1
        let kind: FilterMismatchKind?
        if !admitted {
            kind = .unknownFlow
        } else if reported == .allow, decided != .allow {
            kind = .allowedWithoutAllowDecision
        } else if reported == .deny, decided == .allow {
            kind = .deniedAllowedFlow
        } else {
            kind = nil
        }
        var hub: ServiceChangeHub?
        if let kind, flagged.insert(flowID + "|" + kind.rawValue).inserted {
            if flagged.count > 20_000 {
                flagged.removeAll()
                flagged.insert(flowID + "|" + kind.rawValue)
            }
            mismatches += 1
            recent.append(FilterMismatch(flowID: flowID, kind: kind, decided: decided, reported: reported, at: at))
            if recent.count > 20 { recent.removeFirst(recent.count - 20) }
            hub = changes
        }
        lock.unlock()
        if hub != nil, let kind { Log.error(.filter, "Filter verification mismatch: \(kind.rawValue)") }
        hub?.publish(.filterVerification)
    }
}
