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
    /// Reads a program's signature, by which some rules name it.
    var readSignature: (String) -> CodeSignatureInfo? = { CodeSignatureInfo.read(path: $0) }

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
            r.action == .allow && r.presentation == nil && r.destination == place
                && AppSubject.isSame(r.process?.path, c.processPath) && (r.helper == nil || AppSubject.isSame(r.helper?.path, c.via)) && r.enabled != false
                && r.ports == nil && r.lifetime?.hasExpired(at: now) != true
                && repository.metadata(for: r.id).createdAt >= c.lastSeen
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
        let whole = store.rules.individual.filter {
            $0.action == .deny && $0.destination == nil && AppSubject.isSame($0.process?.path, processPath) && $0.helper == nil
        }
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
        var rule = try draft(action: action, connections: connections, level: level, title: title, via: via, duration: duration)
        outrank(&rule, over: connections, for: duration)
        return rule
    }
    /// The verdict before it is ranked against what decided the connections.
    private func draft(action: Action, connections: [MonitorConnection], level: MonitorLevel, title: String, via: String?, duration: VerdictDuration) throws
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
        // For a whole program "blocked" has to mean blocked, whatever was allowed one place at a time: the rank of the Apps page. No deny passes a list.
        if duration == .permanent, level == .process, action == .deny { rule.priority = RulePriority.extraHigh }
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

    /// The new rule has to win over what decided these connections. For good it is ranked no higher than the engine needs for that, and only
    /// where it is about one place, because a rule above the regular priority also passes every blocklist and the person's own blocked sites.
    /// A rule for good about a whole program is not ranked here: it replaces the contrary ones (`replaced`).
    private func outrank(_ rule: inout Rule, over connections: [MonitorConnection], for duration: VerdictDuration, replacing: [String] = []) {
        let decided = Set(connections.compactMap(\.ruleID)).subtracting(replacing)
        let place = rule.destination
        let beaten = store.rules.individual.filter { old in
            decided.contains(old.id) && old.action != rule.action && old.presentation == nil
                && (place.map { $0.kind != .domain || $0 == old.destination } == true || old.destination == nil || old.destination?.kind == .any)
        }
        guard let highest = beaten.map({ $0.priority ?? RulePriority.regular }).max() else { return }
        let own = rule.priority ?? RulePriority.regular
        // A verdict with an end is above the lists already.
        guard duration == .permanent else {
            rule.priority = max(own, min(highest + 1, RulePriority.extraHigh))
            return
        }
        guard place != nil else { return }
        for priority in own...RulePriority.extraHigh {
            rule.priority = priority
            if connections.allSatisfy({ wins(rule, over: beaten, for: $0) }) { return }
        }
    }
    /// What the engine says when only `rule` and the rules it is to beat are there, as they stood when they decided.
    private func wins(_ rule: Rule, over beaten: [Rule], for c: MonitorConnection) -> Bool {
        let stood = beaten.map { old in
            var old = old
            (old.lifetime, old.profileID, old.groupID) = (nil, nil, nil)
            return old
        }
        guard var engine = try? PolicyEngine(policy: Policy(rules: stood + [rule])) else { return true }
        return engine.evaluate(flow(of: c, named: stood)).action == rule.action
    }
    /// The connection as the engine saw it. The monitor's row carries no signature, so it takes the one the rules to beat name.
    private func flow(of c: MonitorConnection, named rules: [Rule]) -> Flow {
        func identity(_ path: String, _ patterns: [IdentityPattern]) -> ProcessIdentity {
            ProcessIdentity(
                path: path, codeIdentifier: patterns.lazy.compactMap(\.codeIdentifier).first,
                teamIdentifier: patterns.lazy.compactMap(\.teamIdentifier).first, signatureTrusted: true)
        }
        let isAddress = IPAddressSyntax.isValid(c.remoteAddress)
        var flow = Flow(
            id: c.id, process: identity(c.processPath, rules.compactMap(\.process)), userID: rules.lazy.compactMap(\.userID).first ?? getuid(),
            direction: c.direction == .incoming ? .incoming : .outgoing, transport: c.transport.flatMap { Transport(rawValue: $0.lowercased()) } ?? .tcp,
            remoteAddress: isAddress ? c.remoteAddress : "192.0.2.1", remotePort: c.remotePort, timestamp: store.now)
        flow.verifiedHostnames = (c.host ?? (isAddress ? nil : c.remoteAddress)).map { [$0] }
        flow.helper = c.via.map { identity($0, rules.compactMap(\.helper)) }
        return flow
    }
    /// The rules that say the opposite of `rule` about the same program and place, which it takes the place of rather than pile up beside them. A
    /// verdict with an end takes the place of another one only, so that a rule for good is back when it ends. For a whole program they are the
    /// rules the Apps page would replace. Those of a list or a profile, another user's, and those that only present are not a verdict's to delete.
    private func replaced(by rule: Rule, for duration: VerdictDuration) -> [Rule] {
        guard let path = rule.process?.path else { return [] }
        let subject = AppSubject(path: path, signature: readSignature(path))
        return store.rules.individual.filter { old in
            guard old.action != rule.action, old.presentation == nil, AppSubject.isSame(old.helper?.path, rule.helper?.path), subject.isNamed(by: old.process),
                old.groupID == nil, old.profileID == nil, old.userID == nil || old.userID == getuid(),
                duration == .permanent || old.lifetime != nil && old.id.hasPrefix(Self.originPrefix)
            else { return false }
            if let place = rule.destination {
                return old.destination == place && old.direction != .incoming && old.ports == nil && old.transport == nil && old.protocolNumber == nil
            }
            var whole = old
            whole.helper = nil
            return AppStanding.coversWholeApp(whole)
        }
    }
    /// Whether what the person is told holds: the connections of one place are treated as `rule` says, or the whole program at a place it has never
    /// contacted. Lists are left out, which stay in force.
    private func holds(_ rule: Rule, for connections: [MonitorConnection]) -> Bool {
        guard let path = rule.process?.path, var policy = try? store.configuration.policy(forProfile: store.activeProfileID) else { return true }
        policy.rules = policy.rules.rules(outside: Set(store.repository.blocklists.map(\.id)))
        guard var engine = try? PolicyEngine(policy: policy) else { return true }
        let process = AppSubject(path: path, signature: readSignature(path)).process
        let helper = rule.helper?.path.map { AppSubject(path: $0, signature: readSignature($0)).process }
        // 192.0.2.1 is reserved for documentation (RFC 5737), and `.invalid` never resolves (RFC 2606).
        let never = MonitorConnection(id: "standing", processPath: path, host: "a-new-place.invalid", remoteAddress: "192.0.2.1", firstSeen: store.now)
        return (rule.destination == nil ? [never] : connections).allSatisfy { c in
            var asked = flow(of: c, named: [])
            (asked.process, asked.helper, asked.profileID) = (process, helper, store.activeProfileID)
            return engine.evaluate(asked).action == rule.action
        }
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
    /// Adds the rule of a verdict in the place of the ones that said otherwise, and says so when a rule it may not touch still does.
    func apply(action: Action, connections: [MonitorConnection], level: MonitorLevel, title: String, via: String? = nil, duration: VerdictDuration) -> Bool {
        do {
            var r = try draft(action: action, connections: connections, level: level, title: title, via: via, duration: duration)
            let old = replaced(by: r, for: duration).map(\.id)
            outrank(&r, over: connections, for: duration, replacing: old)
            // The new rule first: if it cannot be saved, the old decision still stands.
            _ = try store.add(r, approved: true)
            if !old.isEmpty { try store.delete(ruleIDs: old) }
            if duration == .permanent, level == .process, action == .deny, r.helper == nil, let path = r.process?.path {
                try store.repository.closePlaces(of: AppSubject(path: path, signature: readSignature(path)))
            }
            // A rule with an end is bound to a session or a time that only a live connection carries.
            if duration == .permanent, !holds(r, for: connections) {
                let app = AppName.ofProcess(r.process?.path ?? "")
                lastError = action == .allow ? tr("Another rule still blocks %@.", app) : tr("Another rule still allows %@.", app)
                return false
            }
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
