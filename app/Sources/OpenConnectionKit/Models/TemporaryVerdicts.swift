import Foundation
import Observation
import PolicyCore

public enum VerdictDuration: String, CaseIterable, Identifiable, Sendable {
    case fiveMinutes, untilLogout, permanent
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .fiveMinutes: tr("for 5 Minutes")
        case .untilLogout: tr("Until Logout")
        case .permanent: tr("Permanently")
        }
    }
}

public struct TemporaryVerdict: Identifiable, Equatable, Sendable {
    public let id: String  // rule ID
    public let action: Action
    public let title: String
    public let deadline: Date
    public func remaining(at now: Date) -> TimeInterval { max(0, deadline.timeIntervalSince(now)) }
}

/// Timed allow and deny from the Control Center and the Monitor. They are ordinary rules with a five-minute `untilDate`
/// lifetime and a recognisable origin; "Cancel Timer" deletes the rule. No service call exists for them.
@MainActor @Observable public final class TemporaryVerdicts {
    public static let originPrefix = "controlcenter:"
    public static let duration: TimeInterval = 300
    private let store: RuleStore
    /// Login-session identifier for "Until Logout" (the authenticated session when connected, a synthetic one in simulation).
    public var loginSessionID: () -> String? = { nil }
    public var lastError: String?

    public init(store: RuleStore) { self.store = store }

    public var active: [TemporaryVerdict] {
        let now = store.now
        return store.rules.compactMap { r in
            guard r.id.hasPrefix(Self.originPrefix), let lifetime = r.lifetime, lifetime.kind == .untilDate, !lifetime.hasExpired(at: now),
                let d = lifetime.deadline, r.action != .ask
            else { return nil }
            return TemporaryVerdict(id: r.id, action: r.action, title: Self.title(r), deadline: d)
        }.sorted { $0.deadline < $1.deadline }
    }
    static func title(_ r: Rule) -> String {
        let who = r.process.map { RuleSummary.processName($0) }
        let dest = r.destination.map { RuleSummary.destinationText($0) }
        switch (who, dest) {
        case let (w?, d?): return "\(w) → \(d)"
        case let (w?, nil): return w
        case let (nil, d?): return d
        default: return "Any connection"
        }
    }

    /// Builds the rule for a monitor row or a Control Center entry. `connections` are the connections the row stands for.
    /// `via` names the helper of an "App via helper" row (and the rows under it): the rule then covers only that helper.
    public func rule(action: Action, connections: [MonitorConnection], level: MonitorLevel, title: String, via: String? = nil, duration: VerdictDuration) throws
        -> Rule
    {
        var rule = Rule(id: Self.originPrefix + UUID().uuidString, action: action, priority: duration == .permanent ? RulePriority.regular : RulePriority.high)
        let paths = Set(connections.map(\.processPath))
        if level == .process {
            rule.process = IdentityPattern(path: connections.first?.processPath ?? "")
        } else if paths.count == 1, let p = paths.first {
            rule.process = IdentityPattern(path: p)
        }
        if let via, rule.process != nil { rule.helper = IdentityPattern(path: via) }
        switch level {
        case .process: break
        case .domain: rule.destination = Destination(.domain, title)
        case .host: rule.destination = Destination(.host, title)
        case .address: rule.destination = Destination(.ip, title)
        }
        if level == .process, rule.process?.path?.isEmpty != false { throw StoreError.invalid(tr("The application's path is unknown.")) }
        rule.notes = tr("Set in the menu bar or on the Map.")
        switch duration {
        case .fiveMinutes: rule.lifetime = Lifetime(.untilDate, deadline: store.now.addingTimeInterval(Self.duration))
        case .untilLogout:
            guard let session = loginSessionID() else { throw StoreError.invalid(tr("The login session is not known, so Until Logout is not available.")) }
            rule.lifetime = Lifetime(.untilLogout, token: session)
        case .permanent: rule.id = UUID().uuidString  // permanent verdicts are ordinary rules, not timers
        }
        return rule
    }

    @discardableResult public func apply(action: Action, row: MonitorRow, in monitor: MonitorScreenModel, duration: VerdictDuration) -> Bool {
        let connections = monitor.records(for: row)
        return apply(action: action, connections: connections, level: row.level, title: row.title, via: row.via, duration: duration)
    }
    /// "Allow for 5 Minutes" on a denied connection: the denied host (else address) for the same process.
    @discardableResult public func allowTemporarily(connection c: MonitorConnection, duration: VerdictDuration = .fiveMinutes) -> Bool {
        let hostLevel: MonitorLevel = c.host != nil ? .host : .address
        return apply(action: .allow, connections: [c], level: hostLevel, title: c.host ?? c.remoteAddress, duration: duration)
    }
    /// "Allow" on a connection that was blocked. What a blocklist stopped gets an exception from the lists: the lists hold for every app, and
    /// a rule for one app could not undo a name lookup they refuse. Anything else gets a rule for this app and place.
    @discardableResult public func allowBlocked(_ c: MonitorConnection, duration: VerdictDuration) -> Bool {
        guard let host = c.host, store.repository.isOnBlocklist(c) else { return allowTemporarily(connection: c, duration: duration) }
        do {
            try store.repository.allowSite(host, until: duration == .permanent ? nil : store.now.addingTimeInterval(Self.duration))
            lastError = nil
            return true
        } catch {
            lastError = ServiceText.describe(error: error)
            return false
        }
    }
    /// "Deny for 5 Minutes" on an application: all of its connections.
    @discardableResult public func denyTemporarily(processPath: String, duration: VerdictDuration = .fiveMinutes) -> Bool {
        let c = MonitorConnection(id: "process", processPath: processPath, remoteAddress: "", firstSeen: store.now)
        return apply(action: .deny, connections: [c], level: .process, title: (processPath as NSString).lastPathComponent, duration: duration)
    }
    private func apply(action: Action, connections: [MonitorConnection], level: MonitorLevel, title: String, via: String? = nil, duration: VerdictDuration)
        -> Bool
    {
        do {
            let r = try rule(action: action, connections: connections, level: level, title: title, via: via, duration: duration)
            _ = try store.add(r, approved: true)
            lastError = nil
            return true
        } catch {
            lastError = String(describing: error)
            return false
        }
    }
    public func cancel(_ id: String) {
        do {
            try store.delete(ruleIDs: [id])
            lastError = nil
        } catch { lastError = String(describing: error) }
    }
}
