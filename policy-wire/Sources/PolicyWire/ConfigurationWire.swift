import Foundation
import PolicyCore

// Wire types for the configuration, prompt-reply and monitor RPCs. Original design, not a vendor protocol.
// All payloads are JSON in `Data`, built with `WireCoding` (ISO 8601 dates, sorted keys), the same date format as the
// encrypted store; a client must use the same coders for `Rule` and `Configuration`.

public enum ConfigurationWire {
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
    /// The typed refusal behind an `invalid:` code, when it is one (CC-MDL-05). Clients switch on this instead of searching the text.
    public var failure: ServiceFailure? {
        guard case .invalid(let code) = self else { return nil }
        return ServiceFailure(rawValue: code)
    }
    /// The reply for a typed refusal: `invalid:<code>` on the wire.
    public static func refused(_ failure: ServiceFailure) -> ServiceReplyError { .invalid(failure.rawValue) }
}

/// Refusals the service sends as `invalid:<code>` whose meaning a client acts on. The codes are fixed; the message a person
/// sees is the client's.
public enum ServiceFailure: String, CaseIterable, Sendable {
    /// `cancelPrompt`: the prompt's process still runs, so its attempt cannot be cancelled.
    case processRunning = "process-running"
    /// An allow answer to a prompt whose program changed, before the change was resolved.
    case identityChangePending = "identity-change-pending"
    /// The traffic statistics store is older than the service recorded; queries are refused until the rollback is accepted.
    case statisticsRollbackDetected = "statistics-rollback-detected"
    /// The traffic statistics store could not be opened.
    case statisticsUnavailable = "statistics-unavailable"
    /// Either statistics refusal.
    public var isStatistics: Bool { self == .statisticsRollbackDetected || self == .statisticsUnavailable }
}

// MARK: Prompt replies

/// An answer to a connection alert that may carry the rule the user chose. The service validates the rule with
/// `PolicyEngine`, fills lifetime tokens from the prompted flow, and stores it through the encrypted store.
public struct PromptReply: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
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
    public init(
        decision: ServiceDecision, ruleStored: Bool, ruleID: String? = nil, revision: UInt64? = nil, ruleError: String? = nil,
        codeRequirementsStored: [String]? = nil
    ) {
        self.decision = decision
        self.ruleStored = ruleStored
        self.ruleID = ruleID
        self.revision = revision
        self.ruleError = ruleError
        self.codeRequirementsStored = codeRequirementsStored
    }
}

// MARK: Configuration

public struct ConfigurationRevisions: Codable, Equatable, Sendable {
    public var revision: UInt64
    public var settingsRevision: UInt64
    /// What the service had to make good when it started, until it starts again; nil when nothing was damaged. An emptied list is named only
    /// while it is still empty.
    public var repairs: StorageRepairs?
    public init(revision: UInt64, settingsRevision: UInt64, repairs: StorageRepairs? = nil) {
        self.revision = revision
        self.settingsRevision = settingsRevision
        self.repairs = repairs
    }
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
    /// The blocklists the service left out of memory (`StorageRepairs.pausedLists`): `configuration` has their groups without an entry, whatever was
    /// asked for. nil when there are none, as from a service of an earlier version.
    public var pausedLists: [String]?
    public init(
        revision: UInt64, settingsRevision: UInt64, configuration: Configuration, activeProfileID: String? = nil, effectiveMode: OperationMode,
        omittedRuleCounts: [String: Int], pausedLists: [String]? = nil
    ) {
        self.revision = revision
        self.settingsRevision = settingsRevision
        self.configuration = configuration
        self.activeProfileID = activeProfileID
        self.effectiveMode = effectiveMode
        self.omittedRuleCounts = omittedRuleCounts
        self.pausedLists = pausedLists
    }
}

public enum ConfigurationOperation: Codable, Sendable {
    case upsertRule(Rule)
    case deleteRule(id: String)
    case setRuleEnabled(id: String, enabled: Bool)
    case upsertGroup(RuleGroup)
    /// With `deleteRules` false, rules that still reference the group make the change invalid.
    case deleteGroup(id: String, deleteRules: Bool)
    /// Stores a blocklist group and makes `names` its entries, each with all below it. An entry the user switched off stays off. One
    /// operation with the bare names, so a long list is one change that happens as a whole or not at all.
    case replaceNameList(group: RuleGroup, names: [String])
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
    @RequestVersion public var version = WireVersion.agent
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
    /// The IDs of the rules the change removed, at most `maximumRemovedIDs`: a client that wants to know about all of a long list reads again.
    public var removedRuleIDs: [String]
    public static let maximumRemovedIDs = 10_000
    public init(revision: UInt64, activeProfileID: String? = nil, effectiveMode: OperationMode, removedRuleIDs: [String]) {
        self.revision = revision
        self.activeProfileID = activeProfileID
        self.effectiveMode = effectiveMode
        self.removedRuleIDs = removedRuleIDs
    }
}

// MARK: Settings (opaque to the service)

/// The app's own settings as a JSON object. The service stores it encrypted and versions it but never interprets it.
public struct SettingsSnapshot: Codable, Sendable {
    public var revision: UInt64
    public var data: Data
    /// Whether the caller is a configuration writer, as the service decided when it accepted the connection (`ServiceAuthorization`,
    /// `.writer`). Nil from a service that does not report it; the key is left out then.
    public var callerIsWriter: Bool?
    public init(revision: UInt64, data: Data, callerIsWriter: Bool? = nil) {
        self.revision = revision
        self.data = data
        self.callerIsWriter = callerIsWriter
    }
}
public struct SettingsChange: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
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
    public init(bytesIn: UInt64, bytesOut: UInt64, connections: UInt64, allowed: UInt64, denied: UInt64) {
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.connections = connections
        self.allowed = allowed
        self.denied = denied
    }
}
public struct TrafficRank: Codable, Equatable, Sendable {
    public var name: String
    public var totals: TrafficTotals
    public init(name: String, totals: TrafficTotals) {
        self.name = name
        self.totals = totals
    }
}
public struct TrafficTopQuery: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    /// process, host, domain or rule.
    public var dimension: TrafficDimension
    /// Last N seconds ending now (service clock); nil means all time. 1 second ... `TrafficWindow.maximumSeconds` (1,000 years).
    public var windowSeconds: Int64?
    public var metric: TrafficMetric
    public var limit: Int
    /// The same view as `TrafficConnectionsQuery.includeOtherUsers`, under the same conditions. Default false.
    public var includeOtherUsers: Bool? = nil
    public init(dimension: TrafficDimension, windowSeconds: Int64? = 3600, metric: TrafficMetric = .totalBytes, limit: Int = 10) {
        self.dimension = dimension
        self.windowSeconds = windowSeconds
        self.metric = metric
        self.limit = limit
    }
}
public struct TrafficSeriesQuery: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    public var dimension: TrafficDimension
    /// Ignored for `all` and `hidden`.
    public var name: String
    /// Unix seconds, inclusive. Interval must be at most 100,000 steps.
    public var from: Int64
    public var to: Int64
    public var step: Int64
    /// The same view as `TrafficConnectionsQuery.includeOtherUsers`, under the same conditions. Default false.
    public var includeOtherUsers: Bool? = nil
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
    public init(start: Int64, totals: TrafficTotals) {
        self.start = start
        self.totals = totals
    }
}
public struct TrafficConnectionsQuery: Codable, Sendable {
    public enum Sort: String, Codable, Sendable { case lastSeenDescending, totalBytesDescending, firstSeenAscending }
    @RequestVersion public var version = WireVersion.agent
    public var process: String?
    public var hostContains: String?
    public var domain: String?
    public var ruleID: String?
    /// `allowed` or `denied`; another value is refused.
    public var outcome: TrafficOutcome?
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
    /// Part of the program, the helper, the site or the address, in upper or lower case. What a person types into a search.
    public var text: String? = nil
    /// Only connections that came in, or only those that went out.
    public var direction: HistoryDirection? = nil
    public init(sort: Sort = .lastSeenDescending, limit: Int = 200, offset: Int = 0) {
        self.sort = sort
        self.limit = limit
        self.offset = offset
    }
}
/// The verdict of a connection in the statistics.
public enum TrafficOutcome: WireVocabulary {
    case allowed, denied
    /// A row whose verdict the statistics did not record (wire text `unknown`).
    case unrecorded
    case unknown(String)
    public static let known: [TrafficOutcome] = [.allowed, .denied, .unrecorded]
    public var rawValue: String {
        switch self {
        case .allowed: "allowed"
        case .denied: "denied"
        case .unrecorded: "unknown"
        case .unknown(let text): text
        }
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
    public var outcome: TrafficOutcome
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
    /// Whether the connection came in or went out, and its protocol (added 30 December 2026). For one that came in, `remotePort` is the
    /// port of this Mac. Absent when the store does not know, and from older services.
    public var direction: HistoryDirection? = nil
    public var transport: HistoryTransport? = nil
    /// The name the program gave for a connection that has none of its own (added 1 January 2027). No lookup confirms it and a program can
    /// claim any name: it is shown as its claim, and nothing decides or counts by it.
    public var reportedHost: String? = nil
    public init(
        connectionID: String, process: String, host: String? = nil, domain: String? = nil, remoteAddress: String? = nil, remotePort: UInt16,
        ruleID: String? = nil, outcome: TrafficOutcome, firstSeen: Int64, lastSeen: Int64, closedAt: Int64? = nil, bytesIn: UInt64, bytesOut: UInt64,
        userID: UInt32? = nil, location: TrafficLocation? = nil, via: String? = nil, direction: HistoryDirection? = nil, transport: HistoryTransport? = nil
    ) {
        self.connectionID = connectionID
        self.process = process
        self.host = host
        self.domain = domain
        self.remoteAddress = remoteAddress
        self.remotePort = remotePort
        self.ruleID = ruleID
        self.outcome = outcome
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.closedAt = closedAt
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.userID = userID
        self.location = location
        self.via = via
        self.direction = direction
        self.transport = transport
    }
}
public struct TrafficOverview: Codable, Equatable, Sendable {
    public var all: TrafficTotals
    public var hidden: TrafficTotals
    public var activeConnections: Int
    public var watermark: Int64
    /// The revision of `SeenProgramsReply`, so that it is asked for only when it changed. nil from a service that has no such call.
    public var seenPrograms: UUID?
    public init(all: TrafficTotals, hidden: TrafficTotals, activeConnections: Int, watermark: Int64, seenPrograms: UUID? = nil) {
        self.all = all
        self.hidden = hidden
        self.activeConnections = activeConnections
        self.watermark = watermark
        self.seenPrograms = seenPrograms
    }
}
public struct RuleUsageEntry: Codable, Equatable, Sendable {
    public var ruleID: String
    public var lastMatch: Int64
    public var matchCount: UInt64
    public init(ruleID: String, lastMatch: Int64, matchCount: UInt64) {
        self.ruleID = ruleID
        self.lastMatch = lastMatch
        self.matchCount = matchCount
    }
}
public struct HideRequest: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    public var flowIDs: [String]
    public init(flowIDs: [String]) { self.flowIDs = flowIDs }
    /// Whether `id` can name a row of the connection list: a flow's canonical UUID, or `lookup-<UUID>-<number>`, a blocked lookup.
    public static func isRowID(_ id: String) -> Bool {
        let prefix = "lookup-"
        guard id.hasPrefix(prefix) else { return UUID(uuidString: id)?.uuidString == id }
        let rest = id.dropFirst(prefix.count)
        let run = String(rest.prefix(36))
        guard UUID(uuidString: run)?.uuidString == run, let number = UInt64(rest.dropFirst(37)) else { return false }
        return id == "lookup-\(run)-\(number)"
    }
}
public struct HideResult: Codable, Equatable, Sendable {
    public var hiddenInTraffic: Int
    public var hiddenInHistory: Int
    public init(hiddenInTraffic: Int, hiddenInHistory: Int) {
        self.hiddenInTraffic = hiddenInTraffic
        self.hiddenInHistory = hiddenInHistory
    }
}

// MARK: Re-encryption

/// `recryptConfiguration(payload:)`. `newKeyIdentifier` must already exist in the host's key provider.
public struct RecryptRequest: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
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
    public init(keyIdentifier: String, previousKeyIdentifier: String, revision: UInt64, settingsRevision: UInt64, rewritten: [String]) {
        self.keyIdentifier = keyIdentifier
        self.previousKeyIdentifier = previousKeyIdentifier
        self.revision = revision
        self.settingsRevision = settingsRevision
        self.rewritten = rewritten
    }
}

/// Health of the statistics store.
public struct TrafficStoreStatus: Codable, Equatable, Sendable {
    public var state: TrafficStoreState
    public var generation: UInt64?
    public var recordedGeneration: UInt64?
    public var foundGeneration: UInt64?
    public var droppedJobs: Int
    public init(
        state: TrafficStoreState, generation: UInt64? = nil, recordedGeneration: UInt64? = nil, foundGeneration: UInt64? = nil, droppedJobs: Int
    ) {
        self.state = state
        self.generation = generation
        self.recordedGeneration = recordedGeneration
        self.foundGeneration = foundGeneration
        self.droppedJobs = droppedJobs
    }
}
public enum TrafficStoreState: WireVocabulary {
    case ok
    /// An older copy of the statistics was restored or files were removed (wire text `rollback-detected`).
    case rollbackDetected
    case unavailable
    case unknown(String)
    public static let known: [TrafficStoreState] = [.ok, .rollbackDetected, .unavailable]
    public var rawValue: String {
        switch self {
        case .ok: "ok"
        case .rollbackDetected: "rollback-detected"
        case .unavailable: "unavailable"
        case .unknown(let text): text
        }
    }
}
