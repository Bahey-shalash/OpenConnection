import Clocks
import Foundation
import PolicyCore
import SubscriptionUpdater
import PolicyService
import PolicyWire

/// Runs `SubscriptionUpdater` on its own `nextWake` schedule and applies the results to the live policy through
/// `ConfigurationService`, so every applied update is validated, saved in the encrypted store and given to the
/// policy coordinator like any other configuration change. Original design.
///
/// - Time comes from the injected clock: the schedule is wall time (a list is due at a date), so the loop sleeps with
///   `sleep(until:)`, which notices a wall-clock step. Tests drive a `ManualClock` and use a stub fetcher, so no network.
/// - The updater works on a copy of the saved policy, and its network wait does not hold the configuration. The
///   result is applied with `replaceGroupRules`, which touches only that subscription's group on the latest
///   revision. Edits made while the download was running are therefore not lost. A rule the user disabled stays
///   disabled.
/// - The updater records a download as the live version only when this scheduler commits it, after `replaceGroupRules`
///   succeeded. If applying fails (for example a validation error), the fetched rules and their pending record are kept in
///   memory and retried on the next pass, so they are not downloaded again; the stored state still names the old version,
///   so a restart in between fetches the list afresh.
/// - While a write keeps failing (a full disk), the wait doubles from `minimumGap` to `maximumIdle` and nothing is downloaded again.
/// - The loop never spins: it sleeps until `min(nextWake, now + maximumIdle)` and waits at least `minimumGap` between passes.
public actor SubscriptionScheduler {
    private struct Unapplied {
        var groupID: String
        var kind: SubscriptionKind
        var rules: [Rule]
        var pending: PendingUpdate
    }

    public struct Run: Sendable, Equatable {
        public var subscriptionID: String
        public var outcome: UpdateOutcome
        /// The group content was written to the live configuration.
        public var applied: Bool
        /// Configuration revision after applying, when applied.
        public var revision: UInt64?
        public var applyError: String?
    }

    private let updater: SubscriptionUpdater
    private let store: SubscriptionStore
    private let configuration: ConfigurationService
    private let clock: any WallClock
    private let maximumIdle: TimeInterval
    private let minimumGap: TimeInterval
    private let loop: ScheduledLoop
    /// Fetched versions whose rules could not be written yet, by subscription id, with the record to commit once they are.
    private var unapplied: [String: Unapplied] = [:]
    /// Passes in a row that ended with something unapplied.
    private var failedPasses = 0
    private var lastPass = Date.distantPast
    private var pokeRequested = false
    private var inFlight: [String: Task<Run, Never>] = [:]
    /// Called after every pass or manual update that touched a subscription's state, so the host can announce it.
    private var changeHandler: (@Sendable () -> Void)?
    public private(set) var history: [Run] = []

    public init(
        updater: SubscriptionUpdater, store: SubscriptionStore, configuration: ConfigurationService, clock: any WallClock,
        maximumIdle: TimeInterval = HostPolicy.subscriptionMaximumIdle,
        minimumGap: TimeInterval = HostPolicy.subscriptionMinimumGap
    ) {
        self.updater = updater
        self.store = store
        self.configuration = configuration
        self.clock = clock
        loop = ScheduledLoop(clock: clock)
        self.maximumIdle = max(maximumIdle, 1)
        self.minimumGap = max(minimumGap, 0)
    }

    public func setChangeHandler(_ handler: (@Sendable () -> Void)?) { changeHandler = handler }
    public var isRunning: Bool { loop.isRunning }
    public func start() { loop.start { await self.runLoop() } }
    public func stop() async { await loop.stop() }
    /// Re-read the schedule now, for example after a subscription was added or switched on.
    public func poke() {
        pokeRequested = true
        loop.wake()
    }

    private func runLoop() async {
        await refillEmptiedLists()
        while !Task.isCancelled {
            let now = clock.now()
            var target = now.addingTimeInterval(maximumIdle)
            if let wake = (try? await updater.nextWake()) ?? nil { target = min(target, wake) }
            // An unapplied list is still due, so `nextWake` is in the past. Writing the configuration failed, which the other lists would
            // meet too: they wait with it.
            if !unapplied.isEmpty {
                target = lastPass.addingTimeInterval(Self.retryDelay(failedPasses: failedPasses, minimumGap: minimumGap, maximum: maximumIdle))
            }
            target = max(target, lastPass.addingTimeInterval(minimumGap))
            if target > now, !pokeRequested { await loop.sleep(until: target) }
            pokeRequested = false
            guard !Task.isCancelled else { return }
            _ = await runDue()
        }
    }

    /// Puts back the lists whose saved rules were damaged, from the version each one last downloaded. Only a list without a readable copy of
    /// it is downloaded, and without validators: a 304 would leave it empty.
    func refillEmptiedLists() async {
        guard let emptied = await configuration.revisions().repairs?.emptiedLists, !emptied.isEmpty, let records = try? store.load() else { return }
        var runs: [Run] = []
        for config in records.map(\.config) where emptied.contains(config.groupID) {
            do {
                let current = await configuration.currentPolicy()
                guard let policy = try await updater.restoringLastGood(id: config.id, in: current) else { throw CocoaError(.fileNoSuchFile) }
                let rules = policy.rules.filter { $0.groupID == config.groupID }
                let revision = try await configuration.replaceGroupRules(groupID: config.groupID, rules: rules, creating: nil)
                Log.notice(.subscriptions, "Damaged online list restored: \(rules.count) rules in group (revision \(revision))", detail: config.id)
                runs.append(Run(subscriptionID: config.id, outcome: .notModified, applied: true, revision: revision, applyError: nil))
            } catch {
                Log.error(.subscriptions, "Damaged online list could not be restored from its last version", detail: "\(config.id): \(error)")
                if config.active { runs.append(await runOne(id: config.id, force: true).0) }
            }
        }
        record(runs)
    }

    /// One pass: retries unapplied results, then updates every due subscription. Public for tests and "update now".
    @discardableResult
    public func runDue() async -> [Run] {
        lastPass = clock.now()
        defer { failedPasses = unapplied.isEmpty ? 0 : failedPasses + 1 }
        var runs: [Run] = []
        for (id, pending) in unapplied.sorted(by: { $0.key < $1.key }) {
            runs.append(await apply(id: id, held: pending, outcome: .updated(ruleCount: pending.rules.count)))
        }
        let due: [String]
        do { due = try await updater.dueIDs() } catch {
            // An unreadable store must not look like "nothing is due": say so, the lists stay as they are.
            Log.error(.subscriptions, "Online lists cannot be updated: the list store is unreadable", detail: "\(error)")
            record(runs)
            return runs
        }
        // A list that waits to be written was downloaded already; it stays due only until its record is committed.
        for id in due where unapplied[id] == nil {
            let (run, started) = await runOne(id: id, force: false)
            if started { runs.append(run) }
        }
        record(runs)
        return runs
    }

    /// Updates one subscription now, outside the schedule. `force` also drops the cache validators ("update without
    /// cache"); without it a subscription that is not yet due is skipped. A subscription that is being updated right now
    /// (by the schedule, or by another caller) is not started twice: the caller waits for that update and gets its result.
    @discardableResult
    public func updateNow(id: String, force: Bool = true) async -> Run {
        let (run, started) = await runOne(id: id, force: force)
        if started { record([run]) }
        return run
    }

    /// How long after a pass that left something unapplied the next one comes: the gap, doubled for every such pass before it.
    static func retryDelay(failedPasses: Int, minimumGap: TimeInterval, maximum: TimeInterval) -> TimeInterval {
        min(max(minimumGap, 1) * pow(2, Double(min(max(failedPasses, 1), 32) - 1)), maximum)
    }

    private func record(_ runs: [Run]) {
        history.append(contentsOf: runs)
        let limit = HostPolicy.subscriptionRunHistoryLimit
        if history.count > limit { history.removeFirst(history.count - limit) }
        if !runs.isEmpty { changeHandler?() }
    }

    private func runOne(id: String, force: Bool) async -> (Run, started: Bool) {
        if let running = inFlight[id] { return (await running.value, false) }
        let task = Task { await self.perform(id: id, force: force) }
        inFlight[id] = task
        let run = await task.value
        inFlight.removeValue(forKey: id)
        return (run, true)
    }

    private func perform(id: String, force: Bool) async -> Run {
        let records: [SubscriptionRecord]
        do { records = try store.load() } catch {
            Log.error(.subscriptions, "Online list cannot be updated: the list store is unreadable", detail: "\(id): \(error)")
            return Run(subscriptionID: id, outcome: .failed("The online list store is unreadable"), applied: false, revision: nil, applyError: nil)
        }
        guard let record = records.first(where: { $0.config.id == id }) else {
            return Run(subscriptionID: id, outcome: .failed("Unknown online list"), applied: false, revision: nil, applyError: nil)
        }
        let base = await configuration.currentPolicy()
        let result: UpdateResult
        do { result = try await updater.prepare(id: id, policy: base, force: force) } catch {
            return Run(subscriptionID: id, outcome: .failed("\(error)"), applied: false, revision: nil, applyError: nil)
        }
        let groupID = record.config.groupID
        let rules = result.policy.rules.filter { $0.groupID == groupID }
        guard let pending = result.pending else { return Run(subscriptionID: id, outcome: result.outcome, applied: false, revision: nil, applyError: nil) }
        let held = Unapplied(groupID: groupID, kind: record.config.kind, rules: rules, pending: pending)
        switch result.outcome {
        case .updated:
            return await apply(id: id, held: held, outcome: result.outcome)
        case .notModified:
            // The updater restores last-good rules when the policy lost them; apply only if content differs.
            let before = base.rules.filter { $0.groupID == groupID }
            if Self.differ(rules, before) { return await apply(id: id, held: held, outcome: result.outcome) }
            do { try await updater.commit(pending) } catch {
                return Run(subscriptionID: id, outcome: .failed("\(error)"), applied: false, revision: nil, applyError: nil)
            }
            return Run(subscriptionID: id, outcome: result.outcome, applied: false, revision: nil, applyError: nil)
        case .failed, .skipped:
            return Run(subscriptionID: id, outcome: result.outcome, applied: false, revision: nil, applyError: nil)
        }
    }

    /// Writes the group's rules, and only then commits the updater's record of the version, so the stored state never runs ahead of the
    /// policy. A write that fails keeps `held` for the next pass.
    private func apply(id: String, held: Unapplied, outcome: UpdateOutcome) async -> Run {
        do {
            let revision = try await configuration.replaceGroupRules(
                groupID: held.groupID, rules: held.rules, creating: RuleGroup(id: held.groupID, enabled: true, isBlocklist: held.kind == .blocklist))
            unapplied.removeValue(forKey: id)
            Log.notice(.subscriptions, "Online list applied: \(held.rules.count) rules in group (revision \(revision))", detail: id)
            // The rules are live. If the record cannot be saved, the list is still due and is fetched again, which re-applies the same rules.
            do { try await updater.commit(held.pending) } catch {
                Log.error(.subscriptions, "Online list applied but its update record could not be saved", detail: "\(id): \(error)")
            }
            return Run(subscriptionID: id, outcome: outcome, applied: true, revision: revision, applyError: nil)
        } catch {
            unapplied[id] = held
            Log.error(.subscriptions, "Online list update could not be applied: \(ServiceReplyError.wire(for: error))", detail: id)
            return Run(subscriptionID: id, outcome: outcome, applied: false, revision: nil, applyError: ServiceReplyError.wire(for: error))
        }
    }

    private static func differ(_ a: [Rule], _ b: [Rule]) -> Bool {
        func canonical(_ rules: [Rule]) -> [Data] { rules.sorted { $0.id < $1.id }.compactMap { try? WireCoding.encoder.encode($0) } }
        return canonical(a) != canonical(b)
    }
}
