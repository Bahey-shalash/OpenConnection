import Foundation
import PolicyCore

/// How a verdict ranks against the rules in force, what it takes the place of, and what it closes. Values in, values out: nothing here saves.
struct TemporaryVerdictRanking {
    /// Every rule, the entries of the lists among them.
    var rules: RuleList
    /// The policy of the active profile, for its groups and its mode. Its own rules are replaced by the ones asked about.
    var policy: Policy
    var lists: Set<String>
    var profileID: String?
    var now: Date
    /// Reads a program's signature, by which some rules name it.
    var readSignature: (String) -> CodeSignatureInfo?

    /// What a verdict changes: the rule it adds, the ones that rule takes the place of, and the program whose places are closed after it.
    struct Change {
        var add: Rule
        var remove: [String] = []
        var closes: AppSubject?
    }

    /// The verdict before it is ranked against the rules in force.
    static func draft(
        action: Action, connections: [MonitorConnection], level: MonitorLevel, title: String, via: String?, duration: VerdictDuration, at now: Date,
        session: () -> String?
    ) throws -> Rule {
        let priority = duration == .permanent ? RulePriority.regular : RulePriority.high
        var rule = Rule(id: TemporaryVerdicts.originPrefix + UUID().uuidString, action: action, priority: priority)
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
        case .fiveMinutes: rule.lifetime = Lifetime(.untilDate, deadline: now.addingTimeInterval(TemporaryVerdicts.duration))
        case .untilLogout:
            guard let session = session() else { throw StoreError.invalid(tr("The login session is not known, so Until Logout is not available.")) }
            rule.lifetime = Lifetime(.untilLogout, token: session)
        case .permanent: rule.id = UUID().uuidString  // permanent verdicts are ordinary rules, not timers
        }
        return rule
    }

    func change(for verdict: Rule, over connections: [MonitorConnection]) -> Change {
        let remove = replaced(by: verdict).map(\.id)
        let add = ranked(verdict, over: connections, without: Set(remove))
        var closes: AppSubject?
        // "Blocked" has to mean blocked: the places of a program that is blocked for good do not stay open.
        if add.lifetime == nil, add.action == .deny, add.destination == nil, add.helper == nil, let path = add.process?.path { closes = subject(path) }
        return Change(add: add, remove: remove, closes: closes)
    }

    /// The new rule has to win at what it is about, decided from the rules in force: the one a connection remembers may be gone or not be the one
    /// that decides now. It is made only as strong as the engine needs for that. A rule above the regular priority also passes every blocklist and
    /// the person's own blocked sites, so one for good about a whole program never goes there to allow.
    func ranked(_ verdict: Rule, over connections: [MonitorConnection], without replaced: Set<String> = []) -> Rule {
        // A block for good of a whole program has the rank of the Apps page, and the places are closed after it (`closed`).
        if verdict.lifetime == nil, verdict.destination == nil, verdict.helper == nil, verdict.action == .deny { return verdict }
        let others = inForce(beside: verdict).filter { !replaced.contains($0.id) }
        let aimed = claim(verdict, connections, others, aiming: true)
        let own = verdict.priority ?? RulePriority.regular
        let top = verdict.lifetime == nil && verdict.destination == nil && verdict.action != .deny ? own : RulePriority.extraHigh
        let shapes = shapes(of: verdict, beside: others, for: connections)
        for priority in own...top {
            for var candidate in shapes {
                candidate.priority = priority
                var asked = candidate
                asked.lifetime = nil
                if holds(asked.action, at: aimed, under: RuleList(others + [asked])) { return candidate }
            }
        }
        // Nothing wins: a block is then as strong as it can be, and an allow stays as it was asked for.
        var rule = verdict
        if rule.action == .deny { rule.priority = top }
        return rule
    }

    /// Whether what the person is told holds, under these rules, which have the verdict among them. Lists stay in force, so they count only where
    /// a place is allowed.
    func holds(_ verdict: Rule, for connections: [MonitorConnection]) -> Bool {
        guard verdict.process?.path != nil else { return true }
        let others = inForce(beside: verdict)
        var asked = RuleList(others)
        if verdict.destination != nil, verdict.action == .allow { for list in lists.sorted() { asked.append(rules.rules(inGroup: list)) } }
        return holds(verdict.action, at: claim(verdict, connections, others, aiming: false), under: asked)
    }
    private func holds(_ action: Action, at flows: [Flow], under rules: RuleList) -> Bool {
        var policy = policy
        policy.rules = rules
        guard var engine = try? PolicyEngine(policy: policy) else { return true }
        return flows.allSatisfy { engine.evaluate($0).action == action }
    }

    /// The rule as asked for, then made to name the program as closely as a rule that says otherwise does, and narrower in whose connections and
    /// which direction it covers. All else being equal a block wins, so an allow has to be narrower and a block only as narrow.
    private func shapes(of rule: Rule, beside others: [Rule], for connections: [MonitorConnection]) -> [Rule] {
        let (named, copied) = namings(of: rule, beside: others)
        // A rule for good is not narrowed: it replaces what says otherwise about the same, and what is left is not its to overrule.
        guard rule.lifetime != nil else { return named + copied }
        let users = Set(connections.map { $0.userID ?? getuid() })
        let outgoing = !connections.contains { $0.direction == .incoming }
        func outward(_ rules: [Rule]) -> [Rule] {
            guard outgoing else { return [] }
            return rules.map { rule in
                var rule = rule
                rule.direction = .outgoing
                return rule
            }
        }
        func owned(_ rules: [Rule]) -> [Rule] {
            guard users.count == 1 else { return [] }
            return rules.map { rule in
                var rule = rule
                rule.userID = users.first
                return rule
            }
        }
        return [named, copied].flatMap { rules in
            // A block narrowed to one direction lets the other through, so it takes the person first; an allow the other way round.
            let first = rule.action == .deny ? owned(rules) : outward(rules)
            let second = rule.action == .deny ? outward(rules) : owned(rules)
            return rules + first + second + owned(outward(rules))
        }
    }
    /// `named` adds the path to how a contrary rule names the program. `copied` takes its very words, which may be a signature alone: two rules
    /// that name a program alike are compared by what else they say.
    private func namings(of rule: Rule, beside others: [Rule]) -> (named: [Rule], copied: [Rule]) {
        var named = [rule]
        var copied: [Rule] = []
        for other in others where other.action != rule.action && other.presentation == nil {
            var shaped = rule
            if var process = other.process, let path = rule.process?.path {
                process.path = path
                shaped.process = process
            }
            if var helper = other.helper, let path = rule.helper?.path, AppSubject.isSame(helper.path ?? path, path) {
                helper.path = path
                shaped.helper = helper
            }
            if !named.contains(shaped) { named.append(shaped) }
            if rule.process != nil, let process = other.process {
                shaped.process = process
                if !named.contains(shaped), !copied.contains(shaped) { copied.append(shaped) }
            }
        }
        return (named, copied)
    }

    /// The rules that could decide beside `verdict`: those for its program or for any, and no entries of lists. Their lifetimes are left out,
    /// which name a session or a run of the program that is not known here.
    private func inForce(beside verdict: Rule) -> [Rule] {
        rules.rules(outside: lists).compactMap { old in
            if let path = verdict.process?.path, let other = old.process?.path, !StablePathKey.isSameProgram(other, path) { return nil }
            guard old.lifetime?.hasExpired(at: now) != true else { return nil }
            var old = old
            old.lifetime = nil
            return old
        }
    }

    /// What the verdict is about, as the engine would be asked. One about a place: that place as the rule names it, and the connections of the row.
    /// One about a whole program: a place it has never contacted, and for a block also the row's connections and every place and helper that a
    /// rule names for it. `aiming` leaves out what a domain may not be ranked over: a narrower rule about one host in it stays an exception.
    private func claim(_ verdict: Rule, _ connections: [MonitorConnection], _ others: [Rule], aiming: Bool) -> [Flow] {
        let paths = verdict.process?.path.map { [$0] } ?? Set(connections.map(\.processPath)).sorted()
        let places = paths.flatMap { self.places(of: verdict, from: $0, beside: others) }
        var row = connections.filter { !$0.remoteAddress.isEmpty && (verdict.helper == nil || AppSubject.isSame($0.via, verdict.helper?.path)) }
        if verdict.destination == nil, verdict.action != .deny { row = [] }
        if aiming, verdict.action == .allow, verdict.lifetime == nil, verdict.destination?.kind == .domain { row = [] }
        let asked = flows(places + row, named: others.filter { $0.process != nil })
        // A row may hold connections that the rule does not name; those are no part of the claim.
        var alone = verdict
        (alone.lifetime, alone.userID, alone.direction, alone.profileID, alone.groupID) = (nil, nil, nil, nil, nil)
        var names = try? PolicyEngine(policy: Policy(rules: [alone]))
        return Array(asked.prefix(places.count)) + asked.dropFirst(places.count).filter { names?.evaluate($0).ruleID == verdict.id }
    }
    private func places(of verdict: Rule, from path: String, beside others: [Rule]) -> [MonitorConnection] {
        let via = verdict.helper?.path
        // 192.0.2.1 is reserved for documentation (RFC 5737), and `.invalid` never resolves (RFC 2606).
        func place(_ host: String?, _ address: String = "192.0.2.1", via helper: String?) -> MonitorConnection {
            MonitorConnection(id: "place", processPath: path, host: host, remoteAddress: address, firstSeen: now, via: helper)
        }
        let value = verdict.destination?.value ?? ""
        switch verdict.destination?.kind {
        case .host?: return [place(value, via: via)]
        case .domain?: return [place("a-new-place." + value, via: via)]
        case .ip?: return [place(nil, value, via: via)]
        default: break
        }
        var places = [place("a-new-place.invalid", via: via)]
        guard verdict.action == .deny else { return places }
        for other in others where other.action != .deny && other.presentation == nil {
            let helper = via ?? other.helper?.path
            if helper != via { places.append(place("a-new-place.invalid", via: helper)) }
            switch other.destination?.kind {
            case .host?, .domain?: places += (other.destination?.allValues ?? []).map { place($0, via: helper) }
            case .ip?: places += (other.destination?.allValues ?? []).map { place(nil, $0, via: helper) }
            default: break
            }
        }
        return places
    }
    /// The connections as the engine saw them. A monitor's row carries no signature, so it is read here.
    private func flows(_ connections: [MonitorConnection], named rules: [Rule]) -> [Flow] {
        var signatures: [String: ProcessIdentity] = [:]
        func identity(_ path: String, _ patterns: [IdentityPattern]) -> ProcessIdentity {
            var identity = signatures[path] ?? subject(path).process
            signatures[path] = identity
            // A program that cannot be read now is the one the rules that name its path say it is.
            let own = patterns.filter { AppSubject.isSame($0.path, path) }
            identity.codeIdentifier = identity.codeIdentifier ?? own.lazy.compactMap(\.codeIdentifier).first
            identity.teamIdentifier = identity.teamIdentifier ?? own.lazy.compactMap(\.teamIdentifier).first
            identity.signatureTrusted = true
            return identity
        }
        let processes = rules.compactMap(\.process)
        let helpers = rules.compactMap(\.helper)
        return connections.enumerated().map { index, c in
            let isAddress = IPAddressSyntax.isValid(c.remoteAddress)
            var flow = Flow(
                id: String(index), process: identity(c.processPath, processes), userID: c.userID ?? getuid(),
                direction: c.direction == .incoming ? .incoming : .outgoing, transport: c.transport.flatMap { Transport(rawValue: $0.lowercased()) } ?? .tcp,
                remoteAddress: isAddress ? c.remoteAddress : "192.0.2.1", remotePort: c.remotePort, timestamp: now)
            flow.verifiedHostnames = (c.host ?? (isAddress ? nil : c.remoteAddress)).map { [$0] }
            flow.helper = c.via.map { identity($0, helpers) }
            flow.profileID = profileID
            return flow
        }
    }
    private func subject(_ path: String) -> AppSubject { AppSubject(path: path, signature: readSignature(path)) }

    /// The rules that `verdict` takes the place of rather than pile up beside them. For good: those that say otherwise about the same program and
    /// place; for a whole program they are the ones the Apps page would replace. With an end: only verdicts that cannot outlast it, so that what
    /// held before is back when it ends. A block for a whole program also takes what verdicts allowed it at single places and through helpers.
    /// Rules of a list or a profile, another user's, switched off ones and those that only present are not a verdict's to delete.
    private func replaced(by verdict: Rule) -> [Rule] {
        guard let path = verdict.process?.path else { return [] }
        let subject = subject(path)
        let blocksAll = verdict.action == .deny && verdict.destination == nil && verdict.helper == nil
        return rules.individual.filter { old in
            guard old.action != verdict.action, old.presentation == nil, old.enabled != false, subject.isNamed(by: old.process), old.groupID == nil,
                old.profileID == nil, old.userID == nil || old.userID == getuid()
            else { return false }
            let isTimer = old.lifetime != nil && old.id.hasPrefix(TemporaryVerdicts.originPrefix)
            if let end = verdict.lifetime { guard isTimer, Self.ends(old.lifetime, noLaterThan: end) else { return false } }
            if blocksAll, isTimer, old.direction != .incoming { return true }
            guard AppSubject.isSame(old.helper?.path, verdict.helper?.path) else { return false }
            if let place = verdict.destination {
                return old.destination == place && old.direction != .incoming && old.ports == nil && old.transport == nil && old.protocolNumber == nil
            }
            var whole = old
            whole.helper = nil
            return AppStanding.coversWholeApp(whole)
        }
    }
    private static func ends(_ old: Lifetime?, noLaterThan new: Lifetime) -> Bool {
        guard let old, old.kind == new.kind else { return false }
        return old.kind == .untilLogout ? old.token == new.token : (old.deadline ?? .distantFuture) <= (new.deadline ?? .distantPast)
    }

    /// The allow rules that a block for the whole of `subject` brings down from the priority of the block, where the narrower rule would win, as
    /// they are after it. The block is for every place of the app, through helpers too, for this person: what is narrower in any other way is not
    /// this choice's to change.
    static func closed(_ rules: [Rule], of subject: AppSubject) -> [Rule] {
        rules.filter {
            $0.action == .allow && $0.presentation == nil && $0.enabled != false && $0.groupID == nil && $0.profileID == nil
                && ($0.userID == nil || $0.userID == getuid()) && $0.direction != .incoming
                && ($0.priority ?? RulePriority.regular) >= RulePriority.extraHigh && subject.isNamed(by: $0.process)
        }.map { rule in
            var rule = rule
            rule.priority = rule.lifetime == nil ? RulePriority.regular : RulePriority.high
            return rule
        }
    }
}
