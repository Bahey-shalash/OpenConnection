import Foundation
import PolicyCore
import SharedTestSupport
import Testing
@testable import OpenConnectionKit

/// What the shared menu for a site does to the rules.
@MainActor @Suite(.publicSuffixList)
struct SiteActionsTests {
    private let graph = AppGraph.testing(notifier: RecordingNotifier())
    private var actions: SiteActions { SiteActions(repository: graph.store.repository, verdicts: graph.verdicts, history: graph.history) }

    @Test("\"Block for Every App\" blocks exactly the named site, never the domain above it, and can be taken back")
    func blockForEveryAppBlocksExactlyTheNamedSite() {
        actions.blockEveryApp([SiteTarget(host: "ads.example.com", app: "/bin/app")])
        #expect(graph.store.rules.compactMap { $0.destination?.value } == ["ads.example.com"])
        #expect(graph.history.said?.offersUndo == true)
        graph.history.undo()
        #expect(graph.store.rules.isEmpty)
    }

    @Test("\"Block for This App\" names the app, and \"Always\" allow takes that block away")
    func blockForThisAppAndAllowAgain() {
        let target = SiteTarget(host: "api.example.com", app: "/bin/app")
        actions.blockForApp([target])
        #expect(graph.store.rules.map(\.action) == [.deny])
        #expect(graph.store.rules.first?.process?.path == "/bin/app")
        actions.allow([target], for: .permanent)
        #expect(graph.store.rules.map(\.action) == [.allow])
    }

    @Test("a site taken as a domain is blocked with everything under it")
    func aDomainIsBlockedWithWhatIsUnderIt() {
        actions.blockForApp([SiteTarget(host: "example.com", app: "/bin/app", level: .domain)])
        #expect(graph.store.rules.first?.destination == Destination(.domain, "example.com"))
    }

    @Test("\"For 5 Minutes\" makes a rule that ends")
    func forFiveMinutesEnds() {
        actions.allow([SiteTarget(host: "api.example.com", app: "/bin/app")], for: .fiveMinutes)
        #expect(graph.verdicts.active.map(\.action) == [.allow])
    }

    @Test("without an app, \"Allow\" leaves the site out of the lists, and cannot undo a rule of one's own")
    func withoutAnAppAllowIsAnExceptionFromTheLists() throws {
        try graph.store.repository.blockSite("ads.example.com")
        actions.allow([SiteTarget(host: "ads.example.com")], for: .permanent)
        #expect(graph.store.repository.siteAccess(of: "ads.example.com") == .allowed)

        let own = try graph.store.repository.add(
            Rule(id: "own", action: .deny, priority: 0, destination: Destination(.host, "own.example.com")), approved: true)
        let target = SiteTarget(host: "own.example.com", ruleID: own.id)
        #expect(!actions.canAllow([target]))
        #expect(actions.ownRule(target))
    }

    @Test("\"Allow\" on an address that a list stops makes a rule for the app, and is not offered without one")
    func allowOnAListedAddress() throws {
        try graph.store.repository.blockSite("203.0.113.7")
        let listed = try #require(graph.store.repository.rules.last)
        #expect(!actions.canAllow([SiteTarget(host: "203.0.113.7", ruleID: listed.id, level: .address)]), "a list cannot leave an address out")
        actions.allow([SiteTarget(host: "203.0.113.7", app: "/bin/app", ruleID: listed.id, level: .address)], for: .permanent)
        let rule = try #require(graph.store.repository.rules.first { $0.action == .allow })
        #expect(rule.process?.path == "/bin/app")
        #expect(rule.destination == Destination(.ip, "203.0.113.7"))
        #expect(graph.history.said?.text == MonitorActions.said(.allow, "203.0.113.7", .permanent))
    }

    @Test("\"Always\" allow on a site taken as a domain wins over the block it takes back", arguments: [true, false])
    func allowOnADomainOutranksItsBlock(theRowNamesTheBlock: Bool) throws {
        actions.blockForApp([SiteTarget(host: "example.com", app: "/bin/app", level: .domain)])
        let block = try #require(graph.store.rules.first)
        // Right after the block no connection was decided by it yet, so the row does not name it.
        let ruleID = theRowNamesTheBlock ? block.id : nil
        actions.allow([SiteTarget(host: "example.com", app: "/bin/app", ruleID: ruleID, level: .domain)], for: .permanent)
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: "/bin/app"), userID: getuid(), direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1",
            remotePort: 443, timestamp: graph.store.now)
        var named = flow
        named.verifiedHostnames = ["api.example.com"]
        var engine = try PolicyEngine(policy: Policy(rules: graph.store.rules.individual))
        #expect(engine.evaluate(named).action == .allow)
    }

    @Test("\"Allow\" for an app on a listed site also undoes the app's own block", arguments: [VerdictDuration.permanent, .fiveMinutes])
    func allowOnAListedSiteUndoesTheAppsBlockToo(duration: VerdictDuration) throws {
        let target = SiteTarget(host: "ads.example.com", app: "/bin/app")
        actions.blockForApp([target])
        _ = try graph.store.repository.blockSite("ads.example.com")
        actions.allow([target], for: duration)
        #expect(!blocked("ads.example.com"))
        #expect(graph.verdicts.lastError == nil)
    }

    @Test("the menu of the connection log decides about the connections that were picked, also those of another account", arguments: [true, false])
    func loggedConnectionOfAnotherAccount(allows: Bool) throws {
        let repository = graph.store.repository
        var rule = Rule(id: "theirs", action: allows ? .deny : .allow, priority: RulePriority.high)
        rule.userID = 777
        _ = try repository.add(rule, approved: true)
        var theirs = MonitorFakes.connection("1", process: "/bin/app", host: "cdn.example.com", address: "203.0.113.7")
        theirs.userID = 777
        let picked = [theirs, MonitorFakes.connection("2", process: "/bin/app", host: "img.example.com"), theirs]
        let sites = SiteTarget.sites(of: picked)
        #expect(sites.map(\.host) == ["cdn.example.com", "img.example.com"])
        #expect(sites.map(\.connections.count) == [2, 1])
        let holds = allows ? actions.allow(sites, for: .permanent) : actions.blockForApp(sites)
        var engine = try PolicyEngine(policy: repository.configuration.policy(forProfile: nil))
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: "/bin/app"), userID: 777, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.7",
            remotePort: 443, verifiedHostnames: ["cdn.example.com"], timestamp: repository.now)
        #expect(holds && engine.evaluate(flow).action == (allows ? .allow : .deny))
    }

    @Test("a block in History holds for the account that the row is of", arguments: [true, false])
    func historyRowOfAnotherAccount(fromTheMenu: Bool) throws {
        let repository = graph.store.repository
        var rule = Rule(id: "theirs", action: .allow, priority: RulePriority.high)
        rule.userID = 777
        _ = try repository.add(rule, approved: true)
        var record = DestinationRecord(
            key: DestinationRecord.key(process: "/bin/app", destination: "cdn.example.com"), processPath: "/bin/app", destination: "cdn.example.com",
            addresses: ["203.0.113.7"], firstSeen: repository.now, lastSeen: repository.now)
        record.userID = 777
        if fromTheMenu {
            let connections = RuleRepository.connections(of: record, at: repository.now)
            #expect(actions.blockForApp([SiteTarget(host: record.destination, app: record.processPath, connections: connections)]))
        } else {
            _ = try repository.blockForProgram(record)
        }
        var engine = try PolicyEngine(policy: repository.configuration.policy(forProfile: nil))
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: "/bin/app"), userID: 777, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.7",
            remotePort: 443, verifiedHostnames: ["cdn.example.com"], timestamp: repository.now)
        #expect(engine.evaluate(flow).action == .deny)
    }

    private func blocked(_ host: String) -> Bool {
        let repository = graph.store.repository
        let record = DestinationRecord(
            key: DestinationRecord.key(process: "/bin/app", destination: host), processPath: "/bin/app", destination: host, firstSeen: repository.now,
            lastSeen: repository.now)
        return repository.status(of: record).kind == .blocked
    }

    @Test("blocking one site under a domain that was left out keeps the sites beside it allowed")
    func blockingBelowAnAllowedDomainKeepsTheRest() throws {
        let repository = graph.store.repository
        _ = try repository.blockSite("cdn.example.com")
        try repository.allowSite("cdn.example.com", includesSubdomains: true)
        #expect(repository.saying("x", blocking: ["ads.cdn.example.com"]) == "x")
        _ = try repository.blockSite("ads.cdn.example.com")
        #expect(blocked("ads.cdn.example.com"))
        #expect(!blocked("cdn.example.com"))
        #expect(!blocked("img.cdn.example.com"))
    }

    @Test("where a blocked domain stays above the one left out, the message says what is no longer allowed")
    func blockingSaysWhatClosedAgain() throws {
        let repository = graph.store.repository
        _ = try repository.blockSite("example.com")
        try repository.allowSite("cdn.example.com", includesSubdomains: true)
        #expect(repository.saying("x", blocking: ["ads.cdn.example.com"]) == "x " + tr("%@ is no longer allowed.", "cdn.example.com"))
        _ = try repository.blockSite("ads.cdn.example.com")
        #expect(blocked("ads.cdn.example.com"))
        #expect(blocked("img.cdn.example.com"), "the entry for the domain above covers it again")
    }

    @Test("an exception for a profile that is not on leaves the site blocked, and stays")
    func anExceptionOfAnotherProfileLeavesTheSiteBlocked() throws {
        let repository = graph.store.repository
        try graph.store.repository.addProfile(Profile(id: "work", name: "Work"))
        _ = try repository.blockSite("example.com")
        try repository.allowSite("example.com", profiles: ["work"])
        #expect(repository.blockedSite(covering: "example.com") == "example.com")
    }

    @Test("a block holds beside a timed allow of an app that is itself blocked")
    func aBlockOutranksTheStrongestTimedAllow() throws {
        let repository = graph.store.repository
        var timed = Rule(id: TemporaryVerdicts.originPrefix + "t", action: .allow, priority: RulePriority.extraHigh)
        timed.process = IdentityPattern(path: "/bin/app")
        timed.lifetime = Lifetime(.untilDate, deadline: repository.now.addingTimeInterval(300))
        try repository.add(timed, approved: true)
        actions.blockForApp([SiteTarget(host: "api.example.com", app: "/bin/app")])
        #expect(blocked("api.example.com"))
        #expect(!blocked("other.example.com"), "the rest of the app stays allowed for its time")
    }

    @Test(
        "a block takes hold although the site, or a domain above it, was left out of the lists before",
        arguments: [("example.com", "ads.example.com", "ads.example.com"), ("bücher.example", "bücher.example", "xn--bcher-kva.example")])
    func blockingEndsTheExceptionThatCoversTheSite(allowed: String, blocked: String, seen: String) throws {
        let repository = graph.store.repository
        _ = try repository.blockSite("tracker.other.net")  // the list is there, so the exception is made for it too
        try repository.allowSite(allowed, includesSubdomains: true)
        try repository.allowSite("other.org", includesSubdomains: true)
        _ = try repository.blockSite(blocked)
        #expect(repository.allowedSites.map(\.name).contains("other.org"), "an exception that does not cover the site stays")
        let record = DestinationRecord(
            key: DestinationRecord.key(process: "/bin/app", destination: seen), processPath: "/bin/app", destination: seen, firstSeen: repository.now,
            lastSeen: repository.now)
        #expect(repository.status(of: record).kind == .blocked)
    }

    @Test("a site of \"My Blocklist\" that was left out of the lists since counts as not blocked, so it can be blocked again")
    func aSiteLeftOutSinceCanBeBlockedAgain() throws {
        let repository = graph.store.repository
        _ = try repository.blockSite("example.com")
        #expect(repository.blockedSite(covering: "ads.example.com") == "example.com")
        try repository.allowSite("ads.example.com")
        #expect(repository.blockedSite(covering: "ads.example.com") == nil)
        #expect(repository.blockedSite(covering: "example.com") == "example.com")
    }

    @Test(
        "\"Block for This App\" on one site holds although the whole app, or the site's domain, was allowed for a while",
        arguments: [nil, Destination(.domain, "example.com")])
    func aBlockHoldsBesideATimedAllow(allowed: Destination?) throws {
        let repository = graph.store.repository
        var timed = Rule(id: TemporaryVerdicts.originPrefix + "t", action: .allow, priority: RulePriority.high, destination: allowed)
        timed.process = IdentityPattern(path: "/bin/app")
        timed.lifetime = Lifetime(.untilDate, deadline: repository.now.addingTimeInterval(300))
        try repository.add(timed, approved: true)
        actions.blockForApp([SiteTarget(host: "api.example.com", app: "/bin/app")])
        let record = DestinationRecord(
            key: DestinationRecord.key(process: "/bin/app", destination: "api.example.com"), processPath: "/bin/app", destination: "api.example.com",
            firstSeen: repository.now, lastSeen: repository.now)
        #expect(repository.status(of: record).kind == .blocked)
        #expect(repository.rules.individual.contains { $0.id == timed.id }, "the rest stays allowed until its time")
    }

    private func wholeApp(_ action: Action) throws {
        var rule = Rule(id: "page", action: action, priority: RulePriority.extraHigh)
        rule.process = IdentityPattern(path: "/bin/app")
        try graph.store.repository.add(rule, approved: true)
    }

    @Test("\"Always\" and \"Block for This App\" hold beside what the Apps page set for the whole app", arguments: [Action.allow, .deny])
    func aVerdictHoldsBesideTheAppsPage(_ page: Action) throws {
        try wholeApp(page)
        let target = SiteTarget(host: "api.example.com", app: "/bin/app")
        if page == .deny { actions.allow([target], for: .permanent) } else { actions.blockForApp([target]) }
        #expect(blocked("api.example.com") == (page == .allow))
        #expect(blocked("other.example.com") == (page == .deny), "the rest of the app stays as the page set it")
    }

    @Test("\"Always\" and \"Block for This App\" on a domain take each other's place", arguments: [MonitorLevel.domain, .host])
    func verdictsOnASiteReplaceEachOther(_ level: MonitorLevel) throws {
        let target = SiteTarget(host: "example.com", app: "/bin/app", level: level)
        for action in [Action.deny, .allow, .deny, .allow, .deny, .allow, .deny, .allow] {
            if action == .allow { actions.allow([target], for: .permanent) } else { actions.blockForApp([target]) }
            #expect(blocked("example.com") == (action == .deny))
            #expect(graph.store.rules.map(\.action) == [action])
        }
    }

    @Test("a verdict that another rule overrules says so in the strip instead of claiming it")
    func anOverruledVerdictIsSaid() throws {
        let group = try graph.store.repository.addGroup(name: "Mine", isBlocklist: false)
        var block = Rule(id: "group", action: .deny, priority: RulePriority.extraHigh, destination: Destination(.host, "api.example.com"))
        (block.process, block.groupID) = (IdentityPattern(path: "/bin/app"), group.id)
        try graph.store.repository.add(block, approved: true)
        let target = SiteTarget(host: "api.example.com", app: "/bin/app")
        actions.allow([target], for: .permanent)
        #expect(graph.history.said?.text == tr("Another rule still blocks %@.", "app"), "\(graph.history.said?.text ?? "nil")")
        #expect(graph.verdicts.lastError == nil, "it was said, and no alert follows later")
    }

    @Test(
        "a timed allow of another app, or of another site, leaves a block at its ordinary rank",
        arguments: [("/bin/other", nil), ("/bin/app", Destination(.domain, "example.net"))])
    func anUnrelatedTimedAllowLeavesTheRank(app: String, allowed: Destination?) throws {
        let repository = graph.store.repository
        var timed = Rule(id: TemporaryVerdicts.originPrefix + "t", action: .allow, priority: RulePriority.high, destination: allowed)
        timed.process = IdentityPattern(path: app)
        timed.lifetime = Lifetime(.untilDate, deadline: repository.now.addingTimeInterval(300))
        try repository.add(timed, approved: true)
        actions.blockForApp([SiteTarget(host: "api.example.com", app: "/bin/app")])
        #expect(repository.rules.individual.filter { $0.action == .deny }.map(\.priority) == [RulePriority.regular])
    }
}
