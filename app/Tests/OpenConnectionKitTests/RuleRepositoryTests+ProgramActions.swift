import TrafficStats
import PolicyCore
@testable import OpenConnectionKit
import Foundation
import Testing

extension RuleRepositoryTests {
    @Test("blocking for a program denies only that program and server")
    func blockForProgramDeniesOnlyThatProgramAndServer() throws {
        let store = makeStore()
        let r = record()
        #expect(store.repository.status(of: r).kind == .unknown)
        let rule = try store.repository.blockForProgram(r)
        #expect(rule.action == .deny)
        #expect(rule.process?.path == app)
        #expect(rule.destination?.kind == .host)
        #expect(rule.destination?.value == "api.example.com")
        #expect(rule.profileID == nil)
        #expect(rule.groupID == nil)
        #expect(store.repository.status(of: r).kind == .blocked)
        #expect(store.repository.status(of: r).ruleID == rule.id)
        #expect(store.repository.status(of: r).blocklistName == nil)
        #expect(store.repository.status(of: record("/usr/bin/curl")).kind == .unknown, "another program is not affected")
        #expect(store.repository.status(of: record(app, "www.example.org")).kind == .unknown, "another server is not affected")
        #expect(try store.repository.blockForProgram(r).id == rule.id)
        #expect(store.rules.count == 1, "no duplicate")
    }

    @Test("blocking for a program uses an IP rule for a server known only by address")
    func blockForProgramUsesAnIPRuleForAServerKnownOnlyByAddress() throws {
        let store = makeStore()
        let r = record(app, "198.51.100.7")
        let rule = try store.repository.blockForProgram(r)
        #expect(rule.destination?.kind == .ip)
        #expect(store.repository.status(of: r).kind == .blocked)
    }

    @Test("blocking for a program turns a rule that was off back on")
    func blockForProgramTurnsARuleThatWasOffBackOn() throws {
        let store = makeStore()
        let r = record()
        let rule = try store.repository.blockForProgram(r)
        try store.repository.setEnabled(false, ruleIDs: [rule.id])
        #expect(store.repository.status(of: r).kind == .unknown)
        _ = try store.repository.blockForProgram(r)
        #expect(store.repository.status(of: r).kind == .blocked)
        #expect(store.rules.count == 1)
    }

    @Test("allowing in a profile overrides a blocklist only there")
    func allowInAProfileOverridesABlocklistOnlyThere() throws {
        let (store, home, work) = try storeWithProfiles()
        _ = try store.repository.blockEverywhere(destination: "api.example.com")
        let r = record()
        let rule = try store.repository.allow(r, inProfile: work.id)
        #expect(rule.action == .allow)
        #expect(rule.profileID == work.id)
        #expect(rule.priority ?? 0 > 0, "a Regular allow rule would lose to the blocklist")
        #expect(rule.process?.path == app)
        #expect(rule.destination?.value == "api.example.com")
        #expect(store.repository.status(of: r, inProfile: work.id).kind == .allowed)
        #expect(store.repository.status(of: r, inProfile: home.id).kind == .blocked)
        #expect(store.repository.status(of: r, inProfile: nil).kind == .blocked)
        #expect(store.repository.status(of: record("/usr/bin/curl"), inProfile: work.id).kind == .blocked, "other programs stay blocked")
        #expect(try store.repository.allow(r, inProfile: work.id).id == rule.id)
        #expect(store.rules.filter { $0.action == .allow }.count == 1)
    }

    @Test("allowing in all profiles overrides a blocklist everywhere and removes the program block")
    func allowInAllProfilesOverridesABlocklistEverywhereAndRemovesTheProgramBlock() throws {
        let (store, home, work) = try storeWithProfiles()
        _ = try store.repository.blockEverywhere(destination: "api.example.com")
        let r = record()
        let block = try store.repository.blockForProgram(r)
        let rule = try store.repository.allow(r, inProfile: nil)
        #expect(rule.profileID == nil)
        #expect(store.rule(block.id) == nil, "the program block for the same pair is gone")
        for profile in [home.id, work.id, nil] as [String?] { #expect(store.repository.status(of: r, inProfile: profile).kind == .allowed) }
        #expect(store.repository.status(of: r).detail.hasPrefix(tr("Rule")) == true)
    }

    @Test("blocking for a program after an allow removes the allow, so the block wins")
    func blockForProgramAfterAllowRemovesTheAllowSoTheBlockWins() throws {
        let (store, home, _) = try storeWithProfiles()
        let r = record()
        _ = try store.repository.allow(r, inProfile: home.id)
        _ = try store.repository.allow(r, inProfile: nil)
        #expect(store.rules.filter { $0.action == .allow }.count == 2)
        _ = try store.repository.blockForProgram(r)
        #expect(store.rules.filter { $0.action == .allow }.isEmpty)
        #expect(store.repository.status(of: r, inProfile: home.id).kind == .blocked)
    }

    @Test("allowing fails with an unknown profile or locked editing")
    func allowWithAnUnknownProfileOrLockedEditingFails() throws {
        let store = makeStore()
        #expect(throws: StoreError.notFound) { try store.repository.allow(record(), inProfile: "nope") }
        store.editingLocked = true
        #expect(throws: StoreError.locked) { try store.repository.allow(record(), inProfile: nil) }
        #expect(throws: StoreError.locked) { try store.repository.blockForProgram(record()) }
        #expect(store.rules.isEmpty)
    }
}
