import Foundation
import PolicyCore
import PolicyService
import AgentClient
@testable import OpenConnectionCLI
import PolicyWire

/// Builds wire types that have no public initialiser by decoding JSON, the way the real client receives them.
enum Wire {
    static func make<T: Decodable>(_ object: Any) -> T {
        let data = try! JSONSerialization.data(withJSONObject: object)
        return try! WireCoding.decoder.decode(T.self, from: data)
    }
    static func object<T: Encodable>(_ value: T) -> Any {
        try! JSONSerialization.jsonObject(with: WireCoding.encoder.encode(value))
    }
    static func dnsEntry(
        _ sequence: UInt64, _ name: String, outcome: String = "answered", time: Int64 = 1_800_000_000, resolver: String? = "9.9.9.9:853",
        process: String? = "/usr/bin/curl", answers: String? = "A 192.0.2.1",
        latency: Double? = 12, role: String = "primary", secondary: Bool = false
    ) -> DNSLogEntry {
        var d: [String: Any] = [
            "sequence": sequence, "time": ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(time))), "name": name, "queryType": "A",
            "outcome": outcome, "resolverRole": role,
            "channel": "udp", "route": "base", "usedSecondary": secondary
        ]
        if let resolver {
            d["resolver"] = resolver
            d["dnsProtocol"] = "tls"
        }
        if let process { d["process"] = process }
        if let answers { d["answerSummary"] = answers }
        if let latency { d["latencyMilliseconds"] = latency }
        return make(d)
    }
    static func revisions(_ r: UInt64, _ s: UInt64) -> ConfigurationRevisions { make(["revision": r, "settingsRevision": s]) }
    static func totals(_ i: UInt64 = 0, _ o: UInt64 = 0, _ c: UInt64 = 0, _ a: UInt64 = 0, _ d: UInt64 = 0) -> [String: Any] {
        ["bytesIn": i, "bytesOut": o, "connections": c, "allowed": a, "denied": d]
    }
    static func row(
        _ id: String, process: String = "/usr/bin/curl", host: String? = "example.com", outcome: String = "allowed", first: Int64, last: Int64,
        closed: Int64? = nil,
        bytesIn: UInt64 = 0, bytesOut: UInt64 = 0, rule: String? = nil
    ) -> TrafficConnectionRow {
        var d: [String: Any] = [
            "connectionID": id, "process": process, "remoteAddress": "93.184.216.34", "remotePort": 443, "outcome": outcome,
            "firstSeen": first, "lastSeen": last, "bytesIn": bytesIn, "bytesOut": bytesOut
        ]
        if let host { d["host"] = host }
        if let closed { d["closedAt"] = closed }
        if let rule { d["ruleID"] = rule }
        return make(d)
    }
    static func record(
        _ flow: String, path: String, host: String?, address: String = "192.0.2.5", verdict: HistoricalVerdict, rule: String?, at: Date, sent: UInt64 = 0,
        received: UInt64 = 0
    ) -> ConnectionRecord {
        let descriptor = ConnectionDescriptor(
            flowID: flow, userID: 501, processInstanceID: "p", executablePath: path, remoteAddress: address, remotePort: 443,
            verifiedHostnames: host.map { [$0] } ?? [], startedAt: at, historicalVerdict: verdict, historicalRuleID: rule)
        let latest = TrafficObservation(sequence: 1, observedAt: at, sent: sent, received: received)
        let enc = JSONEncoder()
        let dec = JSONDecoder()
        let obj: [String: Any] = [
            "descriptor": try! JSONSerialization.jsonObject(with: enc.encode(descriptor)),
            "latest": try! JSONSerialization.jsonObject(with: enc.encode(latest)), "timeline": []
        ]
        return try! dec.decode(ConnectionRecord.self, from: JSONSerialization.data(withJSONObject: obj))
    }
    /// A record as the connection list of the statistics has it.
    static func row(of record: ConnectionRecord) -> TrafficConnectionRow {
        let d = record.descriptor
        let time = Int64(d.startedAt.timeIntervalSince1970)
        return TrafficConnectionRow(
            connectionID: d.flowID, process: d.executablePath, host: d.verifiedHostnames.first ?? d.assertedHostname, remoteAddress: d.remoteAddress,
            remotePort: d.remotePort ?? 0, ruleID: d.historicalRuleID, outcome: d.historicalVerdict == .allowed ? .allowed : .denied, firstSeen: time,
            lastSeen: time, bytesIn: record.latest?.cumulative.received ?? 0, bytesOut: record.latest?.cumulative.sent ?? 0, userID: d.userID)
    }
}

/// An in-memory stand-in for the service: it applies the operations the CLI sends and enforces revisions.
final class FakeService: ServiceAPI, @unchecked Sendable {
    private let lock = NSLock()
    var configuration: Configuration
    var revision: UInt64 = 7
    var operationMode: OperationMode?
    var settingsData = Data()
    var settingsRevision: UInt64 = 0
    var callerIsWriter: Bool?
    var verification = FilterVerificationStatus(enabled: false, reportsChecked: 0, mismatchCount: 0, recent: [])
    var repairs: StorageRepairs?
    var activeProfileID: String?
    var records: [ConnectionRecord] = []
    var rows: [TrafficConnectionRow] = []
    /// Runs after each connection query with their number so far, as a store changes between two pages.
    var afterQuery: ((Int) -> Void)?
    var ranks: [TrafficRank] = []
    var subs: [SubscriptionInfo] = []
    var updateOutcomes: [String: SubscriptionUpdateOutcome] = [:]
    var failNextUpdateWith: ServiceReplyError?
    /// Fails the next `updateSettings` only (the configuration write before it still succeeds).
    var failNextSettingsUpdateWith: ServiceReplyError?
    /// Bumps the revision before the next write, simulating another writer.
    var raceBeforeNextWrite = false
    private(set) var log: [String] = []
    private(set) var queries: [TrafficConnectionsQuery] = []
    private(set) var topQueries: [TrafficTopQuery] = []
    /// The answer to `trafficGeoSummary`; nil makes the call answer "not supported", as a service without the call would.
    var geo: TrafficGeoSummary?
    private(set) var geoQueries: [TrafficGeoSummaryQuery] = []
    let principal = AgentPrincipal(userID: 501, sessionID: "audit-session:100001")

    init(configuration: Configuration = Configuration(policy: Policy(rules: []))) { self.configuration = configuration }

    func revisions() async throws -> ConfigurationRevisions {
        lock.withLock { ConfigurationRevisions(revision: revision, settingsRevision: settingsRevision, repairs: repairs) }
    }
    func filterVerification() async throws -> FilterVerificationStatus { lock.withLock { verification } }
    func configuration(includeBlocklistRules: Bool) async throws -> ConfigurationSnapshot {
        lock.withLock {
            var snapshot: ConfigurationSnapshot = Wire.make(
                [
                    "revision": revision, "settingsRevision": settingsRevision, "configuration": Wire.object(configuration),
                    "activeProfileID": activeProfileID as Any? ?? NSNull(), "effectiveMode": "interactive", "omittedRuleCounts": [String: Int]()
                ] as [String: Any])
            snapshot.pausedLists = repairs?.pausedLists
            return snapshot
        }
    }
    func updateConfiguration(_ change: ConfigurationChange) async throws -> ConfigurationChangeResult {
        try lock.withLock {
            log.append("updateConfiguration(\(change.expectedRevision))")
            if let e = failNextUpdateWith {
                failNextUpdateWith = nil
                throw AgentClientError.service(e)
            }
            if raceBeforeNextWrite {
                raceBeforeNextWrite = false
                revision += 1
            }
            guard change.expectedRevision == revision else { throw AgentClientError.service(.revisionConflict(current: revision)) }
            for operation in change.operations { try apply(operation) }
            revision += 1
            return Wire.make(["revision": revision, "effectiveMode": "interactive", "removedRuleIDs": [String]()] as [String: Any])
        }
    }
    /// One operation of a change, as the service would carry it out. Call with `lock` held.
    private func apply(_ op: ConfigurationOperation) throws {
        switch op {
        case .replaceConfiguration(let c): configuration = c
        case .upsertGroup(let g):
            var groups = configuration.policy.groups ?? []
            if let i = groups.firstIndex(where: { $0.id == g.id }) { groups[i] = g } else { groups.append(g) }
            configuration.policy.groups = groups
        case .replaceNameList(let g, let names):
            configuration.policy.groups = (configuration.policy.groups ?? []).filter { $0.id != g.id } + [g]
            configuration.policy.rules.removeAll { $0.groupID == g.id }
            configuration.policy.rules += BlocklistParser.rules(for: names, groupID: g.id)
        case .deleteGroup(let id, true):
            configuration.policy.rules.removeAll { $0.groupID == id }
            configuration.policy.groups?.removeAll { $0.id == id }
        case .upsertProfile(let p):
            configuration.profiles.removeAll { $0.id == p.id }
            configuration.profiles.append(p)
        case .upsertRule(let rule):
            configuration.policy.rules.removeAll { $0.id == rule.id }
            configuration.policy.rules += [rule]
        case .deleteRule(let id): configuration.policy.rules.removeAll { $0.id == id }
        case .setRuleEnabled(let id, let enabled):
            configuration.policy.rules = configuration.policy.rules.mapIndividual { rule in
                var copy = rule
                if copy.id == id { copy.enabled = enabled ? nil : false }
                return copy
            }
        case .setOperationMode(let mode): operationMode = mode
        default: throw AgentClientError.service(.invalid("unexpected operation in fake"))
        }
    }
    func settings() async throws -> SettingsSnapshot {
        lock.withLock {
            var snapshot: SettingsSnapshot = Wire.make(["revision": settingsRevision, "data": settingsData.base64EncodedString()] as [String: Any])
            snapshot.callerIsWriter = callerIsWriter
            return snapshot
        }
    }
    func updateSettings(_ change: SettingsChange) async throws -> ConfigurationRevisions {
        try lock.withLock {
            log.append("updateSettings(\(change.expectedRevision))")
            if let e = failNextSettingsUpdateWith {
                failNextSettingsUpdateWith = nil
                throw AgentClientError.service(e)
            }
            guard change.expectedRevision == settingsRevision else { throw AgentClientError.service(.revisionConflict(current: settingsRevision)) }
            settingsData = change.data
            settingsRevision += 1
            return Wire.revisions(revision, settingsRevision)
        }
    }
    func trafficConnections(_ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] {
        let (page, number) = lock.withLock {
            queries.append(query)
            return (answer(rows + records.map(Wire.row(of:)), to: query), queries.count)
        }
        afterQuery?(number)
        return page
    }
    func trafficGeoSummary(_ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary {
        try lock.withLock {
            geoQueries.append(query)
            guard let geo else { throw CLIError.unsupported("this service has no geo summary call") }
            return geo
        }
    }
    func trafficTop(_ query: TrafficTopQuery) async throws -> [TrafficRank] {
        lock.withLock {
            topQueries.append(query)
            // As the service ranks: an entry with nothing in the measure asked for is not listed.
            return ranks.filter { query.metric == .connections ? $0.totals.connections > 0 : $0.totals.bytesIn + $0.totals.bytesOut > 0 }
        }
    }
    func trafficOverview() async throws -> TrafficOverview {
        Wire.make(["all": Wire.totals(1500, 500, 4, 3, 1), "hidden": Wire.totals(10, 20), "activeConnections": 2, "watermark": 5] as [String: Any])
    }
    func activeProfile() async throws -> ActiveProfileState { lock.withLock { ActiveProfileState(profileID: activeProfileID, source: .manual) } }
    func setActiveProfile(_ id: String?) async throws -> ActiveProfileState {
        lock.withLock {
            log.append("setActiveProfile(\(id ?? "nil"))")
            activeProfileID = id
            return ActiveProfileState(profileID: id, source: .manual)
        }
    }
    func subscriptions() async throws -> [SubscriptionInfo] { lock.withLock { subs } }
    func setSubscriptionSchedule(id: String, seconds: Double) async throws -> SubscriptionInfo {
        lock.withLock {
            log.append("setSubscriptionSchedule(\(id),\(Int(seconds)))")
            let i = subs.firstIndex { $0.descriptor.id == id }!
            subs[i].descriptor.updateIntervalSeconds = seconds
            return subs[i]
        }
    }
    func updateSubscription(id: String, force: Bool) async throws -> SubscriptionUpdateResult {
        lock.withLock {
            log.append("updateSubscription(\(id),\(force))")
            let info = subs.first { $0.descriptor.id == id }!
            let outcome = updateOutcomes[id] ?? .updated
            return SubscriptionUpdateResult(
                info: info, outcome: outcome, detail: outcome == .failed ? "HTTP 500" : nil, applied: outcome == .updated,
                revision: outcome == .updated ? 99 : nil)
        }
    }
    // Re-encryption, log categories, DNS (added 27 October 2026).
    var keyIdentifier = "k1"
    var failRecryptWith: ServiceReplyError?
    var logLevels: [String: LogLevel] = Dictionary(
        uniqueKeysWithValues: ["policy", "prompts", "dns", "filter", "subscriptions", "statistics", "config", "ipc"].map { ($0, LogLevel.notice) })
    var dnsEntries: [DNSLogEntry] = []
    var dnsSnapshot: DNSMetricsSnapshot?
    private(set) var dnsFilters: [(DNSLogFilter, Int)] = []
    var onDNSLog: (@Sendable (Int) -> Void)?
    func recryptConfiguration(expectedRevision: UInt64, newKeyIdentifier: String) async throws -> RecryptResult {
        try lock.withLock {
            log.append("recrypt(\(expectedRevision),\(newKeyIdentifier))")
            if let e = failRecryptWith { throw AgentClientError.service(e) }
            guard expectedRevision == revision else { throw AgentClientError.service(.revisionConflict(current: revision)) }
            guard newKeyIdentifier != keyIdentifier else { throw AgentClientError.service(.invalid("A different, valid key identifier is required")) }
            let previous = keyIdentifier
            keyIdentifier = newKeyIdentifier
            revision += 1
            return Wire.make(
                [
                    "keyIdentifier": newKeyIdentifier, "previousKeyIdentifier": previous, "revision": revision, "settingsRevision": settingsRevision,
                    "rewritten": ["configuration", "settings"]
                ] as [String: Any])
        }
    }
    private func categories() -> [LogCategoryInfo] {
        logLevels.keys.sorted().map { Wire.make(["name": $0, "level": logLevels[$0]!.rawValue, "subsystem": "local.openconnection"] as [String: Any]) }
    }
    func logCategories() async throws -> [LogCategoryInfo] {
        lock.withLock {
            log.append("logCategories")
            return categories()
        }
    }
    func setLogCategory(name: String, level: LogLevel) async throws -> [LogCategoryInfo] {
        try lock.withLock {
            log.append("setLogCategory(\(name),\(level.rawValue))")
            if name == "*" {
                for key in logLevels.keys { logLevels[key] = level }
            } else if logLevels[name] != nil {
                logLevels[name] = level
            } else {
                throw AgentClientError.service(.invalid("Unknown log category"))
            }
            return categories()
        }
    }
    func dnsMetrics() async throws -> DNSMetricsSnapshot {
        try lock.withLock {
            guard let dnsSnapshot else { throw AgentClientError.service(.unavailable) }
            return dnsSnapshot
        }
    }
    func dnsLog(_ filter: DNSLogFilter, limit: Int) async throws -> DNSLogResult {
        let (result, hook) = lock.withLock { () -> (DNSLogResult, (@Sendable (Int) -> Void)?) in
            dnsFilters.append((filter, limit))
            var matches = dnsEntries.filter { e in
                e.sequence > (filter.afterSequence ?? 0) && (filter.nameContains.map { e.name.contains($0) } ?? true)
                    && (filter.outcome.map { e.outcome == $0 } ?? true)
                    && (filter.errorsOnly != true || e.outcome.isError) && (filter.since.map { e.time >= $0 } ?? true)
            }
            matches = filter.afterSequence == nil ? Array(matches.suffix(limit)) : Array(matches.prefix(limit))
            let last = dnsEntries.last?.sequence ?? 0
            return (
                Wire.make(
                    ["entries": matches.map { Wire.object($0) }, "lastSequence": last, "missed": 0, "loggingActive": true, "capacity": 2000] as [String: Any]),
                onDNSLog
            )
        }
        hook?(dnsFilters.count)
        return result
    }
    // The destination list and the history erase (added 30 October 2026).
    /// The pairs `trafficDestinations` answers from; nil makes the call answer "not supported", as a service without it would.
    var destinations: [TrafficDestinationRow]?
    private(set) var destinationQueries: [TrafficDestinationsQuery] = []
    /// The answer to `eraseHistory`; nil makes the call answer "not supported".
    var eraseResult: EraseHistoryResult?
    private(set) var eraseRequests: [Bool] = []
    func trafficDestinations(_ query: TrafficDestinationsQuery) async throws -> [TrafficDestinationRow] {
        try lock.withLock {
            destinationQueries.append(query)
            guard let destinations else { throw CLIError.unsupported("this service has no destination call") }
            let matching = destinations.filter { d in
                (query.process.map { d.process == $0 } ?? true) && (query.hostContains.map { d.host.contains($0) } ?? true)
                    && (query.outcome.map { $0 == .allowed ? d.allowed > 0 : d.denied > 0 } ?? true)
            }
            return Array(matching.sorted { ($0.lastSeen, $1.host) > ($1.lastSeen, $0.host) }.dropFirst(query.offset).prefix(query.limit))
        }
    }
    /// How many times the rollback was accepted.
    private(set) var rollbackAccepts = 0
    func acceptStatisticsRollback() async throws -> TrafficStoreStatus {
        lock.withLock { rollbackAccepts += 1 }
        return TrafficStoreStatus(state: .ok, generation: 7, recordedGeneration: nil, foundGeneration: nil, droppedJobs: 0)
    }
    func eraseHistory(includeRuleUsage: Bool) async throws -> EraseHistoryResult {
        try lock.withLock {
            eraseRequests.append(includeRuleUsage)
            guard let eraseResult else { throw CLIError.unsupported("this service has no erase call") }
            return eraseResult
        }
    }
    /// The answer to `explain`; nil makes the call answer "not supported".
    var explanation: ExplainReply?
    private(set) var explainRequests: [ExplainRequest] = []
    func explain(_ request: ExplainRequest) async throws -> ExplainReply {
        try lock.withLock {
            explainRequests.append(request)
            guard let explanation else { throw CLIError.unsupported("this service cannot explain decisions") }
            return explanation
        }
    }
    /// The answer to `propose-rule`; nil makes the call answer "not supported".
    var proposalResult: RuleProposalResult?
    private(set) var proposals: [RuleProposal] = []
    func proposeRule(_ proposal: RuleProposal) async throws -> RuleProposalResult {
        try lock.withLock {
            proposals.append(proposal)
            guard let proposalResult else { throw CLIError.unsupported("this service takes no suggested rules") }
            return proposalResult
        }
    }
    /// The answer to `new-activity`; nil makes the call answer "not supported".
    var newActivity: TrafficNewActivity?
    private(set) var newActivityQueries: [TrafficNewActivityQuery] = []
    func trafficNewActivity(_ query: TrafficNewActivityQuery) async throws -> TrafficNewActivity {
        try lock.withLock {
            newActivityQueries.append(query)
            guard let newActivity else { throw CLIError.unsupported("this service cannot list new activity") }
            return newActivity
        }
    }
    var calls: [String] { lock.withLock { log } }
    func lastQuery() -> TrafficConnectionsQuery? { lock.withLock { queries.last } }
}

struct Run {
    var status: Int32
    var out: String
    var err: String
}

/// The rows of a connection query, filtered, sorted and paged as the service does it.
private func answer(_ rows: [TrafficConnectionRow], to query: TrafficConnectionsQuery) -> [TrafficConnectionRow] {
    let page = rows.filter { r in
        (query.seenSince.map { r.lastSeen >= $0 } ?? true) && (query.seenUntil.map { r.firstSeen <= $0 } ?? true)
            && (query.outcome.map { r.outcome == $0 } ?? true) && (query.ruleID.map { r.ruleID == $0 } ?? true)
            // As the service matches: the program's whole path, and a part of the recorded name (the address for a nameless one).
            && (query.process.map { r.process == $0 } ?? true)
            && (query.hostContains.map { (r.host ?? r.remoteAddress ?? "").localizedCaseInsensitiveContains($0) } ?? true)
            && (query.minTotalBytes.map { r.bytesIn + r.bytesOut >= $0 } ?? true)
    }
    // Sorted as the service sorts, so a page holds the rows the query asks for.
    let sorted: [TrafficConnectionRow]
    switch query.sort {
    case .firstSeenAscending: sorted = page.sorted { ($0.firstSeen, $0.connectionID) < ($1.firstSeen, $1.connectionID) }
    case .lastSeenDescending: sorted = page.sorted { ($0.lastSeen, $0.connectionID) > ($1.lastSeen, $1.connectionID) }
    case .totalBytesDescending:
        sorted = page.sorted { ($0.bytesIn + $0.bytesOut, $0.connectionID) > ($1.bytesIn + $1.bytesOut, $1.connectionID) }
    }
    return Array(sorted.dropFirst(query.offset).prefix(query.limit))
}

func makeEnvironment(
    _ service: any ServiceAPI, files: MemoryFiles = MemoryFiles(), now: Date = Date(timeIntervalSince1970: 1_800_000_000), origin: ClientOrigin = .direct,
    out: BufferSink = BufferSink(), err: BufferSink = BufferSink(), sleeps: SleepLog = SleepLog(), uid: UInt32 = 501,
    environment: [String: String] = [:]
) -> CLIEnvironment {
    CLIEnvironment(
        connect: { _ in service }, stdout: out, stderr: err,
        readFile: { path in
            guard let d = files[path] else { throw CLIError.failure("cannot read \(path)") }
            return d
        },
        readStandardInput: { files.stdin }, writeFile: { try files.write($0, $1, replace: $2) },
        now: { now }, sleep: { try await sleeps.sleep($0) }, timeZone: TimeZone(identifier: "UTC")!, environment: environment,
        currentUserID: uid, userIDForName: { $0 == "alice" ? 501 : $0 == "bob" ? 502 : nil }, clientOrigin: { origin },
        programIdentity: { path in
            guard path == "/Applications/Example.app" else { throw CLIError.failure("no program at \(path)") }
            return ProcessIdentity(
                path: path + "/Contents/MacOS/Example", codeIdentifier: "com.example.app", teamIdentifier: "TEAM123456", signatureTrusted: true)
        }, isAppleProgram: { $0.hasPrefix("/System/") },
        readListFile: { name, folder in
            guard let data = files[folder + "/" + name] else { throw CLIError.failure("cannot read \(name)") }
            return data
        }, writeListFile: { try files.write($2 + "/" + $1, $0, replace: $3) }, listFileExists: { files[$1 + "/" + $0] != nil },
        publicSuffixTest: { { $0 == "co.uk" } })
}

func invoke(
    _ args: [String], service: any ServiceAPI, files: MemoryFiles = MemoryFiles(), origin: ClientOrigin = .direct, sleeps: SleepLog = SleepLog(),
    now: Date = Date(timeIntervalSince1970: 1_800_000_000), environment: [String: String] = [:]
) async -> Run {
    let out = BufferSink()
    let err = BufferSink()
    let env = makeEnvironment(service, files: files, now: now, origin: origin, out: out, err: err, sleeps: sleeps, environment: environment)
    let status = await CLI.run(args, env: env)
    return Run(status: status, out: out.text, err: err.text)
}
