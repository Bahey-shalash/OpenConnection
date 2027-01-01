import Clocks
import Foundation
import PolicyCore
import PolicyWire
import TrafficStats

/// A provider report the session accepted, as the statistics record it: the byte deltas since the previous accepted report and,
/// for a report of the filter, what it said it did and its sequence (history-store-design.md, section 5).
struct FlowReport: Sendable {
    var userID: UInt32
    var flowID: String
    var bytesIn: UInt64
    var bytesOut: UInt64
    var closed: Bool
    /// The disposition the filter reported; nil for a byte count without a report state (`TrafficStatsHub.recordTraffic`).
    var disposition: Outcome?
    var sequence: UInt64 = 0
    /// The flow, when the service has not decided it yet (a prompt the filter gave up waiting for): the report opens its row with the
    /// reported disposition, and the decision that follows finds it open.
    var undecided: Flow? = nil
}

/// Feeds the statistics store in arrival order (SRP-SVC-09): the coordinator's final decisions, the filter's accepted reports, the
/// flows a provider connection leaves open, lookups the DNS proxy refused, deleted rules and the recording switch.
///
/// - A decision opens the connection with its detail; only when the store refuses the open is the rule match recorded on its own,
///   so a decision is counted once in the rule usage.
/// - A report becomes one journal record: its bytes, its close and its report state. A report with no new bytes keeps a quiet flow's
///   row alive with a zero-byte data event, at most once an hour (BUG-MON-03).
/// - A connection that never reports is closed once its process is gone (`SilentFlows`).
/// - A blocked lookup is a denied row without an address, so what a list stops before it is a connection is in the history too (`BlockedLookups`).
/// - While recording is off (history-store-design.md, section 3), the store gets only nameless `all` counts and rule usage, and the
///   connections go to a memory-only `TrafficHistory` for the live monitor, which is lost at restart and when recording resumes. A row
///   recorded before that is still closed, or it would show as open for days; its end is when recording stopped.
/// - "Hide from monitor" rules hide their connections at the next `settle()`. The files follow at most once in `hideWriteInterval` and at a
///   stop, because that rewrites the whole snapshot. A crash in between brings back the connections hidden since.
/// - Jobs are written together: they wait for the host's regular tick (a second), a query, a stop or a full batch, and a batch is one
///   journal record with one sync. A crash loses at most what came since the last tick.
/// Recording never blocks or fails a decision or a report: what cannot be written, or finds the queue full, is counted in `droppedJobs`.
actor TrafficRecorder {
    enum Job: Sendable {
        case decision(DecisionEvent)
        case report(FlowReport, at: Int64)
        case close(userID: UInt32, flowIDs: [String], at: Int64)
        case closeSilent(flowIDs: [String])
        case forgetRules([String])
        case ruleMatch(ruleID: String, userID: UInt32, at: Int64)
        case blockedLookup(BlockedLookup, at: Int64)
        case recording(Bool)

        var isAboutConnections: Bool {
            switch self {
            case .decision, .report, .close, .closeSilent, .ruleMatch, .blockedLookup: true
            case .forgetRules, .recording: false
            }
        }
    }
    /// The operations of consecutive jobs, for one journal record.
    private struct Batch {
        var operations: [HistoryOperation] = []
        var jobs = 0
        /// The match to record for the rule of an open the store refuses, by the operation's place.
        var ruleMatches: [Int: HistoryOperation] = [:]
    }
    private struct FlowKey: Hashable {
        var userID: UInt32
        var flowID: String
    }

    /// Jobs in one journal record; this many queued ones are written without waiting for the tick.
    static let batchLimit = 512
    /// A report with no new bytes refreshes its flow's row at most this often.
    static let quietDataSeconds: Int64 = 3_600
    /// Least time between two compactions for rules that hide.
    static let hideWriteInterval: TimeInterval = 60
    /// Flows whose last data time is kept; past it, the entries older than the row retention go.
    static let trackedFlowLimit = 100_000

    private nonisolated let queue = TrafficJobQueue()
    private let clock: any WallClock
    private let onWork: @Sendable () -> Void
    private var store: PersistentTrafficHistory?
    private(set) var recording = true
    /// The memory-only store of the live monitor while recording is off; nil while it is on.
    private(set) var live: TrafficHistory?
    /// While recording is off: when that began, and the flows whose rows were open then.
    private var pausedAt: Int64 = 0
    private var openWhenPaused: Set<FlowKey> = []
    /// The connections that run and have no open row, because the filter announced them while recording was off. Their bytes count without a name.
    private var withoutRow: Set<FlowKey> = []
    /// The store may still hold open rows of a service that was killed.
    private var mayHoldLeftovers = true
    private var pendingHides: [UInt32: Set<String>] = [:]
    /// Uptime of the last compaction for hides.
    private var hidesWrittenAt: TimeInterval?
    private var pumping = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var lastData: [FlowKey: Int64] = [:]
    private var silent = SilentFlows()
    private var lookups = BlockedLookups(run: UUID().uuidString)
    private var failedJobs = 0
    private var batch = Batch()
    /// Jobs that could not be recorded (storage error, too many users, unusable store, full queue).
    var droppedJobs: Int { failedJobs + queue.dropped }

    /// - Parameter onWork: called when `secondsUntilDue` became 0 because something arrived.
    init(store: PersistentTrafficHistory?, clock: any WallClock, onWork: @escaping @Sendable () -> Void = {}) {
        self.store = store
        self.clock = clock
        self.onWork = onWork
    }

    /// The store to write from now on: the one opened after an accepted rollback or in place of a damaged one.
    func attach(_ store: PersistentTrafficHistory?) { (self.store, mayHoldLeftovers) = (store, true) }

    nonisolated func enqueue(_ job: Job) {
        switch queue.push(job) {
        case .first: onWork()
        case .batchIsFull: Task { await self.pump() }
        case .queued, .dropped: break
        }
    }

    private func pump() async {
        guard !pumping else { return }
        pumping = true
        await closeLeftovers()
        while case let jobs = queue.takeAll(), !jobs.isEmpty {
            for job in jobs { await process(job) }
            await writeBatch()
        }
        pumping = false
        let ready = idleWaiters
        idleWaiters.removeAll()
        for waiter in ready { waiter.resume() }
    }

    /// Closes what an earlier run left open, when it was last heard of: a killed service closes nothing, and its rows would show as open for days.
    /// Before the first job, because the filter admits again what still runs and that opens the row again. Tried once: later it would close those.
    private func closeLeftovers() async {
        guard mayHoldLeftovers, let store else { return }
        mayHoldLeftovers = false
        var open = ConnectionFilter()
        open.activeOnly = true
        let rows = await store.history.connections(matching: open, limit: .max)
        for start in stride(from: 0, to: rows.count, by: Self.batchLimit) {
            let closes = rows[start..<min(start + Self.batchLimit, rows.count)]
                .map { HistoryOperation.event(.close(at: $0.lastSeen, connectionID: $0.connectionID, userID: $0.userID)) }
            do { try await store.record(closes) } catch { failedJobs += closes.count }
        }
    }

    /// Returns when everything queued so far has been written.
    func drain() async {
        while !queue.isEmpty || pumping || (mayHoldLeftovers && store != nil) {
            if pumping { await withCheckedContinuation { idleWaiters.append($0) } } else { await pump() }
        }
    }

    /// `drain()` plus the hides of "hide from monitor" rules, which the files get when it is time or, at a stop, at once. A compaction that
    /// fails is tried again at the next settle (BUG-SVC-06).
    func settle(writingHides atOnce: Bool = false) async {
        await settleInMemory()
        await writeHides(atOnce: atOnce)
    }

    /// `drain()` plus the hides, for the store in memory only: for a caller that compacts right after, which writes them too.
    func settleInMemory() async {
        await drain()
        // Taken before the first suspension, so ids added meanwhile wait for the next settle.
        let batch = pendingHides
        pendingHides.removeAll()
        for (userID, ids) in batch {
            live?.hide(connectionIDs: Array(ids), userID: userID)
            await store?.hideInMemory(connectionIDs: Array(ids), userID: userID)
        }
    }

    /// Seconds until `settle` has something to write; nil while nothing waits.
    func secondsUntilDue() async -> TimeInterval? {
        guard queue.isEmpty, pendingHides.isEmpty else { return 0 }
        guard let store, await store.hasUnwrittenChanges else { return nil }
        return hidesWrittenAt.map { max($0 + Self.hideWriteInterval - clock.uptime(), 0) } ?? 0
    }

    private func writeHides(atOnce: Bool) async {
        let isDue = hidesWrittenAt.map { clock.uptime() - $0 >= Self.hideWriteInterval } ?? true
        guard atOnce || isDue, let store, await store.hasUnwrittenChanges else { return }
        do {
            try await store.compact()
            hidesWrittenAt = clock.uptime()
        } catch {
            failedJobs += 1
            Log.error(.statistics, "Hiding connections from the monitor could not be written; tried again at the next settle", detail: "\(error)")
        }
    }

    /// Erases the history of every user in `store` (`PersistentTrafficHistory.eraseHistory`) and clears the memory-only view, after
    /// everything queued so far, together with what the recorder remembers of flows. The recording switch stays as it was.
    func erase(in store: PersistentTrafficHistory, includingRuleUsage: Bool) async throws -> ErasedHistory {
        await settle()
        forgetFlows()
        return try await store.eraseHistory(includingRuleUsage: includingRuleUsage)
    }

    /// Clears the memory-only view and what the recorder remembers of flows, for an erase.
    func forgetFlows() {
        pendingHides.removeAll()
        lastData.removeAll()
        silent.removeAll()
        lookups.forget()
        withoutRow.removeAll()
        if live != nil { live = try? TrafficHistory(configuration: Self.liveConfiguration) }
    }

    /// Hides connections in the live store; the caller hides them in the persistent one. Returns the ones it held.
    func hideLive(_ ids: [String], scope: UserScope) -> [String] {
        // Read in place: a copy of the store would make hiding in it copy its rows.
        let held = live?.connectionIDs(among: ids, scope: scope) ?? []
        live?.hide(connectionIDs: held, scope: scope)
        return held
    }

    private func process(_ job: Job) async {
        if case .recording(let on) = job {
            // What came before the switch is written as it was recorded.
            await writeBatch()
            return await switchRecording(on)
        }
        guard let store else {
            failedJobs += 1
            return
        }
        live?.follow(clock: Int64(clock.now().timeIntervalSince1970))
        switch job {
        case .decision(let event): record(event)
        case .report(let report, let at): record(report, at: at)
        case .close(let userID, let ids, let at): close(ids, userID: userID, at: at)
        case .closeSilent(let ids): closeSilent(ids)
        case .ruleMatch(let ruleID, let userID, let at): batch.operations.append(.ruleMatch(ruleID: ruleID, at: at, userID: userID))
        case .blockedLookup(let lookup, let at): record(lookup, at: at)
        case .forgetRules(let ids):
            await writeBatch()
            do { try await store.forgetRules(ids) } catch { failedJobs += 1 }
            return
        case .recording: break
        }
        batch.jobs += 1
        if batch.jobs >= Self.batchLimit { await writeBatch() }
    }

    /// Writes what the jobs so far came to. A failed write loses the batch, never a decision.
    private func writeBatch() async {
        let full = batch
        batch = Batch()
        guard !full.operations.isEmpty, let store else { return }
        do {
            let refusals = try await store.record(full.operations)
            let matches = full.ruleMatches.sorted { $0.key < $1.key }.filter { refusals[$0.key] != nil }.map(\.value)
            let rest = matches + zip(full.operations, refusals).compactMap(Self.nameless)
            if !rest.isEmpty { try await store.record(rest) }
        } catch { failedJobs += full.jobs }
    }

    private func switchRecording(_ on: Bool) async {
        guard on != recording else { return }
        recording = on
        var open = ConnectionFilter()
        open.activeOnly = true
        let rows = on ? [] : await store?.history.connections(matching: open, limit: .max) ?? []
        openWhenPaused = Set(rows.map { FlowKey(userID: $0.userID, flowID: $0.connectionID) })
        pausedAt = Int64(clock.now().timeIntervalSince1970)
        // The rows so far are in the other store.
        lookups.forget()
        live = on ? nil : try? TrafficHistory(configuration: Self.liveConfiguration)
        Log.notice(.statistics, on ? "Connection history recording resumed" : "Connection history recording paused; the monitor keeps memory only")
    }

    private func record(_ event: DecisionEvent) {
        // A cancelled prompt belongs to a process that ended before any verdict; it is neither allowed nor denied traffic.
        guard event.source != .cancelled else { return }
        var open = Self.openEvent(for: event)
        guard open.outcome != .denied || !lookups.isEcho(event.flow, at: open.at) else { return }
        let rule = event.decision.ruleID
        let key = FlowKey(userID: open.userID, flowID: open.connectionID)
        track(key, at: open.at)
        silent.add(event.flow, row: open, at: clock.uptime())
        let match = rule.map { HistoryOperation.ruleMatch(ruleID: $0, at: open.at, userID: open.userID) }
        if recording {
            withoutRow.remove(key)
            // One that is known was counted before. It opens its row again, or gets one that counts nothing.
            open.wasCounted = event.isKnown
            if !event.isKnown { batch.ruleMatches[batch.operations.count] = match }
            batch.operations.append(.event(open))
        } else {
            live?.apply(.event(open))
            if open.outcome == .allowed, !openWhenPaused.contains(key) { withoutRow.insert(key) }
            // Without rows a connection that is known would count anew each time.
            if !event.isKnown {
                batch.operations.append(.event(.nameless(.open, at: open.at, outcome: open.outcome, userID: open.userID)))
                if let match { batch.operations.append(match) }
            }
        }
        if event.decision.hideFromMonitor { pendingHides[open.userID, default: []].insert(open.connectionID) }
    }

    /// A row that opens and closes at once. Seen again it opens and closes once more, which the store counts as the same connection.
    private func record(_ lookup: BlockedLookup, at: Int64) {
        let match = HistoryOperation.ruleMatch(ruleID: lookup.ruleID, at: at, userID: lookup.userID)
        let place = lookups.place(of: lookup, at: at)
        guard let id = place.rowID else { return batch.operations.append(match) }
        let open = TrafficEvent.open(
            at: at, connectionID: id, codeIdentity: lookup.processPath, host: lookup.name, ruleID: lookup.ruleID, outcome: .denied, userID: lookup.userID,
            detail: ConnectionDetail(processInstanceID: "", verifiedHostnames: [lookup.name], transport: .other, direction: .outgoing, startedAt: at))
        let row = [HistoryOperation.event(open), .event(.close(at: at, connectionID: id, userID: lookup.userID))]
        // The first open of a row counts for its rule by itself.
        let countsItself = recording && place.isNew
        if countsItself { batch.ruleMatches[batch.operations.count] = match }
        if recording {
            batch.operations += row
        } else {
            for operation in row { live?.apply(operation) }
            if place.isNew { batch.operations.append(.event(.nameless(.open, at: at, outcome: .denied, userID: lookup.userID))) }
        }
        if !countsItself { batch.operations.append(match) }
    }

    private func record(_ report: FlowReport, at: Int64) {
        let key = FlowKey(userID: report.userID, flowID: report.flowID)
        var ops: [HistoryOperation] = []
        if let flow = report.undecided {
            ops.append(
                .event(Self.openEvent(flow: flow, ruleID: nil, outcome: report.disposition ?? .unknown, at: Date(timeIntervalSince1970: TimeInterval(at)))))
        }
        if let row = silent.reported(report.flowID, at: at) { ops.append(.event(row)) }
        let quietLongEnough = lastData[key].map { at - $0 >= Self.quietDataSeconds } ?? true
        if report.bytesIn > 0 || report.bytesOut > 0 || quietLongEnough {
            ops.append(.event(.data(at: at, connectionID: report.flowID, bytesIn: report.bytesIn, bytesOut: report.bytesOut, userID: report.userID)))
            track(key, at: at)
        }
        if report.closed {
            ops.append(.event(.close(at: at, connectionID: report.flowID, userID: report.userID)))
            lastData.removeValue(forKey: key)
        }
        if let disposition = report.disposition {
            let state = ReportState(disposition: disposition, sequence: report.sequence, reportedAt: at)
            ops.append(.report(connectionID: report.flowID, state: state, userID: report.userID))
        }
        let hasNoRow = report.closed ? withoutRow.remove(key) != nil : withoutRow.contains(key)
        guard !ops.isEmpty else { return }
        if recording, !hasNoRow {
            batch.operations += ops
        } else {
            for op in ops { live?.apply(op) }
            if report.closed { closeRecorded(key) }
            guard report.bytesIn > 0 || report.bytesOut > 0 else { return }
            batch.operations.append(.event(.nameless(.data, at: at, bytesIn: report.bytesIn, bytesOut: report.bytesOut, userID: report.userID)))
        }
    }

    /// The flows a closed provider connection admitted and the filter never reported closed (BUG-MON-03).
    private func close(_ ids: [String], userID: UInt32, at: Int64) {
        guard !ids.isEmpty else { return }
        for key in ids.map({ FlowKey(userID: userID, flowID: $0) }) {
            lastData.removeValue(forKey: key)
            withoutRow.remove(key)
            silent.remove(key.flowID)
        }
        let ops = ids.map { HistoryOperation.event(.close(at: at, connectionID: $0, userID: userID)) }
        guard !recording else { return batch.operations += ops }
        for op in ops { live?.apply(op) }
        for id in ids { closeRecorded(FlowKey(userID: userID, flowID: id)) }
    }

    private func closeSilent(_ ids: [String]) {
        for close in ids.compactMap({ silent.close($0) }) {
            if recording { batch.operations.append(.event(close)) }
            // The live store takes nothing older than a day.
            if live?.apply(.event(close)) == .tooOld {
                live?.apply(.event(.close(at: Int64(clock.now().timeIntervalSince1970), connectionID: close.connectionID, userID: close.userID)))
            }
            closeRecorded(FlowKey(userID: close.userID, flowID: close.connectionID))
        }
    }

    /// Closes the row of a flow recorded before recording went off.
    private func closeRecorded(_ key: FlowKey) {
        guard openWhenPaused.remove(key) != nil else { return }
        batch.operations.append(.event(.close(at: pausedAt, connectionID: key.flowID, userID: key.userID)))
    }

    private func track(_ key: FlowKey, at: Int64) {
        lastData[key] = at
        if lastData.count > Self.trackedFlowLimit { lastData = lastData.filter { at - $0.value < 259_200 } }
    }
}

extension TrafficRecorder {
    /// Closes the rows of the connections that never reported and whose process is gone, and returns them. Cheap to call on every tick.
    func closeEnded(isAlive: @Sendable (String) -> Bool?) async -> [String] {
        await drain()
        let ended = silent.ended(at: clock.uptime(), isAlive: isAlive)
        guard !ended.isEmpty else { return [] }
        // In order with the reports that wait.
        enqueue(.closeSilent(flowIDs: ended))
        await drain()
        return ended.filter(silent.isClosed)
    }

    /// The live store while recording is off: today's first three tiers (1 s for 5 minutes, 10 s for an hour, 1 minute for a day)
    /// and closed rows kept 5 minutes. A connection that is open and quiet stays, or what it transfers later would show nowhere.
    static var liveConfiguration: HistoryConfiguration {
        var configuration = HistoryConfiguration()
        configuration.tiers = Array(HistoryConfiguration.threeDayTiers.prefix(3))
        configuration.openRetentionSeconds = configuration.connectionRetentionSeconds
        configuration.connectionRetentionSeconds = 300
        configuration.longestSilence = quietDataSeconds
        return configuration
    }
}
