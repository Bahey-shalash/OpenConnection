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
    /// The paths of the programs and helpers that were clicked, by which a rule that names one by its signature is known as theirs.
    var programs: [String] = []
    /// How the filter recognises a program, by which some rules name it.
    var readSubject: (String) -> AppSubject
    var work = Work()
    /// What one verdict needed: the programs it read, and for the test that keeps a click short, what it asked of the engine.
    final class Work {
        var identities: [String: ProcessIdentity] = [:]
        var subjects: [String: AppSubject] = [:]
        var engines = 0
        var questions = 0
    }

    /// What a verdict changes: the rule it adds, the ones that rule takes the place of, and the program whose places are closed after it.
    struct Change {
        var add: Rule
        /// The same for the connections at which the filter does not pass the signature on, where `add` needs it to win over another rule.
        var bare: Rule?
        var remove: [String] = []
        var closes: AppSubject?
        /// Ranking it showed already that it holds at everything it claims, so it need not be asked again.
        var isProven = false
    }

    /// `removing` are rules that go with it, on top of those it takes the place of; `keeping` one that it is saved as.
    func change(for verdict: Rule, over connections: [MonitorConnection], removing: [String] = [], keeping: String? = nil) -> Change {
        let old = replaced(by: verdict).filter { !removing.contains($0.id) && $0.id != keeping }
        let (add, bare, isProven) = rank(verdict, over: connections, without: Set(removing + old.map(\.id)))
        let remove = removing + old.filter { bare != nil || !holdsMore($0, than: add) }.map(\.id)
        var closes: AppSubject?
        // "Blocked" has to mean blocked: the places of a program that is blocked for good do not stay open.
        if add.lifetime == nil, add.action == .deny, add.destination == nil, add.helper == nil, let process = add.process {
            closes = subject(path(of: process))
        }
        return Change(add: add, bare: bare, remove: remove, closes: closes, isProven: isProven)
    }

    /// The new rule has to win at what it is about, decided from the rules in force: the one a connection remembers may be gone or not be the one
    /// that decides now. It is made only as strong as the engine needs for that. A rule above the regular priority also passes every blocklist and
    /// the person's own blocked sites, so one for good about a whole program never goes there to allow. One about a single place may: it passes
    /// them for that place only.
    private func rank(_ verdict: Rule, over connections: [MonitorConnection], without replaced: Set<String>)
        -> (rule: Rule, bare: Rule?, isProven: Bool)
    {
        // A block for good of a whole program has the rank of the Apps page, and the places are closed after it (`closed`).
        if verdict.lifetime == nil, verdict.destination == nil, verdict.helper == nil, verdict.action == .deny { return (verdict, nil, false) }
        let asked = question(about: verdict, connections, aiming: true, lists: asksLists(verdict), without: replaced)
        let own = verdict.priority ?? RulePriority.regular
        let top = verdict.lifetime == nil && verdict.destination == nil && verdict.action != .deny ? own : RulePriority.extraHigh
        let shapes = shapes(of: verdict, beside: asked.rules, for: connections)
        let ladder = (own...max(own, top)).flatMap { priority in
            shapes.map { shape in
                var shape = shape
                shape.priority = priority
                return shape
            }
        }
        func weakest(winning probes: [Probe]) -> Rule? {
            ladder.first { every(probes, under: asked.rules + [endless($0)], answers: { $0 == verdict.action }) }
        }
        let isProven = asked.isWhole && verdict.destination != nil
        if let found = weakest(winning: asked.probes) { return (found, nil, isProven) }
        // Above a rule by signature only another one gets, and that holds nothing where the filter does not pass the signature on.
        let bare = asked.probes.filter(\.isBare)
        if !bare.isEmpty, let first = weakest(winning: asked.probes.filter { !$0.isBare }), var second = weakest(winning: bare) {
            second.id = first.id + TemporaryVerdicts.bareSuffix
            let both = asked.rules + [endless(first), endless(second)]
            if every(asked.probes, under: both, answers: { $0 == verdict.action }) { return (first, second, isProven) }
        }
        // A part cannot be won. The rest still is: the choice aims at the most that one of the strongest shapes gets.
        let most = ladder.suffix(shapes.count).map { answered(asked.probes, under: asked.rules + [endless($0)], with: verdict.action) }
            .max { $0.count < $1.count }
        if let most, !most.isEmpty, let found = weakest(winning: most) { return (found, nil, false) }
        // Nothing wins: a block is then as strong as it can be, and an allow stays as it was asked for.
        var rule = verdict
        if rule.action == .deny { rule.priority = top }
        return (rule, nil, false)
    }
    private func endless(_ rule: Rule) -> Rule {
        var rule = rule
        rule.lifetime = nil
        return rule
    }
    /// Lists count where a place is allowed: nothing else can be undone by them.
    private func asksLists(_ verdict: Rule) -> Bool { verdict.action == .allow && verdict.destination != nil }

    /// What keeps a verdict from holding.
    enum Shortfall { case rule, lists }
    /// What keeps what the person is told from holding, under these rules, which have the verdict among them. Nil when nothing does.
    func shortfall(of verdict: Rule, for connections: [MonitorConnection]) -> Shortfall? {
        if holds(verdict, for: connections) { return nil }
        // Allowing a whole program lifts no list: it is told apart from a rule that still decides.
        guard verdict.action == .allow, verdict.destination == nil else { return .rule }
        let asked = question(about: verdict, connections, aiming: false, lists: false)
        return every(asked.probes, under: asked.rules, answers: { $0 == .allow }) ? .lists : .rule
    }
    /// Whether everything the verdict claims is answered as it says.
    func holds(_ verdict: Rule, for connections: [MonitorConnection]) -> Bool {
        let asked = question(about: verdict, connections, aiming: false, lists: verdict.action == .allow)
        return every(asked.probes, under: asked.rules, answers: { $0 == verdict.action })
    }
    /// Whether nothing the verdict is about is still answered the other way round. A connection that would be asked about counts as neither:
    /// what a list's exception or an entry of one's own list promises.
    func isUnopposed(_ verdict: Rule, for connections: [MonitorConnection]) -> Bool {
        let asked = question(about: verdict, connections, aiming: false, lists: true)
        let opposite: Action = verdict.action == .deny ? .allow : .deny
        return every(asked.probes, under: asked.rules, answers: { $0 != opposite })
    }
    /// Whether an entry of a list is about the place of the verdict, left out by an exception or not.
    func isNamedByList(_ verdict: Rule) -> Bool {
        question(about: verdict, [], aiming: false, lists: true).rules.contains { $0.groupID.map(lists.contains) == true }
    }
    private func every(_ probes: [Probe], under rules: [Rule], answers: (Action) -> Bool) -> Bool {
        guard var engine = engine(rules) else { return true }
        return probes.enumerated().allSatisfy { index, probe in
            work.questions += 1
            return answers(engine.evaluate(flow(probe, id: String(index))).action)
        }
    }
    private func answered(_ probes: [Probe], under rules: [Rule], with action: Action) -> [Probe] {
        guard var engine = engine(rules) else { return [] }
        return probes.enumerated().compactMap { index, probe in
            work.questions += 1
            return engine.evaluate(flow(probe, id: String(index))).action == action ? probe : nil
        }
    }
    private func engine(_ rules: [Rule]) -> PolicyEngine? {
        var policy = policy
        policy.rules = RuleList(rules)
        work.engines += 1
        return try? PolicyEngine(policy: policy)
    }
    private func flow(_ probe: Probe, id: String) -> Flow {
        let incoming = probe.direction == .incoming
        var flow = Flow(
            id: id, process: seen(probe.path, bare: probe.isBare), userID: probe.user, direction: probe.direction, transport: probe.transport,
            remoteAddress: probe.address, remotePort: incoming ? 50_000 : probe.port, timestamp: now)
        if incoming { flow.localPort = probe.port }
        flow.verifiedHostnames = probe.host.map { [$0] }
        flow.helper = probe.via.map { seen($0, bare: probe.isBare) }
        flow.protocolNumber = probe.protocolNumber
        flow.profileID = profileID
        return flow
    }

    private func seen(_ path: String, bare: Bool) -> ProcessIdentity { bare && !subject(path).isSettled ? ProcessIdentity(path: path) : identity(path) }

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
        let clicked = rule.process.map { path(of: $0) }
        let via = rule.helper.map { path(of: $0) }
        for other in others where other.action != rule.action && other.presentation == nil {
            var shaped = rule
            // One that holds the program to its signature would hold less of it, or more, under a rule by path alone.
            let isByPathAlone = rule.process?.codeIdentifier != nil && other.process?.codeIdentifier == nil
            if var process = other.process, let clicked, !isByPathAlone {
                process.path = clicked
                shaped.process = process
            }
            if var helper = other.helper, let via, AppSubject.isSame(helper.path ?? via, via) {
                helper.path = via
                shaped.helper = helper
            }
            if !named.contains(shaped) { named.append(shaped) }
            if rule.process != nil, let process = other.process, !isByPathAlone {
                shaped.process = process
                if !named.contains(shaped), !copied.contains(shaped) { copied.append(shaped) }
            }
        }
        return (named, copied)
    }
}

extension RuleRepository {
    /// The ranking against the rules as they stand now, as they are in `profile`.
    func ranking(inProfile profile: String?, readSignature: @escaping (String) -> CodeSignatureInfo?) -> TemporaryVerdictRanking? {
        guard let policy = try? configuration.policy(forProfile: profile) else { return nil }
        return TemporaryVerdictRanking(
            rules: rules, policy: policy, lists: Set(blocklists.map(\.id)), profileID: profile, now: now,
            readSubject: { [seenPrograms] in AppSubject.of($0, seen: seenPrograms[$0], signature: readSignature) })
    }
}
