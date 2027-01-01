import Foundation
import PolicyCore
import PolicyWire
import AgentClient

public enum SubscriptionInterval: Double, CaseIterable, Identifiable, Sendable {
    /// Downloaded once when added, then only with Update Now.
    case manual = 0, weekly = 604_800, monthly = 2_592_000
    public var id: Double { rawValue }
    public var title: String {
        switch self {
        case .manual: tr("Only When I Ask")
        case .weekly: tr("Weekly")
        case .monthly: tr("Monthly")
        }
    }
}

/// Plain-language description of a subscription's state, from the service's `SubscriptionInfo`.
public enum SubscriptionText {
    public static func phase(_ info: SubscriptionInfo) -> String {
        switch info.phase {
        case .neverUpdated: tr("Not updated yet")
        case .upToDate: tr("Up to date")
        case .failing: tr("Failing (%lld in a row)", info.consecutiveFailures)
        case .disabled: tr("Inactive")
        }
    }
    /// "Cosmetic rules ignored: 120", sorted, with our own wording for the known keys and the raw key otherwise. The names left out because
    /// they stand for every site under them are named: "Too broad to block: 7 (co.uk, com.au, …)".
    public static func parseCounts(_ info: SubscriptionInfo) -> [String] {
        (info.parseCounts ?? [:]).sorted { $0.key < $1.key }.map { key, value in
            let line = tr("%@: %lld", label(key), value)
            guard key == "publicSuffixes", let names = info.publicSuffixExamples, !names.isEmpty else { return line }
            return line + " (" + names.joined(separator: ", ") + (value > names.count ? ", …" : "") + ")"
        }
    }
    static func label(_ key: String) -> String {
        let known = [
            "cosmeticRulesIgnored": "Cosmetic rules ignored", "unsupportedRules": "Unsupported rules", "exceptions": "Exception lines",
            "removedByExceptions": "Names left out by exceptions", "unrepresentableExceptions": "Exceptions that could not be applied",
            "wholeSpaceRefused": "Addresses too wide to block",
            "ipv4": "IPv4 entries", "ipv6": "IPv6 entries", "ipv4Entries": "IPv4 entries", "ipv6Entries": "IPv6 entries",
            "cosmetic": "Cosmetic rules ignored", "unsupported": "Unsupported rules", "publicSuffixes": "Too broad to block"
        ]
        if let k = known[key] { return tr(k) }
        // Split camelCase into words.
        var out = ""
        for ch in key {
            if ch.isUppercase, !out.isEmpty { out += " " }
            out.append(out.isEmpty ? Character(ch.uppercased()) : Character(ch.lowercased()))
        }
        return out
    }
    public static func outcome(_ r: SubscriptionUpdateResult) -> String {
        switch r.outcome {
        case .updated:
            return r.applied
                ? tr("Updated. %lld rules applied.", count: r.info.ruleCount) : tr("Downloaded, but not applied: %@.", r.applyError ?? tr("unknown reason"))
        case .notModified: return tr("Already up to date.")
        // A click updates a list also before it is due, so it was switched off or is gone.
        case .skipped:
            return r.info.descriptor.active ? tr("This list was not updated.") : tr("This list is switched off, so it was not updated.")
        default: return tr("Update failed: %@.", r.detail.map(ListFailureText.shown) ?? r.info.shownError ?? tr("unknown reason"))
        }
    }
}

extension ConfigurationMirror {
    /// What was changed here a moment ago goes to the service first. A list changes its rules, and an edit made before that would be refused.
    private func sendEdits() async { await flushOperations() }
    /// The answer to a change of the lists, or what the service says about them afterwards when the answer got lost on its way: `done` finds in it
    /// that the change was made.
    private func answer<T>(_ change: () async throws -> T, orFrom backend: any ConfigurationBackend, done: ([SubscriptionInfo]) -> T?) async throws -> T {
        do { return try await change() } catch {
            if case AgentClientError.service = error { throw error }
            guard let lists = try? await backend.subscriptions(), let made = done(lists) else { throw error }
            return made
        }
    }
    /// Subscribes through the service. The group's name and description are app metadata, saved with the settings.
    @discardableResult public func addSubscription(
        url: String, name: String, kind: SubscriptionKindWire, interval: SubscriptionInterval = .manual, disableNewAllowRules: Bool = true
    ) async throws -> SubscriptionInfo {
        guard let backend, isRemote else { throw StoreError.invalid(tr("Online lists are managed by the background service. Connect it first.")) }
        try repository.guardEditing()
        await sendEdits()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw StoreError.invalid(tr("Enter a name for the list.")) }
        guard !repository.groupMetadata.values.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            throw StoreError.invalid(tr("A group named %@ already exists.", trimmed))
        }
        let valid: URL
        do { valid = try BlocklistParser.validateSubscriptionURL(url.trimmingCharacters(in: .whitespaces)) } catch {
            throw StoreError.invalid(tr("The address must use HTTPS and carry no credentials or fragment."))
        }
        let groupID = UUID().uuidString
        let descriptor = SubscriptionDescriptor(
            id: UUID().uuidString, url: valid.absoluteString, kind: kind, groupID: groupID, updateIntervalSeconds: interval.rawValue,
            disableNewAllowRules: disableNewAllowRules, active: true)
        let metadata = GroupMetadata(name: trimmed, kind: .subscribed, subscriptionURL: valid.absoluteString)
        repository.groupMetadata[groupID] = metadata
        do {
            let info = try await answer({ try await backend.addSubscription(descriptor) }, orFrom: backend) { lists in
                lists.first { $0.descriptor.id == descriptor.id }
            }
            await reloadConfiguration()
            // A reload that was under way when the list was added knew no such group and dropped its name.
            if repository.groups.contains(where: { $0.id == groupID }) { repository.groupMetadata[groupID] = metadata }
            // The new list is known also when this call gets no answer.
            let others = status.subscriptions.filter { $0.descriptor.id != info.descriptor.id }
            status.take(subscriptions: (try? await backend.subscriptions()) ?? (status.knowsSubscriptions ? others + [info] : nil))
            repository.persist()
            let known = BuiltInBlocklists.suggestedSubscriptions.first { $0.url == valid.absoluteString }
            if let known, !known.letsThrough.isEmpty { try? await letLinksThrough(known.letsThrough, inList: groupID) }
            return info
        } catch {
            repository.groupMetadata.removeValue(forKey: groupID)
            throw StoreError.invalid(errorText(error))
        }
    }
    public func subscription(forGroup id: String) -> SubscriptionInfo? { status.subscriptions.first { $0.descriptor.groupID == id } }

    public func removeSubscription(_ info: SubscriptionInfo, deleteRules: Bool) async throws {
        guard let backend, isRemote else { throw StoreError.invalid(tr("Connect the background service first.")) }
        try repository.guardEditing()
        await sendEdits()
        let id = info.descriptor.id
        do {
            try await answer({ _ = try await backend.removeSubscription(id: id, deleteRules: deleteRules) }, orFrom: backend) { lists in
                lists.contains { $0.descriptor.id == id } ? nil : ()
            }
        } catch { throw StoreError.invalid(errorText(error)) }
        if !deleteRules {
            repository.updateGroupMetadata(info.descriptor.groupID) {
                $0.kind = .local
                $0.subscriptionURL = nil
            }
        }
        await reloadConfiguration()
        status.take(subscriptions: try? await backend.subscriptions())
        // The name goes last, so that nothing still shown loses it.
        if deleteRules { repository.groupMetadata.removeValue(forKey: info.descriptor.groupID) }
        repository.persist()
    }
    public func setSubscriptionActive(_ info: SubscriptionInfo, active: Bool) async throws {
        guard let backend, isRemote else { throw StoreError.invalid(tr("Connect the background service first.")) }
        try repository.guardEditing()
        await sendEdits()
        do { _ = try await backend.setSubscriptionActive(id: info.descriptor.id, active: active) } catch { throw StoreError.invalid(errorText(error)) }
        await reloadConfiguration()
        status.take(subscriptions: try? await backend.subscriptions())
    }
    /// How often the list is fetched from now on: only when asked, weekly or monthly.
    public func setSubscriptionSchedule(_ info: SubscriptionInfo, _ interval: SubscriptionInterval) async throws {
        guard let backend, isRemote else { throw StoreError.invalid(tr("Connect the background service first.")) }
        try repository.guardEditing()
        do { _ = try await backend.setSubscriptionSchedule(id: info.descriptor.id, seconds: interval.rawValue) } catch {
            throw StoreError.invalid(errorText(error))
        }
        status.take(subscriptions: try? await backend.subscriptions())
    }
    /// Update Now (`force` false: only when due) and Update Now Without Cache (`force` true).
    @discardableResult public func updateSubscription(_ info: SubscriptionInfo, force: Bool) async throws -> SubscriptionUpdateResult {
        guard let backend, isRemote else { throw StoreError.invalid(tr("Connect the background service first.")) }
        await sendEdits()
        let result: SubscriptionUpdateResult
        do { result = try await backend.updateSubscription(id: info.descriptor.id, force: force) } catch { throw StoreError.invalid(errorText(error)) }
        if result.applied { await reloadConfiguration() }
        status.take(subscriptions: try? await backend.subscriptions())
        return result
    }
}

/// The service's refusal reasons in plain language. The typed refusals (`ServiceFailure`) have their own words.
public enum ServiceText {
    public static func describe(_ reply: ServiceReplyError) -> String {
        switch reply {
        case .revisionConflict: return tr("The rules changed elsewhere, so your last change was not applied. The list was reloaded.")
        case .invalid(let why):
            switch reply.failure {
            case .statisticsRollbackDetected?:
                return tr(
                    """
                    The statistics store is older than the service recorded (a rollback was detected). Statistics are paused until an \
                    administrator accepts the restored data.
                    """)
            case .statisticsUnavailable?:
                return tr("The statistics store could not be opened, so statistics are unavailable. Decisions are not affected.")
            case .identityChangePending?:
                return tr("This app has changed. Decide about that in the question window first.")
            case .processRunning?: return tr("This app is still running, so its question cannot be cancelled.")
            case nil: return tr("The service rejected the change: %@.", why)
            }
        case .unauthorized:
            return tr(
                """
                The service refused this change. Either this user is not an administrator and global rule editing is off, or the change came from \
                a Terminal or scripting host that Security settings do not allow.
                """)
        case .storageFailure: return tr("The service could not save the change.")
        case .unavailable: return tr("The service does not offer this.")
        case .stopped: return tr("The service is shutting down.")
        case .stalePrompt: return tr("That connection was already answered or has expired.")
        case .other(let m): return tr("The service answered: %@.", m)
        }
    }
}
