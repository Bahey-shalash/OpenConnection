import Foundation
import Network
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
    var work = Work()
    /// What one verdict needed: the programs it read, and for the test that keeps a click short, what it asked of the engine.
    final class Work {
        var identities: [String: ProcessIdentity] = [:]
        var engines = 0
        var questions = 0
    }

    /// What a verdict changes: the rule it adds, the ones that rule takes the place of, and the program whose places are closed after it.
    struct Change {
        var add: Rule
        var remove: [String] = []
        var closes: AppSubject?
        /// Ranking it showed already that it holds at everything it claims, so it need not be asked again.
        var isProven = false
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

    /// `removing` are rules that go with it, on top of those it takes the place of.
    func change(for verdict: Rule, over connections: [MonitorConnection], removing: [String] = []) -> Change {
        let remove = removing + replaced(by: verdict).map(\.id).filter { !removing.contains($0) }
        let (add, isProven) = rank(verdict, over: connections, without: Set(remove))
        var closes: AppSubject?
        // "Blocked" has to mean blocked: the places of a program that is blocked for good do not stay open.
        if add.lifetime == nil, add.action == .deny, add.destination == nil, add.helper == nil, let path = add.process?.path { closes = subject(path) }
        return Change(add: add, remove: remove, closes: closes, isProven: isProven)
    }

    /// The new rule has to win at what it is about, decided from the rules in force: the one a connection remembers may be gone or not be the one
    /// that decides now. It is made only as strong as the engine needs for that. A rule above the regular priority also passes every blocklist and
    /// the person's own blocked sites, so one for good about a whole program never goes there to allow. One about a single place may: it passes
    /// them for that place only.
    private func rank(_ verdict: Rule, over connections: [MonitorConnection], without replaced: Set<String>) -> (rule: Rule, isProven: Bool) {
        // A block for good of a whole program has the rank of the Apps page, and the places are closed after it (`closed`).
        if verdict.lifetime == nil, verdict.destination == nil, verdict.helper == nil, verdict.action == .deny { return (verdict, false) }
        let asked = question(about: verdict, connections, aiming: true, without: replaced)
        let own = verdict.priority ?? RulePriority.regular
        let top = verdict.lifetime == nil && verdict.destination == nil && verdict.action != .deny ? own : RulePriority.extraHigh
        let shapes = shapes(of: verdict, beside: asked.rules, for: connections)
        for priority in own...top {
            for var candidate in shapes {
                candidate.priority = priority
                var tried = candidate
                tried.lifetime = nil
                if holds(tried.action, at: asked.probes, under: asked.rules + [tried]) { return (candidate, asked.isWhole) }
            }
        }
        // Nothing wins: a block is then as strong as it can be, and an allow stays as it was asked for.
        var rule = verdict
        if rule.action == .deny { rule.priority = top }
        return (rule, false)
    }

    /// Whether what the person is told holds, under these rules, which have the verdict among them.
    func holds(_ verdict: Rule, for connections: [MonitorConnection]) -> Bool {
        let asked = question(about: verdict, connections, aiming: false)
        return holds(verdict.action, at: asked.probes, under: asked.rules)
    }
    private func holds(_ action: Action, at probes: [Probe], under rules: [Rule]) -> Bool {
        var policy = policy
        policy.rules = RuleList(rules)
        work.engines += 1
        guard var engine = try? PolicyEngine(policy: policy) else { return true }
        return probes.enumerated().allSatisfy { index, probe in
            work.questions += 1
            return engine.evaluate(flow(probe, id: String(index))).action == action
        }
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

    // MARK: the question

    /// A connection that a verdict claims, as the engine is asked about it.
    private struct Probe {
        var path: String
        var via: String?
        var host: String?
        /// Reserved for documentation (RFC 5737).
        var address = "192.0.2.1"
        var direction = Direction.outgoing
        var transport = Transport.tcp
        var protocolNumber: UInt32?
        var port: UInt16?
        var user = getuid()
    }

    /// What the engine is asked, and the rules that can answer: of the connections that the verdict claims one of every kind that could be
    /// answered differently, and of the rules in force those that match one of them. So neither thousands of places nor thousands of rules
    /// about other things make a click slow. Their lifetimes are left out, which name a session or a run of the program that is not known here.
    private func question(about verdict: Rule, _ connections: [MonitorConnection], aiming: Bool, without replaced: Set<String> = [])
        -> (probes: [Probe], rules: [Rule], isWhole: Bool)
    {
        // Lists count where a place is allowed: nothing else can be undone by them.
        let listed = verdict.action == .allow && verdict.destination != nil
        let paths = verdict.process?.path.map { [$0] } ?? Set(connections.map(\.processPath)).sorted()
        let programs = paths.map(identity)
        let individual = rules.individual
        var others = individual.filter { old in
            old.presentation == nil && old.bpfTarget != true && old.enabled != false && old.lifetime?.hasExpired(at: now) != true
                && (listed || old.groupID.map(lists.contains) != true) && (replaced.isEmpty || !replaced.contains(old.id))
                && (old.process.map { pattern in programs.contains { Self.couldName(pattern, $0) } } ?? true)
        }
        let claimed = claim(verdict, connections, paths, others, aiming: aiming)
        if rules.count > individual.count { others += packed(at: claimed.probes, listed: listed) }
        let asked = narrowed(claimed.probes, others, about: verdict, byName: listed)
        return (asked.probes, asked.rules, claimed.isWhole)
    }
    /// The entries of long lists at the places asked, from their tables: going through the lists would take far longer than a click may.
    private func packed(at probes: [Probe], listed: Bool) -> [Rule] {
        var names: Set<String> = []
        var addresses: Set<String> = []
        var entries: [Rule] = []
        for probe in probes {
            if let host = probe.host, names.insert(host).inserted { entries += rules.packedEntries(naming: host, at: nil) }
            if addresses.insert(probe.address).inserted { entries += rules.packedEntries(naming: nil, at: probe.address) }
        }
        var seen: Set<String> = []
        return entries.filter { (listed || $0.groupID.map(lists.contains) != true) && seen.insert($0.id).inserted }
    }

    /// What the verdict is about. One about a place: that place as the rule names it, and the connections of the row, also those that the rule
    /// cannot match. One about a whole program: a place it has never contacted, and for a block also the row's connections and every place,
    /// protocol, port and helper that a rule names for it. `aiming` leaves out what a domain may not be ranked over: a narrower rule about one
    /// host in it stays an exception.
    private func claim(_ verdict: Rule, _ connections: [MonitorConnection], _ paths: [String], _ others: [Rule], aiming: Bool)
        -> (probes: [Probe], isWhole: Bool)
    {
        let users = connections.isEmpty ? [getuid()] : Set(connections.map { $0.userID ?? getuid() }).sorted()
        let places = paths.flatMap { path in users.flatMap { self.places(of: verdict, from: path, user: $0, beside: others) } }
        if verdict.destination == nil, verdict.action != .deny { return (places, true) }
        if aiming, verdict.action == .allow, verdict.lifetime == nil, verdict.destination?.kind == .domain { return (places, false) }
        let row = connections.filter { !$0.remoteAddress.isEmpty && (verdict.helper == nil || AppSubject.isSame($0.via, verdict.helper?.path)) }.map { c in
            let isAddress = IPAddressSyntax.isValid(c.remoteAddress)
            var probe = Probe(path: c.processPath, via: c.via, host: c.host ?? (isAddress ? nil : c.remoteAddress))
            if isAddress { probe.address = c.remoteAddress }
            probe.direction = c.direction == .incoming ? .incoming : .outgoing
            probe.transport = c.transport.flatMap { Transport(rawValue: $0.lowercased()) } ?? .tcp
            (probe.port, probe.user) = (c.remotePort, c.userID ?? getuid())
            return probe
        }
        // No rank helps against what the rule cannot match at all, so it is not aimed at, and counts as not held.
        let aimed = aiming ? row.filter { canMatch(verdict.destination, $0) } : row
        return (places + aimed, aimed.count == row.count)
    }
    /// A name is never matched by what comes in.
    private func canMatch(_ destination: Destination?, _ probe: Probe) -> Bool {
        guard let destination else { return true }
        if destination.kind == .host || destination.kind == .domain, probe.direction == .incoming { return false }
        return Self.covers(destination, probe.host.map(Self.normalized), probe.address)
    }
    private func places(of verdict: Rule, from path: String, user: UInt32, beside others: [Rule]) -> [Probe] {
        let via = verdict.helper?.path
        // `.invalid` never resolves (RFC 2606).
        func place(_ destination: Destination?, via helper: String?) -> [Probe] {
            var probe = Probe(path: path, via: helper, user: user)
            switch destination?.kind {
            case .host?, .domain?:
                return (destination?.allValues ?? []).map { value in
                    var probe = probe
                    probe.host = value
                    return probe
                }
            case .ip?, .cidr?:
                return (destination?.allValues ?? []).map { value in
                    var probe = probe
                    probe.address = String(value.prefix { $0 != "/" })
                    return probe
                }
            case .localNetwork?: probe.address = "192.168.1.1"
            case .multicast?, .bonjour?: probe.address = "224.0.0.251"
            case .broadcast?: probe.address = "255.255.255.255"
            default: probe.host = "a-new-place.invalid"
            }
            return [probe]
        }
        var own = verdict.destination
        if own?.kind == .domain, let value = own?.value { own?.value = "a-new-place." + value }
        var places = place(own, via: via)
        guard verdict.action == .deny else { return places }
        // What says otherwise about a protocol or a port of its own is asked there.
        for other in others where other.action != .deny {
            let helper = via ?? other.helper?.path
            var theirs: [Probe] = []
            if verdict.destination == nil {
                if helper != via { theirs += place(nil, via: helper) }
                theirs += place(other.destination, via: helper)
            } else if other.transport != nil || other.protocolNumber != nil || other.ports != nil {
                theirs = place(own, via: helper)
            }
            guard other.transport != nil || other.protocolNumber != nil || other.ports != nil else {
                places += theirs
                continue
            }
            for var probe in theirs {
                (probe.transport, probe.protocolNumber) = (other.transport ?? Self.transport(of: other.protocolNumber), other.protocolNumber)
                for range in other.ports ?? [] {
                    probe.port = range.lower
                    places.append(probe)
                }
                if other.ports == nil { places.append(probe) }
            }
        }
        return places
    }

    private static func transport(of number: UInt32?) -> Transport {
        switch number {
        case nil, 6: .tcp
        case 17: .udp
        case 1: .icmp
        default: .other
        }
    }

    /// One probe of every kind that the rules could answer differently, and the rules that match one of those. Two probes are of one kind when
    /// the rules that match them say the same in everything but the place they name. `byName` keeps every name, for the lists, which may leave
    /// one name out and not the next.
    private func narrowed(_ probes: [Probe], _ others: [Rule], about verdict: Rule, byName: Bool) -> (probes: [Probe], rules: [Rule]) {
        var names: [String: [Int]] = [:]
        var addresses: [Data: [Int]] = [:]
        var general: [Int] = []
        var special = false
        for (index, rule) in others.enumerated() {
            switch rule.destination?.kind {
            case .host?, .domain?: for name in rule.destination?.allValues ?? [] { names[Self.normalized(name), default: []].append(index) }
            case .ip?: for address in rule.destination?.allValues ?? [] { addresses[Self.bytes(address), default: []].append(index) }
            case nil, .any?: general.append(index)
            default:
                general.append(index)
                special = true
            }
        }
        var sorted = Kinds()
        var parsed: [String: Data] = [:]
        var seen: Set<ProbeKind> = []
        var asked: [Probe] = []
        var matching: Set<Int> = []
        for probe in probes {
            let name = probe.host.map(Self.normalized)
            var found = general
            if !addresses.isEmpty {
                let bytes = parsed[probe.address] ?? Self.bytes(probe.address)
                parsed[probe.address] = bytes
                found += addresses[bytes] ?? []
            }
            var suffix = name.map { Substring($0) }
            while let next = suffix {
                found += (names[String(next)] ?? []).filter { others[$0].destination?.kind == .domain || next.utf8.count == name?.utf8.count }
                suffix = next.firstIndex(of: ".").map { next[next.index(after: $0)...] }
            }
            found = found.filter { applies(others[$0], to: probe) }
            let about = verdict.destination.map { Self.covers($0, name, probe.address) } ?? true
            var kind = ProbeKind(probe, about: about, rules: Set(found.map { sorted.number(of: $0, in: others) }))
            if byName || special { (kind.name, kind.address) = (name, probe.address) } else if name == nil { kind.address = probe.address }
            guard seen.insert(kind).inserted else { continue }
            asked.append(probe)
            matching.formUnion(found)
        }
        return (
            asked,
            matching.sorted().map { index in
                var rule = others[index]
                rule.lifetime = nil
                return rule
            }
        )
    }
    /// Everything of a probe that an answer can depend on, with the rules that match it told apart only by what they say.
    private struct ProbeKind: Hashable {
        var path: String
        var via: String?
        var user: UInt32
        var direction: Direction
        var transport: Transport
        var protocolNumber: UInt32?
        var about: Bool
        var rules: Set<Int>
        var name: String?
        var address: String?
        init(_ probe: Probe, about: Bool, rules: Set<Int>) {
            (path, via, user, direction, transport) = (probe.path, probe.via, probe.user, probe.direction, probe.transport)
            (protocolNumber, self.about, self.rules) = (probe.protocolNumber, about, rules)
        }
    }
    /// Numbers what rules say, whatever place they say it about. Only how deep a name is counts for the ranking.
    private struct Kinds {
        private struct Outline: Hashable {
            var action: Action
            var priority: Int?
            var kind: DestinationKind?
            var labels: Int
        }
        private var said: [Outline: [(rule: Rule, number: Int)]] = [:]
        private var numbers: [Int: Int] = [:]
        private var count = 0
        mutating func number(of index: Int, in rules: [Rule]) -> Int {
            if let known = numbers[index] { return known }
            var rule = rules[index]
            let labels = rule.destination?.value?.utf8.count { $0 == UInt8(ascii: ".") } ?? 0
            let outline = Outline(action: rule.action, priority: rule.priority, kind: rule.destination?.kind, labels: labels)
            (rule.id, rule.destination, rule.notes, rule.lifetime) = ("", nil, nil, nil)
            let number = said[outline]?.first { $0.rule == rule }?.number ?? count
            if number == count {
                said[outline, default: []].append((rule, number))
                count += 1
            }
            numbers[index] = number
            return number
        }
    }
    private static func normalized(_ name: String) -> String {
        HostnameNormalizer.aceName(name, trailingDot: .stripOne) ?? name.lowercased()
    }
    /// An address however it is written.
    private static func bytes(_ address: String) -> Data { IPv4Address(address)?.rawValue ?? IPv6Address(address)?.rawValue ?? Data() }
    private static func covers(_ destination: Destination, _ name: String?, _ address: String) -> Bool {
        let value = destination.value ?? ""
        switch destination.kind {
        case .host: return name == normalized(value)
        case .domain: return name.map { $0 == normalized(value) || $0.hasSuffix("." + normalized(value)) } ?? false
        case .ip: return bytes(value) == bytes(address)
        default: return true
        }
    }
    /// Whether everything of the rule but its destination and its program matches the probe.
    private func applies(_ rule: Rule, to probe: Probe) -> Bool {
        var number = probe.protocolNumber
        if number == nil, rule.protocolNumber != nil {
            number = [Transport.tcp: 6, .udp: 17, .icmp: 1][probe.transport]
        }
        return (rule.userID == nil || rule.userID == probe.user) && (rule.direction == nil || rule.direction == probe.direction)
            && (rule.profileID == nil || rule.profileID == profileID) && (rule.transport == nil || rule.transport == probe.transport)
            && (rule.protocolNumber == nil || rule.protocolNumber == number)
            && (rule.ports.map { ranges in probe.port.map { port in ranges.contains { $0.lower <= port && port <= $0.upper } } ?? false } ?? true)
            // With one program the rules are those that can name it already.
            && (work.identities.count == 1 || rule.process.map { Self.couldName($0, identity(probe.path)) } ?? true)
            && (rule.helper.map { pattern in probe.via.map { Self.couldName(pattern, identity($0)) } ?? false } ?? true)
    }
    /// False only for a pattern that the engine cannot match to this program.
    private static func couldName(_ pattern: IdentityPattern?, _ program: ProcessIdentity) -> Bool {
        guard let pattern else { return true }
        return (pattern.path.map { $0 == pattern.identifyingProperty || AppSubject.isSame($0, program.path) } ?? true)
            && (pattern.codeIdentifier == nil || pattern.codeIdentifier == program.codeIdentifier)
            && (pattern.teamIdentifier == nil || pattern.teamIdentifier == program.teamIdentifier)
    }

    /// The program as the engine saw it. A monitor's row carries no signature, so it is read here.
    private func identity(_ path: String) -> ProcessIdentity {
        if let known = work.identities[path] { return known }
        var identity = subject(path).process
        // A program that cannot be read now is the one the rules that name its path say it is.
        if identity.codeIdentifier == nil || identity.teamIdentifier == nil {
            let own = rules.individual.flatMap { [$0.process, $0.helper] }.compactMap { $0 }.filter { AppSubject.isSame($0.path, path) }
            identity.codeIdentifier = identity.codeIdentifier ?? own.lazy.compactMap(\.codeIdentifier).first
            identity.teamIdentifier = identity.teamIdentifier ?? own.lazy.compactMap(\.teamIdentifier).first
        }
        identity.signatureTrusted = true
        work.identities[path] = identity
        return identity
    }
    private func flow(_ probe: Probe, id: String) -> Flow {
        var flow = Flow(
            id: id, process: identity(probe.path), userID: probe.user, direction: probe.direction, transport: probe.transport,
            remoteAddress: probe.address, remotePort: probe.port, timestamp: now)
        flow.verifiedHostnames = probe.host.map { [$0] }
        flow.helper = probe.via.map(identity)
        flow.protocolNumber = probe.protocolNumber
        flow.profileID = profileID
        return flow
    }
    private func subject(_ path: String) -> AppSubject { AppSubject(path: path, signature: readSignature(path)) }

    /// The rules that `verdict` takes the place of rather than pile up beside them. For good: those that say otherwise about the same program and
    /// place; for a whole program they are the ones the Apps page would replace. One for every program takes the place only of others for every
    /// program. With an end: only verdicts that cannot outlast it, so that what held before is back when it ends. A block for a whole program also
    /// takes what verdicts allowed it at single places and through helpers. Rules of a list or a profile, another user's, switched off ones and
    /// those that only present are not a verdict's to delete.
    private func replaced(by verdict: Rule) -> [Rule] {
        // A rule of one profile takes nothing away that holds in every profile.
        guard verdict.profileID == nil else { return [] }
        let subject = verdict.process?.path.map(subject)
        let blocksAll = verdict.action == .deny && verdict.destination == nil && verdict.helper == nil
        return rules.individual.filter { old in
            guard old.action != verdict.action, old.presentation == nil, old.enabled != false, old.groupID == nil, old.profileID == nil,
                old.userID == nil || old.userID == getuid(), subject.map({ $0.isNamed(by: old.process) }) ?? (old.process == nil)
            else { return false }
            let isTimer = old.lifetime != nil && old.id.hasPrefix(TemporaryVerdicts.originPrefix)
            if let end = verdict.lifetime { guard isTimer, Self.ends(old.lifetime, noLaterThan: end) else { return false } }
            if blocksAll, isTimer, old.direction != .incoming { return true }
            guard (old.helper == nil) == (verdict.helper == nil), AppSubject.isSame(old.helper?.path, verdict.helper?.path) else { return false }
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

extension RuleRepository {
    /// The ranking against the rules as they stand now, as they are in `profile`.
    func ranking(inProfile profile: String?, readSignature: @escaping (String) -> CodeSignatureInfo?) -> TemporaryVerdictRanking? {
        guard let policy = try? configuration.policy(forProfile: profile) else { return nil }
        return TemporaryVerdictRanking(
            rules: rules, policy: policy, lists: Set(blocklists.map(\.id)), profileID: profile, now: now, readSignature: readSignature)
    }
}
