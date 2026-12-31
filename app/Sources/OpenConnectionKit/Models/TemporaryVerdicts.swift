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

/// What lets a connection that was blocked through by now: a rule for the app and the place, or the lists' exception for the place.
public struct Allowance: Equatable, Sendable {
    let ruleIDs: [String]
    let sites: [AllowedSite]
    /// Nil for good.
    public let deadline: Date?
    /// The minutes that are left, at least one, or nil for good.
    public func minutesLeft(at now: Date) -> Int? { deadline.map { max(1, Int(($0.timeIntervalSince(now) / 60).rounded(.up))) } }
    /// How long until the minutes change or the end comes, or nil when nothing about it moves any more.
    public func untilNextMinute(at now: Date) -> TimeInterval? {
        guard let left = deadline?.timeIntervalSince(now), left > 0 else { return nil }
        let part = left.truncatingRemainder(dividingBy: 60)
        return part > 0 ? part : 60
    }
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
        return store.rules.individual.compactMap { r in
            guard r.id.hasPrefix(Self.originPrefix), let lifetime = r.lifetime, lifetime.kind == .untilDate, !lifetime.hasExpired(at: now),
                let d = lifetime.deadline, r.action != .ask
            else { return nil }
            return TemporaryVerdict(id: r.id, action: r.action, title: Self.title(r), deadline: d)
        }.sorted { $0.deadline < $1.deadline }
    }
    /// The answer given since the connection was blocked, or nil. `listed`: a blocklist stopped it (`RuleRepository.isOnBlocklist`), which
    /// only an exception from the lists undoes. A rule from before the block is no answer to it.
    public func allowance(for c: MonitorConnection, listed: Bool) -> Allowance? {
        let repository = store.repository
        if listed {
            guard let host = c.host?.lowercased() else { return nil }
            let sites = repository.allowedSites.filter { site in
                site.profiles == nil && (site.name == host || site.includesSubdomains && host.hasSuffix("." + site.name))
            }
            guard !sites.isEmpty else { return nil }
            return Allowance(ruleIDs: [], sites: sites, deadline: sites.contains { $0.expiresAt == nil } ? nil : sites.compactMap(\.expiresAt).max())
        }
        let place = c.host.map { Destination(.host, $0) } ?? Destination(.ip, c.remoteAddress)
        let now = store.now
        let rules = store.rules.individual.filter { r in
            r.action == .allow && r.destination == place && r.process?.path == c.processPath && (r.helper == nil || r.helper?.path == c.via)
                && r.enabled != false && r.ports == nil && r.lifetime?.hasExpired(at: now) != true && repository.metadata(for: r.id).createdAt >= c.lastSeen
        }
        guard !rules.isEmpty else { return nil }
        let forGood = rules.contains { $0.lifetime?.deadline == nil }
        return Allowance(ruleIDs: rules.map(\.id), sites: [], deadline: forGood ? nil : rules.compactMap { $0.lifetime?.deadline }.max())
    }
    /// "End": the usual rules apply again.
    public func end(_ allowance: Allowance) {
        do {
            if !allowance.ruleIDs.isEmpty { try store.delete(ruleIDs: allowance.ruleIDs) }
            for site in allowance.sites { try store.repository.removeAllowedSite(site) }
            lastError = nil
        } catch { lastError = errorText(error) }
    }
    /// The rule that blocks the whole app for now, if one does.
    public func block(of processPath: String) -> TemporaryVerdict? {
        let whole = store.rules.individual.filter { $0.action == .deny && $0.destination == nil && $0.process?.path == processPath && $0.helper == nil }
        let ids = Set(whole.map(\.id))
        return active.first { ids.contains($0.id) }
    }
    static func title(_ r: Rule) -> String {
        var who = r.process.map { RuleSummary.processName($0) }
        if let app = who, let helper = r.helper { who = tr("%@ via %@", app, RuleSummary.processName(helper)) }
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
        outrank(&rule, over: connections)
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

    /// A rule that decided these connections the other way, for the same place or for everything, would tie with `rule` or win by naming the
    /// program more closely. A rule about one place stays in force under a rule about the whole app.
    private func outrank(_ rule: inout Rule, over connections: [MonitorConnection]) {
        let decided = Set(connections.compactMap(\.ruleID))
        let beaten = store.rules.individual.filter { old in
            decided.contains(old.id) && old.action != rule.action && (old.destination == nil || old.destination == rule.destination)
        }
        guard let highest = beaten.map({ $0.priority ?? RulePriority.regular }).max() else { return }
        rule.priority = max(rule.priority ?? RulePriority.regular, min(highest + 1, RulePriority.extraHigh))
    }

    @discardableResult public func apply(action: Action, row: MonitorRow, in monitor: MonitorScreenModel, duration: VerdictDuration) -> Bool {
        var connections = monitor.records(for: row)
        // What the row stood for may have left the list while its menu was open. A row of one program still names it; for a server's own row
        // nobody can tell any more whether it was one program or many, and a rule without a program would hold for every one.
        if connections.isEmpty, let program = row.program {
            connections = [MonitorConnection(id: "row", processPath: program, remoteAddress: "", firstSeen: store.now)]
        }
        guard !connections.isEmpty, row.program != "" else {
            lastError = row.program == "" ? tr("The application's path is unknown.") : errorText(StoreError.notFound)
            return false
        }
        return apply(action: action, connections: connections, level: row.level, title: row.title, via: row.via, duration: duration)
    }
    /// "Allow for 5 Minutes" on a denied connection: the denied host (else address) for the same process.
    @discardableResult public func allowTemporarily(connection c: MonitorConnection, duration: VerdictDuration = .fiveMinutes) -> Bool {
        let hostLevel: MonitorLevel = c.host != nil ? .host : .address
        return apply(action: .allow, connections: [c], level: hostLevel, title: c.host ?? c.remoteAddress, via: c.via, duration: duration)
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
            lastError = errorText(error)
            return false
        }
    }
    /// "Deny for 5 Minutes" on an application: all of its connections.
    @discardableResult public func denyTemporarily(processPath: String, duration: VerdictDuration = .fiveMinutes) -> Bool {
        let c = MonitorConnection(id: "process", processPath: processPath, remoteAddress: "", firstSeen: store.now)
        return apply(action: .deny, connections: [c], level: .process, title: AppName.ofProcess(processPath), duration: duration)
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
            lastError = errorText(error)
            return false
        }
    }
    public func cancel(_ id: String) {
        do {
            try store.delete(ruleIDs: [id])
            lastError = nil
        } catch { lastError = errorText(error) }
    }
}
