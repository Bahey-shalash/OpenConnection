import XCTest
import TrafficStats
import PolicyCore
@testable import OpenConnectionKit

@MainActor final class DestinationActionsTests: XCTestCase {
    override func setUp() async throws { RegistrableDomain.use(PublicSuffixList.bundled) }
    override func tearDown() async throws { RegistrableDomain.use(nil) }
    private let app = "/Applications/App.app/Contents/MacOS/App"
    private func record(_ path: String? = nil, _ server: String = "api.example.com", ip: String = "203.0.113.4") -> DestinationRecord {
        let log = DestinationLog(fileURL: nil)
        let isIP = IPAddressSyntax.isValid(server)
        log.merge([
            MonitorConnection(
                id: UUID().uuidString, processPath: path ?? app, host: isIP ? nil : server, remoteAddress: isIP ? server : ip,
                firstSeen: Date(timeIntervalSince1970: 100))
        ])
        return log.records[0]
    }
    private func storeWithProfiles() throws -> (RuleStore, Profile, Profile) {
        let store = makeStore()
        let home = Profile(id: "home", name: "Home")
        let work = Profile(id: "work", name: "Work")
        try store.addProfile(home)
        try store.addProfile(work)
        return (store, home, work)
    }

    // MARK: block everywhere

    func testBlockEverywhereMakesMyBlocklistOnceAndAddsTheRegistrableDomain() throws {
        let store = makeStore()
        let rule = try store.repository.blockEverywhere(destination: "Telemetry.Tracker.Example.com")
        let list = try XCTUnwrap(store.blocklists.first)
        XCTAssertEqual(store.blocklists.count, 1)
        XCTAssertEqual(store.groupName(list.id), "My Blocklist")
        XCTAssertEqual(store.repository.groupMetadata[list.id]?.kind, .local)
        XCTAssertEqual(rule.action, .deny)
        XCTAssertEqual(rule.groupID, list.id)
        XCTAssertEqual(rule.destination?.kind, .domain)
        XCTAssertEqual(rule.destination?.value, "example.com")
        XCTAssertNil(rule.process)
        XCTAssertNil(rule.profileID)
        XCTAssertEqual(rule.priority ?? 0, 0)
        // Another subdomain of the same domain, and the same name again, add nothing.
        let again = try store.repository.blockEverywhere(destination: "other.example.com")
        _ = try store.repository.blockEverywhere(destination: "api.example.com")
        XCTAssertEqual(again.id, rule.id)
        XCTAssertEqual(store.rules(inGroup: list.id).count, 1)
        _ = try store.repository.blockEverywhere(destination: "ads.other.net")
        XCTAssertEqual(store.rules(inGroup: list.id).count, 2)
        XCTAssertEqual(store.blocklists.count, 1)
    }
    func testBlockEverywhereUsesTheAddressForAnIPAndTheHostWhenThereIsNoDomain() throws {
        let store = makeStore()
        let ip = try store.repository.blockEverywhere(destination: "198.51.100.9")
        XCTAssertEqual(ip.destination?.kind, .ip)
        XCTAssertEqual(ip.destination?.value, "198.51.100.9")
        let v6 = try store.repository.blockEverywhere(destination: "2001:db8::1")
        XCTAssertEqual(v6.destination?.kind, .ip)
        let single = try store.repository.blockEverywhere(destination: "printer")
        XCTAssertEqual(single.destination?.kind, .host)
        XCTAssertEqual(single.destination?.value, "printer")
        XCTAssertThrowsError(try store.repository.blockEverywhere(destination: "  "))
    }
    func testBlockEverywhereAppliesToEveryProgramAndEveryProfileUnlessAProfileSwitchesTheListOff() throws {
        let (store, home, work) = try storeWithProfiles()
        _ = try store.repository.blockEverywhere(destination: "api.example.com")
        let list = try XCTUnwrap(store.blocklists.first)
        let a = record(app)
        let b = record("/usr/bin/curl")
        for profile in [home.id, work.id, nil] as [String?] {
            XCTAssertEqual(store.repository.status(of: a, inProfile: profile).kind, .blocked)
            XCTAssertEqual(store.repository.status(of: b, inProfile: profile).kind, .blocked)
        }
        XCTAssertEqual(store.repository.status(of: a, inProfile: home.id).blocklistName, "My Blocklist")
        try store.repository.setGroup(list.id, disabled: true, inProfile: work.id)
        XCTAssertEqual(store.repository.status(of: a, inProfile: work.id).kind, .unknown)
        XCTAssertEqual(store.repository.status(of: a, inProfile: home.id).kind, .blocked)
    }
    func testBlockEverywhereSwitchesAnOffListBackOn() throws {
        let store = makeStore()
        _ = try store.repository.blockEverywhere(destination: "a.example.com")
        let list = try XCTUnwrap(store.blocklists.first)
        try store.repository.setGroupEnabled(false, groupID: list.id)
        _ = try store.repository.blockEverywhere(destination: "b.example.net")
        XCTAssertTrue(store.repository.groups.first { $0.id == list.id }?.enabled == true)
    }
    func testBlockEverywhereFailsWhenRuleEditingIsOffOrTheNameIsTakenByAnotherGroup() throws {
        let store = makeStore()
        store.editingLocked = true
        XCTAssertThrowsError(try store.repository.blockEverywhere(destination: "a.example.com")) { XCTAssertEqual($0 as? StoreError, .locked) }
        store.editingLocked = false
        _ = try store.addGroup(name: "My Blocklist")  // an ordinary group with that name
        XCTAssertThrowsError(try store.repository.blockEverywhere(destination: "a.example.com"))
        XCTAssertTrue(store.rules.isEmpty)
    }

    // MARK: block for one program

    func testBlockForProgramDeniesOnlyThatProgramAndServer() throws {
        let store = makeStore()
        let r = record()
        XCTAssertEqual(store.repository.status(of: r).kind, .unknown)
        let rule = try store.repository.blockForProgram(r)
        XCTAssertEqual(rule.action, .deny)
        XCTAssertEqual(rule.process?.path, app)
        XCTAssertEqual(rule.destination?.kind, .host)
        XCTAssertEqual(rule.destination?.value, "api.example.com")
        XCTAssertNil(rule.profileID)
        XCTAssertNil(rule.groupID)
        XCTAssertEqual(store.repository.status(of: r).kind, .blocked)
        XCTAssertEqual(store.repository.status(of: r).ruleID, rule.id)
        XCTAssertNil(store.repository.status(of: r).blocklistName)
        XCTAssertEqual(store.repository.status(of: record("/usr/bin/curl")).kind, .unknown, "another program is not affected")
        XCTAssertEqual(store.repository.status(of: record(app, "www.example.org")).kind, .unknown, "another server is not affected")
        XCTAssertEqual(try store.repository.blockForProgram(r).id, rule.id)
        XCTAssertEqual(store.rules.count, 1, "no duplicate")
    }
    func testBlockForProgramUsesAnIPRuleForAServerKnownOnlyByAddress() throws {
        let store = makeStore()
        let r = record(app, "198.51.100.7")
        let rule = try store.repository.blockForProgram(r)
        XCTAssertEqual(rule.destination?.kind, .ip)
        XCTAssertEqual(store.repository.status(of: r).kind, .blocked)
    }
    func testBlockForProgramTurnsARuleThatWasOffBackOn() throws {
        let store = makeStore()
        let r = record()
        let rule = try store.repository.blockForProgram(r)
        try store.repository.setEnabled(false, ruleIDs: [rule.id])
        XCTAssertEqual(store.repository.status(of: r).kind, .unknown)
        _ = try store.repository.blockForProgram(r)
        XCTAssertEqual(store.repository.status(of: r).kind, .blocked)
        XCTAssertEqual(store.rules.count, 1)
    }

    // MARK: allow

    func testAllowInAProfileOverridesABlocklistOnlyThere() throws {
        let (store, home, work) = try storeWithProfiles()
        _ = try store.repository.blockEverywhere(destination: "api.example.com")
        let r = record()
        let rule = try store.repository.allow(r, inProfile: work.id)
        XCTAssertEqual(rule.action, .allow)
        XCTAssertEqual(rule.profileID, work.id)
        XCTAssertGreaterThan(rule.priority ?? 0, 0, "a Regular allow rule would lose to the blocklist")
        XCTAssertEqual(rule.process?.path, app)
        XCTAssertEqual(rule.destination?.value, "api.example.com")
        XCTAssertEqual(store.repository.status(of: r, inProfile: work.id).kind, .allowed)
        XCTAssertEqual(store.repository.status(of: r, inProfile: home.id).kind, .blocked)
        XCTAssertEqual(store.repository.status(of: r, inProfile: nil).kind, .blocked)
        XCTAssertEqual(store.repository.status(of: record("/usr/bin/curl"), inProfile: work.id).kind, .blocked, "other programs stay blocked")
        XCTAssertEqual(try store.repository.allow(r, inProfile: work.id).id, rule.id)
        XCTAssertEqual(store.rules.filter { $0.action == .allow }.count, 1)
    }
    func testAllowInAllProfilesOverridesABlocklistEverywhereAndRemovesTheProgramBlock() throws {
        let (store, home, work) = try storeWithProfiles()
        _ = try store.repository.blockEverywhere(destination: "api.example.com")
        let r = record()
        let block = try store.repository.blockForProgram(r)
        let rule = try store.repository.allow(r, inProfile: nil)
        XCTAssertNil(rule.profileID)
        XCTAssertNil(store.rule(block.id), "the program block for the same pair is gone")
        for profile in [home.id, work.id, nil] as [String?] { XCTAssertEqual(store.repository.status(of: r, inProfile: profile).kind, .allowed) }
        XCTAssertEqual(store.repository.status(of: r).detail.hasPrefix(tr("Rule")), true)
    }
    func testBlockForProgramAfterAllowRemovesTheAllowSoTheBlockWins() throws {
        let (store, home, _) = try storeWithProfiles()
        let r = record()
        _ = try store.repository.allow(r, inProfile: home.id)
        _ = try store.repository.allow(r, inProfile: nil)
        XCTAssertEqual(store.rules.filter { $0.action == .allow }.count, 2)
        _ = try store.repository.blockForProgram(r)
        XCTAssertTrue(store.rules.filter { $0.action == .allow }.isEmpty)
        XCTAssertEqual(store.repository.status(of: r, inProfile: home.id).kind, .blocked)
    }
    func testAllowWithAnUnknownProfileOrLockedEditingFails() throws {
        let store = makeStore()
        XCTAssertThrowsError(try store.repository.allow(record(), inProfile: "nope")) { XCTAssertEqual($0 as? StoreError, .notFound) }
        store.editingLocked = true
        XCTAssertThrowsError(try store.repository.allow(record(), inProfile: nil)) { XCTAssertEqual($0 as? StoreError, .locked) }
        XCTAssertThrowsError(try store.repository.blockForProgram(record())) { XCTAssertEqual($0 as? StoreError, .locked) }
        XCTAssertTrue(store.rules.isEmpty)
    }

    // MARK: status

    func testStatusFollowsTheActiveProfileAndExistingRules() throws {
        let (store, home, work) = try storeWithProfiles()
        let r = record()
        XCTAssertEqual(store.repository.status(of: r), .unknown)
        // A rule of the person's own, not made by this list.
        var mine = Rule(id: "mine", action: .allow, destination: Destination(.domain, "example.com"))
        mine.process = IdentityPattern(path: app)
        mine.profileID = home.id
        _ = try store.add(mine)
        store.activeProfileID = home.id
        XCTAssertEqual(store.repository.status(of: r).kind, .allowed)
        XCTAssertEqual(store.repository.status(of: r).ruleID, "mine")
        store.activeProfileID = work.id
        XCTAssertEqual(store.repository.status(of: r).kind, .unknown)
        XCTAssertEqual(store.repository.status(of: r, inProfile: home.id).kind, .allowed, "an explicit profile wins over the active one")
    }
    func testStatusNamesTheListForAnImportedBlocklistAndTreatsAskAsUndecided() throws {
        let store = makeStore()
        _ = try store.importBlocklist(Data("tracker.example.net\n".utf8), name: "Ad servers")
        let hit = store.repository.status(of: record(app, "cdn.tracker.example.net"))
        XCTAssertEqual(hit.kind, .blocked)
        XCTAssertEqual(hit.blocklistName, "Ad servers")
        var ask = Rule(id: "ask", action: .ask, destination: Destination(.domain, "example.com"))
        ask.process = IdentityPattern(path: app)
        _ = try store.add(ask)
        XCTAssertEqual(store.repository.status(of: record()).kind, .unknown)
    }
    func testStatusesEvaluatesManyRecordsWithOneEngineAndKeysThemByRecord() throws {
        let store = makeStore()
        let a = record(app, "a.example.com")
        let b = record(app, "b.example.org")
        let c = record("/usr/bin/curl", "a.example.com")
        _ = try store.repository.blockForProgram(a)
        let all = store.repository.statuses(of: [a, b, c])
        XCTAssertEqual(all[a.key]?.kind, .blocked)
        XCTAssertEqual(all[b.key]?.kind, .unknown)
        XCTAssertEqual(all[c.key]?.kind, .unknown)
    }
    func testASilentDenyProfileIsNotReportedAsABlockWhenNoRuleDecided() throws {
        let store = makeStore()
        try store.addProfile(Profile(id: "lockdown", name: "Lockdown", mode: .silentDeny))
        XCTAssertEqual(store.repository.status(of: record(), inProfile: "lockdown").kind, .unknown)
    }
}

@MainActor final class DestinationFileActionTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("oc-destination-actions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }
    private func connection(_ id: String, _ host: String) -> MonitorConnection {
        MonitorConnection(
            id: id, processPath: "/Applications/App.app/Contents/MacOS/App", host: host, remoteAddress: "203.0.113.4",
            firstSeen: Date(timeIntervalSince1970: 100))
    }
    func testExportWritesACopyOfTheGivenRowsAndLeavesTheLogAlone() throws {
        let log = DestinationLog(fileURL: nil)
        log.merge([connection("a", "a.example.com"), connection("b", "b.example.com")])
        let copy = folder.appendingPathComponent("copy.csv")
        try log.export(Array(log.records.prefix(1)), to: copy)
        XCTAssertEqual(DestinationLog.parse(try String(contentsOf: copy, encoding: .utf8)).count, 1)
        let all = folder.appendingPathComponent("all.csv")
        try log.export(to: all)
        XCTAssertEqual(DestinationLog.parse(try String(contentsOf: all, encoding: .utf8)), log.records)
        XCTAssertEqual(log.records.count, 2)
        XCTAssertFalse(log.fileExists, "an in-memory log has no file")
        XCTAssertNil(log.fileURL)
    }
    func testClearAndSaveEmptiesTheFileOnDisk() throws {
        let url = folder.appendingPathComponent("destinations.csv")
        let log = DestinationLog(fileURL: url)
        log.merge([connection("a", "a.example.com")])
        log.saveIfNeeded()
        XCTAssertTrue(log.fileExists)
        XCTAssertEqual(DestinationLog.parse(try String(contentsOf: url, encoding: .utf8)).count, 1)
        log.clearAndSave()
        XCTAssertTrue(log.records.isEmpty)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), DestinationLog.header.joined(separator: ",") + "\n")
        XCTAssertTrue(log.displayPath.hasSuffix("destinations.csv"))
    }
}
