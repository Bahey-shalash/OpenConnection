import Clocks
import CryptoKit
import FileSystemPort
import Foundation
import PolicyCore
import TrafficStats
import PolicyWire

/// Connects the service to the monitor's one history store (`TrafficStats`, history-store-design.md). Original design.
///
/// - One `PersistentTrafficHistory` holds every user's partition. The service passes the kernel-attested UID on every
///   event and a scope for every query on behalf of a user (`UserScope.visible`): the user alone, an administrator with the
///   system accounts, or everyone while "Hide my connections from other users" is off. The monitor package cannot
///   authenticate a caller, so this class is where separation is enforced.
/// - What is recorded, and in which order, is the `TrafficRecorder`'s: the coordinator's decisions (through
///   `DecisionObserver`), the filter's accepted reports, provider connections that end, DNS-proxy rule matches, deleted rules and
///   the recording switch. Timestamps are the service clock, never a provider claim.
/// - Queries settle the recorder first, then read the store through the pure `TrafficQueryMapping`; the legacy `history` reply is
///   `HistorySnapshotProjection` and the world map `GeoSummaryBuilder`.
/// - Anti-rollback: the store records its generation in a `GenerationCounterStore`. Pass a counter that lives outside the
///   data directory (`generationProtection: .custom`) for protection against a whole-directory restore. If the store
///   opens older than the recorded generation, or cannot be opened at all, the hub does not stop the firewall: it
///   records nothing, answers queries with an error and reports `status()`. `acceptRollback()` is the explicit
///   decision to keep the restored data.
public actor TrafficStatsHub: DecisionObserver {
    /// Whether the statistics store is usable.
    public enum Integrity: Sendable, Equatable {
        case ok
        /// The store is older than the generation recorded outside it: an earlier copy was restored or files were removed.
        case rollbackDetected(recorded: UInt64, found: UInt64)
        /// The store could not be opened. `damaged`: its files are, or the key is wrong (which looks the same), so no later try can read
        /// them. Otherwise the reason may pass (a locked keychain, a full disk) or the files are a newer build's.
        case unavailable(damaged: Bool)
    }

    private let key: SymmetricKey
    private let directory: URL
    private let configuration: HistoryConfiguration
    private let durable: Bool
    private let clock: any WallClock
    private let fileSystem: any FileSystem
    private let protection: GenerationProtection
    private let recorder: TrafficRecorder
    /// Which builds of each program connected (`programSeen`).
    nonisolated let builds: ProgramBuildLog
    private var store: PersistentTrafficHistory?
    public private(set) var integrity: Integrity = .ok
    private var geo: (any GeoLocationProviding)?
    let onWork: @Sendable () -> Void

    /// - Parameter configuration: the store's tiers and limits; the default is the one store's, with history kept for good.
    /// - Parameter maximumUsers: upper bound of user partitions (`HistoryConfiguration.maxUsers`).
    /// - Parameter generationProtection: where the anti-rollback counter lives. Production passes `.custom(counter)` with a
    ///   counter outside the data directory; the default keeps `traffic.generation` inside it.
    /// - Parameter clock, fileSystem: the defaults are the live adapters, for the client packages' tests; the daemon passes its own.
    /// - Parameter onWork: called, on whatever thread brought it, when something waits to be written that did not before (`secondsUntilDue`).
    public init(
        directory: URL, key: SymmetricKey, configuration: HistoryConfiguration = .allTime, maximumUsers: Int = 64,
        durable: Bool = true, clock: any WallClock = SystemClock(), fileSystem: any FileSystem = LiveFileSystem(),
        generationProtection: GenerationProtection = .directoryFile, onWork: @escaping @Sendable () -> Void = {}
    ) throws {
        guard key.bitCount == 256, maximumUsers > 0 else { throw ServiceError.invalidConfiguration("Invalid traffic statistics settings") }
        try fileSystem.createDirectory(directory, mode: 0o700)
        var configuration = configuration
        configuration.maxUsers = min(configuration.maxUsers, maximumUsers)
        self.directory = directory
        self.key = key
        self.configuration = configuration
        self.durable = durable
        self.clock = clock
        self.fileSystem = fileSystem
        self.protection = generationProtection
        let (opened, integrity) = Self.open(
            directory: directory, key: key, configuration: self.configuration, durable: durable, protection: generationProtection, allowRollback: false,
            clock: clock, fileSystem: fileSystem)
        store = opened
        self.integrity = integrity
        self.onWork = onWork
        recorder = TrafficRecorder(store: opened, clock: clock, onWork: onWork)
        builds = ProgramBuildLog(directory: directory, key: key, fileSystem: fileSystem)
        if builds.foundDamage { Log.error(.statistics, "The record of program builds could not be read and begins anew") }
    }

    private static func open(
        directory: URL, key: SymmetricKey, configuration: HistoryConfiguration, durable: Bool, protection: GenerationProtection,
        allowRollback: Bool, clock: any WallClock, fileSystem: any FileSystem
    ) -> (PersistentTrafficHistory?, Integrity) {
        do {
            let store = try PersistentTrafficHistory(
                directory: directory, key: key, configuration: configuration, durable: durable, generationProtection: protection,
                allowRollback: allowRollback, wallClock: clock, fileSystem: fileSystem)
            return (store, .ok)
        } catch TrafficStatsError.rollbackDetected(let recorded, let found) {
            Log.error(.statistics, "Statistics store is older than the recorded generation (rollback)")
            return (nil, .rollbackDetected(recorded: recorded, found: found))
        } catch let error as TrafficStatsError where error.isDamage {
            Log.error(.statistics, "Statistics store has the wrong key or is damaged")
            return (nil, .unavailable(damaged: true))
        } catch {
            Log.error(.statistics, "Statistics store could not be opened", detail: "\(error)")
            return (nil, .unavailable(damaged: false))
        }
    }

    /// Keeps the restored statistics after a rollback was detected: the person confirmed a deliberate restore. Resets the
    /// recorded generation to the restored store's.
    public func acceptRollback() async throws {
        guard case .rollbackDetected = integrity else { return }
        reopen(allowRollback: true)
        await recorder.attach(store)
        guard store != nil else { throw ServiceError.storageFailure }
    }
    private func reopen(allowRollback: Bool = false) {
        (store, integrity) = Self.open(
            directory: directory, key: key, configuration: configuration, durable: durable, protection: protection, allowRollback: allowRollback, clock: clock,
            fileSystem: fileSystem)
    }

    /// The way out of `.unavailable` for an erase: tries the store again, since what kept it closed may be over, and when its files are damaged
    /// puts an empty one in their place (`PersistentTrafficHistory.startAfresh`). A store that cannot be read for another reason is left alone.
    /// Returns whether it started afresh.
    private func recoverStore() async throws -> Bool {
        // What was queued before the erase does not belong in the new store.
        await recorder.drain()
        guard case .unavailable = integrity else { return false }
        reopen()
        var startedAfresh = false
        if case .unavailable(damaged: true) = integrity {
            do {
                try PersistentTrafficHistory.startAfresh(
                    directory: directory, key: key, configuration: configuration, durable: durable, generationProtection: protection, fileSystem: fileSystem)
            } catch {
                Log.error(.statistics, "The damaged statistics store could not be replaced", detail: "\(error)")
                throw ServiceError.storageFailure
            }
            reopen()
            startedAfresh = store != nil
        }
        if store != nil { await recorder.attach(store) }
        return startedAfresh
    }

    /// The geolocation source for connection rows and `geoSummary`. nil = none.
    public func setGeoProvider(_ provider: (any GeoLocationProviding)?) { geo = provider }
    public var geoProvider: (any GeoLocationProviding)? { geo }

    /// Events that could not be recorded (storage error, too many users, unusable store). Recording never blocks or fails a decision.
    public var droppedJobs: Int {
        get async { await recorder.droppedJobs }
    }

    /// Health of the statistics store, for a status RPC.
    public func status() async -> TrafficStoreStatus {
        let generation = await store?.generation
        let dropped = await recorder.droppedJobs
        switch integrity {
        case .ok: return TrafficStoreStatus(state: .ok, generation: generation, recordedGeneration: nil, foundGeneration: nil, droppedJobs: dropped)
        case .rollbackDetected(let recorded, let found):
            return TrafficStoreStatus(state: .rollbackDetected, generation: nil, recordedGeneration: recorded, foundGeneration: found, droppedJobs: dropped)
        case .unavailable:
            return TrafficStoreStatus(state: .unavailable, generation: nil, recordedGeneration: nil, foundGeneration: nil, droppedJobs: dropped)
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

    nonisolated var nowSeconds: Int64 { Int64(clock.now().timeIntervalSince1970) }

    public nonisolated func decisionMade(_ event: DecisionEvent) { recorder.enqueue(.decision(event)) }
    /// A provider report that the session accepted: byte deltas since the previous accepted report.
    public nonisolated func recordTraffic(userID: UInt32, flowID: String, bytesIn: UInt64, bytesOut: UInt64, closed: Bool) {
        recordReport(FlowReport(userID: userID, flowID: flowID, bytesIn: bytesIn, bytesOut: bytesOut, closed: closed))
    }
    /// A filter report the session accepted, with its disposition and sequence (the row's report state), which lists the flow in the
    /// `history` reply.
    public nonisolated func recordReport(
        userID: UInt32, flowID: String, disposition: Action, sequence: UInt64, bytesIn: UInt64, bytesOut: UInt64, closed: Bool
    ) {
        recordReport(
            FlowReport(
                userID: userID, flowID: flowID, bytesIn: bytesIn, bytesOut: bytesOut, closed: closed, disposition: disposition == .allow ? .allowed : .denied,
                sequence: sequence))
    }
    nonisolated func recordReport(_ report: FlowReport) { recorder.enqueue(.report(report, at: nowSeconds)) }
    /// Closes the rows of flows a provider connection admitted and that never reported closed: the connection ended (BUG-MON-03).
    nonisolated func closeFlows(_ flowIDs: [String], userID: UInt32) { recorder.enqueue(.close(userID: userID, flowIDs: flowIDs, at: nowSeconds)) }
    /// Drops usage statistics of deleted rules (time series and totals keep the history).
    public nonisolated func forgetRules(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        recorder.enqueue(.forgetRules(ids))
    }
    /// The DNS proxy answered a blocked name itself: a denied row without an address, and one more use of the rule.
    nonisolated func recordBlockedLookup(_ lookup: BlockedLookup) { recorder.enqueue(.blockedLookup(lookup, at: nowSeconds)) }
    /// A rule matched, and nothing else is to be kept of it: a blocked lookup that a rule hides from the monitor. Counts once in the rule usage.
    public nonisolated func recordRuleMatch(ruleID: String, userID: UInt32) { recorder.enqueue(.ruleMatch(ruleID: ruleID, userID: userID, at: nowSeconds)) }
    /// The `settings.monitor.recordHistory` switch, in order with the events around it. Off keeps nothing that names a program or a
    /// server on disk; the store keeps nameless totals and rule usage, and the monitor works from memory (history-store-design.md, 3).
    public nonisolated func setRecording(_ on: Bool) {
        builds.setRecording(on)
        recorder.enqueue(.recording(on))
    }
    /// Whether connections are recorded, after everything queued so far.
    public func isRecording() async -> Bool {
        await recorder.drain()
        return await recorder.recording
    }

    /// Returns when everything queued so far has been written.
    public func drain() async { await recorder.drain() }
    /// `drain()` plus the hides of "hide from monitor" rules. Queries call this first.
    /// - Parameter writingHides: puts them in the files now, for a stop; otherwise that happens at most once a minute.
    public func settle(writingHides: Bool = false) async { await recorder.settle(writingHides: writingHides) }

    /// Seconds until the host has to call `settle` and `saveBuilds` for what waits; nil while nothing does.
    public func secondsUntilDue() async -> TimeInterval? {
        let build = builds.unsavedSince.map { min(max(Double($0) + Self.buildSaveDelay - clock.now().timeIntervalSince1970, 0), Self.buildSaveDelay) }
        return [build, await recorder.secondsUntilDue()].compactMap { $0 }.min()
    }

    /// The store's state and, while recording is off, the live store's, after everything queued so far.
    private func settled() async throws -> (store: TrafficHistory, live: TrafficHistory?) {
        await recorder.settle()
        let history = await (try requireStore()).history
        return (history, await recorder.live)
    }

    /// The recorded history alone, after everything queued so far.
    func settledStore() async throws -> TrafficHistory { try await settled().store }

    // MARK: queries (scoped to one user unless the caller has been authorized for more, with the system accounts or with everyone)

    public func top(userID: UInt32, systemAccounts: Bool = false, _ query: TrafficTopQuery) async throws -> [TrafficRank] {
        guard let kind = TrafficQueryMapping.counterKind(query.dimension), kind != .all, kind != .hidden,
            query.windowSeconds.map(TrafficQueryMapping.isValid(window:)) ?? true, (1...1000).contains(query.limit)
        else { throw ServiceError.invalidConfiguration("Invalid top-list query") }
        let (store, live) = try await settled()
        return TrafficQueryMapping.top(
            store, live: live, kind: kind, windowSeconds: query.windowSeconds, metric: TrafficQueryMapping.metric(query.metric), limit: query.limit,
            now: nowSeconds, scope: .visible(to: userID, systemAccounts: systemAccounts, in: store, live)
        ).map { TrafficRank(name: $0.name, totals: TrafficQueryMapping.totals($0.counters)) }
    }

    public func series(userID: UInt32, systemAccounts: Bool = false, _ query: TrafficSeriesQuery) async throws -> [TrafficSeriesPoint] {
        guard let kind = TrafficQueryMapping.counterKind(query.dimension), query.name.utf8.count <= 4096, TrafficQueryMapping.isValid(series: query)
        else { throw ServiceError.invalidConfiguration("Invalid time-series query") }
        let (store, live) = try await settled()
        return TrafficQueryMapping.series(
            store, live: live, kind: kind, name: query.name, from: query.from, to: query.to, step: query.step,
            scope: .visible(to: userID, systemAccounts: systemAccounts, in: store, live)
        )
        .map { TrafficSeriesPoint(start: $0.start, totals: TrafficQueryMapping.totals($0.counters)) }
    }

    public func connections(userID: UInt32, _ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] {
        try await connections(viewer: userID, includeOtherUsers: false, query)
    }

    /// Connections of the viewer, with those of the system accounts when `systemAccounts`, or of every user when `includeOtherUsers` (the
    /// caller has already decided that the viewer may see them). Rows carry their `userID`.
    public func connections(
        viewer: UInt32, includeOtherUsers: Bool, systemAccounts: Bool = false, _ query: TrafficConnectionsQuery
    ) async throws -> [TrafficConnectionRow] {
        let filter = try TrafficQueryMapping.filter(query)
        let (store, live) = try await settled()
        var geoCache: [String: TrafficLocation?] = [:]
        let geo = self.geo
        return TrafficQueryMapping.connections(
            store, live: live, matching: filter, sort: TrafficQueryMapping.sort(query.sort), limit: query.limit, offset: query.offset,
            scope: includeOtherUsers ? .all : .visible(to: viewer, systemAccounts: systemAccounts, in: store, live)
        ).map { TrafficQueryMapping.row($0, location: GeoSummaryBuilder.location(for: $0.remoteAddress, using: geo, cache: &geoCache)) }
    }

    /// Destination pairs of the same users as `connections`: which program talked to which server, kept for good. Rows carry their `userID`
    /// and the place of their latest address.
    public func destinations(
        viewer: UInt32, includeOtherUsers: Bool, systemAccounts: Bool = false, _ query: TrafficDestinationsQuery
    ) async throws -> [TrafficDestinationRow] {
        let filter = try TrafficQueryMapping.filter(query, now: nowSeconds)
        let (store, _) = try await settled()
        var geoCache: [String: TrafficLocation?] = [:]
        let geo = self.geo
        return store.destinations(
            matching: filter, sort: TrafficQueryMapping.sort(query.sort), limit: query.limit, offset: query.offset,
            scope: includeOtherUsers ? .all : .visible(to: viewer, systemAccounts: systemAccounts, in: store)
        ).map { TrafficQueryMapping.row($0, location: GeoSummaryBuilder.location(for: $0.remoteAddress, using: geo, cache: &geoCache)) }
    }

    /// Connections and bytes per country or place over a window, for the world map. Same user separation as `connections`. A window up
    /// to the row retention reads the connection rows, and so does one that asks for active connections only. A longer window reads the
    /// destination table: each pair seen within it counts with its whole record, at the place of its latest address.
    public func geoSummary(
        viewer: UInt32, includeOtherUsers: Bool, systemAccounts: Bool = false, _ query: TrafficGeoSummaryQuery
    ) async throws -> TrafficGeoSummary {
        let window = query.windowSeconds ?? 3600
        guard TrafficQueryMapping.isValid(window: window), (1...2_000).contains(query.limit) else {
            throw ServiceError.invalidConfiguration("Invalid geo summary query")
        }
        var builder = GeoSummaryBuilder(groupBy: query.groupBy, databaseAvailable: geo != nil)
        let limit = GeoSummaryBuilder.rowLimit
        let (store, live) = try await settled()
        let scope: UserScope = includeOtherUsers ? .all : .visible(to: viewer, systemAccounts: systemAccounts, in: store, live)
        var geoCache: [String: TrafficLocation?] = [:]
        let geo = self.geo
        let examined: Int
        if window > configuration.connectionRetentionSeconds, query.activeOnly != true {
            var filter = TrafficDestinationsQuery()
            filter.windowSeconds = window
            filter.process = query.process
            filter.outcome = query.outcome
            let pairs = store.destinations(matching: try TrafficQueryMapping.filter(filter, now: nowSeconds), limit: limit, scope: scope)
            builder.add(pairs.map { TrafficQueryMapping.row($0, location: GeoSummaryBuilder.location(for: $0.remoteAddress, using: geo, cache: &geoCache)) })
            examined = pairs.count
        } else {
            var filter = TrafficConnectionsQuery()
            filter.process = query.process
            filter.outcome = query.outcome
            filter.activeOnly = query.activeOnly
            filter.seenSince = nowSeconds - window
            let rows = TrafficQueryMapping.connections(
                store, live: live, matching: try TrafficQueryMapping.filter(filter), sort: .lastSeenDescending, limit: limit, offset: 0, scope: scope)
            builder.add(rows.map { TrafficQueryMapping.row($0, location: GeoSummaryBuilder.location(for: $0.remoteAddress, using: geo, cache: &geoCache)) })
            examined = rows.count
        }
        return builder.summary(windowSeconds: window, limit: query.limit, truncated: examined == limit, geo: geo)
    }

    public func overview(userID: UInt32, systemAccounts: Bool = false) async throws -> TrafficOverview {
        let (store, live) = try await settled()
        let scope = UserScope.visible(to: userID, systemAccounts: systemAccounts, in: store, live)
        var active = ConnectionFilter()
        active.activeOnly = true
        let open = TrafficQueryMapping.connections(store, live: live, matching: active, sort: .lastSeenDescending, limit: 50_000, offset: 0, scope: scope)
        return TrafficOverview(
            all: TrafficQueryMapping.totals(TrafficQueryMapping.counters(store, live: live, kind: .all, scope: scope)),
            hidden: TrafficQueryMapping.totals(TrafficQueryMapping.counters(store, live: live, kind: .hidden, scope: scope)),
            activeConnections: open.count, watermark: max(store.now, live?.now ?? 0))
    }

    /// Usage of every rule: the latest match and the count. `userID` limits it to one user, with the system accounts when `systemAccounts`;
    /// nil is the merged view of everyone (rules are system wide).
    public func ruleUsage(userID: UInt32? = nil, systemAccounts: Bool = false) async throws -> [RuleUsageEntry] {
        let (store, _) = try await settled()
        let usage = store.allRuleUsage(scope: userID.map { .visible(to: $0, systemAccounts: systemAccounts, in: store) } ?? .all)
        return usage.map { RuleUsageEntry(ruleID: $0.key, lastMatch: $0.value.lastMatch, matchCount: $0.value.matchCount) }.sorted { $0.ruleID < $1.ruleID }
    }

    /// The caller's connection history in the shape of the legacy `history` reply (`HistorySnapshotProjection`).
    public func historySnapshot(userID: UInt32, systemAccounts: Bool = false) async throws -> UserHistorySnapshot {
        let (store, live) = try await settled()
        return HistorySnapshotProjection.snapshot(
            userID: userID, scope: .visible(to: userID, systemAccounts: systemAccounts, in: store, live), store: store, live: live,
            now: max(nowSeconds, store.now))
    }

    /// Hides the user's own connections by flow ID, and those of the system accounts when `systemAccounts`. Unknown or foreign IDs are ignored.
    /// Returns how many were hidden.
    @discardableResult
    public func hide(userID: UInt32, systemAccounts: Bool = false, flowIDs: [String]) async throws -> Int {
        guard flowIDs.count <= 10_000 else { throw ServiceError.invalidConfiguration("Too many connections") }
        // The files are written once, below, with what rules have hidden since.
        await recorder.settleInMemory()
        let store = try requireStore()
        // Only the user IDs are kept: a copy of the histories would make hiding in them copy their rows.
        var users = await store.history.users
        users += await recorder.live?.users ?? []
        let scope = UserScope.visible(to: userID, systemAccounts: systemAccounts, among: users)
        let inLive = await recorder.hideLive(flowIDs, scope: scope)
        // One that is saved too is one row of the list, so it counts once.
        let onlyLive = inLive.isEmpty ? 0 : Self.count(inLive, missingIn: await store.history)
        return try await store.hide(connectionIDs: flowIDs, scope: scope) + onlyLive
    }
    private static func count(_ flowIDs: [String], missingIn history: TrafficHistory) -> Int {
        let users = history.users
        return flowIDs.count { id in !users.contains { history.ledger(of: id, userID: $0) != nil } }
    }

    /// Erases the recorded history of every user, in the store and in the memory-only view, and commits that to disk before it returns
    /// (history-store-design.md, section 9, answer 2). Rule usage stays unless the request asks for it too. Recording goes on as before, and
    /// a damaged store starts afresh.
    public func eraseHistory(_ request: EraseHistoryRequest) async throws -> EraseHistoryResult {
        let startedAfresh = try await recoverStore()
        let store = try requireStore()
        try builds.erase()
        if startedAfresh {
            await recorder.forgetFlows()
            Log.notice(.statistics, "The damaged statistics store was replaced by an empty one")
            return EraseHistoryResult(connections: 0, destinations: 0, ruleUsage: 0, generation: await store.generation)
        }
        let erased = try await recorder.erase(in: store, includingRuleUsage: request.includeRuleUsage == true)
        Log.notice(.statistics, "Recorded history erased", detail: "\(erased.connections) connections, \(erased.destinations) destinations")
        return EraseHistoryResult(
            connections: erased.connections, destinations: erased.destinations, ruleUsage: erased.ruleUsage, generation: await store.generation)
    }

    /// Imports the retired connection history's archive into the store and makes it durable (history-store-design.md, section 4).
    public func importLegacyHistory(_ archive: LegacyConnectionHistoryArchive) async throws -> LegacyImportReport {
        await recorder.settle()
        return try await requireStore().importLegacy(archive)
    }

    /// The whole history, every user's. Not public: a caller outside the service gets rows through the calls that filter by user.
    func wholeHistory() async throws -> TrafficHistory? {
        await recorder.settle()
        guard let store else { return nil }
        return await store.history
    }
}

extension UserScope {
    /// The rows of `viewer`, with those of the system accounts among the users of `histories` when `systemAccounts`.
    static func visible(to viewer: UInt32, systemAccounts: Bool, in histories: TrafficHistory?...) -> UserScope {
        visible(to: viewer, systemAccounts: systemAccounts, among: systemAccounts ? histories.flatMap { $0?.users ?? [] } : [])
    }
    fileprivate static func visible(to viewer: UInt32, systemAccounts: Bool, among users: [UInt32]) -> UserScope {
        systemAccounts ? .users(Set(users.filter(SystemAccounts.contains)).union([viewer])) : .user(viewer)
    }
}
