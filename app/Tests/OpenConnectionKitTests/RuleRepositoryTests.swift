import TrafficStats
import PolicyCore
import PolicyWire
@testable import OpenConnectionKit
import Foundation
import Testing

/// The repository's destination actions: blocking a destination everywhere or for one program, allowing it, and the status of a record.
@Suite(.publicSuffixList)
@MainActor struct RuleRepositoryTests {
    let app = "/Applications/App.app/Contents/MacOS/App"

    func record(_ path: String? = nil, _ server: String = "api.example.com", ip: String = "203.0.113.4") -> DestinationRecord {
        let log = DestinationLog(fileURL: nil)
        let isIP = IPAddressSyntax.isValid(server)
        log.merge([
            MonitorConnection(
                id: UUID().uuidString, processPath: path ?? app, host: isIP ? nil : server, remoteAddress: isIP ? server : ip,
                firstSeen: Date(timeIntervalSince1970: 100))
        ])
        return log.records[0]
    }

    func storeWithProfiles() throws -> (RuleStore, Profile, Profile) {
        let store = makeStore()
        let home = Profile(id: "home", name: "Home")
        let work = Profile(id: "work", name: "Work")
        try store.addProfile(home)
        try store.addProfile(work)
        return (store, home, work)
    }

    @Test("blocking everywhere makes My Blocklist once and adds the registrable domain")
    func blockEverywhereMakesMyBlocklistOnceAndAddsTheRegistrableDomain() throws {
        let store = makeStore()
        let rule = try store.repository.blockEverywhere(destination: "Telemetry.Tracker.Example.com")
        let list = try #require(store.blocklists.first)
        #expect(store.blocklists.count == 1)
        #expect(store.groupName(list.id) == "My Blocklist")
        #expect(store.repository.groupMetadata[list.id]?.kind == .local)
        #expect(rule.action == .deny)
        #expect(rule.groupID == list.id)
        #expect(rule.destination?.kind == .domain)
        #expect(rule.destination?.value == "example.com")
        #expect(rule.process == nil)
        #expect(rule.profileID == nil)
        #expect(rule.priority ?? 0 == 0)
        // Another subdomain of the same domain, and the same name again, add nothing.
        let again = try store.repository.blockEverywhere(destination: "other.example.com")
        _ = try store.repository.blockEverywhere(destination: "api.example.com")
        #expect(again.id == rule.id)
        #expect(store.rules(inGroup: list.id).count == 1)
        _ = try store.repository.blockEverywhere(destination: "ads.other.net")
        #expect(store.rules(inGroup: list.id).count == 2)
        #expect(store.blocklists.count == 1)
    }

    @Test("blocking a site blocks the site that was named, not its whole domain")
    func blockingASiteBlocksTheSiteThatWasNamed() throws {
        let store = makeStore()
        let site = try store.repository.blockSite(" Ads.Example.com").destination
        #expect(site?.kind == .domain && site?.value == "ads.example.com")
        let address = try store.repository.blockSite("198.51.100.9").destination
        #expect(address?.kind == .ip && address?.value == "198.51.100.9")
        let single = try store.repository.blockSite("printer").destination
        #expect(single?.kind == .host && single?.value == "printer")
        #expect(throws: (any Error).self) { try store.repository.blockSite(" ") }
    }

    @Test("blocking everywhere uses the address for an IP and the host when there is no domain")
    func blockEverywhereUsesTheAddressForAnIPAndTheHostWhenThereIsNoDomain() throws {
        let store = makeStore()
        let ip = try store.repository.blockEverywhere(destination: "198.51.100.9")
        #expect(ip.destination?.kind == .ip)
        #expect(ip.destination?.value == "198.51.100.9")
        let v6 = try store.repository.blockEverywhere(destination: "2001:db8::1")
        #expect(v6.destination?.kind == .ip)
        let single = try store.repository.blockEverywhere(destination: "printer")
        #expect(single.destination?.kind == .host)
        #expect(single.destination?.value == "printer")
        #expect(throws: (any Error).self) { try store.repository.blockEverywhere(destination: "  ") }
    }

    @Test("blocking everywhere applies to every program and profile unless a profile switches the list off")
    func blockEverywhereAppliesToEveryProgramAndProfileUnlessAProfileSwitchesTheListOff() throws {
        let (store, home, work) = try storeWithProfiles()
        _ = try store.repository.blockEverywhere(destination: "api.example.com")
        let list = try #require(store.blocklists.first)
        let a = record(app)
        let b = record("/usr/bin/curl")
        for profile in [home.id, work.id, nil] as [String?] {
            #expect(store.repository.status(of: a, inProfile: profile).kind == .blocked)
            #expect(store.repository.status(of: b, inProfile: profile).kind == .blocked)
        }
        #expect(store.repository.status(of: a, inProfile: home.id).blocklistName == "My Blocklist")
        try store.repository.setGroup(list.id, disabled: true, inProfile: work.id)
        #expect(store.repository.status(of: a, inProfile: work.id).kind == .unknown)
        #expect(store.repository.status(of: a, inProfile: home.id).kind == .blocked)
    }

    @Test("blocking everywhere switches an off list back on")
    func blockEverywhereSwitchesAnOffListBackOn() throws {
        let store = makeStore()
        _ = try store.repository.blockEverywhere(destination: "a.example.com")
        let list = try #require(store.blocklists.first)
        try store.repository.setGroupEnabled(false, groupID: list.id)
        _ = try store.repository.blockEverywhere(destination: "b.example.net")
        #expect(store.repository.groups.first { $0.id == list.id }?.enabled == true)
    }

    @Test("blocking everywhere fails when rule editing is off or the name is taken by another group")
    func blockEverywhereFailsWhenRuleEditingIsOffOrTheNameIsTaken() throws {
        let store = makeStore()
        store.editingLocked = true
        #expect(throws: StoreError.locked) { try store.repository.blockEverywhere(destination: "a.example.com") }
        store.editingLocked = false
        _ = try store.addGroup(name: "My Blocklist")  // an ordinary group with that name
        #expect(throws: (any Error).self) { try store.repository.blockEverywhere(destination: "a.example.com") }
        #expect(store.rules.isEmpty)
    }

    @Test("usage that the service sends again tells no view anything")
    func sameUsageTellsNoViewAnything() throws {
        let store = RuleStore(persistence: InMemoryPersistence())
        let repository = store.repository
        try repository.add(Rule(id: "a", action: .allow), approved: true)
        let usage = [RuleUsageEntry(ruleID: "a", lastMatch: 1_000, matchCount: 3), RuleUsageEntry(ruleID: "gone", lastMatch: 5, matchCount: 1)]
        repository.applyUsage(usage)
        #expect(repository.metadata(for: "a").useCount == 3)
        #expect(repository.ruleMetadata["gone"] == nil)
        let calls = Calls.ofChange { _ = repository.ruleMetadata }
        repository.applyUsage(usage)
        #expect(calls.count == 0)
        repository.applyUsage([RuleUsageEntry(ruleID: "a", lastMatch: 1_001, matchCount: 4)])
        #expect(calls.count == 1)
        #expect(repository.metadata(for: "a").useCount == 4)
    }
}
