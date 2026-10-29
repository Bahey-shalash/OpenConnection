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
/// - If applying fails (for example a validation error), the fetched rules are kept in memory and retried on the next
///   pass; the updater already recorded the download as successful, so it would not fetch them again.
/// - The loop never spins: it sleeps until `min(nextWake, now + maximumIdle)` and waits at least `minimumGap` between passes.
public actor SubscriptionScheduler {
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
    private var loop: Task<Void, Never>?
    private var sleeper: Task<Void, Never>?
    private var unapplied: [String: (groupID: String, kind: SubscriptionKind, rules: [Rule])] = [:]
    private var lastPass = Date.distantPast
    private var pokeRequested = false
    private var inFlight: [String: Task<Run, Never>] = [:]
    /// Called after every pass or manual update that touched a subscription's state, so the host can announce it.
    private var changeHandler: (@Sendable () -> Void)?
    public private(set) var history: [Run] = []
    public private(set) var passes = 0

    public init(
        updater: SubscriptionUpdater, store: SubscriptionStore, configuration: ConfigurationService, clock: any WallClock,
        maximumIdle: TimeInterval = 3600, minimumGap: TimeInterval = 5
    ) {
        self.updater = updater
        self.store = store
        self.configuration = configuration
        self.clock = clock
        self.maximumIdle = max(maximumIdle, 1)
        self.minimumGap = max(minimumGap, 0)
    }

    public func setChangeHandler(_ handler: (@Sendable () -> Void)?) { changeHandler = handler }
    public var isRunning: Bool { loop != nil }
    public func start() {
        guard loop == nil else { return }
        loop = Task { await self.runLoop() }
    }
    public func stop() async {
        let running = loop
        loop = nil
        running?.cancel()
        sleeper?.cancel()
        await running?.value
    }
    /// Re-read the schedule now, for example after a subscription was added or switched on.
    public func poke() {
        pokeRequested = true
        sleeper?.cancel()
    }

    private func runLoop() async {
        while !Task.isCancelled {
            let now = clock.now()
            var target = now.addingTimeInterval(maximumIdle)
            if let wake = (try? await updater.nextWake()) ?? nil { target = min(target, wake) }
            if !unapplied.isEmpty { target = min(target, now.addingTimeInterval(minimumGap > 0 ? minimumGap : 1)) }
            target = max(target, lastPass.addingTimeInterval(minimumGap))
            if target > now, !pokeRequested {
                let clock = clock
                let deadline = target
                let task = Task<Void, Never> { _ = try? await clock.sleep(until: deadline) }
                sleeper = task
                // Not a child task: when stop() ran before it existed, cancel it here or stop() waits out the whole delay.
                if Task.isCancelled { task.cancel() }
                await task.value
                sleeper = nil
            }
            pokeRequested = false
            guard !Task.isCancelled else { return }
            _ = await runDue()
        }
    }

    /// One pass: retries unapplied results, then updates every due subscription. Public for tests and "update now".
    @discardableResult
    public func runDue() async -> [Run] {
        lastPass = clock.now()
        passes += 1
        var runs: [Run] = []
        for (id, pending) in unapplied.sorted(by: { $0.key < $1.key }) {
            runs.append(
                await apply(id: id, groupID: pending.groupID, kind: pending.kind, rules: pending.rules, outcome: .updated(ruleCount: pending.rules.count)))
        }
        let due: [String]
        do { due = try await updater.dueIDs() } catch {
            // An unreadable store must not look like "nothing is due": say so, the lists stay as they are.
            Log.error(.subscriptions, "Online lists cannot be updated: the list store is unreadable", detail: "\(error)")
            record(runs)
            return runs
        }
        for id in due {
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

    private func record(_ runs: [Run]) {
        history.append(contentsOf: runs)
        if history.count > 200 { history.removeFirst(history.count - 200) }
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
        do { result = try await updater.update(id: id, policy: base, force: force) } catch {
            return Run(subscriptionID: id, outcome: .failed("\(error)"), applied: false, revision: nil, applyError: nil)
        }
        let groupID = record.config.groupID
        let rules = result.policy.rules.filter { $0.groupID == groupID }
        switch result.outcome {
        case .updated:
            return await apply(id: id, groupID: groupID, kind: record.config.kind, rules: rules, outcome: result.outcome)
        case .notModified:
            // The updater restores last-good rules when the policy lost them; apply only if content differs.
            let before = base.rules.filter { $0.groupID == groupID }
            if Self.differ(rules, before) { return await apply(id: id, groupID: groupID, kind: record.config.kind, rules: rules, outcome: result.outcome) }
            return Run(subscriptionID: id, outcome: result.outcome, applied: false, revision: nil, applyError: nil)
        case .failed, .skipped:
            return Run(subscriptionID: id, outcome: result.outcome, applied: false, revision: nil, applyError: nil)
        }
    }

    private func apply(id: String, groupID: String, kind: SubscriptionKind, rules: [Rule], outcome: UpdateOutcome) async -> Run {
        do {
            let revision = try await configuration.replaceGroupRules(
                groupID: groupID, rules: rules, creating: RuleGroup(id: groupID, enabled: true, isBlocklist: kind == .blocklist))
            unapplied.removeValue(forKey: id)
            Log.notice(.subscriptions, "Online list applied: \(rules.count) rules in group (revision \(revision))", detail: id)
            return Run(subscriptionID: id, outcome: outcome, applied: true, revision: revision, applyError: nil)
        } catch {
            unapplied[id] = (groupID, kind, rules)
            Log.error(.subscriptions, "Online list update could not be applied: \(ServiceReplyError.wire(for: error))", detail: id)
            return Run(subscriptionID: id, outcome: outcome, applied: false, revision: nil, applyError: ServiceReplyError.wire(for: error))
        }
    }

    private static func differ(_ a: [Rule], _ b: [Rule]) -> Bool {
        func canonical(_ rules: [Rule]) -> [Data] { rules.sorted { $0.id < $1.id }.compactMap { try? WireCoding.encoder.encode($0) } }
        return canonical(a) != canonical(b)
    }
}
