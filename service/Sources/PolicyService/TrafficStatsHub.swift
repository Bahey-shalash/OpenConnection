import Foundation
import CryptoKit
import PolicyCore
import TrafficStats

/// Connects the service to the monitor's multi-resolution history (`TrafficStats`). Original design.
///
/// - One `PersistentTrafficHistory` holds every user's partition. The service passes the kernel-attested UID on every
///   event and `.user(uid)` for every query on behalf of a user; only an administrator-approved request uses
///   `.all` (rule usage, and connections of other users while "Hide my connections from other users" is off). The
///   monitor package cannot authenticate a caller, so this class is where separation is enforced.
/// - Every final decision of the coordinator arrives here through `DecisionObserver` and is queued in order. It opens
///   the connection (outcome, process path, host or address, rule), which also counts the rule match once. Only when
///   the store refuses the open (capacity, a hidden id, too old) the match is recorded with `recordRuleMatch`, so
///   a decision never goes missing from rule usage and is never counted twice.
/// - Provider reports arrive as byte deltas computed by the provider session from accepted cumulative counters.
/// - Timestamps are the service clock at the moment of the decision or report, never a provider claim.
/// - A rule that says "hide from monitor" hides the connection at the next `settle()` (a tick or any query) in one
///   batch, because `hide` compacts the store each time.
/// - Anti-rollback: the store records its generation in a `GenerationCounterStore`. Pass a counter that lives outside the
///   data directory (`generationProtection: .custom`) for protection against a whole-directory restore. If the store
///   opens older than the recorded generation, or cannot be opened at all, the hub does not stop the firewall: it
///   records nothing, answers queries with an error and reports `status()`. `acceptRollback()` is the explicit
///   decision to keep the restored data.
public actor TrafficStatsHub: DecisionObserver {
    private enum Job: Sendable {
        case decision(DecisionEvent)
        case traffic(userID: UInt32, flowID: String, bytesIn: UInt64, bytesOut: UInt64, closed: Bool, at: Int64)
        case forgetRules([String])
        case ruleMatch(ruleID: String, userID: UInt32, at: Int64)
    }
    /// Whether the statistics store is usable.
    public enum Integrity: Sendable, Equatable {
        case ok
        /// The store is older than the generation recorded outside it: an earlier copy was restored or files were removed.
        case rollbackDetected(recorded: UInt64, found: UInt64)
        /// The store could not be opened (wrong key, corruption, I/O). The message names the category only.
        case unavailable(String)
    }
    private final class Queue: @unchecked Sendable {
        private let lock = NSLock()
        private var jobs: [Job] = []
        func push(_ job: Job) {
            lock.lock()
            jobs.append(job)
            lock.unlock()
        }
        func pop() -> Job? {
            lock.lock()
            defer { lock.unlock() }
            return jobs.isEmpty ? nil : jobs.removeFirst()
        }
        var isEmpty: Bool {
            lock.lock()
            defer { lock.unlock() }
            return jobs.isEmpty
        }
    }

    private let key: SymmetricKey
    private let directory: URL
    private let configuration: HistoryConfiguration
    private let durable: Bool
    private let clock: ServiceClock
    private let protection: GenerationProtection
    private let queue = Queue()
    private var store: PersistentTrafficHistory?
    public private(set) var integrity: Integrity = .ok
    private var pendingHides: [UInt32: Set<String>] = [:]
    /// Users whose last hide failed; their kept ids are retried and written at the next settle.
    private var failedHideUsers = Set<UInt32>()
    private var pumping = false
    private var geo: (any GeoLocationProviding)?
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    /// Events that could not be recorded (storage error, too many users, unusable store). Recording never blocks or fails a decision.
    public private(set) var droppedJobs = 0

    /// - Parameter maximumUsers: upper bound of user partitions (`HistoryConfiguration.maxUsers`).
    /// - Parameter generationProtection: where the anti-rollback counter lives. Production passes `.custom(counter)` with a
    ///   counter outside the data directory; the default keeps `traffic.generation` inside it.
    public init(
        directory: URL, key: SymmetricKey, configuration: HistoryConfiguration = HistoryConfiguration(), maximumUsers: Int = 64,
        durable: Bool = true, clock: @escaping ServiceClock = { Date() }, generationProtection: GenerationProtection = .directoryFile
    ) throws {
        guard key.bitCount == 256, maximumUsers > 0 else { throw ServiceError.invalidConfiguration("Invalid traffic statistics settings") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var configuration = configuration
        configuration.maxUsers = min(configuration.maxUsers, maximumUsers)
        self.directory = directory
        self.key = key
        self.configuration = configuration
        self.durable = durable
        self.clock = clock
        self.protection = generationProtection
        (store, integrity) = Self.open(
            directory: directory, key: key, configuration: self.configuration, durable: durable, protection: generationProtection, allowRollback: false,
            clock: clock)
    }

    private static func open(
        directory: URL, key: SymmetricKey, configuration: HistoryConfiguration, durable: Bool, protection: GenerationProtection,
        allowRollback: Bool, clock: @escaping ServiceClock
    ) -> (PersistentTrafficHistory?, Integrity) {
        do {
            let store = try PersistentTrafficHistory(
                directory: directory, key: key, configuration: configuration, durable: durable, generationProtection: protection,
                allowRollback: allowRollback, clock: { Int64(clock().timeIntervalSince1970) })
            return (store, .ok)
        } catch TrafficStatsError.rollbackDetected(let recorded, let found) {
            Log.error(.statistics, "Statistics store is older than the recorded generation (rollback)")
            return (nil, .rollbackDetected(recorded: recorded, found: found))
        } catch TrafficStatsError.wrongKeyOrCorrupt {
            Log.error(.statistics, "Statistics store has the wrong key or is damaged")
            return (nil, .unavailable("wrong key or damaged statistics"))
        } catch {
            Log.error(.statistics, "Statistics store could not be opened")
            return (nil, .unavailable("statistics store could not be opened"))
        }
    }

    /// Keeps the restored statistics after a rollback was detected: the person confirmed a deliberate restore. Resets the
    /// recorded generation to the restored store's.
    public func acceptRollback() throws {
        guard case .rollbackDetected = integrity else { return }
        (store, integrity) = Self.open(
            directory: directory, key: key, configuration: configuration, durable: durable, protection: protection, allowRollback: true, clock: clock)
        guard store != nil else { throw ServiceError.storageFailure }
    }

    /// The geolocation source for connection rows and `geoSummary`. nil = none.
    public func setGeoProvider(_ provider: (any GeoLocationProviding)?) { geo = provider }
    public var geoProvider: (any GeoLocationProviding)? { geo }

    /// Health of the statistics store, for a status RPC.
    public func status() async -> TrafficStoreStatus {
        let generation = await store?.generation
        switch integrity {
        case .ok: return TrafficStoreStatus(state: "ok", generation: generation, recordedGeneration: nil, foundGeneration: nil, droppedJobs: droppedJobs)
        case .rollbackDetected(let recorded, let found):
            return TrafficStoreStatus(
                state: "rollback-detected", generation: nil, recordedGeneration: recorded, foundGeneration: found, droppedJobs: droppedJobs)
        case .unavailable:
            return TrafficStoreStatus(state: "unavailable", generation: nil, recordedGeneration: nil, foundGeneration: nil, droppedJobs: droppedJobs)
        }
    }
    private func requireStore() throws -> PersistentTrafficHistory {
        if let store { return store }
        throw ServiceError.statisticsUnavailable(
            rollback: {
                if case .rollbackDetected = integrity { return true }
                return false
            }())
    }

    // MARK: recording

    public nonisolated func decisionMade(_ event: DecisionEvent) {
        queue.push(.decision(event))
        Task { await self.pump() }
    }
    /// A provider report that the session accepted: byte deltas since the previous accepted report.
    public nonisolated func recordTraffic(userID: UInt32, flowID: String, bytesIn: UInt64, bytesOut: UInt64, closed: Bool) {
        queue.push(.traffic(userID: userID, flowID: flowID, bytesIn: bytesIn, bytesOut: bytesOut, closed: closed, at: Int64(clock().timeIntervalSince1970)))
        Task { await self.pump() }
    }
    /// Drops usage statistics of deleted rules (time series and totals keep the history).
    public nonisolated func forgetRules(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        queue.push(.forgetRules(ids))
        Task { await self.pump() }
    }

    /// A rule matched without a connection (the DNS proxy answered a blocked name itself): counts once in the rule usage.
    public nonisolated func recordRuleMatch(ruleID: String, userID: UInt32) {
        queue.push(.ruleMatch(ruleID: ruleID, userID: userID, at: Int64(clock().timeIntervalSince1970)))
        Task { await self.pump() }
    }

    private func pump() async {
        guard !pumping else { return }
        pumping = true
        while let job = queue.pop() { await process(job) }
        pumping = false
        let ready = idleWaiters
        idleWaiters.removeAll()
        for waiter in ready { waiter.resume() }
    }
    /// Returns when everything queued so far has been written.
    public func drain() async {
        while !queue.isEmpty || pumping {
            if pumping { await withCheckedContinuation { idleWaiters.append($0) } } else { await pump() }
        }
    }
    /// `drain()` plus the batched hides of "hide from monitor" rules. Queries call this first.
    public func settle() async {
        await drain()
        // Taken before the first suspension, so ids added meanwhile wait for the next settle. A user whose hide fails keeps its ids
        // for the next settle (BUG-SVC-06).
        let batch = pendingHides
        pendingHides.removeAll()
        for (userID, ids) in batch where !ids.isEmpty {
            guard let store else { continue }
            do {
                let hidden = try await store.hide(connectionIDs: Array(ids), userID: userID)
                // The store hides in memory before it writes, so a retry can find nothing new to hide: write it then.
                if hidden == 0, failedHideUsers.contains(userID) { try await store.compact() }
                failedHideUsers.remove(userID)
            } catch {
                droppedJobs += 1
                pendingHides[userID, default: []].formUnion(ids)
                failedHideUsers.insert(userID)
                Log.error(.statistics, "Hiding \(ids.count) connection(s) from the monitor failed; retried at the next settle")
            }
        }
    }

    private func process(_ job: Job) async {
        guard let store else {
            droppedJobs += 1
            return
        }
        do {
            switch job {
            case .decision(let event): try await record(event, in: store)
            case .traffic(let userID, let flowID, let bytesIn, let bytesOut, let closed, let at):
                var events: [TrafficEvent] = []
                if bytesIn > 0 || bytesOut > 0 { events.append(.data(at: at, connectionID: flowID, bytesIn: bytesIn, bytesOut: bytesOut, userID: userID)) }
                if closed { events.append(.close(at: at, connectionID: flowID, userID: userID)) }
                if !events.isEmpty { try await store.ingest(events) }
            case .forgetRules(let ids):
                for id in ids { try await store.forgetRule(id) }
            case .ruleMatch(let ruleID, let userID, let at):
                try await store.recordRuleMatch(ruleID: ruleID, at: at, userID: userID)
            }
        } catch { droppedJobs += 1 }
    }

    private func record(_ event: DecisionEvent, in store: PersistentTrafficHistory) async throws {
        // A cancelled prompt belongs to a process that ended before any verdict; it is neither allowed nor denied traffic.
        guard event.source != .cancelled else { return }
        let flow = event.flow
        let decision = event.decision
        let at = Int64(event.at.timeIntervalSince1970)
        // Verified DNS names only; an unverified assertion never becomes the host. Without one, the address.
        let host = flow.verifiedHostnames?.sorted().first ?? flow.remoteAddress
        let outcome: Outcome = decision.action == .allow ? .allowed : .denied
        // The UID is the kernel-attested one the flow was admitted with, never a caller claim.
        // The responsible app stays the counter key; the helper that really opened the socket (when different) is metadata for "App via helper" rows.
        let via = flow.helper.map(\.path).flatMap { $0 == flow.process.path ? nil : $0 }
        let report = try await store.ingest([
            .open(
                at: at, connectionID: flow.id, codeIdentity: flow.process.path, host: host, remoteAddress: flow.remoteAddress,
                remotePort: flow.remotePort ?? 0, ruleID: decision.ruleID, outcome: outcome, userID: flow.userID, via: via)
        ])
        if report.accepted == 0, let rule = decision.ruleID { try await store.recordRuleMatch(ruleID: rule, at: at, userID: flow.userID) }
        if decision.hideFromMonitor { pendingHides[flow.userID, default: []].insert(flow.id) }
    }

    private var nowSeconds: Int64 { Int64(clock().timeIntervalSince1970) }

    // MARK: queries (scoped to one user unless the caller has been authorized for more)

    public func top(userID: UInt32, _ query: TrafficTopQuery) async throws -> [TrafficRank] {
        guard let kind = Self.counterKind(query.dimension), kind != .all, kind != .hidden,
            query.windowSeconds.map({ (1...2_592_000).contains($0) }) ?? true, (1...1000).contains(query.limit)
        else { throw ServiceError.invalidConfiguration("Invalid top-list query") }
        await settle()
        let store = try requireStore()
        let metric: RankMetric
        switch query.metric {
        case .totalBytes: metric = .totalBytes
        case .bytesIn: metric = .bytesIn
        case .bytesOut: metric = .bytesOut
        case .connections: metric = .connections
        }
        return await store.history.top(kind, windowSeconds: query.windowSeconds, metric: metric, limit: query.limit, now: nowSeconds, scope: .user(userID))
            .map { TrafficRank(name: $0.name, totals: Self.totals($0.counters)) }
    }

    public func series(userID: UInt32, _ query: TrafficSeriesQuery) async throws -> [TrafficSeriesPoint] {
        guard let kind = Self.counterKind(query.dimension), query.step > 0, query.from <= query.to, query.name.utf8.count <= 4096,
            (query.to - query.from) / query.step <= 100_000
        else { throw ServiceError.invalidConfiguration("Invalid time-series query") }
        await settle()
        let store = try requireStore()
        return await store.history.timeSeries(kind, name: query.name, from: query.from, to: query.to, step: query.step, scope: .user(userID))
            .map { TrafficSeriesPoint(start: $0.start, totals: Self.totals($0.counters)) }
    }

    public func connections(userID: UInt32, _ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] {
        try await connections(viewer: userID, includeOtherUsers: false, query)
    }

    /// Connections of the viewer, or of every user when `includeOtherUsers` (the caller has already decided that the
    /// viewer may see them). Rows carry their `userID`.
    public func connections(viewer: UInt32, includeOtherUsers: Bool, _ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] {
        var filter = ConnectionFilter()
        filter.codeIdentity = query.process
        filter.hostContains = query.hostContains
        filter.domain = query.domain
        filter.ruleID = query.ruleID
        filter.activeOnly = query.activeOnly
        filter.seenSince = query.seenSince
        filter.seenUntil = query.seenUntil
        filter.minTotalBytes = query.minTotalBytes
        switch query.outcome {
        case nil: break
        case "allowed": filter.outcome = .allowed
        case "denied": filter.outcome = .denied
        default: throw ServiceError.invalidConfiguration("Unknown outcome filter")
        }
        guard (1...1000).contains(query.limit), query.offset >= 0, query.offset <= 1_000_000 else {
            throw ServiceError.invalidConfiguration("Invalid connection query")
        }
        await settle()
        let store = try requireStore()
        let sort: ConnectionSort
        switch query.sort {
        case .lastSeenDescending: sort = .lastSeenDescending
        case .totalBytesDescending: sort = .totalBytesDescending
        case .firstSeenAscending: sort = .firstSeenAscending
        }
        var geoCache: [String: TrafficLocation?] = [:]
        let geo = self.geo
        return await store.history.connections(
            matching: filter, sort: sort, limit: query.limit, offset: query.offset, scope: includeOtherUsers ? .all : .user(viewer)
        ).map { row in
            TrafficConnectionRow(
                connectionID: row.connectionID, process: row.codeIdentity, host: row.host, domain: row.domain, remoteAddress: row.remoteAddress,
                remotePort: row.remotePort, ruleID: row.ruleID, outcome: row.outcome == .allowed ? "allowed" : row.outcome == .denied ? "denied" : "unknown",
                firstSeen: row.firstSeen, lastSeen: row.lastSeen, closedAt: row.closedAt, bytesIn: row.bytesIn, bytesOut: row.bytesOut, userID: row.userID,
                location: Self.location(for: row.remoteAddress, using: geo, cache: &geoCache), via: row.via)
        }
    }

    /// Connections and bytes per country or place over a window, for the world map. Same user separation as `connections`.
    public func geoSummary(viewer: UInt32, includeOtherUsers: Bool, _ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary {
        let window = query.windowSeconds ?? 3600
        guard (1...2_592_000).contains(window), (1...2_000).contains(query.limit) else { throw ServiceError.invalidConfiguration("Invalid geo summary query") }
        var base = TrafficConnectionsQuery(sort: .lastSeenDescending, limit: 1000, offset: 0)
        base.process = query.process
        base.outcome = query.outcome
        base.activeOnly = query.activeOnly
        base.seenSince = nowSeconds - window
        var groups: [String: TrafficGeoGroup] = [:]
        var examined = 0
        var truncated = false
        while true {
            base.offset = examined
            let page = try await connections(viewer: viewer, includeOtherUsers: includeOtherUsers, base)
            for row in page {
                let location = row.location ?? (geo == nil ? nil : .unknown)
                guard let location else { continue }
                let key: String
                switch location.kind {
                case .localNetwork: key = "local"
                case .unknown: key = "unknown"
                case .located:
                    let country = location.countryCode ?? "??"
                    key = query.groupBy == .country ? country : "\(country)|\(location.region ?? "")|\(location.city ?? "")"
                }
                var group =
                    groups[key]
                    ?? TrafficGeoGroup(
                        key: key, location: Self.groupLocation(location, by: query.groupBy), connections: 0, activeConnections: 0, allowed: 0, denied: 0,
                        bytesIn: 0, bytesOut: 0, lastSeen: 0)
                group.connections += 1
                if row.closedAt == nil { group.activeConnections += 1 }
                if row.outcome == "allowed" { group.allowed += 1 } else if row.outcome == "denied" { group.denied += 1 }
                group.bytesIn += row.bytesIn
                group.bytesOut += row.bytesOut
                group.lastSeen = max(group.lastSeen, row.lastSeen)
                groups[key] = group
            }
            examined += page.count
            if page.count < 1000 { break }
            if examined >= Self.geoRowLimit {
                truncated = true
                break
            }
        }
        let ordered = groups.values.sorted { ($0.bytesIn + $0.bytesOut, $0.connections, $1.key) > ($1.bytesIn + $1.bytesOut, $1.connections, $0.key) }
        return TrafficGeoSummary(
            windowSeconds: window, groupBy: query.groupBy, groups: Array(ordered.prefix(query.limit)),
            totalConnections: groups.values.reduce(0) { $0 + $1.connections },
            truncated: truncated, databaseAvailable: geo != nil, attribution: geo?.attribution, attributionURL: geo?.attributionURL)
    }
    /// Country groups keep the country only (no city or coordinates of whichever row came first).
    private static func groupLocation(_ location: TrafficLocation, by: TrafficGeoSummaryQuery.GroupBy) -> TrafficLocation {
        guard location.kind == .located, by == .country else { return location }
        return TrafficLocation(kind: .located, countryCode: location.countryCode, continentCode: location.continentCode)
    }

    public func overview(userID: UInt32) async throws -> TrafficOverview {
        await settle()
        let store = try requireStore()
        let history = await store.history
        let scope = UserScope.user(userID)
        var active = ConnectionFilter()
        active.activeOnly = true
        return TrafficOverview(
            all: Self.totals(history.counters(.all, scope: scope)), hidden: Self.totals(history.counters(.hidden, scope: scope)),
            activeConnections: history.connections(matching: active, limit: 50_000, scope: scope).count, watermark: history.now)
    }

    /// Usage of every rule: the latest match and the count. `userID` limits it to one user; nil is the merged
    /// administrator view (rules are system wide).
    public func ruleUsage(userID: UInt32? = nil) async throws -> [RuleUsageEntry] {
        await settle()
        let store = try requireStore()
        let usage = await store.history.allRuleUsage(scope: userID.map { .user($0) } ?? .all)
        return usage.map { RuleUsageEntry(ruleID: $0.key, lastMatch: $0.value.lastMatch, matchCount: $0.value.matchCount) }.sorted { $0.ruleID < $1.ruleID }
    }

    /// Hides the user's own connections by flow ID. Unknown or foreign IDs are ignored. Returns how many were hidden.
    @discardableResult
    public func hide(userID: UInt32, flowIDs: [String]) async throws -> Int {
        guard flowIDs.count <= 10_000 else { throw ServiceError.invalidConfiguration("Too many connections") }
        await settle()
        return try await requireStore().hide(connectionIDs: flowIDs, userID: userID)
    }

    /// Test and diagnostic access: the whole history, all users.
    public func history(userID: UInt32) async throws -> TrafficHistory? {
        await settle()
        guard let store else { return nil }
        return await store.history
    }

    private static func counterKind(_ dimension: TrafficDimension) -> CounterKind? {
        switch dimension {
        case .all: .all
        case .process: .process
        case .host: .host
        case .domain: .domain
        case .rule: .rule
        case .hidden: .hidden
        }
    }
    private static func totals(_ counters: Counters) -> TrafficTotals {
        TrafficTotals(
            bytesIn: counters.bytesIn, bytesOut: counters.bytesOut, connections: counters.connections, allowed: counters.allowed, denied: counters.denied)
    }
}

/// Health of the statistics store.
public struct TrafficStoreStatus: Codable, Equatable, Sendable {
    /// "ok", "rollback-detected" (an older copy of the statistics was restored or files were removed) or "unavailable".
    public var state: String
    public var generation: UInt64?
    public var recordedGeneration: UInt64?
    public var foundGeneration: UInt64?
    public var droppedJobs: Int
}
