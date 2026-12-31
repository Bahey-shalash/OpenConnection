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
///   revision. Edits made while the download was running are therefore not lost: a switch the user changed since the
///   download began stays as they left it.
/// - The updater records a download as the live version only when this scheduler commits it, after `replaceGroupRules`
///   succeeded. If applying fails (for example a validation error), the fetched rules and their pending record are kept in
///   memory and retried on the next pass, so they are not downloaded again; the stored state still names the old version,
///   so a restart in between fetches the list afresh.
/// - While a write keeps failing (a full disk), the wait doubles from `minimumGap` to `maximumIdle`. Nothing is downloaded again while
///   the rules wait to be written; a list whose record cannot be saved stays due, and is fetched again only after that wait.
/// - A failed update shows on the list itself (`lastError`, `lastAttempt`, `consecutiveFailures`, `nextDue`), a failed write of its
///   rules included, and the last good version stays in force.
/// - A list that was removed or switched off while its download ran is not written: `apply` looks at the list again right before the write,
///   and a group that was there before the download and is gone since is not created again.
/// - The loop never spins: it sleeps until `min(nextWake, now + maximumIdle)` and waits at least `minimumGap` between passes.
public actor SubscriptionScheduler {
    private struct Unapplied {
        var groupID: String
        var kind: SubscriptionKind
        var rules: RuleList
        /// The group's rules that `rules` were worked out from: a switch changed since then, even while they were held back, stays.
        var base: RuleList
        var pending: PendingUpdate
        /// The group was missing already when the download began, so writing the rules may create it. One that was there and is missing at
        /// the write was deleted meanwhile, with the list or by hand.
        var createsGroup: Bool
    }

    /// An update whose outcome is missing from the list store.
    struct UnsavedRecord: Sendable, Equatable {
        var message: String
        var at: Date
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
    /// Passes in a row that ended with something not written.
    private var failedPasses = 0
    /// What could not be written to the list store, by subscription id. The store cannot say it itself, so `SubscriptionManager` shows it.
    private(set) var unsaved: [String: UnsavedRecord] = [:]
    /// A list's record could not be saved, so the list still looks due.
    private var recordNotSaved = false
    private var lastPass = Date.distantPast
    private var pokeRequested = false
    private var inFlight: [String: Task<Run, Never>] = [:]
    /// No update begins any more.
    private var isStopped = false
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
    public func start() {
        isStopped = false
        loop.start { await self.runLoop() }
    }
    /// Ends the downloads too: a slow server would hold the service up until macOS kills it, with the history not written yet. A cancelled
    /// download is no failure of its list, which stays due. Rules that arrived are still written.
    public func stop() async {
        isStopped = true
        for update in inFlight.values { update.cancel() }
        await loop.stop()
    }
    /// Re-read the schedule now, for example after a subscription was added or switched on.
    public func poke() {
        pokeRequested = true
        loop.wake()
    }

    private func runLoop() async {
        await refillEmptiedLists()
        while !Task.isCancelled {
            let now = clock.now()
            // The clock was set back since the last pass: the gaps count from now, or they would last until the old time is reached again.
            lastPass = min(lastPass, now)
            var target = now.addingTimeInterval(maximumIdle)
            // A paused list stays due, so while there is one the schedule only says when to look again.
            if await pausedLists().isEmpty, let wake = (try? await updater.nextWake()) ?? nil { target = min(target, wake) }
            // An unapplied list is still due, so `nextWake` is in the past. Writing the configuration failed, which the other lists would
            // meet too: they wait with it.
            if !unapplied.isEmpty || recordNotSaved {
                target = lastPass.addingTimeInterval(Self.retryDelay(failedPasses: failedPasses, minimumGap: minimumGap, maximum: maximumIdle))
            }
            target = max(target, lastPass.addingTimeInterval(minimumGap))
            if target > now, !pokeRequested { await loop.sleep(until: target) }
            pokeRequested = false
            loop.forgetWake()
            guard !Task.isCancelled else { return }
            _ = await runDue()
        }
    }

    /// The groups of the lists the service left out because it kept crashing (`StartGuard`). The schedule leaves them alone, or it would bring back what
    /// may have made it crash; a person's "update now" brings one back.
    private func pausedLists() async -> Set<String> { Set(await configuration.revisions().repairs?.pausedLists ?? []) }

    /// Puts back the lists whose saved rules were damaged, from the version each one last downloaded. Only a list without a readable copy of
    /// it is downloaded, and without validators: a 304 would leave it empty.
    func refillEmptiedLists() async {
        guard let emptied = await configuration.revisions().repairs?.emptiedLists, !emptied.isEmpty, let records = try? store.load() else { return }
        var runs: [Run] = []
        for config in records.map(\.config) where emptied.contains(config.groupID) {
            do {
                let current = await configuration.currentPolicy()
                guard let policy = try await updater.restoringLastGood(id: config.id, in: current) else { throw CocoaError(.fileNoSuchFile) }
                let rules = policy.rules.rules(inGroup: config.groupID)
                let revision = try await configuration.replaceGroupRules(groupID: config.groupID, rules: rules, creating: nil)
                Log.notice(.subscriptions, "Damaged online list restored: \(rules.count) rules in group (revision \(revision))", detail: config.id)
                runs.append(Run(subscriptionID: config.id, outcome: .notModified, applied: true, revision: revision, applyError: nil))
            } catch {
                Log.error(.subscriptions, "Damaged online list could not be restored from its last version", detail: "\(config.id): \(error)")
                if config.active { runs.append(await runOne(id: config.id, force: true, asked: false).0) }
            }
        }
        record(runs)
    }

    /// One pass: retries unapplied results, then updates every due subscription. Public for tests and "update now".
    @discardableResult
    public func runDue() async -> [Run] {
        lastPass = clock.now()
        recordNotSaved = false
        defer { failedPasses = unapplied.isEmpty && !recordNotSaved ? 0 : failedPasses + 1 }
        var runs: [Run] = []
        // A list removed or switched off while its rules waited to be written must not come back with them.
        if !unapplied.isEmpty, let records = try? store.load() {
            let wanted = Set(records.filter(\.config.active).map(\.config.id))
            unapplied = unapplied.filter { wanted.contains($0.key) }
        }
        // One at a time with the updates a person asks for: rules that a newer version replaces meanwhile are no longer written.
        for id in unapplied.keys.sorted() where unapplied[id] != nil {
            let (run, started) = await runOne(id: id, force: false, asked: false)
            if started { runs.append(run) }
        }
        let due: [String]
        do {
            let paused = await pausedLists()
            let left = paused.isEmpty ? [] : Set(try store.load().map(\.config).filter { paused.contains($0.groupID) }.map(\.id))
            due = try await updater.dueIDs().filter { !left.contains($0) }
        } catch {
            // An unreadable store must not look like "nothing is due": say so, the lists stay as they are.
            Log.error(.subscriptions, "Online lists cannot be updated: the list store is unreadable", detail: "\(error)")
            record(runs)
            return runs
        }
        // A list that waits to be written was downloaded already; it stays due only until its record is committed.
        for id in due where unapplied[id] == nil {
            let (run, started) = await runOne(id: id, force: false, asked: false)
            if started { runs.append(run) }
        }
        record(runs)
        return runs
    }

    /// Updates one subscription now, outside the schedule and whether or not it is due. `force` also drops the cache validators ("update without
    /// cache") and accepts a list that became much smaller. A subscription that is being updated right now
    /// (by the schedule, or by another caller) is not started twice: the caller waits for that update and gets its result.
    @discardableResult
    public func updateNow(id: String, force: Bool = true) async -> Run {
        let (run, started) = await runOne(id: id, force: force, asked: true)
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

    private func runOne(id: String, force: Bool, asked: Bool) async -> (Run, started: Bool) {
        if let running = inFlight[id] { return (await running.value, false) }
        guard !isStopped else {
            return (Run(subscriptionID: id, outcome: .failed("The service is stopping"), applied: false, revision: nil, applyError: nil), false)
        }
        let task = Task { await self.perform(id: id, force: force, asked: asked) }
        inFlight[id] = task
        let run = await task.value
        inFlight.removeValue(forKey: id)
        return (run, true)
    }

    private func perform(id: String, force: Bool, asked: Bool) async -> Run {
        let records: [SubscriptionRecord]
        do { records = try store.load() } catch {
            Log.error(.subscriptions, "Online list cannot be updated: the list store is unreadable", detail: "\(id): \(error)")
            return Run(subscriptionID: id, outcome: .failed("The online list store is unreadable"), applied: false, revision: nil, applyError: nil)
        }
        guard let record = records.first(where: { $0.config.id == id }) else {
            return Run(subscriptionID: id, outcome: .failed("Unknown online list"), applied: false, revision: nil, applyError: nil)
        }
        // Rules that wait to be written were downloaded already: a plain "update" tries to write them, a forced one fetches anew.
        if !force, record.config.active, let held = unapplied[id] {
            return await apply(id: id, held: held, outcome: .updated(ruleCount: held.rules.count))
        }
        let base = await configuration.currentPolicy()
        let result: UpdateResult
        do { result = try await updater.prepare(id: id, policy: base, force: force, asked: asked) } catch {
            // Apart from a cancel, only the list store can make this throw: the attempt could not be recorded.
            if !Task.isCancelled {
                noteUnsaved(id, error)
                Log.error(.subscriptions, "Online list update failed and could not be recorded", detail: "\(id): \(error)")
            }
            return Run(subscriptionID: id, outcome: .failed("\(error)"), applied: false, revision: nil, applyError: nil)
        }
        if case .failed(let message) = result.outcome {
            unsaved[id] = nil  // `prepare` recorded the failure
            Log.error(.subscriptions, "Online list update failed; the last good version stays", detail: "\(id): \(message)")
        }
        let groupID = record.config.groupID
        let rules = result.policy.rules.rules(inGroup: groupID)
        guard let pending = result.pending else { return Run(subscriptionID: id, outcome: result.outcome, applied: false, revision: nil, applyError: nil) }
        let held = Unapplied(
            groupID: groupID, kind: record.config.kind, rules: rules, base: base.rules.rules(inGroup: groupID), pending: pending,
            createsGroup: !(base.groups ?? []).contains { $0.id == groupID })
        switch result.outcome {
        case .updated:
            return await apply(id: id, held: held, outcome: result.outcome)
        case .notModified:
            return await settleNotModified(id: id, held: held)
        case .failed, .skipped:
            return Run(subscriptionID: id, outcome: result.outcome, applied: false, revision: nil, applyError: nil)
        }
    }

    /// A 304: the updater restores last-good rules when the policy lost them, so they are applied only when they differ from what is there.
    private func settleNotModified(id: String, held: Unapplied) async -> Run {
        if Self.differ(held.rules, held.base) { return await apply(id: id, held: held, outcome: .notModified) }
        do {
            try await updater.commit(held.pending)
            unsaved[id] = nil
        } catch {
            noteUnsaved(id, error)
            return Run(subscriptionID: id, outcome: .failed("\(error)"), applied: false, revision: nil, applyError: nil)
        }
        return Run(subscriptionID: id, outcome: .notModified, applied: false, revision: nil, applyError: nil)
    }

    /// Writes the group's rules, and only then commits the updater's record of the version, so the stored state never runs ahead of the
    /// policy. A write that fails keeps `held` for the next pass. A list that is no longer wanted is not written.
    private func apply(id: String, held: Unapplied, outcome: UpdateOutcome) async -> Run {
        do {
            guard try isWanted(id: id, groupID: held.groupID) else { return dropped(id) }
        } catch {
            noteUnsaved(id, error)
            Log.error(.subscriptions, "Online list not applied: the list store is unreadable", detail: "\(id): \(error)")
            return Run(subscriptionID: id, outcome: .failed("The online list store is unreadable"), applied: false, revision: nil, applyError: nil)
        }
        let group = RuleGroup(id: held.groupID, enabled: true, isBlocklist: held.kind == .blocklist)
        do {
            let revision = try await configuration.replaceGroupRules(
                groupID: held.groupID, rules: held.rules, creating: held.createsGroup ? group : nil, since: held.base)
            unapplied.removeValue(forKey: id)
            Log.notice(.subscriptions, "Online list applied: \(held.rules.count) rules in group (revision \(revision))", detail: id)
            // The rules are live. If the record cannot be saved, the list is still due and is fetched again, which re-applies the same rules.
            do {
                try await updater.commit(held.pending)
                unsaved[id] = nil
                noteSkippedNames(id: id)
            } catch {
                noteUnsaved(id, error)
                Log.error(.subscriptions, "Online list applied but its update record could not be saved", detail: "\(id): \(error)")
            }
            return Run(subscriptionID: id, outcome: outcome, applied: true, revision: revision, applyError: nil)
        } catch {
            if !held.createsGroup, await !(configuration.currentPolicy().groups ?? []).contains(where: { $0.id == held.groupID }) { return dropped(id) }
            unapplied[id] = held
            let code = ServiceReplyError.wire(for: error)
            Log.error(.subscriptions, "Online list update could not be applied: \(code)", detail: id)
            await recordUnapplied(id: id, code: code)
            return Run(subscriptionID: id, outcome: outcome, applied: false, revision: nil, applyError: code)
        }
    }

    /// Whether the list is still there, switched on and filling the same group.
    private func isWanted(id: String, groupID: String) throws -> Bool {
        try store.load().contains { $0.config.id == id && $0.config.active && $0.config.groupID == groupID }
    }

    /// The end of an update whose list or group went away meanwhile. A list that is still registered stays due and is fetched again.
    private func dropped(_ id: String) -> Run {
        unapplied[id] = nil
        Log.notice(.subscriptions, "Online list not applied: it was removed or switched off, or its rule group was deleted, during the update", detail: id)
        return Run(subscriptionID: id, outcome: .skipped, applied: false, revision: nil, applyError: nil)
    }

    /// Shows on the list itself that its new version is not in force, and when the write is tried again.
    private func recordUnapplied(id: String, code: String) async {
        let retryAt = clock.now().addingTimeInterval(Self.retryDelay(failedPasses: failedPasses + 1, minimumGap: minimumGap, maximum: maximumIdle))
        let message = "The list was downloaded, but its rules could not be saved (\(code)). The download is kept and tried again"
        do {
            try await updater.recordUnstored(id: id, message: message, retryAt: retryAt)
            unsaved[id] = nil
        } catch {
            noteUnsaved(id, error)
            Log.error(.subscriptions, "Online list failure could not be recorded", detail: "\(id): \(error)")
        }
    }

    private func noteUnsaved(_ id: String, _ error: any Error) {
        recordNotSaved = true
        unsaved[id] = UnsavedRecord(
            message: "The result of the last update could not be saved (\(ServiceReplyError.wire(for: error))). The list is downloaded again later",
            at: clock.now())
    }

    private func noteSkippedNames(id: String) {
        guard let state = (try? store.load())?.first(where: { $0.config.id == id })?.state, let names = state.publicSuffixExamples else { return }
        let count = state.parseCounts?["publicSuffixes"] ?? names.count
        Log.notice(
            .subscriptions, "Online list: \(count) lines left out because each would block every site under a name",
            detail: "\(id): \(names.joined(separator: ", "))")
    }

    private static func differ(_ a: RuleList, _ b: RuleList) -> Bool {
        if a == b { return false }
        func canonical(_ rules: RuleList) -> [Data] { rules.sorted { $0.id < $1.id }.compactMap { try? WireCoding.encoder.encode($0) } }
        return canonical(a) != canonical(b)
    }
}
