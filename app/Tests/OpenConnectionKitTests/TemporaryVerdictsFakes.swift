import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

enum VerdictScope: String, CaseIterable {
    case app, domain, host, address, helper
}

enum VerdictChoice: CustomStringConvertible, Sendable {
    case verdict(Action, VerdictDuration, VerdictScope)
    case page(AppAccess?)

    static let all: [VerdictChoice] =
        [Action.allow, .deny].flatMap { action in
            VerdictDuration.allCases.flatMap { duration in VerdictScope.allCases.map { VerdictChoice.verdict(action, duration, $0) } }
        } + pages
    static let pages: [VerdictChoice] = [.page(.allow), .page(.block), .page(.ask), .page(nil)]
    static let verdicts = Array(all.dropLast(pages.count))
    /// One of each kind: of a whole program, of one place and through a helper, with an end and for good.
    static let kinds: [VerdictChoice] = [Action.allow, .deny].flatMap { action in
        [VerdictDuration.fiveMinutes, .permanent].flatMap { duration in
            [VerdictScope.app, .host, .helper].map { VerdictChoice.verdict(action, duration, $0) }
        }
    }

    var description: String {
        switch self {
        case .verdict(let action, let duration, let scope): "\(action.rawValue) \(scope.rawValue) \(duration.rawValue)"
        case .page(let access): "page \(access?.rawValue ?? "forget")"
        }
    }
}

let verdictTool = "/Applications/Tool.app/Contents/MacOS/Tool"
let verdictHelper = "/usr/bin/ssh"
let verdictOtherApp = "/usr/bin/curl"

/// One connection the engine is asked about.
struct VerdictProbe {
    var host: String?
    var address: String
    var via = false
    var path = verdictTool
    var isListed: Bool { host?.hasSuffix(".other.net") == true }

    static let all: [VerdictProbe] = {
        let places: [(String?, String)] = [
            ("a-new.place.test", "192.0.2.1"), ("new.example.com", "192.0.2.1"), ("api.example.com", "203.0.113.7"),
            ("www.example.com", "203.0.113.8"), ("elsewhere.org", "203.0.113.7"), (nil, "203.0.113.7"), ("ads.other.net", "203.0.113.9"),
            ("tracked.other.net", "203.0.113.9")
        ]
        return places.flatMap { host, address in [false, true].map { VerdictProbe(host: host, address: address, via: $0) } }
            + [VerdictProbe(host: "api.example.com", address: "203.0.113.7", path: verdictOtherApp)]
    }()

    func flow(at now: Date, session: String) -> Flow {
        let mine = path == verdictTool
        var flow = Flow(
            id: "p",
            process: ProcessIdentity(
                path: path, codeIdentifier: mine ? "com.example.tool" : "com.apple.curl", teamIdentifier: mine ? "ABCDE12345" : nil, signatureTrusted: true),
            userID: getuid(), direction: .outgoing, transport: .tcp, remoteAddress: address, remotePort: 443, timestamp: now)
        flow.verifiedHostnames = host.map { [$0] }
        flow.loginSessionID = session
        if via { flow.helper = ProcessIdentity(path: verdictHelper, codeIdentifier: "com.apple.ssh", signatureTrusted: true) }
        return flow
    }

    func isAbout(_ scope: VerdictScope) -> Bool {
        guard path == verdictTool else { return false }
        switch scope {
        case .app: return true
        case .helper: return via
        case .domain: return host?.hasSuffix(".example.com") == true
        case .host: return host == "api.example.com"
        case .address: return address == "203.0.113.7"
        }
    }
    /// What the message "allowed" or "blocked" claims. An allow for the whole app leaves what was decided about single places.
    func isClaimed(by action: Action, _ scope: VerdictScope) -> Bool {
        guard isAbout(scope), !isListed else { return false }
        switch scope {
        case .app: return action == .deny || host == "a-new.place.test" && !via
        case .helper: return action == .deny || host == "a-new.place.test"
        case .domain, .host, .address: return !via
        }
    }
}

let verdictSignatures = [
    verdictTool: CodeSignatureInfo(identifier: "com.example.tool", teamIdentifier: "ABCDE12345"),
    verdictHelper: CodeSignatureInfo(identifier: "com.apple.ssh", appleSigned: true)
]

/// What the engine says about rules, and what of it breaks what a choice promises.
final class VerdictJudge {
    private var known: [String: [Action]] = [:]

    /// What the rules say, without their names: two sequences that leave the same rules behave the same from there on.
    static func key(_ rules: [Rule]) -> String {
        rules.map { rule in
            let end = rule.lifetime.map { "\($0.kind.rawValue)\($0.deadline?.timeIntervalSince1970 ?? 0)\($0.token ?? "")" } ?? "-"
            let names = [rule.process, rule.helper].map { "\($0?.path ?? "-")\($0?.codeIdentifier ?? "-")" }.joined()
            let place = "\(rule.destination?.kind.rawValue ?? "-")\(rule.destination?.value ?? "")"
            let narrowed = "\(rule.direction?.rawValue ?? "-")\(rule.userID.map(String.init) ?? "-")\(rule.groupID ?? "-")"
            let off = "\(rule.enabled == false)\(rule.profileID ?? "-")\(rule.presentation?.rawValue ?? "-")"
            return [rule.action.rawValue, String(rule.priority ?? 0), end, names, place, narrowed, off].joined(separator: " ")
        }.sorted().joined(separator: ";")
    }

    private func answers(_ rules: [Rule], _ policy: Policy, at now: Date, session: String) -> [Action] {
        let key = "\(Self.key(rules))|\(now.timeIntervalSince1970)|\(session)"
        if let answers = known[key] { return answers }
        var policy = policy
        policy.rules = RuleList(rules)
        guard var engine = try? PolicyEngine(policy: policy) else { return [] }
        let answers = VerdictProbe.all.enumerated().map { index, probe in
            var flow = probe.flow(at: now, session: session)
            flow.id = "p\(index)"
            return engine.evaluate(flow).action
        }
        known[key] = answers
        return answers
    }

    /// Whether the choice may fail to hold at `index`: a rule about something narrower than it, or beside it, decides there, or a rule for good
    /// about no place would have to open every list to win over a block.
    private func mayFail(_ choice: VerdictChoice, at index: Int, _ rules: [Rule], _ policy: Policy, _ now: Date) -> Bool {
        var policy = policy
        policy.rules = RuleList(rules)
        guard case .verdict(let action, let duration, let scope) = choice, var engine = try? PolicyEngine(policy: policy) else { return false }
        let decided = engine.evaluate(VerdictProbe.all[index].flow(at: now, session: "s1")).ruleID
        guard let rule = rules.first(where: { $0.id == decided }), rule.action != action else { return false }
        // A block for good of the whole app closes every place, those through helpers too.
        if action == .deny && duration == .permanent && scope == .app { return false }
        if rule.helper != nil && scope != .helper { return true }
        switch rule.destination?.kind {
        case nil: return action == .allow && duration == .permanent && scope == .helper
        case .ip?: return scope != .address
        case .host?: return scope != .host
        default: return scope != .domain && scope != .host
        }
    }

    /// `claimed`: what was said after the choice turned the rules `old` into `new`.
    func problems(_ choice: VerdictChoice, claimed: Bool, old: [Rule], new: [Rule], policy: Policy, at now: Date) -> [String] {
        let before = answers(old, policy, at: now, session: "s1")
        let after = old == new ? before : answers(new, policy, at: now, session: "s1")
        let probes = Array(VerdictProbe.all.enumerated())
        var problems: [String] = []
        var duration = VerdictDuration.permanent
        if case .verdict(let action, let length, let scope) = choice {
            duration = length
            let wrong = probes.filter { $0.element.isClaimed(by: action, scope) && after[$0.offset] != action }.map(\.offset)
            if claimed != wrong.isEmpty { problems.append(claimed ? "claims success, but not at probes \(wrong)" : "reports an error that is none") }
            if !claimed, !wrong.allSatisfy({ mayFail(choice, at: $0, new, policy, now) }) { problems.append("cannot be made at probes \(wrong)") }
            problems += probes.filter { !$0.element.isAbout(scope) && after[$0.offset] != before[$0.offset] }.map { "changes probe \($0.offset)" }
        } else {
            problems += probes.filter { $0.element.path != verdictTool && after[$0.offset] != before[$0.offset] }.map { "changes probe \($0.offset)" }
        }
        guard old != new else { return problems }
        let later = now.addingTimeInterval(duration == .fiveMinutes ? TemporaryVerdicts.duration + 1 : 86_400)
        let session = duration == .fiveMinutes ? "s1" : "s2"
        let listed = probes.filter(\.element.isListed).map(\.offset)
        // A choice for good opens no list. One made earlier with an end may still hold them open, so what counts is what is left when all have ended.
        if duration == .permanent, !listed.contains(where: { before[$0] == .deny && after[$0] != .deny }) { return problems }
        let ended = answers(new, policy, at: later, session: session)
        let without = answers(old, policy, at: later, session: session)
        if duration == .permanent {
            problems += listed.filter { without[$0] == .deny && ended[$0] != .deny }.map { "opens listed probe \($0)" }
        } else if ended != without {
            problems.append("after its end probes \(ended.indices.filter { ended[$0] != without[$0] }) are not as before")
        }
        return problems
    }

    /// The connections of the row a choice is made on, as the monitor holds them.
    static func row(_ scope: VerdictScope, at now: Date, rule: (Flow) -> String? = { _ in nil }) -> [MonitorConnection] {
        VerdictProbe.all.enumerated().compactMap { index, probe in
            guard probe.isAbout(scope), !probe.isListed, probe.host?.hasPrefix("new.") != true, probe.host != "a-new.place.test",
                scope == .helper || !probe.via
            else { return nil }
            return MonitorConnection(
                id: "c\(index)", processPath: probe.path, host: probe.host, remoteAddress: probe.address, ruleID: rule(probe.flow(at: now, session: "s1")),
                firstSeen: now, via: probe.via ? verdictHelper : nil)
        }
    }
    /// What the row is called, and how deep it stands.
    static func row(of scope: VerdictScope) -> (level: MonitorLevel, title: String, via: String?) {
        switch scope {
        case .app: (.process, "Tool", nil)
        case .helper: (.process, "ssh", verdictHelper)
        case .domain: (.domain, "example.com", nil)
        case .host: (.host, "api.example.com", nil)
        case .address: (.address, "203.0.113.7", nil)
        }
    }
}

/// The rules as values, with verdicts made about them as `TemporaryVerdicts.apply` makes them, and no store: many can be worked through at once.
struct VerdictTable {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    let policy = Policy(
        rules: [Rule](), groups: [RuleGroup(id: "ads", isBlocklist: true), RuleGroup(id: "mine", isBlocklist: true)], mode: .interactive)
    private(set) var rules: [Rule]

    init() {
        var ads = domainRule(.deny, "ads.other.net", id: "entry-ads")
        ads.groupID = "ads"
        var mine = domainRule(.deny, "tracked.other.net", id: "entry-mine")
        mine.groupID = "mine"
        rules = [ads, mine, domainRule(.allow, "unrelated.example", process: verdictOtherApp, id: "unrelated")]
    }

    private var ranking: TemporaryVerdictRanking {
        TemporaryVerdictRanking(
            rules: RuleList(rules), policy: policy, lists: ["ads", "mine"], profileID: nil, now: Self.now, readSignature: { verdictSignatures[$0] })
    }

    /// Returns whether it claims that the choice holds. Only verdicts: the Apps page needs the store.
    mutating func make(_ choice: VerdictChoice) -> Bool {
        guard case .verdict(let action, let duration, let scope) = choice else { return false }
        let row = VerdictJudge.row(of: scope)
        let connections = VerdictJudge.row(scope, at: Self.now)
        guard
            let verdict = try? TemporaryVerdictRanking.draft(
                action: action, connections: connections, level: row.level, title: row.title, via: row.via, duration: duration, at: Self.now,
                session: { "s1" })
        else { return false }
        let change = ranking.change(for: verdict, over: connections)
        rules.append(change.add)
        rules.removeAll { change.remove.contains($0.id) }
        if let subject = change.closes {
            for closed in TemporaryVerdictRanking.closed(rules, of: subject) {
                if let index = rules.firstIndex(where: { $0.id == closed.id }) { rules[index] = closed }
            }
        }
        return ranking.holds(change.add, for: connections)
    }
}

/// The same choices made through the store, the history and the Apps page, beside rules that nothing may change.
@MainActor final class VerdictWorld {
    private let clock = ManualClock(now: VerdictTable.now)
    private let store: RuleStore
    private let verdicts: TemporaryVerdicts
    private let history: ChangeHistory
    private let judge = VerdictJudge()
    private var path: [VerdictChoice] = []
    private var untouched: [Rule] = []
    private var fixtures: Set<String> = []
    private var explored: [String: Int] = [:]
    private var failures: [String] = []
    private(set) var failed = 0
    private(set) var steps = 0

    var report: String { "\(failed) failures in \(steps) steps:\n\(failures.joined(separator: "\n"))" }

    init(withUntouchables: Bool = true) throws {
        store = makeStore(clock)
        verdicts = TemporaryVerdicts(store: store)
        history = ChangeHistory(repository: store.repository, clock: clock)
        verdicts.loginSessionID = { "s1" }
        verdicts.readSignature = { verdictSignatures[$0] }
        try store.repository.blockSite("tracked.other.net")
        let list = try store.addGroup(name: "Ads", isBlocklist: true)
        var entry = domainRule(.deny, "ads.other.net", id: "entry-1")
        entry.groupID = list.id
        try store.add(entry)
        try store.add(domainRule(.allow, "unrelated.example", process: verdictOtherApp, id: "unrelated"))
        if withUntouchables { try addUntouchable() }
        fixtures = Set(store.rules.individual.map(\.id))
    }

    /// Rules about the whole app that no choice may change. None of them is about a connection that is asked here.
    private func addUntouchable() throws {
        try store.repository.addProfile(Profile(id: "work", name: "Work", mode: .interactive))
        let off = try store.repository.addGroup(name: "Old", isBlocklist: false, enabled: false)
        let changes: [(String, (inout Rule) -> Void)] = [
            ("group", { $0.groupID = off.id }), ("profile", { $0.profileID = "work" }), ("user", { $0.userID = getuid() + 1 }),
            ("incoming", { $0.direction = .incoming }), ("off", { $0.enabled = false }), ("presentation", { $0.presentation = .notify })
        ]
        for (name, change) in changes {
            for action in [Action.allow, .deny] {
                var rule = Rule(id: "\(name)-\(action.rawValue)", action: action, priority: RulePriority.extraHigh)
                rule.process = IdentityPattern(path: verdictTool)
                change(&rule)
                untouched.append(try store.add(rule))
            }
        }
    }

    /// Makes the choice as the app does, and returns whether it claims that the choice holds.
    private func make(_ choice: VerdictChoice) -> Bool {
        switch choice {
        case .verdict(let action, let duration, let scope):
            let row = VerdictJudge.row(of: scope)
            // The deciding rule, one that is gone, or none, as a row may carry any of them.
            var engine = steps % 3 == 0 ? try? PolicyEngine(policy: store.configuration.policy(forProfile: nil)) : nil
            let gone = steps % 3 == 1 ? "gone" : nil
            let connections = VerdictJudge.row(scope, at: clock.now()) { engine?.evaluate($0).ruleID ?? gone }
            return history.perform("choice") {
                verdicts.apply(action: action, connections: connections, level: row.level, title: row.title, via: row.via, duration: duration)
            }
        case .page(let access):
            let subject = AppSubject(path: verdictTool, signature: verdictSignatures[verdictTool])
            do {
                try history.perform("choice") { try store.repository.setAccess(access, for: subject, pathOnly: false) }
                return true
            } catch { return false }
        }
    }

    private func fail(_ what: String) {
        failed += 1
        if failures.count < 60 { failures.append("\(path.map(\.description).joined(separator: ", ")): \(what)") }
    }

    /// Makes every choice of the first level, after each every one of the next, and takes each back.
    /// - Parameter once: rules that were explored before are not explored again from as deep or deeper.
    func explore(_ levels: [[VerdictChoice]], once: Bool = false) {
        guard let level = levels.first else { return }
        for choice in level {
            path.append(choice)
            defer { path.removeLast() }
            steps += 1
            let rules = Array(store.rules)
            let claimed = make(choice)
            let changed = Array(store.rules)
            if let policy = try? store.configuration.policy(forProfile: nil) {
                for problem in judge.problems(choice, claimed: claimed, old: rules, new: changed, policy: policy, at: clock.now()) { fail(problem) }
            }
            for rule in untouched where store.repository.rule(rule.id) != rule { fail("changed \(rule.id)") }
            if changed != rules {
                history.undo()
                if Array(store.rules) != rules { fail("undo does not give the rules back") }
                history.redo()
            }
            if levels.count > 1, !once || isNew(levels.count) { explore(Array(levels.dropFirst()), once: once) }
            if changed != rules { history.undo() }
        }
    }
    private func isNew(_ left: Int) -> Bool {
        let key = VerdictJudge.key(store.rules.individual.filter { !fixtures.contains($0.id) })
        guard explored[key].map({ $0 < left }) ?? true else { return false }
        explored[key] = left
        return true
    }
}
