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
    /// The setting to name programs by path only.
    var pathOnly = false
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
        /// What goes with it (`RulePair`). For a block the same by the program's signature, which holds it in another folder too. For an allow the
        /// same by its path, where the filter does not always pass the signature on and `add` needs it to win over another rule.
        var second: Rule?
        var remove: [String] = []
        var closes: AppSubject?
        /// Ranking it showed already that it holds at everything it claims, so it need not be asked again.
        var isProven = false
    }

    /// `removing` are rules that go with it, on top of those it takes the place of.
    func change(for verdict: Rule, over connections: [MonitorConnection], removing: [String] = []) -> Change {
        let signed = signed(verdict)
        var taken = Set(removing)
        let old = (replaced(by: verdict) + (signed.map(replaced) ?? [])).filter { taken.insert($0.id).inserted }
        let ranked = rank(verdict, signed, over: connections, without: taken)
        let (add, second) = ranked.second.map { Self.alike(ranked.rule, $0) } ?? (ranked.rule, nil)
        // One that holds the program in every folder stays where the new ones do not.
        let isHeldEverywhere = second.map { $0.process?.path == nil } ?? false
        let remove =
            removing
            + old.filter { old in
                if signed != nil, old.action == .deny { return old.process?.path != nil || isHeldEverywhere }
                return second != nil || !holdsMore(old, than: add)
            }.map(\.id)
        var closes: AppSubject?
        // "Blocked" has to mean blocked: the places of a program that is blocked for good do not stay open.
        if add.lifetime == nil, add.action == .deny, add.destination == nil, add.helper == nil, let process = add.process {
            closes = subject(path(of: process))
        }
        return Change(add: add, second: second, remove: rules.withPartners(remove), closes: closes, isProven: ranked.isProven)
    }

    /// Two rules that are one choice are equally strong and hold for the same connections. Otherwise they are two to a person too (`RulePair`).
    private static func alike(_ first: Rule, _ second: Rule) -> (Rule, Rule?) {
        var (first, second) = (first, second)
        let rank = max(first.priority ?? RulePriority.regular, second.priority ?? RulePriority.regular)
        (first.priority, second.priority) = (rank, rank)
        second.userID = first.userID ?? second.userID
        second.direction = first.direction ?? second.direction
        return (first, second)
    }

    /// Lists count where a place is allowed: nothing else can be undone by them.
    func asksLists(_ verdict: Rule) -> Bool { verdict.action == .allow && verdict.destination != nil }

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
    func every(_ probes: [Probe], under rules: [Rule], answers: (Action) -> Bool) -> Bool {
        guard var engine = engine(rules) else { return true }
        return probes.enumerated().allSatisfy { index, probe in
            work.questions += 1
            return answers(engine.evaluate(flow(probe, id: String(index))).action)
        }
    }
    func answered(_ probes: [Probe], under rules: [Rule], with action: Action) -> [Probe] {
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
            id: id, process: seen(probe.path, in: probe), userID: probe.user, direction: probe.direction, transport: probe.transport,
            remoteAddress: probe.address, remotePort: incoming ? 50_000 : probe.port, timestamp: now)
        if incoming { flow.localPort = probe.port }
        flow.verifiedHostnames = probe.host.map { [$0] }
        flow.helper = probe.via.map { seen($0, in: probe) }
        flow.protocolNumber = probe.protocolNumber
        flow.profileID = profileID
        return flow
    }

    private func seen(_ path: String, in probe: Probe) -> ProcessIdentity {
        if probe.isMoved, let signed = subject(path).signed {
            return ProcessIdentity(
                path: "/another-folder/program", codeIdentifier: signed.codeIdentifier, teamIdentifier: signed.teamIdentifier, signatureTrusted: true)
        }
        return probe.bare.contains(path) ? ProcessIdentity(path: path) : identity(path)
    }
}

extension RuleRepository {
    /// The ranking against the rules as they stand now, as they are in `profile`. `isIntact` is for a choice that is made (`chosen`).
    func ranking(
        inProfile profile: String?, readSignature: @escaping (String) -> CodeSignatureInfo?, isIntact: ((String) -> Bool)? = nil
    ) -> TemporaryVerdictRanking? {
        guard let policy = try? configuration.policy(forProfile: profile) else { return nil }
        return TemporaryVerdictRanking(
            rules: rules, policy: policy, lists: Set(blocklists.map(\.id)), profileID: profile, now: now,
            readSubject: { [self] path in
                let subject = subject(of: path, signature: readSignature)
                return isIntact.map { chosen(subject, signature: readSignature, isIntact: $0) } ?? subject
            }, pathOnly: settings.alert.preferPathBasedRules)
    }
}
