import Foundation
import PolicyCore
import SubscriptionUpdater
import PolicyService
import PolicyWire

/// The host side of the subscription RPCs (`AgentRPC.subscriptions` and friends). Wraps `SubscriptionUpdater` for the
/// list and the bookkeeping, and `SubscriptionScheduler` for the schedule and for "update now", and announces every
/// change through the `ServiceChangeHub`. Authorization happens before a call gets here (`ConfigurationService`).
public actor SubscriptionManager: SubscriptionManaging {
    private let updater: SubscriptionUpdater
    private let store: SubscriptionStore
    private let scheduler: SubscriptionScheduler
    private let configuration: ConfigurationService
    private let changes: ServiceChangeHub?

    public init(
        updater: SubscriptionUpdater, store: SubscriptionStore, scheduler: SubscriptionScheduler, configuration: ConfigurationService,
        changes: ServiceChangeHub? = nil
    ) {
        self.updater = updater
        self.store = store
        self.scheduler = scheduler
        self.configuration = configuration
        self.changes = changes
    }

    public func list() async throws -> [SubscriptionInfo] {
        let unsaved = await scheduler.unsaved
        return try store.load().map { Self.info($0, unsaved: unsaved[$0.config.id]) }.sorted { $0.descriptor.id < $1.descriptor.id }
    }

    public func storeStatus() throws -> SubscriptionStoreStatus { SubscriptionStoreStatus(unreadableCopy: try store.unreadableCopy()) }

    public func add(_ descriptor: SubscriptionDescriptor) async throws -> SubscriptionInfo {
        let config = SubscriptionConfig(
            id: descriptor.id, url: descriptor.url, kind: descriptor.kind == .blocklist ? .blocklist : .ruleGroup, groupID: descriptor.groupID,
            updateInterval: descriptor.updateIntervalSeconds, disableNewAllowRules: descriptor.disableNewAllowRules, active: descriptor.active)
        try await updater.add(config)
        // The group is there from the start, empty until the first download. The app keeps a list's name with its group, so without one the
        // name was dropped, and a list whose download failed showed nowhere.
        do {
            try await configuration.createGroupIfMissing(RuleGroup(id: config.groupID, enabled: true, isBlocklist: config.kind == .blocklist))
        } catch {
            try? await updater.remove(id: config.id)
            throw error
        }
        await scheduler.poke()
        changes?.publish(.subscriptions)
        return try await info(descriptor.id)
    }

    public func remove(id: String, deleteRules: Bool) async throws {
        guard let record = try store.load().first(where: { $0.config.id == id }) else { throw PolicyError.invalid("Unknown online list") }
        // The rules go first: if that fails, nothing has changed and the list is still there to try again.
        var rulesDeleted = false
        do {
            if deleteRules { rulesDeleted = try await deleteGroup(record.config.groupID) }
            try await updater.remove(id: id)
        } catch {
            // The rules are already gone but the list is still registered: agents must hear that the lists changed.
            if rulesDeleted {
                await scheduler.poke()
                changes?.publish(.subscriptions)
            }
            throw error
        }
        await scheduler.poke()
        changes?.publish(.subscriptions)
    }

    /// Deletes the group with its rules, whatever else changes the configuration meanwhile, such as an update of another list. Returns whether
    /// it was there. The agent endpoint authorized the caller for `removeSubscription`; the group goes as the service's own change.
    private func deleteGroup(_ id: String) async throws -> Bool {
        var attempts = 10
        while true {
            let current = await configuration.currentConfiguration()
            guard (current.configuration.policy.groups ?? []).contains(where: { $0.id == id }) else { return false }
            let deletion = ConfigurationChange(expectedRevision: current.revision, operations: [.deleteGroup(id: id, deleteRules: true)])
            do {
                try await configuration.apply(deletion, as: .internal)
                return true
            } catch ServiceError.revisionConflict where attempts > 1 { attempts -= 1 }
        }
    }

    public func setActive(id: String, active: Bool) async throws -> SubscriptionInfo {
        try await updater.setActive(id: id, active)
        await scheduler.poke()
        changes?.publish(.subscriptions)
        return try await info(id)
    }

    public func setInterval(id: String, seconds: Double) async throws -> SubscriptionInfo {
        try await updater.setInterval(id: id, seconds)
        await scheduler.poke()
        changes?.publish(.subscriptions)
        return try await info(id)
    }

    public func update(id: String, force: Bool) async throws -> SubscriptionUpdateResult {
        guard try store.load().contains(where: { $0.config.id == id }) else { throw PolicyError.invalid("Unknown online list") }
        let run = await scheduler.updateNow(id: id, force: force)
        let outcome: SubscriptionUpdateOutcome
        let detail: String?
        switch run.outcome {
        case .updated(let count):
            outcome = .updated
            detail = "\(count) rules"
        case .notModified:
            outcome = .notModified
            detail = nil
        case .failed(let message):
            outcome = .failed
            detail = message
        case .skipped:
            outcome = .skipped
            detail = nil
        }
        return SubscriptionUpdateResult(
            info: try await info(id), outcome: outcome, detail: detail, applied: run.applied, revision: run.revision, applyError: run.applyError)
    }

    private func info(_ id: String) async throws -> SubscriptionInfo {
        let unsaved = await scheduler.unsaved[id]
        guard let record = try store.load().first(where: { $0.config.id == id }) else { throw PolicyError.invalid("Unknown online list") }
        return Self.info(record, unsaved: unsaved)
    }

    /// `unsaved` is what the store could not take: the list shows it in place of what the store last said.
    static func info(_ record: SubscriptionRecord, unsaved: SubscriptionScheduler.UnsavedRecord? = nil) -> SubscriptionInfo {
        let config = record.config
        var state = record.state
        if let unsaved {
            state.lastError = unsaved.message
            state.lastAttempt = unsaved.at
            state.consecutiveFailures = max(state.consecutiveFailures, 1)
        }
        let phase: SubscriptionPhaseWire =
            !config.active ? .disabled : state.consecutiveFailures > 0 ? .failing : state.lastSuccess == nil ? .neverUpdated : .upToDate
        return SubscriptionInfo(
            descriptor: SubscriptionDescriptor(
                id: config.id, url: config.url, kind: config.kind == .blocklist ? .blocklist : .ruleGroup, groupID: config.groupID,
                updateIntervalSeconds: config.updateInterval, disableNewAllowRules: config.disableNewAllowRules, active: config.active),
            phase: phase, lastSuccess: state.lastSuccess, lastError: state.lastError, lastAttempt: state.lastAttempt, ruleCount: state.ruleCount,
            rejectedLineCount: state.rejectedLineCount, nextDue: state.nextDue, consecutiveFailures: state.consecutiveFailures, parseCounts: state.parseCounts,
            publicSuffixExamples: state.publicSuffixExamples)
    }
}
