import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// Sites that get through although a blocklist names them. An exception takes the lists' word away and grants nothing.
@MainActor struct AllowedSitesTests {
    private let clock = ManualClock()
    private let app = ProcessIdentity(path: "/bin/app")
    private func repository(lists: Int = 2) throws -> RuleRepository {
        let repository = AppGraph.testing(notifier: RecordingNotifier(), clock: clock).store.repository
        for i in 0..<lists { try repository.importBlocklist(Data("ads.example.com\n".utf8), name: "List \(i)") }
        return repository
    }
    private func action(_ host: String, _ repository: RuleRepository) throws -> Action {
        var engine = try PolicyEngine(policy: repository.configuration.policy(forProfile: repository.activeProfileID))
        return engine.evaluate(
            Flow(
                id: "f", process: app, userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1", remotePort: 443,
                verifiedHostnames: [host], profileID: repository.activeProfileID, timestamp: repository.now)
        ).action
    }

    @Test("an allowed site leaves every list and falls back to the choice for new connections")
    func allowedSiteLeavesEveryList() throws {
        let repository = try repository()
        repository.mode = .interactive
        #expect(try action("ads.example.com", repository) == .deny)
        try repository.allowSite("https://ads.example.com/banner?x=1")
        #expect(try action("ads.example.com", repository) == .ask, "no permission comes with the exception")
        #expect(try action("sub.ads.example.com", repository) == .deny, "only the name itself")
        let site = try #require(repository.allowedSites.first)
        #expect(repository.allowedSites.count == 1, "one row for both lists")
        #expect(site.lists.count == 2)
        try repository.removeAllowedSite(site)
        #expect(repository.allowedSites.isEmpty)
        #expect(try action("ads.example.com", repository) == .deny)
    }

    @Test("a list the exception was not made for still blocks the site, and so does a rule")
    func otherListsAndRulesStillBlock() throws {
        let repository = try repository()
        let first = try #require(repository.blocklists.first?.id)
        try repository.allowSite("ads.example.com", lists: [first])
        #expect(try action("ads.example.com", repository) == .deny)
        try repository.allowSite("ads.example.com")
        repository.mode = .silentAllow
        #expect(try action("ads.example.com", repository) == .allow)
        try repository.add(Rule(id: "mine", action: .deny, destination: Destination(.host, "ads.example.com")))
        #expect(try action("ads.example.com", repository) == .deny)
    }

    @Test("an exception ends by itself, and a new answer for the site replaces the old one")
    func exceptionEndsAndIsReplaced() throws {
        let repository = try repository(lists: 1)
        try repository.allowSite("ads.example.com", until: clock.now().addingTimeInterval(60))
        #expect(repository.allowedSites.first?.expiresAt != nil)
        clock.advance(by: 60)
        #expect(repository.allowedSites.isEmpty)
        #expect(try action("ads.example.com", repository) == .deny)
        try repository.allowSite("ads.example.com", until: clock.now().addingTimeInterval(60))
        try repository.allowSite("ads.example.com", includesSubdomains: true)
        #expect(repository.blocklists.first?.exceptions?.count == 1, "the ended one and the replaced one are gone")
        #expect(repository.allowedSites.first?.expiresAt == nil)
        #expect(repository.allowedSites.first?.includesSubdomains == true)
    }

    @Test("what is no site or lies in the past is refused and changes nothing", arguments: ["", "com", "203.0.113.4", "two words.com"])
    func nonsenseIsRefused(text: String) throws {
        let repository = try repository(lists: 1)
        #expect(throws: StoreError.self) { try repository.allowSite(text) }
        #expect(throws: StoreError.self) { try repository.allowSite("ads.example.com", until: repository.now) }
        #expect(repository.allowedSites.isEmpty)
    }

    @Test("blocking a site again takes back the exception made for it")
    func blockingAgainTakesTheExceptionBack() throws {
        let repository = try repository(lists: 0)
        try repository.blockSite("ads.example.com")
        try repository.allowSite("ads.example.com")
        #expect(try action("ads.example.com", repository) != .deny)
        try repository.blockSite("ads.example.com")
        #expect(try action("ads.example.com", repository) == .deny)
    }

    @Test("Allow on a blocked connection makes an exception when a list blocked it and a rule for the app otherwise")
    func allowOnABlockedConnection() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        let repository = graph.store.repository
        let list = try repository.importBlocklist(Data("ads.example.com\n".utf8), name: "List").group
        let entry = try #require(repository.rules(inGroup: list.id).first)
        func blocked(by rule: String?) -> MonitorConnection {
            MonitorConnection(
                id: "c", processPath: app.path, host: "ads.example.com", remoteAddress: "192.0.2.1", outcome: .denied, ruleID: rule, firstSeen: clock.now())
        }
        let rules = repository.rules.count
        #expect(graph.verdicts.allowBlocked(blocked(by: entry.id), duration: .fiveMinutes))
        #expect(repository.allowedSites.first?.expiresAt == clock.now().addingTimeInterval(TemporaryVerdicts.duration))
        #expect(repository.rules.count == rules, "no rule for every app")
        #expect(graph.verdicts.allowBlocked(blocked(by: nil), duration: .permanent))
        let made = try #require(repository.rules.first { $0.action == .allow })
        #expect(made.process?.path == app.path)
        #expect(made.destination?.kind == .host)
        #expect(made.destination?.value == "ads.example.com")
    }

    @Test(
        "a site under Sites You Blocked says so when it gets through all the same",
        arguments: [("ads.example.com", false, true), ("example.com", true, true), ("example.com", false, false), ("other.example", true, false)])
    func aBlockedSiteSaysThatItGetsThrough(allowed: String, subdomains: Bool, getsThrough: Bool) throws {
        let repository = try repository(lists: 0)
        repository.mode = .silentAllow
        try repository.commit(repository.policy, profiles: [Profile(id: "home", name: "Home", mode: .silentAllow)])
        let entry = try repository.blockSite("ads.example.com")
        func reason() -> String? { SiteRows.whyNotBlocked(entry, in: repository) }
        #expect(reason() == nil)
        try repository.allowSite(allowed, includesSubdomains: subdomains, profiles: ["home"])
        #expect(try reason() == nil && action("ads.example.com", repository) == .deny, "that profile is not on")
        repository.activeProfileID = "home"
        #expect(reason() == (getsThrough ? tr("Gets through, because “%@” is under Allowed Anyway", allowed) : nil))
        #expect(try action("ads.example.com", repository) == (getsThrough ? .allow : .deny))
        repository.activeProfileID = nil
        try repository.allowSite(allowed, includesSubdomains: subdomains, until: clock.now().addingTimeInterval(60))
        #expect((reason() != nil) == getsThrough)
        clock.advance(by: 61)
        #expect(try reason() == nil && action("ads.example.com", repository) == .deny, "the time is over")
    }

    @Test("deleting a profile ends what was allowed in it alone, and keeps the rest of an exception")
    func deletingAProfileEndsItsAllowedSites() throws {
        let repository = try repository(lists: 1)
        try repository.commit(repository.policy, profiles: [Profile(id: "home", name: "Home"), Profile(id: "work", name: "Work")])
        try repository.allowSite("one.ads.example.com", profiles: ["home"])
        try repository.allowSite("both.ads.example.com", profiles: ["home", "work"])
        try repository.deleteProfile("home", deleteRules: false)
        #expect(repository.allowedSites.map(\.name) == ["both.ads.example.com"])
        #expect(repository.allowedSites.first?.profiles == ["work"])
    }

    @Test("deleting a profile drops its unfinished DNS server, which would stop every later DNS change, and keeps a finished one")
    func deletingAProfileDropsItsUnfinishedDNSServer() throws {
        let repository = try repository(lists: 1)
        try repository.commit(repository.policy, profiles: [Profile(id: "home", name: "Home"), Profile(id: "work", name: "Work")])
        repository.settings.dns.setMode(.ownResolver, forProfile: "home")
        repository.settings.dns.setMode(.ownResolver, forProfile: "work")
        repository.settings.dns.profileResolvers["home"]?.primary = DNSResolverChoice(dnsProtocol: .https)
        try repository.deleteProfile("home", deleteRules: false)
        try repository.deleteProfile("work", deleteRules: false)
        #expect(repository.settings.dns.profileResolvers["home"] == nil)
        #expect(repository.settings.dns.profileResolvers["work"] != nil)
    }
}
