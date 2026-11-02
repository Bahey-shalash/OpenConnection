import Foundation
import PolicyCore
import PolicyWire
import Synchronization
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
/// flows a provider connection leaves open, DNS-proxy rule matches, deleted rules and the recording switch.
///
/// - A decision opens the connection with its detail; only when the store refuses the open is the rule match recorded on its own,
///   so a decision is counted once in the rule usage.
/// - A report becomes one journal record: its bytes, its close and its report state. A report with no new bytes keeps a quiet flow's
///   row alive with a zero-byte data event, at most once an hour (BUG-MON-03).
/// - While recording is off (history-store-design.md, section 3), the store gets only nameless `all` counts and rule usage, and the
///   connections go to a memory-only `TrafficHistory` for the live monitor, which is lost at restart and when recording resumes.
/// - "Hide from monitor" rules hide their connections at the next `settle()`, in one batch per user, because a hide compacts.
/// Recording never blocks or fails a decision or a report: what cannot be written is counted in `droppedJobs`.
actor TrafficRecorder {
    enum Job: Sendable {
        case decision(DecisionEvent)
        case report(FlowReport, at: Int64)
        case close(userID: UInt32, flowIDs: [String], at: Int64)
        case forgetRules([String])
        case ruleMatch(ruleID: String, userID: UInt32, at: Int64)
        case recording(Bool)
    }
    /// The jobs in arrival order. A lock rather than actor state, so `decisionMade` can enqueue from inside the coordinator without
    /// waiting for this actor.
    private final class Queue: Sendable {
        private let jobs = Mutex<[Job]>([])
        func push(_ job: Job) { jobs.withLock { $0.append(job) } }
        func pop() -> Job? { jobs.withLock { $0.isEmpty ? nil : $0.removeFirst() } }
        var isEmpty: Bool { jobs.withLock { $0.isEmpty } }
    }
    private struct FlowKey: Hashable {
        var userID: UInt32
        var flowID: String
    }

    /// A report with no new bytes refreshes its flow's row at most this often.
    static let quietDataSeconds: Int64 = 3_600
    /// Flows whose last data time is kept; past it, the entries older than the row retention go.
    static let trackedFlowLimit = 100_000
    /// The live store while recording is off: today's first three tiers (1 s for 5 minutes, 10 s for an hour, 1 minute for a day)
    /// and rows kept 5 minutes after their last traffic.
    static var liveConfiguration: HistoryConfiguration {
        var configuration = HistoryConfiguration()
        configuration.tiers = Array(HistoryConfiguration.threeDayTiers.prefix(3))
        configuration.connectionRetentionSeconds = 300
        return configuration
    }

    private nonisolated let queue = Queue()
    private var store: PersistentTrafficHistory?
    private(set) var recording = true
    /// The memory-only store of the live monitor while recording is off; nil while it is on.
    private(set) var live: TrafficHistory?
    private var pendingHides: [UInt32: Set<String>] = [:]
    /// Users whose last hide failed; their kept ids are retried and written at the next settle.
    private var failedHideUsers = Set<UInt32>()
    private var pumping = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var lastData: [FlowKey: Int64] = [:]
    /// Jobs that could not be recorded (storage error, too many users, unusable store).
    private(set) var droppedJobs = 0

    init(store: PersistentTrafficHistory?) { self.store = store }

    /// The store to write from now on: the reopened one after an accepted rollback.
    func attach(_ store: PersistentTrafficHistory?) { self.store = store }

    nonisolated func enqueue(_ job: Job) {
        queue.push(job)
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
    func drain() async {
        while !queue.isEmpty || pumping {
            if pumping { await withCheckedContinuation { idleWaiters.append($0) } } else { await pump() }
        }
    }

    /// `drain()` plus the batched hides of "hide from monitor" rules.
    func settle() async {
        await drain()
        // Taken before the first suspension, so ids added meanwhile wait for the next settle. A user whose hide fails keeps its ids
        // for the next settle (BUG-SVC-06).
        let batch = pendingHides
        pendingHides.removeAll()
        for (userID, ids) in batch where !ids.isEmpty {
            live?.hide(connectionIDs: Array(ids), userID: userID)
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

    /// Erases the history of every user in `store` (`PersistentTrafficHistory.eraseHistory`) and clears the memory-only view, after
    /// everything queued so far, together with what the recorder remembers of flows. The recording switch stays as it was.
    func erase(in store: PersistentTrafficHistory, includingRuleUsage: Bool) async throws -> ErasedHistory {
        await settle()
        pendingHides.removeAll()
        failedHideUsers.removeAll()
        lastData.removeAll()
        if live != nil { live = try? TrafficHistory(configuration: Self.liveConfiguration) }
        return try await store.eraseHistory(includingRuleUsage: includingRuleUsage)
    }

    /// Hides connections in the live store; the caller hides them in the persistent one. Returns how many it held.
    func hideLive(_ ids: [String], userID: UInt32) -> Int { live?.hide(connectionIDs: ids, userID: userID) ?? 0 }

    private func process(_ job: Job) async {
        if case .recording(let on) = job { return switchRecording(on) }
        guard let store else {
            droppedJobs += 1
            return
        }
        do {
            switch job {
            case .decision(let event): try await record(event, in: store)
            case .report(let report, let at): try await record(report, at: at, in: store)
            case .close(let userID, let ids, let at): try await close(ids, userID: userID, at: at, in: store)
            case .forgetRules(let ids): for id in ids { try await store.forgetRule(id) }
            case .ruleMatch(let ruleID, let userID, let at): try await store.recordRuleMatch(ruleID: ruleID, at: at, userID: userID)
            case .recording: break
            }
        } catch { droppedJobs += 1 }
    }

    private func switchRecording(_ on: Bool) {
        guard on != recording else { return }
        recording = on
        live = on ? nil : try? TrafficHistory(configuration: Self.liveConfiguration)
        Log.notice(.statistics, on ? "Connection history recording resumed" : "Connection history recording paused; the monitor keeps memory only")
    }

    private func record(_ event: DecisionEvent, in store: PersistentTrafficHistory) async throws {
        // A cancelled prompt belongs to a process that ended before any verdict; it is neither allowed nor denied traffic.
        guard event.source != .cancelled else { return }
        let open = Self.openEvent(for: event)
        let rule = event.decision.ruleID
        track(FlowKey(userID: open.userID, flowID: open.connectionID), at: open.at)
        if recording {
            let report = try await store.ingest([open])
            if report.accepted == 0, let rule { try await store.recordRuleMatch(ruleID: rule, at: open.at, userID: open.userID) }
        } else {
            live?.apply(.event(open))
            var nameless: [HistoryOperation] = [.event(.nameless(.open, at: open.at, outcome: open.outcome, userID: open.userID))]
            if let rule { nameless.append(.ruleMatch(ruleID: rule, at: open.at, userID: open.userID)) }
            try await store.record(nameless)
        }
        if event.decision.hideFromMonitor { pendingHides[open.userID, default: []].insert(open.connectionID) }
    }

    /// The open event of a decided flow. Timestamps are the service clock at the decision, never a provider claim.
    static func openEvent(for event: DecisionEvent) -> TrafficEvent {
        openEvent(flow: event.flow, ruleID: event.decision.ruleID, outcome: event.decision.action == .allow ? .allowed : .denied, at: event.at)
    }

    /// The open event of `flow` with the given verdict at `at`.
    static func openEvent(flow: Flow, ruleID: String?, outcome: Outcome, at: Date) -> TrafficEvent {
        // Verified DNS names only; an unverified assertion never becomes the host. Without one, the address.
        let host = flow.verifiedHostnames?.sorted().first ?? flow.remoteAddress
        // The responsible app stays the counter key; the helper that really opened the socket (when different) is metadata for "App via
        // helper" rows. The UID is the kernel-attested one the flow was admitted with, never a caller claim.
        let via = flow.helper.map(\.path).flatMap { $0 == flow.process.path ? nil : $0 }
        // Detail is metadata: a name too long for the store is left out rather than refusing the row.
        func fits(_ text: String) -> Bool { text.utf8.count <= 4_096 }
        let detail = ConnectionDetail(
            processInstanceID: flow.process.instanceID.flatMap { fits($0) ? $0 : nil } ?? "",
            assertedHostname: flow.assertedHostname.flatMap { fits($0) ? $0 : nil },
            verifiedHostnames: Array((flow.verifiedHostnames ?? []).filter(fits).prefix(ConnectionDetail.maxVerifiedHostnames)),
            transport: Self.transport(flow.transport), direction: flow.direction == .incoming ? .incoming : .outgoing,
            startedAt: Int64(flow.timestamp.timeIntervalSince1970))
        return .open(
            at: Int64(at.timeIntervalSince1970), connectionID: flow.id, codeIdentity: flow.process.path, host: host, remoteAddress: flow.remoteAddress,
            remotePort: flow.remotePort ?? 0, ruleID: ruleID, outcome: outcome, userID: flow.userID, via: via, detail: detail)
    }

    private static func transport(_ transport: Transport) -> FlowTransport {
        switch transport {
        case .tcp: .tcp
        case .udp: .udp
        case .icmp: .icmp
        case .other: .other
        }
    }

    private func record(_ report: FlowReport, at: Int64, in store: PersistentTrafficHistory) async throws {
        let key = FlowKey(userID: report.userID, flowID: report.flowID)
        var ops: [HistoryOperation] = []
        if let flow = report.undecided {
            ops.append(
                .event(Self.openEvent(flow: flow, ruleID: nil, outcome: report.disposition ?? .unknown, at: Date(timeIntervalSince1970: TimeInterval(at)))))
        }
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
        guard !ops.isEmpty else { return }
        if recording {
            try await store.record(ops)
        } else {
            for op in ops { live?.apply(op) }
            guard report.bytesIn > 0 || report.bytesOut > 0 else { return }
            try await store.record([.event(.nameless(.data, at: at, bytesIn: report.bytesIn, bytesOut: report.bytesOut, userID: report.userID))])
        }
    }

    /// The flows a closed provider connection admitted and the filter never reported closed (BUG-MON-03).
    private func close(_ ids: [String], userID: UInt32, at: Int64, in store: PersistentTrafficHistory) async throws {
        guard !ids.isEmpty else { return }
        for id in ids { lastData.removeValue(forKey: FlowKey(userID: userID, flowID: id)) }
        let ops = ids.map { HistoryOperation.event(.close(at: at, connectionID: $0, userID: userID)) }
        if recording { try await store.record(ops) } else { for op in ops { live?.apply(op) } }
    }

    private func track(_ key: FlowKey, at: Int64) {
        lastData[key] = at
        if lastData.count > Self.trackedFlowLimit { lastData = lastData.filter { at - $0.value < 259_200 } }
    }
}
