import Foundation
import PolicyCore

/// How strong the new rule has to be, and how it names the program, to win at what the verdict is about.
extension TemporaryVerdictRanking {
    /// The new rule has to win at what it is about, decided from the rules in force: the one a connection remembers may be gone or not be the one
    /// that decides now. It is made only as strong as the engine needs for that. A rule above the regular priority also passes every blocklist and
    /// the person's own blocked sites, so one for good about a whole program never goes there to allow. One about a single place may: it passes
    /// them for that place only.
    func rank(_ verdict: Rule, _ signed: Rule?, over connections: [MonitorConnection], without replaced: Set<String>)
        -> (rule: Rule, second: Rule?, isProven: Bool)
    {
        // A block for good of a whole program has the rank of the Apps page, and the places are closed after it (`closed`).
        if verdict.lifetime == nil, verdict.destination == nil, verdict.helper == nil, verdict.action == .deny { return (verdict, signed, false) }
        let asked = question(about: verdict, connections, aiming: true, lists: asksLists(verdict), without: Set(rules.withPartners(Array(replaced))))
        let isProven = asked.isWhole && verdict.destination != nil
        let paths = ladder(of: verdict, beside: asked.rules, for: connections)
        var elsewhere: Rule?
        if let signed {
            let checked = asked.probes.filter { !$0.isBare }
            let moved = checked.map(\.moved)
            let signatures = ladder(of: signed, beside: asked.rules, for: connections)
            for aim in [moved, moved + checked] {
                if let second = weakest(signatures, winning: aim, beside: asked.rules),
                    let first = weakest(paths, winning: asked.probes, beside: asked.rules + [endless(second)])
                {
                    return (first, second, isProven)
                }
            }
            elsewhere = best(signatures, winning: moved, beside: asked.rules)
        }
        if let found = weakest(paths, winning: asked.probes, beside: asked.rules) { return (found, elsewhere, isProven) }
        if let (first, second) = split(paths, winning: asked.probes, beside: asked.rules) ?? inBothWords(verdict, winning: asked.probes, beside: asked.rules) {
            return (first, second, isProven)
        }
        // A part cannot be won. The rest still is: the choice aims at the most that one of the strongest shapes gets.
        if let found = best(paths, winning: asked.probes, beside: asked.rules) { return (found, elsewhere, false) }
        // Nothing wins: a block is then as strong as it can be, and an allow stays as it was asked for.
        var rule = verdict
        if rule.action == .deny { rule.priority = top(of: verdict) }
        return (rule, elsewhere, false)
    }
    private func own(_ verdict: Rule) -> Int { verdict.priority ?? RulePriority.regular }
    private func top(of verdict: Rule) -> Int {
        let staysRegular = verdict.lifetime == nil && verdict.destination == nil && verdict.action != .deny
        return max(own(verdict), staysRegular ? own(verdict) : RulePriority.extraHigh)
    }
    /// Every shape of the rule at each priority it may have, the weakest first.
    private func ladder(of rule: Rule, beside others: [Rule], for connections: [MonitorConnection]) -> [Rule] {
        let shapes = shapes(of: rule, beside: others, for: connections)
        return (own(rule)...top(of: rule)).flatMap { priority in
            shapes.map { shape in
                var shape = shape
                shape.priority = priority
                return shape
            }
        }
    }
    private func weakest(_ ladder: [Rule], winning probes: [Probe], beside others: [Rule]) -> Rule? {
        ladder.first { rule in every(probes, under: others + [endless(rule)], answers: { $0 == rule.action }) }
    }
    /// The weakest that wins the most any of the strongest wins. nil when none wins anything.
    private func best(_ ladder: [Rule], winning probes: [Probe], beside others: [Rule]) -> Rule? {
        let strongest = ladder.filter { $0.priority == ladder.last?.priority }
        let most = strongest.map { answered(probes, under: others + [endless($0)], with: $0.action) }.max { $0.count < $1.count }
        return most.flatMap { $0.isEmpty ? nil : weakest(ladder, winning: $0, beside: others) }
    }
    /// Above a rule by signature only another one gets, and that holds nothing where the filter does not pass the signature on: one for each.
    private func split(_ ladder: [Rule], winning probes: [Probe], beside others: [Rule]) -> (Rule, Rule)? {
        let bare = probes.filter(\.isBare)
        guard !bare.isEmpty, let first = weakest(ladder, winning: probes.filter { !$0.isBare }, beside: others),
            var second = weakest(ladder, winning: bare, beside: others)
        else { return nil }
        second.id = first.id + RulePair.suffix
        return every(probes, under: others + [endless(first), endless(second)], answers: { $0 == first.action }) ? (first, second) : nil
    }

    /// What is allowed through a helper is ordered before a block of the whole program only where both name the program in the same words, and a
    /// block names it in two.
    private func inBothWords(_ verdict: Rule, winning probes: [Probe], beside others: [Rule]) -> (Rule, Rule)? {
        guard verdict.action == .allow, verdict.helper != nil, let name = verdict.process, let signed = subject(path(of: name)).signed else { return nil }
        for priority in own(verdict)...top(of: verdict) {
            var (first, second) = (verdict, verdict)
            (first.priority, second.priority) = (priority, priority)
            second.id += RulePair.suffix
            second.process = name == signed ? IdentityPattern(path: path(of: name)) : signed
            if every(probes, under: others + [endless(first), endless(second)], answers: { $0 == .allow }) { return (first, second) }
        }
        return nil
    }
    /// The same block for the program by its signature, as the filter knows it in any folder. nil where that names nothing else.
    func signed(_ verdict: Rule) -> Rule? {
        guard verdict.action == .deny, !pathOnly else { return nil }
        let names = [verdict.process, verdict.helper].map { $0.flatMap { subject(path(of: $0)).signed } }
        guard names.contains(where: { $0 != nil }) else { return nil }
        var rule = verdict
        rule.id += RulePair.suffix
        (rule.process, rule.helper) = (names[0] ?? verdict.process, names[1] ?? verdict.helper)
        if let process = names[0], let path = verdict.process?.path {
            KnownPrograms.shared.learn(identifier: process.codeIdentifier, team: process.teamIdentifier, path: path)
        }
        return rule
    }
    private func endless(_ rule: Rule) -> Rule {
        var rule = rule
        rule.lifetime = nil
        return rule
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
        let clicked = rule.process.map { path(of: $0) }
        let via = rule.helper.map { path(of: $0) }
        for other in others where other.action != rule.action && other.presentation == nil {
            var shaped = rule
            // A rule by path alone must not take the signature from one that asks for it: beside its path it is the closer one.
            let isByPathAlone = rule.process?.codeIdentifier != nil && other.process?.codeIdentifier == nil
            if var process = isByPathAlone ? rule.process : other.process, let clicked {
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
