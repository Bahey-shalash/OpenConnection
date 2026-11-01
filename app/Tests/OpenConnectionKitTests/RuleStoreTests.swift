import PortsTestSupport
import XCTest
import PolicyCore
@testable import OpenConnectionKit

@MainActor final class RuleStoreTests: XCTestCase {
    func testAddUpdateDeleteAndMetadata() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        let r = try store.add(domainRule(id: "a"))
        XCTAssertEqual(store.metadata(for: "a").createdAt, clock.now())
        XCTAssertTrue(store.metadata(for: "a").approved)
        clock.advance(by: 60)
        var changed = r
        changed.action = .deny
        try store.update(changed)
        XCTAssertEqual(store.rule("a")?.action, .deny)
        XCTAssertEqual(store.metadata(for: "a").modifiedAt, clock.now())
        try store.repository.setEnabled(false, ruleIDs: ["a"])
        XCTAssertEqual(store.rule("a")?.enabled, false)
        XCTAssertFalse(store.isActive(store.rule("a")!))
        try store.delete(ruleIDs: ["a"])
        XCTAssertTrue(store.rules.isEmpty)
        XCTAssertNil(store.repository.ruleMetadata["a"])
    }
    func testRejectsInvalidAndDuplicateRules() throws {
        let store = makeStore()
        try store.add(domainRule(id: "a"))
        XCTAssertThrowsError(try store.add(domainRule(id: "a")))
        var bad = domainRule()
        bad.destination = Destination(.domain, "bad domain")
        XCTAssertThrowsError(try store.add(bad))
        XCTAssertEqual(store.rules.count, 1)
    }
    func testLockedEditingBlocksMutationButNotReads() throws {
        let store = makeStore()
        try store.add(domainRule(id: "a"))
        store.settings.security.allowRuleEditing = false
        XCTAssertTrue(store.editingLocked)
        XCTAssertThrowsError(try store.add(domainRule())) { XCTAssertEqual($0 as? StoreError, .locked) }
        XCTAssertThrowsError(try store.delete(ruleIDs: ["a"]))
        XCTAssertThrowsError(try store.repository.setEnabled(false, ruleIDs: ["a"]))
        XCTAssertEqual(store.rules.count, 1)
        store.settings.security.allowRuleEditing = true
        XCTAssertNoThrow(try store.delete(ruleIDs: ["a"]))
    }
    func testMarkNewRulesUnapprovedAndApprove() throws {
        let store = makeStore()
        store.settings.advanced.markNewRulesUnapproved = true
        try store.add(domainRule(id: "a"))
        XCTAssertFalse(store.metadata(for: "a").approved)
        store.repository.approve(ruleIDs: ["a"])
        XCTAssertTrue(store.metadata(for: "a").approved)
    }
    func testActiveRespectsFilterGroupProfileAndExpiry() throws {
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
        var tr = domainRule(id: "c")
        tr.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(10))
        try store.add(tr)
        XCTAssertTrue(store.isActive(store.rule("a")!))
        XCTAssertFalse(store.isActive(store.rule("b")!))
        XCTAssertTrue(store.isActive(store.rule("c")!))
        try store.repository.setGroupEnabled(false, groupID: g.id)
        XCTAssertFalse(store.isActive(store.rule("a")!))
        store.activeProfileID = "p1"
        XCTAssertTrue(store.isActive(store.rule("b")!))
        clock.advance(by: 11)
        XCTAssertFalse(store.isActive(store.rule("c")!))
        XCTAssertEqual(try store.removeExpiredRules(), 1)
        XCTAssertNil(store.rule("c"))
        store.settings.general.filterEnabled = false
        XCTAssertFalse(store.isActive(store.rule("b")!))
    }
    func testBlocklistImportAndRefreshReplacesEntries() throws {
        let store = makeStore()
        let first = try store.importBlocklist(Data("a.example.com\nb.example.com\nbad line here\n".utf8), name: "List")
        XCTAssertEqual(first.imported, 2)
        XCTAssertEqual(first.rejectedLines, [3])
        XCTAssertEqual(store.blocklists.count, 1)
        XCTAssertEqual(store.rules(inGroup: first.group.id).count, 2)
        let second = try store.importBlocklist(Data("b.example.com\nc.example.com\n".utf8), name: "List", into: first.group.id)
        XCTAssertEqual(second.group.id, first.group.id)
        XCTAssertEqual(Set(store.rules(inGroup: first.group.id).compactMap { $0.destination?.value }), ["b.example.com", "c.example.com"])
        XCTAssertEqual(store.repository.ruleMetadata.count, 2)
    }
    func testBlocklistEntriesMarkedUnapprovedWhenConfigured() throws {
        let store = makeStore()
        store.settings.advanced.markNewBlocklistEntriesUnapproved = true
        let r = try store.importBlocklist(Data("a.example.com\n".utf8), name: "L")
        XCTAssertFalse(store.metadata(for: store.rules(inGroup: r.group.id)[0].id).approved)
    }
    func testGroupNamesAreUniqueAndDeleteKeepsRulesDisabled() throws {
        let store = makeStore()
        let g = try store.addGroup(name: "Mine")
        XCTAssertThrowsError(try store.addGroup(name: "mine"))
        XCTAssertThrowsError(try store.addGroup(name: "  "))
        var r = domainRule(id: "a")
        r.groupID = g.id
        try store.add(r)
        try store.repository.deleteGroup(g.id, deleteRules: false)
        XCTAssertNil(store.rule("a")?.groupID)
        XCTAssertEqual(store.rule("a")?.enabled, false)
        XCTAssertFalse(store.metadata(for: "a").approved)
    }
    func testImportRulesWithStrategies() throws {
        let store = makeStore()
        let g = try store.addGroup(name: "G")
        try store.repository.importRules([domainRule(.allow, "a.example.com", id: "x")], intoGroup: g.id, strategy: .retainExisting)
        try store.repository.importRules(
            [domainRule(.allow, "a.example.com", id: "y"), domainRule(.allow, "b.example.com", id: "z")], intoGroup: g.id, strategy: .retainExisting)
        XCTAssertEqual(store.rules(inGroup: g.id).count, 2)
        XCTAssertNotNil(store.rule("x"))
        try store.repository.importRules([domainRule(.allow, "c.example.com", id: "w")], intoGroup: g.id, strategy: .replaceGroup)
        XCTAssertEqual(store.rules(inGroup: g.id).map(\.id), ["w"])
    }
    func testExportRulesIsDecodable() throws {
        let store = makeStore()
        let g = try store.addGroup(name: "G")
        var r = domainRule(id: "a")
        r.groupID = g.id
        try store.add(r)
        let decoded = try JSONDecoder().decode([Rule].self, from: try store.repository.exportRules(inGroup: g.id))
        XCTAssertEqual(decoded.map(\.id), ["a"])
    }
    func testUsageTracking() throws {
        let store = makeStore()
        try store.add(domainRule(id: "a"))
        store.recordUse(ruleID: "a")
        store.recordUse(ruleID: "a")
        store.recordUse(ruleID: "missing")
        XCTAssertEqual(store.metadata(for: "a").useCount, 2)
        XCTAssertNotNil(store.metadata(for: "a").lastUsedAt)
        XCTAssertNil(store.repository.ruleMetadata["missing"])
    }
    func testPersistenceRoundTripOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oc-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let persistence = JSONFilePersistence(url: dir.appendingPathComponent("c.json"))
        let a = makeStore(persistence: persistence)
        var r = domainRule(.deny, "example.com", id: "a")
        r.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 1_900_000_000))
        try a.add(r)
        a.mode = .silentDeny
        a.settings.alert.timeoutSeconds = 12
        a.settings.dns.enabled = true
        let b = makeStore(persistence: persistence)
        XCTAssertEqual(b.rules.map(\.id), ["a"])
        XCTAssertEqual(b.mode, .silentDeny)
        XCTAssertEqual(b.settings.alert.timeoutSeconds, 12)
        XCTAssertTrue(b.settings.dns.enabled)
        XCTAssertEqual(b.rule("a")?.lifetime?.deadline, Date(timeIntervalSince1970: 1_900_000_000))
        let perms = try FileManager.default.attributesOfItem(atPath: persistence.url.path)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600)
    }
    func testBackupExportImport() throws {
        let a = makeStore()
        try a.add(domainRule(id: "a"))
        a.settings.alert.timeoutSeconds = 77
        let b = makeStore()
        try b.repository.importBackup(try a.exportBackup())
        XCTAssertEqual(b.rules.count, 1)
        XCTAssertEqual(b.settings.alert.timeoutSeconds, 77)
        XCTAssertThrowsError(try b.repository.importBackup(Data("{}".utf8)))
    }
    func testProfileDeleteOptions() throws {
        let store = makeStore()
        try store.addProfile(Profile(id: "p", name: "P"))
        var r = domainRule(id: "a")
        r.profileID = "p"
        try store.add(r)
        store.activeProfileID = "p"
        try store.repository.deleteProfile("p", deleteRules: false)
        XCTAssertNil(store.rule("a")?.profileID)
        XCTAssertNil(store.activeProfileID)
        XCTAssertTrue(store.profiles.isEmpty)
    }
}
