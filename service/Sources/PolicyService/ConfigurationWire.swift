import Foundation
import PolicyCore

// Wire types for the configuration, prompt-reply and monitor RPCs. Original design, not a vendor protocol.
// All payloads are JSON in `Data`. Configuration payloads use `ConfigurationWire` coders (ISO 8601 dates, sorted
// keys), the same date format as the encrypted store; a client must use the same coders for `Rule` and `Configuration`.

public enum ConfigurationWire {
    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
    /// Upper bound for one request payload (a change, a reply or a query).
    public static let maximumRequestBytes = 8 * 1024 * 1024
    public static let maximumSettingsBytes = 256 * 1024
    public static let maximumOperations = 10_000
}

/// Error strings carried in the `String?` slot of the new RPC replies. Stable codes, then a detail after the colon.
public enum ServiceReplyError: Error, Equatable, Sendable {
    case revisionConflict(current: UInt64)
    case invalid(String)
    case unauthorized
    case stopped
    case stalePrompt
    case storageFailure
    case unavailable
    case other(String)

    public init(wire: String) {
        let parts = wire.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        switch parts[0] {
        case "revision-conflict":
            // A conflict without a readable revision is not a conflict the client can act on: read it as an unknown error.
            guard parts.count > 1, let current = UInt64(parts[1]) else {
                self = .other(wire)
                return
            }
            self = .revisionConflict(current: current)
        case "invalid": self = .invalid(parts.count > 1 ? parts[1] : "")
        case "unauthorized": self = .unauthorized
        case "stopped": self = .stopped
        case "stale-prompt": self = .stalePrompt
        case "storage-failure": self = .storageFailure
        case "unavailable": self = .unavailable
        default: self = .other(wire)
        }
    }
    public var wire: String {
        switch self {
        case .revisionConflict(let current): "revision-conflict:\(current)"
        case .invalid(let message): "invalid:\(message)"
        case .unauthorized: "unauthorized"
        case .stopped: "stopped"
        case .stalePrompt: "stale-prompt"
        case .storageFailure: "storage-failure"
        case .unavailable: "unavailable"
        case .other(let message): message
        }
    }
    /// Maps any error thrown inside the service to a reply string. Unknown errors reveal nothing.
    public static func wire(for error: any Error) -> String {
        switch error {
        case let reply as ServiceReplyError: return reply.wire
        case let service as ServiceError:
            switch service {
            case .stopped: return ServiceReplyError.stopped.wire
            case .unauthorized, .flowIdentityConflict: return ServiceReplyError.unauthorized.wire
            case .stalePrompt: return ServiceReplyError.stalePrompt.wire
            case .invalidResponse: return ServiceReplyError.invalid("Invalid response").wire
            case .promptLimit: return ServiceReplyError.invalid("Prompt limit reached").wire
            case .revisionConflict(let current): return ServiceReplyError.revisionConflict(current: current).wire
            case .invalidConfiguration(let message): return ServiceReplyError.invalid(message).wire
            case .storageFailure: return ServiceReplyError.storageFailure.wire
            case .processStillRunning: return ServiceReplyError.invalid("process-running").wire
            case .identityChangePending: return ServiceReplyError.invalid("identity-change-pending").wire
            case .statisticsUnavailable(let rollback):
                return ServiceReplyError.invalid(rollback ? "statistics-rollback-detected" : "statistics-unavailable").wire
            }
        case let policy as PolicyError: return ServiceReplyError.invalid(policy.description).wire
        case is DecodingError: return ServiceReplyError.invalid("Malformed request").wire
        default: return ServiceReplyError.storageFailure.wire
        }
    }
}

// MARK: Prompt replies

/// An answer to a connection alert that may carry the rule the user chose. The service validates the rule with
/// `PolicyEngine`, fills lifetime tokens from the prompted flow, and stores it through the encrypted store.
public struct PromptReply: Codable, Sendable {
    public var token: UUID
    public var action: Action
    /// Optional. Its action must equal `action`. An empty `id` lets the service pick one. A `once` lifetime is
    /// treated as "this connection only": the reply is answered but nothing is stored.
    public var rule: Rule?
    /// Application change protection: remember the designated requirement of the connecting process (and its helper) when a rule
    /// is stored. nil means yes. Ignored when the service has no identity guard or the reply stores no rule.
    public var rememberIdentity: Bool? = nil
    public init(token: UUID, action: Action, rule: Rule? = nil, rememberIdentity: Bool? = nil) {
        self.token = token
        self.action = action
        self.rule = rule
        self.rememberIdentity = rememberIdentity
    }
}
public struct PromptReplyResult: Codable, Sendable {
    public var decision: ServiceDecision
    /// True when the rule is now part of the saved configuration.
    public var ruleStored: Bool
    public var ruleID: String?
    /// Configuration revision after the rule was stored.
    public var revision: UInt64?
    /// Why a supplied rule was not stored although the connection was answered (a storage failure). With `ruleStored` true: why the
    /// stored rule could not be applied at once (the service stopping). Nil otherwise.
    public var ruleError: String?
    /// Executable paths whose code requirement was stored with this reply (application change protection). nil from older services.
    public var codeRequirementsStored: [String]? = nil
}

// MARK: Configuration

public struct ConfigurationRevisions: Codable, Equatable, Sendable {
    public var revision: UInt64
    public var settingsRevision: UInt64
}

public struct ConfigurationSnapshot: Codable, Sendable {
    public var revision: UInt64
    public var settingsRevision: UInt64
    public var configuration: Configuration
    /// Profile applied to flows right now. Runtime state of the service, not part of `configuration`.
    public var activeProfileID: String?
    /// Mode in force: the active profile's mode, else `configuration.policy.mode`.
    public var effectiveMode: OperationMode
    /// Set when `includeBlocklistRules` was false: number of rules left out of each blocklist group.
    public var omittedRuleCounts: [String: Int]
}

public enum ConfigurationOperation: Codable, Sendable {
    case upsertRule(Rule)
    case deleteRule(id: String)
    case setRuleEnabled(id: String, enabled: Bool)
    case upsertGroup(RuleGroup)
    /// With `deleteRules` false, rules that still reference the group make the change invalid.
    case deleteGroup(id: String, deleteRules: Bool)
    case upsertProfile(Profile)
    /// Rules that still reference the profile make the change invalid.
    case deleteProfile(id: String)
    /// Sets `configuration.policy.mode`.
    case setOperationMode(OperationMode)
    /// Runtime switch; not saved. Needs an existing profile or nil.
    case setActiveProfile(String?)
    /// Replaces everything. Use the granular operations unless importing a whole file.
    case replaceConfiguration(Configuration)
}

public struct ConfigurationChange: Codable, Sendable {
    public var expectedRevision: UInt64
    public var operations: [ConfigurationOperation]
    public init(expectedRevision: UInt64, operations: [ConfigurationOperation]) {
        self.expectedRevision = expectedRevision
        self.operations = operations
    }
}
public struct ConfigurationChangeResult: Codable, Sendable {
    public var revision: UInt64
    public var activeProfileID: String?
    public var effectiveMode: OperationMode
    public var removedRuleIDs: [String]
}

// MARK: Settings (opaque to the service)

/// The app's own settings as a JSON object. The service stores it encrypted and versions it but never interprets it.
public struct SettingsSnapshot: Codable, Sendable {
    public var revision: UInt64
    public var data: Data
}
public struct SettingsChange: Codable, Sendable {
    public var expectedRevision: UInt64
    public var data: Data
    public init(expectedRevision: UInt64, data: Data) {
        self.expectedRevision = expectedRevision
        self.data = data
    }
}

// MARK: Monitor queries

public enum TrafficDimension: String, Codable, Sendable { case all, process, host, domain, rule, hidden }
public enum TrafficMetric: String, Codable, Sendable { case totalBytes, bytesIn, bytesOut, connections }

public struct TrafficTotals: Codable, Equatable, Sendable {
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    public var connections: UInt64
    public var allowed: UInt64
    public var denied: UInt64
}
public struct TrafficRank: Codable, Equatable, Sendable {
    public var name: String
    public var totals: TrafficTotals
}
public struct TrafficTopQuery: Codable, Sendable {
    /// process, host, domain or rule.
    public var dimension: TrafficDimension
    /// Last N seconds ending now (service clock); nil means all time. 1 ... 30 days.
    public var windowSeconds: Int64?
    public var metric: TrafficMetric
    public var limit: Int
    public init(dimension: TrafficDimension, windowSeconds: Int64? = 3600, metric: TrafficMetric = .totalBytes, limit: Int = 10) {
        self.dimension = dimension
        self.windowSeconds = windowSeconds
        self.metric = metric
        self.limit = limit
    }
}
public struct TrafficSeriesQuery: Codable, Sendable {
    public var dimension: TrafficDimension
    /// Ignored for `all` and `hidden`.
    public var name: String
    /// Unix seconds, inclusive. Interval must be at most 100,000 steps.
    public var from: Int64
    public var to: Int64
    public var step: Int64
    public init(dimension: TrafficDimension = .all, name: String = "", from: Int64, to: Int64, step: Int64) {
        self.dimension = dimension
        self.name = name
        self.from = from
        self.to = to
        self.step = step
    }
}
public struct TrafficSeriesPoint: Codable, Equatable, Sendable {
    public var start: Int64
    public var totals: TrafficTotals
}
public struct TrafficConnectionsQuery: Codable, Sendable {
    public enum Sort: String, Codable, Sendable { case lastSeenDescending, totalBytesDescending, firstSeenAscending }
    public var process: String?
    public var hostContains: String?
    public var domain: String?
    public var ruleID: String?
    public var outcome: String?  // "allowed" | "denied"
    public var activeOnly: Bool?
    public var seenSince: Int64?
    public var seenUntil: Int64?
    public var minTotalBytes: UInt64?
    public var sort: Sort
    public var limit: Int
    public var offset: Int
    /// "Show connections of other users". Honoured only for an administrator, and only while the setting "Hide my
    /// connections from other users" is off; otherwise the answer holds the caller's own connections. Default false.
    public var includeOtherUsers: Bool? = nil
    public init(sort: Sort = .lastSeenDescending, limit: Int = 200, offset: Int = 0) {
        self.sort = sort
        self.limit = limit
        self.offset = offset
    }
}
public struct TrafficConnectionRow: Codable, Equatable, Sendable {
    public var connectionID: String
    public var process: String
    public var host: String?
    public var domain: String?
    public var remoteAddress: String?
    public var remotePort: UInt16
    public var ruleID: String?
    public var outcome: String  // "allowed" | "denied" | "unknown"
    public var firstSeen: Int64
    public var lastSeen: Int64
    public var closedAt: Int64?
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    /// Whose connection this is. Set by the service on every row it returns.
    public var userID: UInt32? = nil
    /// Where the remote address is (added 27 October 2026). Set when the host has a geolocation database; local-network addresses
    /// carry `.localNetwork` even without one. Absent otherwise.
    public var location: TrafficLocation? = nil
    /// Helper executable path when a different process than `process` (the responsible app) opened the socket, for "App via helper" rows.
    /// Absent for direct connections and from older services.
    public var via: String? = nil
}
public struct TrafficOverview: Codable, Equatable, Sendable {
    public var all: TrafficTotals
    public var hidden: TrafficTotals
    public var activeConnections: Int
    public var watermark: Int64
}
public struct RuleUsageEntry: Codable, Equatable, Sendable {
    public var ruleID: String
    public var lastMatch: Int64
    public var matchCount: UInt64
}
public struct HideRequest: Codable, Sendable {
    public var flowIDs: [String]
    public init(flowIDs: [String]) { self.flowIDs = flowIDs }
}
public struct HideResult: Codable, Equatable, Sendable {
    public var hiddenInTraffic: Int
    public var hiddenInHistory: Int
}

// MARK: Re-encryption

/// `recryptConfiguration(payload:)`. `newKeyIdentifier` must already exist in the host's key provider.
public struct RecryptRequest: Codable, Sendable {
    public var expectedRevision: UInt64
    public var newKeyIdentifier: String
    public init(expectedRevision: UInt64, newKeyIdentifier: String) {
        self.expectedRevision = expectedRevision
        self.newKeyIdentifier = newKeyIdentifier
    }
}
public struct RecryptResult: Codable, Equatable, Sendable {
    public var keyIdentifier: String
    public var previousKeyIdentifier: String
    /// Configuration revision after the rewrite.
    public var revision: UInt64
    public var settingsRevision: UInt64
    /// Stores that were rewritten: configuration, settings, state, codeRequirements (those that exist).
    public var rewritten: [String]
}
