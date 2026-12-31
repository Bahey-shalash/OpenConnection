import Foundation
import PolicyCore
import PortsTestSupport
import SharedTestSupport
import Testing
@testable import OpenConnectionKit

/// The rule store: rules, groups, profiles, blocklists and their metadata, held in memory and saved through the persistence.
@MainActor struct RuleStoreTests {
    /// Used by the extension files, which cannot declare stored properties.
    let scratch = ScratchFolder("rule-store")

    @Test("a rule is added, changed, disabled and deleted together with its metadata")
    func ruleIsAddedChangedDisabledAndDeletedTogetherWithItsMetadata() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        let r = try store.add(domainRule(id: "a"))
        #expect(store.metadata(for: "a").createdAt == clock.now())
        #expect(store.metadata(for: "a").approved)
        clock.advance(by: 60)
        var changed = r
        changed.action = .deny
        try store.update(changed)
        #expect(store.rule("a")?.action == .deny)
        #expect(store.metadata(for: "a").modifiedAt == clock.now())
        try store.repository.setEnabled(false, ruleIDs: ["a"])
        #expect(store.rule("a")?.enabled == false)
        #expect(!store.isActive(store.rule("a")!))
        try store.delete(ruleIDs: ["a"])
        #expect(store.rules.isEmpty)
        #expect(store.repository.ruleMetadata["a"] == nil)
    }

    @Test("an invalid or duplicate rule is refused")
    func invalidOrDuplicateRuleIsRefused() throws {
        let store = makeStore()
        try store.add(domainRule(id: "a"))
        #expect(throws: (any Error).self) { try store.add(domainRule(id: "a")) }
        var bad = domainRule()
        bad.destination = Destination(.domain, "bad domain")
        #expect(throws: (any Error).self) { try store.add(bad) }
        #expect(store.rules.count == 1)
    }

    @Test("locked editing blocks every change but not reading")
    func lockedEditingBlocksEveryChangeButNotReading() throws {
        let store = makeStore()
        try store.add(domainRule(id: "a"))
        store.settings.security.allowRuleEditing = false
        #expect(store.editingLocked)
        #expect(throws: StoreError.locked) { try store.add(domainRule()) }
        #expect(throws: (any Error).self) { try store.delete(ruleIDs: ["a"]) }
        #expect(throws: (any Error).self) { try store.repository.setEnabled(false, ruleIDs: ["a"]) }
        #expect(store.rules.count == 1)
        store.settings.security.allowRuleEditing = true
        #expect(throws: Never.self) { try store.delete(ruleIDs: ["a"]) }
    }

    @Test("a new rule starts unapproved when the setting says so and is approved on request")
    func newRuleStartsUnapprovedWhenTheSettingSaysSoAndIsApprovedOnRequest() throws {
        let store = makeStore()
        store.settings.advanced.markNewRulesUnapproved = true
        try store.add(domainRule(id: "a"))
        #expect(!store.metadata(for: "a").approved)
        store.repository.approve(ruleIDs: ["a"])
        #expect(store.metadata(for: "a").approved)
    }

    @Test("a rule is active by its filter switch, group, profile and expiry")
    func ruleIsActiveByItsFilterSwitchGroupProfileAndExpiry() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        let g = try store.addGroup(name: "G")
        let p = Profile(id: "p1", name: "Work")
        try store.addProfile(p)
        var r = domainRule(id: "a")
        r.groupID = g.id
        try store.add(r)
        var pr = domainRule(id: "b")
        pr.profileID = "p1"
        try store.add(pr)
        var timed = domainRule(id: "c")
        timed.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(10))
        try store.add(timed)
        #expect(store.isActive(store.rule("a")!))
        #expect(!store.isActive(store.rule("b")!))
        #expect(store.isActive(store.rule("c")!))
        try store.repository.setGroupEnabled(false, groupID: g.id)
        #expect(!store.isActive(store.rule("a")!))
        store.activeProfileID = "p1"
        #expect(store.isActive(store.rule("b")!))
        clock.advance(by: 11)
        #expect(!store.isActive(store.rule("c")!))
        #expect(try store.removeExpiredRules() == 1)
        #expect(store.rule("c") == nil)
        store.settings.general.filterEnabled = false
        #expect(!store.isActive(store.rule("b")!))
    }

    @Test("importing a blocklist again replaces its entries")
    func importingABlocklistAgainReplacesItsEntries() throws {
        let store = makeStore()
        let first = try store.importBlocklist(Data("a.example.com\nb.example.com\nbad line here\n".utf8), name: "List")
        #expect(first.imported == 2)
        #expect(first.rejectedLines == [3])
        #expect(store.blocklists.count == 1)
        #expect(store.rules(inGroup: first.group.id).count == 2)
        let second = try store.importBlocklist(Data("b.example.com\nc.example.com\n".utf8), name: "List", into: first.group.id)
        #expect(second.group.id == first.group.id)
        #expect(Set(store.rules(inGroup: first.group.id).compactMap { $0.destination?.value }) == ["b.example.com", "c.example.com"])
        #expect(store.repository.ruleMetadata.count == 2)
    }

    @Test("a file without a name neither empties a blocklist nor makes one")
    func aFileWithoutANameChangesNothing() throws {
        let store = makeStore()
        let list = try store.importBlocklist(Data("a.example.com\n".utf8), name: "List")
        for text in ["", "# nothing here\n", "<html><body>Not found</body></html>\n"] {
            #expect(throws: StoreError.self) { try store.importBlocklist(Data(text.utf8), name: "List", into: list.group.id) }
            #expect(throws: StoreError.self) { try store.importBlocklist(Data(text.utf8), name: "Other") }
        }
        #expect(store.blocklists.count == 1 && store.rules(inGroup: list.group.id).count == 1)
    }

    @Test("a download that arrives after its blocklist was removed does not bring it back")
    func aLateRefreshOfARemovedListChangesNothing() throws {
        let store = makeStore()
        let list = try store.importBlocklist(Data("a.example.com\n".utf8), name: "List")
        try store.repository.deleteGroup(list.group.id, deleteRules: true)
        #expect(throws: StoreError.notFound) { try store.importBlocklist(Data("a.example.com\n".utf8), name: "List", into: list.group.id) }
        #expect(store.blocklists.isEmpty && store.rules.isEmpty)
    }

    @Test("blocklist entries start unapproved when the setting says so")
    func blocklistEntriesStartUnapprovedWhenTheSettingSaysSo() throws {
        let store = makeStore()
        store.settings.advanced.markNewBlocklistEntriesUnapproved = true
        let r = try store.importBlocklist(Data("a.example.com\n".utf8), name: "L")
        #expect(!store.metadata(for: store.rules(inGroup: r.group.id)[0].id).approved)
    }

    @Test("group names are unique and deleting a group keeps its rules, disabled")
    func groupNamesAreUniqueAndDeletingAGroupKeepsItsRulesDisabled() throws {
        let store = makeStore()
        let g = try store.addGroup(name: "Mine")
        #expect(throws: (any Error).self) { try store.addGroup(name: "mine") }
        #expect(throws: (any Error).self) { try store.addGroup(name: "  ") }
        var r = domainRule(id: "a")
        r.groupID = g.id
        try store.add(r)
        try store.repository.deleteGroup(g.id, deleteRules: false)
        #expect(store.rule("a")?.groupID == nil)
        #expect(store.rule("a")?.enabled == false)
        #expect(!store.metadata(for: "a").approved)
    }

    @Test("imported rules keep the existing ones or replace the group, by strategy")
    func importedRulesKeepTheExistingOnesOrReplaceTheGroupByStrategy() throws {
        let store = makeStore()
        let g = try store.addGroup(name: "G")
        try store.repository.importRules([domainRule(.allow, "a.example.com", id: "x")], intoGroup: g.id, strategy: .retainExisting)
        try store.repository.importRules(
            [domainRule(.allow, "a.example.com", id: "y"), domainRule(.allow, "b.example.com", id: "z")], intoGroup: g.id, strategy: .retainExisting)
        #expect(store.rules(inGroup: g.id).count == 2)
        #expect(store.rule("x") != nil)
        try store.repository.importRules([domainRule(.allow, "c.example.com", id: "w")], intoGroup: g.id, strategy: .replaceGroup)
        #expect(store.rules(inGroup: g.id).map(\.id) == ["w"])
    }

    @Test("exported rules decode")
    func exportedRulesDecode() throws {
        let store = makeStore()
        let g = try store.addGroup(name: "G")
        var r = domainRule(id: "a")
        r.groupID = g.id
        try store.add(r)
        let decoded = try JSONDecoder().decode([Rule].self, from: try store.repository.exportRules(inGroup: g.id))
        #expect(decoded.map(\.id) == ["a"])
    }

    @Test("use is counted for known rules only")
    func useIsCountedForKnownRulesOnly() throws {
        let store = makeStore()
        try store.add(domainRule(id: "a"))
        store.recordUse(ruleID: "a")
        store.recordUse(ruleID: "a")
        store.recordUse(ruleID: "missing")
        #expect(store.metadata(for: "a").useCount == 2)
        #expect(store.metadata(for: "a").lastUsedAt != nil)
        #expect(store.repository.ruleMetadata["missing"] == nil)
    }

    /// Pins invariants.md D19: what a store saved to its file comes back from that file, which is owner-only.
    @Test("a store reads back from its file what it saved")
    func storeReadsBackFromItsFileWhatItSaved() throws {
        let dir = try scratch.directory()
        let persistence = JSONFilePersistence(url: dir.appendingPathComponent("c.json"))
        let a = makeStore(persistence: persistence)
        var r = domainRule(.deny, "example.com", id: "a")
        r.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 1_900_000_000))
        try a.add(r)
        a.mode = .silentDeny
        a.settings.alert.timeoutSeconds = 12
        a.settings.dns.enabled = true
        let b = makeStore(persistence: persistence)
        #expect(b.rules.map(\.id) == ["a"])
        #expect(b.mode == .silentDeny)
        #expect(b.settings.alert.timeoutSeconds == 12)
        #expect(b.settings.dns.enabled)
        #expect(b.rule("a")?.lifetime?.deadline == Date(timeIntervalSince1970: 1_900_000_000))
        let perms = try FileManager.default.attributesOfItem(atPath: persistence.url.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
    }

    /// Pins invariants.md D21 and M29: a backup carries the rules and settings, and a file that is not a backup is refused.
    @Test("a backup exports and imports")
    func backupExportsAndImports() throws {
        let a = makeStore()
        try a.add(domainRule(id: "a"))
        a.settings.alert.timeoutSeconds = 77
        let b = makeStore()
        try b.repository.importBackup(try a.exportBackup())
        #expect(b.rules.count == 1)
        #expect(b.settings.alert.timeoutSeconds == 77)
        #expect(throws: (any Error).self) { try b.repository.importBackup(Data("{}".utf8)) }
    }

    @Test("deleting a profile without its rules clears their profile and the active one")
    func deletingAProfileWithoutItsRulesClearsTheirProfileAndTheActiveOne() throws {
        let store = makeStore()
        try store.addProfile(Profile(id: "p", name: "P"))
        var r = domainRule(id: "a")
        r.profileID = "p"
        try store.add(r)
        store.activeProfileID = "p"
        try store.repository.deleteProfile("p", deleteRules: false)
        #expect(store.rule("a")?.profileID == nil)
        #expect(store.activeProfileID == nil)
        #expect(store.profiles.isEmpty)
    }

    @Test("a rule imported for a profile this Mac does not have arrives switched off, and later changes still work")
    func importOfRuleForUnknownProfile() throws {
        let store = makeStore()
        let group = try store.addGroup(name: "Mine")
        var rule = domainRule(.allow, "example.com", id: "a")
        rule.profileID = "elsewhere"
        try store.repository.importRules([rule], intoGroup: group.id, strategy: .retainExisting)
        #expect(store.rule("a")?.profileID == nil)
        #expect(store.rule("a")?.enabled == false, "for every profile it would allow more than it was made for")
        #expect(!store.metadata(for: "a").approved)
        try store.add(domainRule(.deny, "other.example", id: "b"))
        #expect(store.rules.map(\.id) == ["a", "b"])
    }

    @Test("a rule of a missing profile never takes the place of the same rule for every profile")
    func strayRuleNeverTakesTheWayOfAGlobalOne() throws {
        var stray = domainRule(.deny, "x.com", id: "stray")
        stray.profileID = "elsewhere"
        let same = domainRule(.deny, "x.com", id: "same")
        for strategy in [RuleImportStrategy.retainExisting, .preferImported, .replaceGroup] {
            for file in [[stray], [stray, same], [same, stray]] {
                let store = makeStore()
                let group = try store.addGroup(name: "Mine")
                var kept = domainRule(.deny, "x.com", id: "kept")
                kept.groupID = group.id
                try store.add(kept)
                try store.repository.importRules(file, intoGroup: group.id, strategy: strategy)
                // Replacing with a file that only has the stray rule replaces: its rule cannot hold here.
                let replacedByTheStray = strategy == .replaceGroup && file.count == 1
                let holding = store.rules.filter { $0.enabled != false && $0.profileID == nil }
                #expect(holding.count == (replacedByTheStray ? 0 : 1), "\(strategy) \(file.map(\.id))")
            }
        }
    }

    @Test("deciding about an app or a site leaves the rules that only notify or hide as they are")
    func rulesThatOnlyPresentSurviveDecisions() throws {
        let store = makeStore()
        let path = "/usr/local/bin/tool"
        var notify = Rule(id: "notify", action: .allow)
        var hide = Rule(id: "hide", action: .allow, priority: RuleRepository.destinationAllowPriority, destination: Destination(.host, "example.com"))
        (notify.process, hide.process) = (IdentityPattern(path: path), IdentityPattern(path: path))
        (notify.presentation, hide.presentation) = (.notify, .hideFromMonitor)
        try store.add([notify, hide])
        let record = DestinationsScreenFakes.record("example.com", path: path)
        var filter = RuleFilter()
        filter.verdicts = [.allow]
        #expect(!filter.matches(notify, currentUserID: 501), "it allows nothing")
        try store.repository.allow(record, inProfile: nil)
        #expect(store.rules.contains { $0.presentation == nil && $0.action == .allow && $0.destination != nil }, "the site is allowed by a rule")
        try store.repository.blockForProgram(record)
        try store.repository.setAccess(.allow, for: AppSubject(path: path), pathOnly: true)
        try store.repository.setAccess(.block, for: AppSubject(path: path), pathOnly: true)
        #expect(store.rule("notify") != nil)
        #expect(store.rule("hide") != nil)
        #expect(!AppStanding.coversWholeApp(notify))
    }

    @Test("exported rules can be imported into another group, and the rules they are copies of stay as they are")
    func exportedRulesGoIntoAnotherGroup() throws {
        let store = makeStore()
        let work = try store.addGroup(name: "Work")
        var rule = domainRule(.deny, "one.example", id: "one")
        rule.groupID = work.id
        try store.add(rule)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file = try decoder.decode([Rule].self, from: store.repository.exportRules(inGroup: work.id))
        let copy = try store.addGroup(name: "Copy")
        for _ in 1...2 { try store.repository.importRules(file, intoGroup: copy.id, strategy: .retainExisting) }
        #expect(store.rules(inGroup: copy.id).map(\.destination) == [rule.destination], "once, however often the file is read")
        #expect(store.rules(inGroup: work.id).map(\.id) == ["one"])
        try store.repository.importRules(file, intoGroup: work.id, strategy: .preferImported)
        #expect(store.rules(inGroup: work.id).map(\.id) == ["one"], "in its own group a rule keeps its identifier")
        try store.repository.deleteGroup(work.id, deleteRules: false)
        let again = try store.addGroup(name: "Work")
        try store.repository.importRules(file, intoGroup: again.id, strategy: .preferImported)
        #expect(store.rules(inGroup: again.id).map(\.enabled) == [rule.enabled])
        #expect(store.rule("one")?.enabled == false, "the rule kept from the deleted group stays off")
        #expect(throws: (any Error).self, "a file that names one rule twice is still refused") {
            let twice = domainRule(.deny, "two.example", id: "two")
            try store.repository.importRules([twice, twice], intoGroup: again.id, strategy: .retainExisting)
        }
    }
}
