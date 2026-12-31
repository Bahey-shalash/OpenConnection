import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionKit

/// Verdicts given on a server's own row, which may stand for several apps, and what they cost.
extension TemporaryVerdictsTests {
    private var first: String { "/Applications/First.app/Contents/MacOS/First" }
    private var second: String { "/Applications/Second.app/Contents/MacOS/Second" }

    private func connections(to host: String, direction: MonitorConnection.Direction = .outgoing) -> [MonitorConnection] {
        [first, second].enumerated().map { index, path in
            MonitorConnection(
                id: "row\(index)", processPath: path, host: host, remoteAddress: "203.0.113.4", direction: direction,
                firstSeen: Date(timeIntervalSince1970: 1))
        }
    }
    private func answer(
        _ path: String, _ host: String, _ store: RuleStore, transport: Transport = .tcp, port: UInt16 = 443, direction: Direction = .outgoing
    ) throws -> Action {
        var flow = Flow(
            id: "f", process: ProcessIdentity(path: path), userID: getuid(), direction: direction, transport: transport,
            remoteAddress: "203.0.113.4", remotePort: port, timestamp: store.now)
        flow.verifiedHostnames = [host]
        var engine = try PolicyEngine(policy: store.configuration.policy(forProfile: nil))
        return engine.evaluate(flow).action
    }
    private func verdicts(_ store: RuleStore) -> TemporaryVerdicts {
        let verdicts = TemporaryVerdicts(store: store)
        verdicts.readSignature = { _ in nil }
        return verdicts
    }
    /// A list too long to be kept as rules, with `sites` among its entries.
    private func addLongList(_ sites: [String], to store: RuleStore) throws {
        let list = try store.addGroup(name: "Long", isBlocklist: true)
        let entries = (sites + (0..<300).map { "filler-\($0).invalid" }).enumerated().map { index, name in
            var entry = domainRule(.deny, name, id: "long-\(index)")
            entry.groupID = list.id
            return entry
        }
        _ = try store.repository.add(entries, approved: true)
    }

    @Test("allowing a blocked site on a row of several apps allows it for them, and leaves the list in force elsewhere", arguments: [false, true])
    func allowingAListedSiteForSeveralApps(long: Bool) throws {
        let store = makeStore()
        let v = verdicts(store)
        if long {
            try addLongList(["example.com", "other.test"], to: store)
        } else {
            try store.repository.blockSite("example.com")
            try store.repository.blockSite("other.test")
        }
        #expect(try answer(first, "example.com", store) == .deny)
        #expect(v.apply(action: .allow, connections: connections(to: "example.com"), level: .host, title: "example.com", duration: .permanent))
        for path in [first, second] {
            #expect(try answer(path, "example.com", store) == .allow)
            #expect(try answer(path, "other.test", store) == .deny)
        }
    }

    @Test("verdicts for a site on a row of several apps take each other's place")
    func verdictsForSeveralAppsReplaceEachOther() throws {
        let store = makeStore()
        let v = verdicts(store)
        let row = connections(to: "files.example.org")
        for action in [Action.deny, .allow, .deny, .allow, .deny, .allow, .deny, .allow] {
            #expect(v.apply(action: action, connections: row, level: .host, title: "files.example.org", duration: .permanent))
            #expect(try answer(first, "files.example.org", store) == action)
            #expect(store.rules.individual.map(\.action) == [action])
        }
    }

    @Test("a block that cannot reach what came in says so")
    func aBlockThatCannotReachIncomingConnectionsSaysSo() throws {
        let store = makeStore()
        let v = verdicts(store)
        var allow = Rule(id: "in", action: .allow, destination: nil)
        allow.process = IdentityPattern(path: first)
        allow.direction = .incoming
        try store.add(allow)
        let row = [connections(to: "peer.example.org", direction: .incoming)[0]]
        #expect(!v.apply(action: .deny, connections: row, level: .host, title: "peer.example.org", duration: .permanent))
        #expect(v.lastError?.contains("First") == true, "\(v.lastError ?? "nil")")
    }

    @Test(
        "a block is claimed only where it closes what was allowed for one protocol or port",
        arguments: [(Transport.udp, nil), (.tcp, 22), (.udp, 53)] as [(Transport, UInt16?)], [RulePriority.high, RulePriority.extraHigh])
    func aBlockIsNotClaimedWhereOneProtocolStaysAllowed(_ narrow: (transport: Transport, port: UInt16?), priority: Int) throws {
        for level in [MonitorLevel.process, .host] {
            let store = makeStore()
            let v = verdicts(store)
            var allow = Rule(id: "narrow", action: .allow, priority: priority, destination: Destination(.host, "files.example.org"))
            allow.process = IdentityPattern(path: first)
            (allow.transport, allow.ports) = (narrow.transport, narrow.port.map { [PortRange($0)] })
            try store.add(allow)
            let row = [connections(to: "files.example.org")[0]]
            let held = v.apply(action: .deny, connections: row, level: level, title: "files.example.org", duration: .fiveMinutes)
            let left = try answer(first, "files.example.org", store, transport: narrow.transport, port: narrow.port ?? 443)
            // Nothing outranks a rule of the highest rank that is narrower.
            #expect(left == (priority == RulePriority.extraHigh ? .allow : .deny), "\(level)")
            #expect(held == (left == .deny), "\(level)")
            #expect(held || v.lastError?.contains("First") == true, "\(v.lastError ?? "nil")")
        }
    }

    /// The click is made on the main actor: what it asks of the engine must not grow with the rules and places.
    @Test("thousands of places and rules about other programs are asked about as a few")
    func aBlockAmongThousandsOfPlacesIsAFewQuestions() throws {
        var rules: [Rule] = (0..<5_000).map { number in
            var rule = domainRule(.allow, "place-\(number).example.org", id: "place-\(number)")
            rule.process = IdentityPattern(path: first)
            return rule
        }
        rules += (0..<200).map { number in
            var rule = Rule(id: "signed-\(number)", action: .allow)
            rule.process = IdentityPattern(codeIdentifier: "com.example.other\(number)", teamIdentifier: "ABCDE12345")
            return rule
        }
        rules += (0..<14_800).map { domainRule(.deny, "other-\($0).test", process: second, id: "other-\($0)") }
        let ranking = TemporaryVerdictRanking(
            rules: RuleList(rules), policy: Policy(rules: [Rule](), mode: .interactive), lists: [], profileID: nil, now: Date(timeIntervalSince1970: 1),
            readSignature: { _ in CodeSignatureInfo(identifier: "com.example.first", teamIdentifier: "ABCDE12345") })
        let row = [connections(to: "place-1.example.org")[0]]
        let verdict = try TemporaryVerdictRanking.draft(
            action: .deny, connections: row, level: .process, title: "First", via: nil, duration: .fiveMinutes, at: ranking.now, session: { nil })
        let change = ranking.change(for: verdict, over: row)
        #expect(change.add.priority == RulePriority.high)
        #expect(ranking.work.engines <= 2, "\(ranking.work.engines) engines")
        #expect(ranking.work.questions <= 8, "\(ranking.work.questions) questions")
    }
}
