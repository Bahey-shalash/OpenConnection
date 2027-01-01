import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionKit

/// What the strip says after a choice, asked of the engine with the connections the choice is about.
extension TemporaryVerdictsTests {
    private var mail: String { "mail.example.com" }
    private var program: String { "/bin/app" }

    private struct Asked {
        var host: String?
        var address = "203.0.113.4"
        var port: UInt16 = 443
        var transport = Transport.tcp
        var incoming = false
        var via: String?
    }
    private func answer(_ graph: AppGraph, _ asked: Asked) throws -> Action {
        var engine = try PolicyEngine(policy: graph.store.configuration.policy(forProfile: nil))
        var flow = Flow(
            id: "f", process: ProcessIdentity(path: program), userID: getuid(), direction: asked.incoming ? .incoming : .outgoing,
            transport: asked.transport, remoteAddress: asked.address, remotePort: asked.incoming ? 50_000 : asked.port, timestamp: graph.store.now)
        if asked.incoming { flow.localPort = asked.port }
        flow.verifiedHostnames = asked.host.map { [$0] }
        flow.helper = asked.via.map { ProcessIdentity(path: $0) }
        return engine.evaluate(flow).action
    }
    private func actions(_ graph: AppGraph) -> SiteActions {
        SiteActions(repository: graph.store.repository, verdicts: graph.verdicts, history: graph.history)
    }
    /// A rule as an alert writes it.
    private func alert(_ graph: AppGraph, _ action: Action, _ destination: Destination?, _ narrow: (inout Rule) -> Void = { _ in }) throws {
        var rule = Rule(id: UUID().uuidString, action: action, priority: RulePriority.regular)
        (rule.process, rule.destination) = (IdentityPattern(path: program), destination)
        narrow(&rule)
        _ = try graph.store.repository.add(rule, approved: true)
    }
    private func seen(_ graph: AppGraph, host: String?, address: String = "203.0.113.4", port: UInt16 = 443, incoming: Bool = false, via: String? = nil)
        -> MonitorConnection
    {
        MonitorConnection(
            id: "c", processPath: program, host: host, remoteAddress: address, remotePort: port, direction: incoming ? .incoming : .outgoing,
            firstSeen: graph.store.now, via: via)
    }

    @Test("\"Always\" from the site menu undoes a block of one port or protocol", arguments: [(UInt16(993), Transport.tcp), (443, .udp)])
    func allowFromTheSiteMenuUndoesANarrowBlock(port: UInt16, transport: Transport) throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try alert(graph, .deny, Destination(.host, mail)) { ($0.ports, $0.transport) = ([PortRange(port)], transport) }
        #expect(actions(graph).allow([SiteTarget(host: mail, app: program)], for: .permanent))
        #expect(try answer(graph, Asked(host: mail, port: port, transport: transport)) == .allow)
    }

    @Test("allowing an app for good says so when a block of one port stays")
    func allowingAnAppSaysWhenAPortStaysBlocked() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try alert(graph, .deny, nil) { ($0.ports, $0.transport) = ([PortRange(443)], .tcp) }
        #expect(!graph.verdicts.apply(action: .allow, connections: [seen(graph, host: mail)], level: .process, title: "App", duration: .permanent))
        #expect(graph.verdicts.lastError == tr("Another rule still blocks %@.", AppName.ofProcess(program)))
    }

    @Test("a site menu on a row through a helper undoes the block of that helper")
    func theSiteMenuUndoesAHelperBlock() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try alert(graph, .deny, Destination(.host, mail)) { $0.helper = IdentityPattern(path: "/usr/bin/ssh") }
        let target = SiteTarget(host: mail, app: program, connections: [seen(graph, host: mail, via: "/usr/bin/ssh")])
        #expect(actions(graph).allow([target], for: .permanent))
        #expect(try answer(graph, Asked(host: mail, via: "/usr/bin/ssh")) == .allow)
    }

    @Test("\"Block for This App\" holds for what comes in from the address too", arguments: [true, false])
    func blockForThisAppHoldsForWhatComesIn(withTheConnection: Bool) throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try alert(graph, .allow, Destination(.ip, "192.168.1.5")) { $0.direction = .incoming }
        let rows = withTheConnection ? [seen(graph, host: nil, address: "192.168.1.5", port: 5000, incoming: true)] : []
        #expect(actions(graph).blockForApp([SiteTarget(host: "192.168.1.5", app: program, level: .address, connections: rows)]))
        #expect(try answer(graph, Asked(address: "192.168.1.5", port: 5000, incoming: true)) == .deny)
    }

    @Test("a verdict on what comes in to a port of this Mac holds there", arguments: [Action.allow, .deny])
    func aVerdictHoldsOnTheLocalPort(action: Action) throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try alert(graph, action == .allow ? .deny : .allow, Destination(.ip, "192.168.1.5")) {
            ($0.direction, $0.ports, $0.transport) = (.incoming, [PortRange(5000)], .tcp)
        }
        let row = seen(graph, host: nil, address: "::ffff:192.168.1.5", port: 5000, incoming: true)
        #expect(graph.verdicts.apply(action: action, connections: [row], level: .address, title: "192.168.1.5", duration: .permanent))
        #expect(try answer(graph, Asked(address: "192.168.1.5", port: 5000, incoming: true)) == action)
    }

    @Test("blocking an app for good closes what was allowed to come in")
    func blockingAnAppClosesWhatComesIn() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try alert(graph, .allow, nil) { ($0.direction, $0.priority) = (.incoming, RulePriority.extraHigh) }
        #expect(graph.verdicts.apply(action: .deny, connections: [seen(graph, host: mail)], level: .process, title: "App", duration: .permanent))
        #expect(try answer(graph, Asked(port: 5000, incoming: true)) == .deny)
    }

    @Test("\"Allow\" on a listed site the app is blocked from too lets the app through")
    func allowOnAListedAndBlockedSiteLetsTheAppThrough() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try alert(graph, .deny, Destination(.host, mail))
        let entry = try graph.store.repository.blockSite(mail)
        var row = seen(graph, host: mail)
        (row.ruleID, row.outcome) = (entry.id, .denied)
        #expect(graph.verdicts.allowBlocked(row, duration: .permanent))
        #expect(try answer(graph, Asked(host: mail)) == .allow)
    }

    @Test("an allow of an address that a list stops ranks above the lists while the list is not loaded")
    func anAllowPassesAListThatIsNotLoaded() async throws {
        let entries = (0..<1_200).map { number in
            var entry = Rule(id: "entry\(number)", action: .deny, priority: 0, destination: Destination(.ip, "198.51.\(number / 250).\(number % 250)"))
            entry.groupID = "long"
            return entry
        }
        let backend = FakeBackend(rules: entries, groups: [RuleGroup(id: "long", isBlocklist: true)])
        await backend.setPush(false)
        let store = makeStore()
        await store.attach(backend)
        var row = MonitorConnection(id: "c", processPath: program, remoteAddress: "198.51.0.3", remotePort: 443, firstSeen: store.now)
        (row.ruleID, row.outcome) = ("entry3", .denied)
        let verdicts = TemporaryVerdicts(store: store)
        verdicts.readSignature = { _ in nil }
        #expect(verdicts.apply(action: .allow, connections: [row], level: .address, title: "198.51.0.3", duration: .permanent))
        let added = store.rules.individual.first { $0.action == .allow }
        #expect(added?.priority == RulePriority.overridesBlocklist)
    }

    @Test("\"Allow\" again on a listed site left out before renews the exception and adds no rule")
    func allowAgainOnAListedSiteAddsNothing() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try graph.store.repository.blockSite(mail)
        let target = SiteTarget(host: mail, app: program)
        #expect(actions(graph).allow([target], for: .fiveMinutes))
        let count = graph.store.rules.count
        #expect(actions(graph).allow([target], for: .fiveMinutes))
        #expect(graph.store.rules.count == count)
    }

    @Test("\"Allow\" for one app on a site left out that no list names still gives the app its rule")
    func allowOnASiteNoListNamesGivesARule() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try graph.store.repository.blockSite("other.example.org")
        try graph.store.repository.allowSite(mail)
        #expect(actions(graph).allow([SiteTarget(host: mail, app: program)], for: .permanent))
        #expect(try answer(graph, Asked(host: mail)) == .allow)
    }

    @Test("\"For 5 Minutes\" from an old row keeps an exception that is there for good")
    func forFiveMinutesKeepsAnExceptionForGood() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let entry = try graph.store.repository.blockSite(mail)
        try graph.store.repository.allowSite(mail)
        #expect(actions(graph).allow([SiteTarget(host: mail, ruleID: entry.id)], for: .fiveMinutes))
        #expect(graph.store.repository.allowedSites.map(\.expiresAt) == [nil])
    }

    @Test("\"Block for Every App\" says so when an app is still let through")
    func blockForEveryAppSaysWhenAnAppGetsThrough() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try alert(graph, .allow, Destination(.host, mail)) { $0.priority = RulePriority.extraHigh }
        #expect(!actions(graph).blockEveryApp([SiteTarget(host: mail)]))
        #expect(graph.history.said?.text == tr("Another rule still allows %@.", mail))
    }

    @Test("sites dropped on Blocking are not said to be blocked for every app while an app is let through")
    func droppedSitesSayWhenAnAppGetsThrough() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try alert(graph, .allow, Destination(.host, mail)) { $0.priority = RulePriority.extraHigh }
        graph.monitorActions.blockForEveryApp([mail, "other.example.org"])
        #expect(graph.verdicts.lastError == tr("Another rule still allows %@.", mail))
        #expect(graph.history.said == nil)
    }

    @Test("a rule about a domain is asked beyond the one name that another rule answers")
    func aDomainRuleIsAskedBeyondItsOwnName() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try alert(graph, .allow, Destination(.domain, "example.com")) { $0.priority = RulePriority.extraHigh }
        try alert(graph, .deny, Destination(.host, "example.com")) { $0.priority = RulePriority.extraHigh }
        let row = seen(graph, host: "other.example.org")
        #expect(!graph.verdicts.apply(action: .deny, connections: [row], level: .process, title: "App", duration: .fiveMinutes))
        #expect(try answer(graph, Asked(host: "new.example.com")) == .allow, "what was said is so")
    }

    @Test("History's Allow and Block leave a switched-off rule where it is", arguments: [Action.allow, .deny])
    func historyKeepsASwitchedOffRule(action: Action) throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try alert(graph, action == .allow ? .deny : .allow, Destination(.host, mail)) { $0.enabled = false }
        let old = try #require(graph.store.rules.individual.first)
        let record = DestinationRecord(
            key: DestinationRecord.key(process: program, destination: mail), processPath: program, destination: mail, firstSeen: graph.store.now,
            lastSeen: graph.store.now)
        if action == .allow {
            try graph.store.repository.allow(record, inProfile: nil)
        } else {
            try graph.store.repository.blockForProgram(record)
        }
        #expect(graph.store.repository.rule(old.id) == old)
    }

    @Test("a choice made again adds nothing", arguments: [VerdictDuration.fiveMinutes, .permanent])
    func aChoiceMadeAgainAddsNothing(duration: VerdictDuration) throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let target = SiteTarget(host: mail, app: program)
        #expect(actions(graph).allow([target], for: duration))
        let count = graph.store.rules.count
        #expect(actions(graph).allow([target], for: duration))
        #expect(graph.store.rules.count == count)
    }
}

extension VerdictRequest {
    /// As a row asks: one program unless the connections come from several.
    static func of(
        _ action: Action, _ connections: [MonitorConnection], _ level: MonitorLevel, _ title: String, _ via: String?, _ duration: VerdictDuration
    ) -> VerdictRequest {
        VerdictRequest(
            action: action, duration: duration, level: level, title: title, program: program(of: connections, level: level), via: via,
            connections: connections)
    }
}

extension TemporaryVerdicts {
    @discardableResult func apply(
        action: Action, connections: [MonitorConnection], level: MonitorLevel, title: String, via: String? = nil, duration: VerdictDuration
    ) -> Bool {
        apply(VerdictRequest.of(action, connections, level, title, via, duration))
    }
    /// The rule a verdict would add, ranked as `apply` ranks it, without adding it.
    func rule(action: Action, connections: [MonitorConnection], level: MonitorLevel, title: String, via: String? = nil, duration: VerdictDuration) throws
        -> Rule
    {
        let request = VerdictRequest.of(action, connections, level, title, via, duration)
        let verdict = try request.draft(at: ranking?.now ?? .distantPast, session: loginSessionID)
        return ranking?.change(for: verdict, over: connections).add ?? verdict
    }
}
