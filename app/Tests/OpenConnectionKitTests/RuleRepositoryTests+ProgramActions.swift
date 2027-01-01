import TrafficStats
import PolicyCore
@testable import OpenConnectionKit
import Foundation
import Testing
import PortsTestSupport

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
        _ = try store.repository.blockSite("api.example.com")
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
        _ = try store.repository.blockSite("api.example.com")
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

    @Test("a block from History holds against what allows the app at a higher rank", arguments: [RulePriority.high, RulePriority.extraHigh])
    func blockForProgramHoldsAgainstAHigherAllow(priority: Int) throws {
        let store = makeStore()
        let r = record()
        var domain = Rule(id: "domain", action: .allow, priority: priority, destination: Destination(.domain, "example.com"))
        domain.process = IdentityPattern(path: app)
        _ = try store.add(domain, approved: true)
        _ = try store.repository.blockForProgram(r)
        #expect(store.repository.status(of: r).kind == .blocked)
        #expect(store.repository.status(of: record(app, "www.example.com")).kind == .allowed, "the rest of the domain stays open")
    }

    @Test("an allow from History holds against a block of the whole app, and only for that server")
    func allowHoldsAgainstAWholeAppBlock() throws {
        let store = makeStore()
        let r = record()
        var whole = Rule(id: "whole", action: .deny, priority: RulePriority.extraHigh)
        whole.process = IdentityPattern(path: app)
        _ = try store.add(whole, approved: true)
        _ = try store.repository.allow(r, inProfile: nil)
        #expect(store.repository.status(of: r).kind == .allowed)
        #expect(store.repository.status(of: record(app, "www.example.org")).kind == .blocked)
    }

    @Test("History says so when a rule it may not touch still decides")
    func historySaysWhenARuleStillDecides() throws {
        let store = makeStore()
        var narrow = Rule(id: "port", action: .allow, priority: RulePriority.extraHigh, destination: Destination(.host, "api.example.com"))
        narrow.process = IdentityPattern(path: app)
        narrow.ports = [PortRange(443)]
        _ = try store.add(narrow, approved: true)
        #expect(throws: StoreError.invalid(tr("Another rule still allows %@.", AppName.ofProcess(app)))) {
            try store.repository.blockForProgram(record())
        }
        #expect(store.rules.contains { $0.action == .deny }, "what could be done was done")
        #expect(store.rule("port") != nil)
    }

    @Test("a rule that ends, or covers less, is not taken for the one History was asked to make", arguments: [Action.deny, .allow])
    func historyMakesItsOwnRuleBesideOneThatDoesLess(action: Action) throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        var timed = Rule(id: "timed", action: action, priority: RulePriority.high, destination: Destination(.host, "api.example.com"))
        timed.process = IdentityPattern(path: app)
        timed.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(300))
        var udp = timed
        (udp.id, udp.lifetime, udp.transport) = ("udp", nil, .udp)
        var incoming = udp
        (incoming.id, incoming.transport, incoming.direction) = ("incoming", nil, .incoming)
        var theirs = incoming
        (theirs.id, theirs.direction, theirs.userID) = ("theirs", nil, getuid() + 1)
        _ = try store.repository.add([timed, udp, incoming, theirs], approved: true)

        let made = action == .deny ? try store.repository.blockForProgram(record()) : try store.repository.allow(record(), inProfile: nil)

        #expect(!["timed", "udp", "incoming", "theirs"].contains(made.id))
        #expect(made.lifetime == nil && made.transport == nil && made.userID == nil && made.direction == .outgoing)
        clock.advance(by: 600)
        #expect(store.repository.status(of: record()).kind == (action == .deny ? .blocked : .allowed))
    }

    @Test("an action from History keeps what is about incoming connections or another account", arguments: [Action.deny, .allow])
    func historyKeepsRulesItWasNotAskedAbout(action: Action) throws {
        let store = makeStore()
        var incoming = Rule(
            id: "incoming", action: action == .deny ? .allow : .deny, priority: RulePriority.regular,
            destination: Destination(.ip, "198.51.100.7"))
        incoming.process = IdentityPattern(path: app)
        incoming.direction = .incoming
        var theirs = incoming
        (theirs.id, theirs.direction, theirs.userID) = ("theirs", nil, getuid() + 1)
        _ = try store.repository.add([incoming, theirs], approved: true)
        let r = record(app, "198.51.100.7")

        if action == .deny { _ = try store.repository.blockForProgram(r) } else { _ = try store.repository.allow(r, inProfile: nil) }

        #expect(store.rule("incoming") != nil)
        #expect(store.rule("theirs") != nil)
    }

    @Test("a list from a file that is called like the own one holds no site the person blocked")
    func aForeignListOfTheOwnNameIsNotTheOwnOne() throws {
        let repository = makeStore().repository
        _ = try repository.importBlocklist(Data("ads.example.com\n".utf8), name: RuleRepository.myBlocklistName)
        #expect(repository.myBlockedRules.isEmpty)
        #expect(repository.blockedSite(covering: "ads.example.com") == nil)
    }
}
