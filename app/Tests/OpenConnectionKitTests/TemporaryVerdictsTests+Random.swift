import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// Random clicks through every entry point, on random rules as the alerts write them. What a click claims is asked of the whole engine.
extension TemporaryVerdictsTests {
    /// `OPENCONNECTION_EXHAUSTIVE=1` runs many more, after a change to how verdicts are ranked.
    @Test("random clicks claim nothing that the engine denies, and touch nothing that is not theirs")
    func randomClicksClaimOnlyWhatHolds() throws {
        let exhaustive = ProcessInfo.processInfo.environment["OPENCONNECTION_EXHAUSTIVE"] == "1"
        var failures: [String] = []
        for seed in 0..<(exhaustive ? 4_000 : 320) where failures.count < 5 {
            var world = try RandomWorld(seed: UInt64(seed))
            for click in 0..<8 where failures.isEmpty || exhaustive {
                failures += try world.click().map { "seed \(seed), click \(click): \($0)" }
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }
}

/// SplitMix64, so that a failure can be run again from its seed.
private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func one<T>(_ values: [T]) -> T { values[Int.random(in: 0..<values.count, using: &self)] }
    mutating func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &self) < percent }
}

/// What a click says it did, and where.
private struct Claim {
    var action: Action
    var level: MonitorLevel
    var title = ""
    /// Nil where the click is about every app.
    var program: String?
    var via: String?
    var connections: [MonitorConnection] = []
    var outgoingOnly = false
    /// Said of every app: nothing is answered the other way, and what no rule covers is asked about.
    var everyApp = false
    /// The click leaves a listed site out of the lists, which grants nothing: what no rule covers is asked about.
    var mayAsk = false
}

/// How the filter reports the signed program. The file shows its signature in every case.
private enum Report: CaseIterable {
    /// It has not connected yet, so either may come.
    case unknown
    case checked, unchecked, both
    /// How what a click says is asked. A block holds however the program comes, a copy in another folder too. An allow names the signature, so
    /// it is for a program that shows it, unless the filter was seen not to check this one.
    func ways(for action: Action) -> [Way] {
        switch self {
        // The file is not there either, so its signature counts for nothing.
        case .unchecked: [.bare]
        case .both: action == .deny ? [.signed, .bare, .moved] : [.signed, .bare]
        case .unknown, .checked: action == .deny ? [.signed, .bare, .moved] : [.signed]
        }
    }
}
private enum Way { case signed, bare, moved }

@MainActor private struct RandomWorld {
    private static let programs = ["/bin/app", "/usr/bin/tool"]
    private static let helper = "/usr/bin/ssh"
    /// One program is signed by a developer, so some rules name it by that, and verdicts where the filter always reported it.
    private static let signed = "/usr/bin/tool"
    private static let signature = CodeSignatureInfo(identifier: "com.example.tool", teamIdentifier: "ABCDE12345")
    private static func read(_ path: String) -> CodeSignatureInfo? { path == signed ? signature : nil }
    private static let hosts = ["mail.example.com", "www.example.com", "example.com", "ads.other.net"]
    private static let addresses = ["203.0.113.4", "192.168.1.5"]
    private static let ports: [UInt16] = [443, 993, 5000]

    private var dice: Dice
    private let store: RuleStore
    private let verdicts: TemporaryVerdicts
    private let history: ChangeHistory
    private var untouched: [Rule] = []
    private let report: Report

    init(seed: UInt64) throws {
        dice = Dice(state: seed)
        report = Report.allCases[Int(seed % 4)]
        let clock = ManualClock()
        store = makeStore(clock)
        verdicts = TemporaryVerdicts(store: store)
        verdicts.loginSessionID = { "s1" }
        verdicts.readSignature = Self.read
        history = ChangeHistory(repository: store.repository, clock: clock)
        if report != .unknown {
            store.repository.seenPrograms[Self.signed] =
                .seen(Self.signed, as: report == .unchecked ? nil : Self.signature, varies: report == .both ? true : nil)
        }
        try store.repository.addProfile(Profile(id: "work", name: "Work", mode: .interactive))
        try addLists()
        for _ in 0..<Int.random(in: 1...6, using: &dice) { try addRule() }
    }

    private mutating func addLists() throws {
        if dice.chance(50) {
            let host = dice.one(Self.hosts)
            _ = try store.repository.blockSite(host)
        }
        guard dice.chance(50) else { return }
        let list = try store.addGroup(name: "Ads", isBlocklist: true)
        var entry = Rule(id: "entry", action: .deny, priority: 0, destination: Destination(.host, "ads.other.net"))
        entry.groupID = list.id
        _ = try store.repository.add(entry, approved: true)
        if dice.chance(25) { try store.repository.allowSite("ads.other.net") }
    }

    private mutating func addRule() throws {
        var rule = Rule(id: UUID().uuidString, action: dice.one([.allow, .deny]), priority: dice.one([0, 0, 0, 1, 2]))
        rule.process = dice.chance(85) ? IdentityPattern(path: dice.one(Self.programs)) : nil
        if rule.process?.path == Self.signed, dice.chance(40) {
            rule.process = IdentityPattern(codeIdentifier: "com.example.tool", teamIdentifier: "ABCDE12345", requireTrustedSignature: true)
        }
        if rule.process != nil, dice.chance(15) { rule.helper = IdentityPattern(path: Self.helper) }
        switch Int.random(in: 0..<4, using: &dice) {
        case 0 where rule.process != nil: break
        case 1: rule.destination = Destination(.domain, "example.com")
        case 2: rule.destination = Destination(.ip, dice.one(Self.addresses))
        default: rule.destination = Destination(.host, dice.one(Self.hosts))
        }
        let isName = rule.destination?.kind == .host || rule.destination?.kind == .domain
        if dice.chance(30) { rule.direction = isName ? .outgoing : dice.one([.outgoing, .incoming]) }
        if dice.chance(25) { (rule.ports, rule.transport) = ([PortRange(dice.one(Self.ports))], dice.one([.tcp, .udp])) }
        if dice.chance(10) { rule.userID = dice.one([getuid(), getuid() + 1]) }
        if dice.chance(5) { rule.enabled = false }
        if dice.chance(5) { rule.profileID = "work" }
        let added = try store.repository.add(rule, approved: true)
        if added.userID == getuid() + 1 || added.enabled == false || added.profileID != nil { untouched.append(added) }
    }

    private mutating func connection(of program: String, via: String?) -> MonitorConnection {
        let host = dice.chance(70) ? dice.one(Self.hosts) : nil
        let incoming = host == nil && dice.chance(35)
        var connection = MonitorConnection(
            id: UUID().uuidString, processPath: program, host: host, remoteAddress: dice.one(Self.addresses), remotePort: dice.one(Self.ports),
            direction: incoming ? .incoming : .outgoing, firstSeen: store.now, via: via)
        if dice.chance(15) { connection.transport = "udp" }
        return connection
    }

    // MARK: one click

    mutating func click() throws -> [String] {
        let before = state
        let kept = untouched.compactMap { store.repository.rule($0.id) }
        let kind = Int.random(in: 0..<8, using: &dice)
        var (claim, held, change) = try prepared(kind)
        claim.mayAsk = (kind == 2 || kind == 4) && isListed(claim.title)
        let after = state
        var problems: [String] = []
        if held { problems += try wrong(claim).prefix(2).map { "kind \(kind) claims \(claim.action) \(claim.level) \(claim.title), not at \($0)" } }
        // History's actions switch on a rule that says just what they would add, and its Block is for every profile, so it takes away what one of
        // them allowed at the same place.
        let isTheSame = { (rule: Rule) in
            guard kind == 7, rule.process?.path == claim.program || rule.process?.path == nil && claim.program == Self.signed,
                rule.destination?.value == claim.title
            else { return false }
            return rule.enabled == false && rule.action == claim.action || rule.profileID != nil && rule.action == .allow && claim.action == .deny
        }
        if kept.contains(where: { store.repository.rule($0.id) != $0 && !isTheSame($0) }) { problems.append("kind \(kind) changed a rule that is not its own") }
        if before != after {
            history.undo()
            if state != before { problems.append("kind \(kind): undo does not put back what was there") }
            history.redo()
        }
        let count = store.rules.count
        change()
        if store.rules.count > count { problems.append("kind \(kind) \(claim.action) \(claim.level): made again, it adds a rule") }
        return problems
    }
    private var state: [String] {
        store.rules.individual.map { "\($0.id) \($0.action) \($0.priority ?? 0) \($0.enabled ?? true)" }.sorted()
            + store.repository.allowedSites.map(\.id).sorted()
    }

    /// Makes the click, and returns what it says, whether it says that it holds, and the same click again.
    private mutating func prepared(_ kind: Int) throws -> (Claim, Bool, () -> Void) {
        let program = dice.one(Self.programs)
        let via = dice.chance(20) ? Self.helper : nil
        let first = connection(of: program, via: via)
        let duration: VerdictDuration = dice.one([.fiveMinutes, .permanent])
        switch kind {
        case 0: return row(first, duration)
        case 1, 2:
            let level: MonitorLevel = first.host != nil ? .host : .address
            let claim = Claim(action: .allow, level: level, title: first.displayHost, program: program, via: via, connections: [first])
            return made(claim) { [verdicts] in
                kind == 1 ? verdicts.allowTemporarily(connection: first, duration: duration) : verdicts.allowBlocked(first, duration: duration)
            }
        case 3:
            let claim = Claim(action: .deny, level: .process, program: program, connections: [first])
            return made(claim) { [verdicts] in verdicts.denyTemporarily(processPath: program, connections: [first], duration: duration) }
        case 4, 5, 6: return site(kind, first, duration)
        default: return history(of: first)
        }
    }
    private func made(_ claim: Claim, _ click: @escaping @MainActor () -> Bool) -> (Claim, Bool, () -> Void) {
        let held = history.perform("click") { click() }
        return (claim, held, { [history] in _ = history.perform("click") { click() } })
    }
    /// A row of the Map: one to three connections of one program.
    private mutating func row(_ first: MonitorConnection, _ duration: VerdictDuration) -> (Claim, Bool, () -> Void) {
        var level: MonitorLevel = first.host == nil ? .address : .host
        if first.host?.hasSuffix("example.com") == true, dice.chance(40) { level = .domain }
        if dice.chance(30) { level = .process }
        let title = level == .domain ? "example.com" : level == .process ? "App" : first.displayHost
        var rows = [first]
        for _ in 0..<Int.random(in: 0...2, using: &dice) {
            var more = connection(of: first.processPath, via: first.via)
            if level != .process { (more.host, more.remoteAddress, more.direction) = (first.host, first.remoteAddress, first.direction) }
            rows.append(more)
        }
        let action: Action = dice.one([.allow, .deny])
        let claim = Claim(action: action, level: level, title: title, program: first.processPath, via: first.via, connections: rows)
        return made(claim) { [verdicts, rows] in
            verdicts.apply(action: action, connections: rows, level: level, title: title, via: first.via, duration: duration)
        }
    }
    private mutating func site(_ kind: Int, _ first: MonitorConnection, _ duration: VerdictDuration) -> (Claim, Bool, () -> Void) {
        let level: MonitorLevel = first.host == nil ? .address : .host
        let app = kind == 4 && dice.chance(25) ? nil : first.processPath
        // The rule that decided about the site, as a row knows it: one that names it.
        let ruleID = dice.chance(30) ? store.rules.individual.last { $0.destination?.value == first.displayHost }?.id : nil
        let target = SiteTarget(host: first.displayHost, app: app, ruleID: ruleID, level: level, connections: app == nil ? [] : [first])
        let actions = SiteActions(repository: store.repository, verdicts: verdicts, history: history)
        let action: Action = kind == 4 ? .allow : .deny
        var claim = Claim(action: action, level: level, title: first.displayHost, program: app, connections: target.connections)
        (claim.via, claim.everyApp) = (nil, app == nil)
        let click: @MainActor () -> Bool
        switch kind {
        case 4: click = { actions.allow([target], for: duration) }
        case 5: click = { actions.blockForApp([target]) }
        default:
            (claim.program, claim.connections, claim.everyApp) = (nil, [], true)
            if first.host != nil { claim.level = .domain }
            click = { actions.blockEveryApp([target]) }
        }
        // An address that is on no list can only be given a rule, which names the app.
        let held = click()
        return (claim, held, { _ = click() })
    }
    private mutating func history(of first: MonitorConnection) -> (Claim, Bool, () -> Void) {
        let destination = first.displayHost
        let record = DestinationRecord(
            key: DestinationRecord.key(process: first.processPath, destination: destination), processPath: first.processPath, destination: destination,
            addresses: [first.remoteAddress], firstSeen: store.now, lastSeen: store.now)
        let action: Action = dice.one([.allow, .deny])
        var claim = Claim(action: action, level: first.host == nil ? .address : .host, title: destination, program: first.processPath)
        claim.outgoingOnly = true
        let click: @MainActor () -> Bool = { [history, store] in
            (try? history.perform("click") {
                if action == .allow {
                    try store.repository.allow(record, inProfile: nil, readSignature: Self.read)
                } else {
                    try store.repository.blockForProgram(record, readSignature: Self.read)
                }
            }) != nil
        }
        return (claim, click(), { _ = click() })
    }

    private static func described(_ rule: Rule) -> String {
        let who = [rule.process.map { $0.path ?? "signed" }, rule.helper?.path].map { $0 ?? "*" }.joined(separator: " via ")
        let place = rule.destination?.value ?? "*"
        let narrowed = [rule.direction?.rawValue, rule.transport?.rawValue, rule.ports?.first.map { "\($0.lower)" }].compactMap { $0 }
        return "\(rule.action) \(rule.priority ?? 0) \(who) \(place) \(narrowed) \(rule.groupID ?? "") \(rule.userID.map(String.init) ?? "")"
    }

    // MARK: the judge

    /// Whether a list names the host, the entries made by earlier clicks among them.
    private func isListed(_ host: String) -> Bool {
        store.rules.individual.contains { entry in
            guard entry.groupID != nil, let name = entry.destination?.value else { return false }
            return host == name || host.hasSuffix("." + name)
        }
    }

    /// A connection inside what was clicked.
    private mutating func inside(_ claim: Claim) -> (connection: MonitorConnection, incoming: Bool) {
        let program = claim.program ?? dice.one(Self.programs)
        var c = connection(of: program, via: claim.via ?? (dice.chance(25) ? Self.helper : nil))
        switch claim.level {
        case .process:
            break
        case .host:
            c.host = claim.title
        case .domain:
            c.host = dice.one([claim.title, "new." + claim.title])
        case .address:
            c.remoteAddress = claim.title
        }
        let named = claim.level == .host || claim.level == .domain
        let incoming = !named && !claim.outgoingOnly && dice.chance(30)
        if incoming { c.host = nil }
        c.direction = incoming ? .incoming : .outgoing
        return (c, incoming)
    }

    private mutating func wrong(_ claim: Claim) throws -> [String] {
        var engine = try PolicyEngine(policy: store.configuration.policy(forProfile: nil))
        var asked = claim.connections.filter { !(claim.outgoingOnly && $0.direction == .incoming) && (claim.via == nil || $0.via == claim.via) }
        // A click about a name says nothing about what comes in from its address.
        if claim.level == .host || claim.level == .domain { asked = asked.filter { $0.direction != .incoming } }
        for _ in 0..<24 { asked.append(inside(claim).connection) }
        return asked.flatMap { c in report.ways(for: claim.action).compactMap { way in answered(otherwise: claim, c, way, by: &engine) } }
    }
    private func answered(otherwise claim: Claim, _ c: MonitorConnection, _ way: Way, by engine: inout PolicyEngine) -> String? {
        // Allowing a whole program lifts no list.
        if claim.action == .allow, claim.level == .process, c.host.map(isListed) == true || isListed(c.remoteAddress) { return nil }
        let signature = way == .bare ? nil : Self.read(c.processPath)
        let process = ProcessIdentity(
            path: way == .moved && signature != nil ? "/another-folder/tool" : c.processPath, codeIdentifier: signature?.identifier,
            teamIdentifier: signature?.teamIdentifier, signatureTrusted: signature.map { _ in true })
        var flow = Flow(
            id: "f", process: process, userID: getuid(), direction: c.direction == .incoming ? .incoming : .outgoing,
            transport: c.transport == "udp" ? .udp : .tcp, remoteAddress: c.remoteAddress,
            remotePort: c.direction == .incoming ? 50_000 : c.remotePort, timestamp: store.now)
        if c.direction == .incoming { flow.localPort = c.remotePort }
        flow.verifiedHostnames = c.host.map { [$0] }
        flow.helper = c.via.map { ProcessIdentity(path: $0) }
        flow.loginSessionID = "s1"
        let decision = engine.evaluate(flow)
        let opposite: Action = claim.action == .allow ? .deny : .allow
        let holds = claim.everyApp ? decision.action != opposite : decision.action == claim.action || claim.mayAsk && decision.action == .ask
        guard !holds, decision.selectionStatus != .unresolved else { return nil }
        let rule = decision.ruleID.flatMap { store.repository.rule($0) }.map(Self.described) ?? "-"
        return "\(c.processPath) via \(c.via ?? "-") \(c.host ?? "-") \(c.remoteAddress):\(c.remotePort ?? 0) \(flow.direction) "
            + "\(flow.transport): \(decision.action) by \(rule)\(way == .signed ? "" : ", \(way)")"
    }
}
