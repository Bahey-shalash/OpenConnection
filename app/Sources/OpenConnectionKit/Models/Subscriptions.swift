import Foundation
import PolicyCore
import PolicyService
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
        case .neverUpdated: "Not updated yet"
        case .upToDate: "Up to date"
        case .failing: "Failing (\(info.consecutiveFailures) in a row)"
        case .disabled: "Inactive"
        }
    }
    /// "Cosmetic rules ignored: 120", sorted, with our own wording for the known keys and the raw key otherwise.
    public static func parseCounts(_ info: SubscriptionInfo) -> [String] {
        (info.parseCounts ?? [:]).sorted { $0.key < $1.key }.map { key, value in "\(label(key)): \(value)" }
    }
    static func label(_ key: String) -> String {
        let known = [
            "cosmeticRulesIgnored": "Cosmetic rules ignored", "unsupportedRules": "Unsupported rules", "exceptions": "Exceptions skipped",
            "ipv4": "IPv4 entries", "ipv6": "IPv6 entries", "ipv4Entries": "IPv4 entries", "ipv6Entries": "IPv6 entries",
            "cosmetic": "Cosmetic rules ignored", "unsupported": "Unsupported rules"
        ]
        if let k = known[key] { return k }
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
        case "updated": return r.applied ? "Updated. \(r.info.ruleCount) rules applied." : "Downloaded, but not applied: \(r.applyError ?? "unknown reason")."
        case "notModified": return "Already up to date."
        case "skipped": return "Not due yet."
        default: return "Update failed: \(r.detail ?? r.info.lastError ?? "unknown reason")."
        }
    }
}

extension RuleStore {
    /// Subscribes through the service. The group's name and description are app metadata, saved with the settings.
    @discardableResult public func addSubscription(
        url: String, name: String, kind: SubscriptionKindWire, interval: SubscriptionInterval = .manual, disableNewAllowRules: Bool = true
    ) async throws -> SubscriptionInfo {
        guard let backend, isRemote else { throw StoreError.invalid("Online lists are managed by the policy service. Connect it first.") }
        try guardEditing()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw StoreError.invalid("Enter a name for the list.") }
        guard !groupMetadata.values.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            throw StoreError.invalid("A group named \(trimmed) already exists.")
        }
        let valid: URL
        do { valid = try BlocklistParser.validateSubscriptionURL(url.trimmingCharacters(in: .whitespaces)) } catch {
            throw StoreError.invalid("The address must use HTTPS and carry no credentials or fragment.")
        }
        let groupID = UUID().uuidString
        let descriptor = SubscriptionDescriptor(
            id: UUID().uuidString, url: valid.absoluteString, kind: kind, groupID: groupID, updateIntervalSeconds: interval.rawValue,
            disableNewAllowRules: disableNewAllowRules, active: true)
        groupMetadata[groupID] = GroupMetadata(name: trimmed, kind: .subscribed, subscriptionURL: valid.absoluteString)
        do {
            let info = try await backend.addSubscription(descriptor)
            await reloadConfiguration()
            subscriptions = (try? await backend.subscriptions()) ?? subscriptions
            persist()
            return info
        } catch {
            groupMetadata.removeValue(forKey: groupID)
            throw StoreError.invalid(Self.describeSync(error))
        }
    }
    public func subscription(forGroup id: String) -> SubscriptionInfo? { subscriptions.first { $0.descriptor.groupID == id } }

    public func removeSubscription(_ info: SubscriptionInfo, deleteRules: Bool) async throws {
        guard let backend, isRemote else { throw StoreError.invalid("Connect the policy service first.") }
        try guardEditing()
        do { _ = try await backend.removeSubscription(id: info.descriptor.id, deleteRules: deleteRules) } catch {
            throw StoreError.invalid(Self.describeSync(error))
        }
        if deleteRules {
            groupMetadata.removeValue(forKey: info.descriptor.groupID)
        } else {
            updateGroupMetadata(info.descriptor.groupID) {
                $0.kind = .local
                $0.subscriptionURL = nil
            }
        }
        await reloadConfiguration()
        subscriptions = (try? await backend.subscriptions()) ?? subscriptions
        persist()
    }
    public func setSubscriptionActive(_ info: SubscriptionInfo, active: Bool) async throws {
        guard let backend, isRemote else { throw StoreError.invalid("Connect the policy service first.") }
        try guardEditing()
        do { _ = try await backend.setSubscriptionActive(id: info.descriptor.id, active: active) } catch { throw StoreError.invalid(Self.describeSync(error)) }
        await reloadConfiguration()
        subscriptions = (try? await backend.subscriptions()) ?? subscriptions
    }
    /// How often the list is fetched from now on: only when asked, weekly or monthly.
    public func setSubscriptionSchedule(_ info: SubscriptionInfo, _ interval: SubscriptionInterval) async throws {
        guard let backend, isRemote else { throw StoreError.invalid("Connect the policy service first.") }
        try guardEditing()
        do { _ = try await backend.setSubscriptionSchedule(id: info.descriptor.id, seconds: interval.rawValue) } catch {
            throw StoreError.invalid(Self.describeSync(error))
        }
        subscriptions = (try? await backend.subscriptions()) ?? subscriptions
    }
    /// Update Now (`force` false: only when due) and Update Now Without Cache (`force` true).
    @discardableResult public func updateSubscription(_ info: SubscriptionInfo, force: Bool) async throws -> SubscriptionUpdateResult {
        guard let backend, isRemote else { throw StoreError.invalid("Connect the policy service first.") }
        let result: SubscriptionUpdateResult
        do { result = try await backend.updateSubscription(id: info.descriptor.id, force: force) } catch { throw StoreError.invalid(Self.describeSync(error)) }
        if result.applied { await reloadConfiguration() }
        subscriptions = (try? await backend.subscriptions()) ?? subscriptions
        return result
    }
}

/// The service's refusal reasons in plain language. The first three are the new statistics and cancel codes.
public enum ServiceText {
    public static func describe(_ reply: ServiceReplyError) -> String {
        switch reply {
        case .revisionConflict: return "The rules changed elsewhere, so your last change was not applied. The list was reloaded."
        case .invalid(let why):
            if why.contains("statistics-rollback-detected") {
                return
                    "The statistics store is older than the service recorded (a rollback was detected). Statistics are paused until an "
                    + "administrator accepts the restored data."
            }
            if why.contains("statistics-unavailable") {
                return "The statistics store could not be opened, so statistics are unavailable. Decisions are not affected."
            }
            if why.contains("identity-change-pending") {
                return "This connection is waiting for a decision about a changed program. Answer the signature panel in the alert first."
            }
            if why.contains("process-running") { return "The service says this process is still running, so its attempt cannot be cancelled." }
            return "The service rejected the change: \(why)."
        case .unauthorized:
            return
                "The service refused this change. Either this user is not an administrator and global rule editing is off, or the change came from "
                + "a Terminal or scripting host that Security settings do not allow."
        case .storageFailure: return "The service could not save the change."
        case .unavailable: return "The service does not offer this."
        case .stopped: return "The service is shutting down."
        case .stalePrompt: return "That connection was already answered or has expired."
        case .other(let m): return "The service answered: \(m)."
        }
    }
}
