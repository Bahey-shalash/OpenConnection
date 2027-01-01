import Foundation
import Observation
import PolicyCore
import PolicyWire

/// What the policy service last reported about itself. nil and empty until read, and in local mode.
@MainActor @Observable public final class ServiceStatus {
    public internal(set) var activeProfileState: ActiveProfileState?
    public internal(set) var networkStatus: NetworkStatus? { didSet { if let networkStatus { onNetworkStatus?(networkStatus) } } }
    /// What the Focus of the person asks for, as the service last said.
    public internal(set) var focus: FocusStatus?
    /// Hears each report about the network, also one that says what the last one said.
    @ObservationIgnored var onNetworkStatus: ((NetworkStatus) -> Void)?
    public private(set) var filterVerification: FilterVerificationStatus?
    /// The last question about it got no answer. One lost call says nothing about the filter, a second one in a row does.
    @ObservationIgnored private var lostVerification = false
    func take(verification: FilterVerificationStatus?) {
        if verification != nil || lostVerification { filterVerification = verification }
        lostVerification = verification == nil
        onVerification?()
    }
    /// Hears of each report about the parts.
    @ObservationIgnored var onVerification: (() -> Void)?
    /// The service is gone, and what it said about the filter says nothing about the one that comes back.
    func forgetVerification() { (filterVerification, lostVerification) = (nil, false) }
    public internal(set) var trafficStatus: TrafficStoreStatus?
    public private(set) var subscriptions: [SubscriptionInfo] = []
    /// The service has said which lists it fetches. Before that, an empty `subscriptions` says nothing.
    private(set) var knowsSubscriptions = false
    /// A call that got no answer leaves what is known.
    func take(subscriptions read: [SubscriptionInfo]?) {
        guard let read else { return }
        (subscriptions, knowsSubscriptions) = (read, true)
    }
    /// The file the online list store was set aside under because it could not be read, until a list is added again.
    public internal(set) var unreadableSubscriptionStore: String?
    /// Signature requirements the service remembers for programs (Settings > Security).
    public internal(set) var codeRequirements: [CodeRequirementRecord] = []
    public internal(set) var logCategories: [LogCategoryInfo] = []
    public internal(set) var lastRecrypt: RecryptResult?

    /// Damaged files the service made good when it started; nil when there were none.
    public internal(set) var repairs: StorageRepairs? { didSet { if !missesAChange { sawMissingChange = false } } }
    /// The last change to the rules or the settings may be missing.
    var missesAChange: Bool { repairs?.rules == true || repairs?.settings == true }
    /// The person has read which change that is, so nothing points there any more.
    var sawMissingChange = false
    /// The lists that block nothing now, because they were damaged or left out.
    var listsOff: [String] { (repairs?.emptiedLists ?? []) + (repairs?.pausedLists ?? []) }

    /// What the user has to know about `repairs`: which change may be missing and which lists do not block yet.
    public func repairNotice(groupName: (String) -> String) -> String? {
        guard let repairs else { return nil }
        var parts: [String] = []
        if repairs.afterCrashes == true {
            if repairs.rules || repairs.settings || repairs.pausedLists?.isEmpty == false {
                parts.append(tr("The background service stopped several times in a row."))
            }
            if repairs.rules { parts.append(tr("The rules from before the last change are in force. Check your latest rules.")) }
            if repairs.settings { parts.append(tr("The settings from before the last change are in force. Check your settings.")) }
        } else {
            if repairs.rules { parts.append(tr("The saved rules were damaged, so the version before the last change is in force. Check your latest rules.")) }
            if repairs.settings { parts.append(tr("The saved settings were damaged, so the ones before the last change are in force. Check your settings.")) }
        }
        if repairs.serviceFile == true {
            parts.append(tr("The background service could not use its own setup file, so an earlier copy of it is in force."))
        }
        if let lists = listNotice(groupName: groupName) { parts.append(lists) }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
    /// The part about the lists.
    func listNotice(groupName: (String) -> String) -> String? {
        guard let repairs else { return nil }
        var parts: [String] = []
        if !repairs.emptiedLists.isEmpty {
            let names = repairs.emptiedLists.map(groupName).formatted(.list(type: .and))
            parts.append(tr("These blocklists were damaged and block nothing until you update or import them again: %@.", names))
        }
        if let paused = repairs.pausedLists, !paused.isEmpty {
            let names = paused.map(groupName).formatted(.list(type: .and))
            parts.append(tr("These blocklists are off until you update them or restart the Mac: %@.", names))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Leaving service mode. The lists Settings read on demand stay until they are read again.
    func clearLive() {
        activeProfileState = nil
        networkStatus = nil
        focus = nil
        forgetVerification()
        trafficStatus = nil
        (subscriptions, knowsSubscriptions) = ([], false)
        unreadableSubscriptionStore = nil
        repairs = nil
    }
}

// MARK: calls that read or change the service's state beside the configuration

extension ConfigurationMirror {
    /// Reads which profile is active for this person, and how it became so.
    private func readActiveProfile() async {
        guard let backend, let s = try? await backend.activeProfile(), isRemote else { return }
        status.activeProfileState = s
        applying { repository.activeProfileID = s.profileID }
        await profileWasNamed(s)
    }
    /// Takes the person's choice of a profile back, so that the Focus and the network decide again.
    func releaseProfileChoice() async {
        guard let backend else { return }
        do {
            status.activeProfileState = try await backend.releaseProfileChoice()
            syncMessage = nil
            await reloadConfiguration()
        } catch { syncMessage = errorText(error) }
    }
    /// Tells the service what a Focus asks for since `time` (seconds since 1970). nil when it did not take the call.
    func setFocus(_ choice: FocusChoice, at time: TimeInterval) async -> FocusStatus? {
        guard let backend, let reply = try? await backend.setFocus(choice, at: time) else { return nil }
        status.focus = reply
        // What comes next looks at the rules of the profile that is on now.
        await readActiveProfile()
        return reply
    }
    func readFocus() async -> FocusStatus? {
        guard let backend, let known = try? await backend.focusStatus() else { return nil }
        status.focus = known
        return known
    }
    func takeHeldQuestions() async -> [Prompt] { (try? await backend?.takeHeldQuestions()) ?? [] }

    /// Reads the service's status endpoints. A missing one only leaves its part empty.
    public func refreshStatus() async {
        guard let backend else { return }
        await readActiveProfile()
        status.networkStatus = (try? await backend.networkStatus()) ?? status.networkStatus
        status.take(verification: try? await backend.filterVerification())
        status.trafficStatus = try? await backend.trafficStatus()
        status.take(subscriptions: try? await backend.subscriptions())
        status.unreadableSubscriptionStore = (try? await backend.subscriptionStoreStatus())?.unreadableCopy
        status.codeRequirements = (try? await backend.codeRequirements()) ?? status.codeRequirements
        // Disconnected meanwhile.
        if !isRemote { status.clearLive() }
    }
    public func refreshSubscriptions() async {
        guard let backend else { return }
        do { status.take(subscriptions: try await backend.subscriptions()) } catch { syncMessage = errorText(error) }
    }
    public func refreshCodeRequirements() async {
        guard let backend else { return }
        do { status.codeRequirements = try await backend.codeRequirements() } catch { syncMessage = errorText(error) }
    }
    public func removeCodeRequirement(key: String) async {
        guard let backend else { return }
        do {
            status.codeRequirements = try await backend.removeCodeRequirement(key: key)
            syncMessage = nil
        } catch { syncMessage = errorText(error) }
    }
    public func refreshLogCategories() async {
        guard let backend else { return }
        do {
            status.logCategories = try await backend.logCategories()
            syncMessage = nil
        } catch { syncMessage = errorText(error) }
    }
    /// The service keeps the levels only while it runs, so the ones read before it started again say nothing any more.
    func readLogCategoriesAgain(from backend: any ConfigurationBackend) async {
        guard !status.logCategories.isEmpty else { return }
        status.logCategories = (try? await backend.logCategories()) ?? []
    }
    public func setLogCategory(_ name: String, level: LogLevel) async {
        guard let backend else { return }
        do {
            status.logCategories = try await backend.setLogCategory(name: name, level: level)
            syncMessage = nil
        } catch { syncMessage = errorText(error) }
    }
    /// Rewrites the service's encrypted files under a new key identifier. Administrator only. Queued edits go first.
    @discardableResult public func recryptConfiguration(newKeyIdentifier: String) async -> RecryptResult? {
        guard let backend else {
            syncMessage = tr("Connect the background service first.")
            return nil
        }
        await flushRemote()
        do {
            let r = try await backend.recryptConfiguration(expectedRevision: knownRevision, newKeyIdentifier: newKeyIdentifier)
            knownRevision = r.revision
            settingsSync.knownRevision = r.settingsRevision
            status.lastRecrypt = r
            syncMessage = nil
            return r
        } catch {
            syncMessage = errorText(error)
            await reloadConfiguration()
            return nil
        }
    }

    /// Keeps the restored statistics after a rollback was detected. A writer's call; a refusal is shown in `syncMessage`.
    public func acceptStatisticsRollback() async {
        guard let backend else {
            syncMessage = tr("Connect the background service first.")
            return
        }
        do {
            status.trafficStatus = try await backend.acceptStatisticsRollback()
            syncMessage = nil
        } catch {
            syncMessage = errorText(error)
        }
    }

    /// Has the service delete all it keeps when it is removed, which has to happen right after this, or takes that back. Returns why not, or nil.
    func setErasesOnRemoval(_ erases: Bool) async -> String? {
        guard let backend else { return tr("Connect the background service first.") }
        do {
            _ = try await backend.setErasesOnRemoval(erases)
            return nil
        } catch { return errorText(error) }
    }

    /// Deletes the service's recorded history of every user (the rule usage stays unless `includeRuleUsage`). A writer's call; a
    /// refusal is shown in `syncMessage`. Returns what went away, or nil.
    @discardableResult public func eraseHistory(includeRuleUsage: Bool = false) async -> EraseHistoryResult? {
        guard let backend else {
            syncMessage = tr("Connect the background service first.")
            return nil
        }
        do {
            let result = try await backend.eraseHistory(includeRuleUsage: includeRuleUsage)
            syncMessage = nil
            // The erase started a damaged store afresh, so its notice goes now and not with a later poll.
            if status.trafficStatus?.state == .unavailable { await refreshStatus() }
            return result
        } catch {
            syncMessage = errorText(error)
            return nil
        }
    }
}
