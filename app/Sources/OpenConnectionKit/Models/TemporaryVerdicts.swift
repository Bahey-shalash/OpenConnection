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

/// What a blocked row offers: the answer given since, nothing to do, or "Allow".
public enum BlockedStanding: Equatable, Sendable {
    /// Nil: no rule blocks it any more, and there is nothing to end.
    case allowed(Allowance?)
    case blocked(listed: Bool)
}

/// Timed allow and deny from the Control Center and the Monitor. They are ordinary rules with a five-minute `untilDate`
/// lifetime and a recognisable origin; "Cancel Timer" deletes the rule. No service call exists for them.
@MainActor @Observable public final class TemporaryVerdicts {
    nonisolated public static let originPrefix = "controlcenter:"
    /// After the id of a verdict, for its second rule (`TemporaryVerdictRanking.Change.bare`).
    nonisolated static let bareSuffix = ".bare"
    nonisolated public static let duration: TimeInterval = 300
    private let store: RuleStore
    /// Login-session identifier for "Until Logout" (the authenticated session when connected, a synthetic one in simulation).
    public var loginSessionID: () -> String? = { nil }
    public var lastError: String?
    /// The rule of the last choice that holds as it was said, for the row it was made on. Nil when it does not.
    private(set) var made: String?
    /// Reads the signature of a program that has not connected since the service started, by which some rules name it.
    var readSignature: (String) -> CodeSignatureInfo? = { CodeSignatureInfo.known(path: $0) }

    public init(store: RuleStore) { self.store = store }

    /// The answers that hold now and end by themselves. One that was switched off does nothing.
    public var active: [TemporaryVerdict] {
        let now = store.now
        return store.rules.individual.compactMap { r in
            guard r.id.hasPrefix(Self.originPrefix), r.enabled != false, let lifetime = r.lifetime, lifetime.kind == .untilDate, !lifetime.hasExpired(at: now),
                let d = lifetime.deadline, r.action != .ask, !isSecond(r.id)
            else { return nil }
            return TemporaryVerdict(id: r.id, action: r.action, title: Self.title(r), deadline: d)
        }.sorted { $0.deadline < $1.deadline }
    }
    /// Whether the rule goes with another one, which stands for both.
    private func isSecond(_ id: String) -> Bool { id.hasSuffix(Self.bareSuffix) && store.repository.rule(String(id.dropLast(Self.bareSuffix.count))) != nil }
    /// Asked of the rules as they stand, each time the row is shown: the heading of its menu and what the menu does come from the same answer.
    public func standing(of c: MonitorConnection) -> BlockedStanding {
        let listed = c.host != nil && store.repository.isOnBlocklist(c)
        if let allowance = allowance(for: c, listed: listed) { return .allowed(allowance) }
        return isOpen(c, listed: listed) ? .allowed(nil) : .blocked(listed: listed)
    }
    /// Whether an "Allow" would change nothing: everything it is about gets through already.
    private func isOpen(_ c: MonitorConnection, listed: Bool) -> Bool {
        // What blocked it may be an entry of a list that is not loaded, which cannot be asked about.
        if listed, store.repository.link?.holdsPartialBlocklists == true { return false }
        let request = Self.request(for: c, duration: .permanent)
        guard let draft = try? draft(request), let ranking = ranking(for: request) else { return false }
        return ranking.holds(draft, for: request.connections)
    }
    /// The answer given since the connection was blocked, or nil. `listed`: a blocklist stopped it (`RuleRepository.isOnBlocklist`), which
    /// only an exception from the lists undoes. A rule from before the block is no answer to it.
    public func allowance(for c: MonitorConnection, listed: Bool) -> Allowance? {
        let repository = store.repository
        if listed {
            guard let host = c.host?.lowercased() else { return nil }
            // Another list may leave the site out while the one that stopped it does not.
            let list = c.ruleID.flatMap { repository.rule($0)?.groupID }
            let sites = repository.allowedSites.filter { site in
                site.profiles == nil && (site.name == host || site.includesSubdomains && host.hasSuffix("." + site.name))
                    && (list.map(site.lists.contains) ?? true)
            }
            guard !sites.isEmpty else { return nil }
            return Allowance(ruleIDs: [], sites: sites, deadline: sites.contains { $0.expiresAt == nil } ? nil : sites.compactMap(\.expiresAt).max())
        }
        let place = c.host.map { Destination(.host, $0) } ?? Destination(.ip, c.remoteAddress)
        let now = store.now
        let rules = store.rules.individual.filter { r in
            r.action == .allow && r.presentation == nil && r.destination == place && r.enabled != false
                && r.ports == nil && r.lifetime?.hasExpired(at: now) != true
                && repository.metadata(for: r.id).createdAt >= c.lastSeen
                && isNamed(c.processPath, by: r.process) && (r.helper == nil || c.via.map { isNamed($0, by: r.helper) } ?? false)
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
        // Only the rules a click made for a while are looked at: this is asked for every row, and reading a signature takes the main thread.
        let timed = active.filter { $0.action == .deny }
        let ids = Set(timed.map(\.id))
        let whole = Set(
            store.rules.individual.filter {
                ids.contains($0.id) && $0.destination == nil && $0.helper == nil && isNamed(processPath, by: $0.process)
            }.map(\.id))
        return timed.first { whole.contains($0.id) }
    }
    /// The signature is read only for a rule that does not name a path.
    private func isNamed(_ path: String, by pattern: IdentityPattern?) -> Bool {
        if let named = pattern?.path, !AppSubject.isSame(named, path) { return false }
        if pattern?.path != nil, pattern?.codeIdentifier == nil { return true }
        return store.repository.subject(of: path, signature: readSignature).isNamed(by: pattern)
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

    /// Ranks against the rules as they stand now.
    var ranking: TemporaryVerdictRanking? { store.repository.ranking(inProfile: store.activeProfileID, readSignature: readSignature) }
    /// The same, knowing what was clicked.
    private func ranking(for request: VerdictRequest) -> TemporaryVerdictRanking? {
        var ranking = ranking
        ranking?.programs = [request.program, request.via].compactMap { $0 } + request.connections.flatMap { [$0.processPath, $0.via].compactMap { $0 } }
        return ranking
    }
    func draft(_ request: VerdictRequest) throws -> Rule {
        try request.draft(at: store.now, session: loginSessionID, naming: store.repository.pattern(for:))
    }
    @discardableResult public func apply(action: Action, row: MonitorRow, in monitor: MonitorScreenModel, duration: VerdictDuration) -> Bool {
        let connections = monitor.records(for: row)
        // What the row stood for may have left the list while its menu was open. A row of one program still names it; for a server's own row
        // nobody can tell any more whether it was one program or many, and a rule without a program would hold for every one.
        guard !connections.isEmpty || row.program != nil, row.program != "" else {
            made = nil
            lastError = row.program == "" ? tr("The application's path is unknown.") : errorText(StoreError.notFound)
            return false
        }
        return apply(
            VerdictRequest(
                action: action, duration: duration, level: row.level, title: row.title,
                program: connections.isEmpty ? row.program : VerdictRequest.program(of: connections, level: row.level), via: row.via, connections: connections))
    }
    /// "Allow for 5 Minutes" on a denied connection: the denied host (else address) for the same process.
    @discardableResult public func allowTemporarily(connection c: MonitorConnection, duration: VerdictDuration = .fiveMinutes) -> Bool {
        apply(Self.request(for: c, duration: duration))
    }
    /// "Allow" on a connection that was blocked. What a blocklist stopped gets an exception from the lists: the lists hold for every app, and
    /// a rule for one app could not undo a name lookup they refuse. The app's own rules are looked at in the same step.
    @discardableResult public func allowBlocked(_ c: MonitorConnection, duration: VerdictDuration) -> Bool {
        guard c.host != nil, store.repository.isOnBlocklist(c) else { return allowTemporarily(connection: c, duration: duration) }
        return allowListed(Self.request(for: c, duration: duration))
    }
    private static func request(for c: MonitorConnection, duration: VerdictDuration) -> VerdictRequest {
        VerdictRequest(
            action: .allow, duration: duration, level: c.host != nil ? .host : .address, title: c.host ?? c.remoteAddress, program: c.processPath, via: c.via,
            connections: [c])
    }
    /// "Deny for 5 Minutes" on an application: all of its connections, those of them at hand.
    @discardableResult public func denyTemporarily(
        processPath: String, connections: [MonitorConnection] = [], duration: VerdictDuration = .fiveMinutes
    ) -> Bool {
        apply(
            VerdictRequest(
                action: .deny, duration: duration, level: .process, title: AppName.ofProcess(processPath), program: processPath, connections: connections))
    }
    /// The one way a choice becomes a rule: ranked against what decides now, added in the place of what said otherwise, and looked at again.
    /// Says whether what the person is told holds; what does not is in `lastError`.
    @discardableResult func apply(_ request: VerdictRequest) -> Bool {
        made = nil
        do {
            var verdict = try draft(request)
            // Only a rank above the regular one passes a list, and a long list of addresses may not be here to be asked.
            let isListed = request.isListed || request.connections.contains { store.repository.isOnBlocklist($0) }
            if isListed, verdict.action == .allow, verdict.destination?.kind == .ip {
                verdict.priority = max(verdict.priority ?? RulePriority.regular, RulePriority.overridesBlocklist)
            }
            let change = ranking(for: request)?.change(for: verdict, over: request.connections) ?? TemporaryVerdictRanking.Change(add: verdict)
            // The new rule first: if it cannot be saved, the old decision still stands.
            _ = try store.add([change.add, change.bare].compactMap { $0 }, approved: true)
            if !change.remove.isEmpty { try store.delete(ruleIDs: change.remove) }
            if let subject = change.closes { try store.repository.closePlaces(of: subject, comingInToo: true) }
            // Asked about what was clicked: the rule that was added may have had to be narrower than that.
            if !change.isProven, let shortfall = ranking(for: request)?.shortfall(of: verdict, for: request.connections) {
                lastError = Self.problem(shortfall, verdict, program: request.program)
                return false
            }
            (lastError, made) = (nil, change.add.id)
            return true
        } catch {
            lastError = errorText(error)
            return false
        }
    }
    /// Whether an entry of a list names what is asked about, left out by an exception or not.
    func isNamedByList(_ request: VerdictRequest) -> Bool {
        guard let ranking = ranking(for: request), let draft = try? draft(request) else { return false }
        return ranking.isNamedByList(draft)
    }
    /// Whether no app still reaches a site that went on the person's own list, past it. `entry` is that list's.
    func isBlockedForEveryApp(_ entry: Rule) -> Bool {
        var asked = entry
        asked.groupID = nil
        guard ranking?.isUnopposed(asked, for: []) != false else {
            lastError = Self.problem(.rule, asked, program: nil)
            return false
        }
        (lastError, made) = (nil, entry.id)
        return true
    }
    /// A choice of several parts holds only as a whole.
    func forgetChoice() { made = nil }
    private static func problem(_ shortfall: TemporaryVerdictRanking.Shortfall, _ rule: Rule, program: String?) -> String {
        let who = program.map { AppName.ofProcess($0) } ?? rule.destination?.value ?? ""
        if shortfall == .lists { return tr("Sites on a blocklist stay blocked for %@.", who) }
        return rule.action == .allow ? tr("Another rule still blocks %@.", who) : tr("Another rule still allows %@.", who)
    }
    /// "Allow" on a site that a list stops. The lists leave it out, which holds for every app, and where one app was clicked, its own rules are
    /// ranked over in the same step. An exception that is there for good stays one.
    @discardableResult func allowListed(_ request: VerdictRequest) -> Bool {
        made = nil
        do {
            try leaveOut(request)
            guard let draft = try? draft(request), let ranking = ranking(for: request) else { return false }
            // The exception grants nothing, so what would be asked about is as it should be: only what still says no is left to answer.
            if ranking.isUnopposed(draft, for: request.connections) {
                lastError = nil
                return true
            }
            if request.program != nil { return apply(request) }
            lastError = Self.problem(.rule, draft, program: request.program)
            return false
        } catch {
            lastError = errorText(error)
            return false
        }
    }
    private func leaveOut(_ request: VerdictRequest) throws {
        let repository = store.repository
        let end = request.duration == .permanent ? nil : store.now.addingTimeInterval(Self.duration)
        let name = TemporaryVerdictRanking.normalized(request.title)
        let forGood = repository.allowedSites.filter { site in
            site.name == name && site.expiresAt == nil && site.profiles == nil && (site.includesSubdomains || request.level != .domain)
        }
        let rest = Set(repository.blocklists.map(\.id)).subtracting(forGood.flatMap(\.lists))
        if !forGood.isEmpty, rest.isEmpty { return }
        try repository.allowSite(request.title, includesSubdomains: request.level == .domain, lists: end == nil || forGood.isEmpty ? nil : rest, until: end)
    }
    public func cancel(_ id: String) {
        do {
            try store.delete(ruleIDs: [id] + [id + Self.bareSuffix].filter { store.repository.rule($0) != nil })
            lastError = nil
        } catch { lastError = errorText(error) }
    }
}
