import TrafficStats
import PolicyCore
@testable import OpenConnectionKit
import Foundation
import Testing

extension RuleRepositoryTests {
    @Test("the status follows the active profile and existing rules")
    func statusFollowsTheActiveProfileAndExistingRules() throws {
        let (store, home, work) = try storeWithProfiles()
        let r = record()
        #expect(store.repository.status(of: r) == .unknown)
        // A rule of the person's own, not made by this list.
        var mine = Rule(id: "mine", action: .allow, destination: Destination(.domain, "example.com"))
        mine.process = IdentityPattern(path: app)
        mine.profileID = home.id
        _ = try store.add(mine)
        store.activeProfileID = home.id
        #expect(store.repository.status(of: r).kind == .allowed)
        #expect(store.repository.status(of: r).ruleID == "mine")
        store.activeProfileID = work.id
        #expect(store.repository.status(of: r).kind == .unknown)
        #expect(store.repository.status(of: r, inProfile: home.id).kind == .allowed, "an explicit profile wins over the active one")
    }

    @Test("the status names the list of an imported blocklist and treats Ask as undecided")
    func statusNamesTheListForAnImportedBlocklistAndTreatsAskAsUndecided() throws {
        let store = makeStore()
        _ = try store.importBlocklist(Data("tracker.example.net\n".utf8), name: "Ad servers")
        let hit = store.repository.status(of: record(app, "cdn.tracker.example.net"))
        #expect(hit.kind == .blocked)
        #expect(hit.blocklistName == "Ad servers")
        var ask = Rule(id: "ask", action: .ask, destination: Destination(.domain, "example.com"))
        ask.process = IdentityPattern(path: app)
        _ = try store.add(ask)
        #expect(store.repository.status(of: record()).kind == .unknown)
    }

    @Test("a list that came without a name shows no bare identifier")
    func aListThatCameWithoutANameShowsNoBareIdentifier() throws {
        let store = makeStore()
        let id = "95592ED5-C0A6-4363-9BC5-BA4D483A80A9"
        try store.replace(with: Policy(rules: [], groups: [RuleGroup(id: id, isBlocklist: true), RuleGroup(id: "ads", isBlocklist: true)]))
        #expect(store.groupName(id) == "Unnamed List")
        #expect(store.groupName("ads") == "ads", "an identifier somebody chose says something")
    }

    @Test("the statuses of many records come from one engine, keyed by record")
    func statusesEvaluateManyRecordsWithOneEngineAndKeyThemByRecord() throws {
        let store = makeStore()
        let a = record(app, "a.example.com")
        let b = record(app, "b.example.org")
        let c = record("/usr/bin/curl", "a.example.com")
        _ = try store.repository.blockForProgram(a)
        let all = store.repository.statuses(of: [a, b, c])
        #expect(all[a.key]?.kind == .blocked)
        #expect(all[b.key]?.kind == .unknown)
        #expect(all[c.key]?.kind == .unknown)
    }

    @Test("an address in one of the person's own local ranges counts as the local network, as it does for the filter")
    func ownLocalRangesCountAsLocal() throws {
        let store = makeStore()
        _ = try store.add(Rule(id: "lan", action: .deny, destination: Destination(.localNetwork)))
        let r = record(app, "203.0.113.9")
        #expect(store.repository.status(of: r).kind == .unknown)
        store.settings.monitor.additionalLocalRanges = ["203.0.113.0/24"]
        #expect(store.repository.status(of: r).kind == .blocked)
        #expect(store.repository.status(of: record(app, "198.51.100.9")).kind == .unknown, "an address outside them stays outside")
    }

    @Test("a silent-deny profile is not reported as a block when no rule decided")
    func silentDenyProfileIsNotReportedAsABlockWhenNoRuleDecided() throws {
        let store = makeStore()
        try store.addProfile(Profile(id: "lockdown", name: "Lockdown", mode: .silentDeny))
        #expect(store.repository.status(of: record(), inProfile: "lockdown").kind == .unknown)
    }
}
