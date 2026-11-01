import PolicyCore
import XCTest
@testable import OpenConnectionKit

/// The stages of the rules list after `RuleQuery`, moved out of the view (BUG-CFG-04: the list the user sees is the list that is tested).
final class RuleListQueryTests: XCTestCase {
    private let me: UInt32 = 501
    private func rule(
        _ id: String, action: Action = .allow, path: String? = nil, user: UInt32? = nil, direction: Direction? = nil, kind: DestinationKind? = nil
    )
        -> Rule
    {
        var r = Rule(id: id, action: action, destination: kind.map { Destination($0, "example.com") })
        r.process = path.map { IdentityPattern(path: $0) }
        r.userID = user
        r.direction = direction
        return r
    }
    private func row(_ r: Rule, useCount: Int = 0, modified: Date = Date(timeIntervalSince1970: 0), lastUsed: Date? = nil, approved: Bool = true) -> RuleRow {
        var meta = RuleMetadata(createdAt: Date(timeIntervalSince1970: 0))
        meta.modifiedAt = modified
        meta.useCount = useCount
        meta.lastUsedAt = lastUsed
        meta.approved = approved
        return RuleRow(rule: r, meta: meta, active: true, groupName: nil, profileName: nil, now: Date(timeIntervalSince1970: 0))
    }

    func testTheOwnerIsSystemForRootMeForThisUserAndAnyoneOtherwise() {
        XCTAssertEqual(RuleOwnerKind.of(rule("a"), currentUserID: me), .anyone)
        XCTAssertEqual(RuleOwnerKind.of(rule("a", user: 0), currentUserID: me), .system)
        XCTAssertEqual(RuleOwnerKind.of(rule("a", user: me), currentUserID: me), .me)
        XCTAssertEqual(RuleOwnerKind.of(rule("a", user: 502), currentUserID: me), .anyone)
    }
    func testTheProcessKindComesFromThePath() {
        XCTAssertNil(RuleProcessKind.of(rule("a")))
        for path in ["/System/Library/x", "/usr/bin/x", "/sbin/x", "/bin/x"] { XCTAssertEqual(RuleProcessKind.of(rule("a", path: path)), .macOS, path) }
        XCTAssertEqual(RuleProcessKind.of(rule("a", path: "/Applications/A.app/Contents/MacOS/A")), .application)
        XCTAssertEqual(RuleProcessKind.of(rule("a", path: "/opt/tool")), .background)
    }
    func testAnEmptyFilterMatchesEverythingAndIsNotActive() {
        let filter = RuleFilter()
        XCTAssertFalse(filter.isActive)
        XCTAssertTrue(filter.matches(rule("a", action: .deny, user: 0), currentUserID: me))
    }
    func testEachFilterRestrictsByItsOwnSet() {
        var filter = RuleFilter()
        filter.verdicts = [.deny]
        XCTAssertTrue(filter.isActive)
        XCTAssertFalse(filter.matches(rule("a", action: .allow), currentUserID: me))
        XCTAssertTrue(filter.matches(rule("a", action: .deny), currentUserID: me))

        filter = RuleFilter()
        filter.directions = [.incoming]
        XCTAssertFalse(filter.matches(rule("a", direction: .outgoing), currentUserID: me))
        XCTAssertTrue(filter.matches(rule("a", direction: .incoming), currentUserID: me))
        XCTAssertTrue(filter.matches(rule("a"), currentUserID: me), "a rule for both directions stays")

        filter = RuleFilter()
        filter.owners = [.me]
        XCTAssertTrue(filter.matches(rule("a", user: me), currentUserID: me))
        XCTAssertFalse(filter.matches(rule("a", user: 0), currentUserID: me))

        filter = RuleFilter()
        filter.processKinds = [.macOS]
        XCTAssertTrue(filter.matches(rule("a", path: "/usr/bin/x"), currentUserID: me))
        XCTAssertFalse(filter.matches(rule("a"), currentUserID: me), "a rule with no program has no kind")
    }
    func testTheAddressFilterAlsoKeepsRanges() {
        var filter = RuleFilter()
        filter.servers = [.ip]
        XCTAssertTrue(filter.matches(rule("a", kind: .cidr), currentUserID: me))
        XCTAssertTrue(filter.matches(rule("a", kind: .ip), currentUserID: me))
        XCTAssertFalse(filter.matches(rule("a", kind: .domain), currentUserID: me))
        XCTAssertFalse(filter.matches(rule("a"), currentUserID: me), "no destination counts as any")
        filter.servers = [.any]
        XCTAssertTrue(filter.matches(rule("a"), currentUserID: me))
    }
    func testBlocklistsStartByLastUseAndHaveNoFilterStage() {
        XCTAssertEqual(RuleListQuery(item: .blocklist("b")).sort, .lastUsed)
        XCTAssertEqual(RuleListQuery(item: .all).sort, .natural)
        var query = RuleListQuery(item: .all)
        query.filter.verdicts = [.deny]
        let rules = [rule("a", action: .allow), rule("b", action: .deny)]
        XCTAssertEqual(query.filtered(rules, item: .all, currentUserID: me).map(\.id), ["b"])
        XCTAssertEqual(query.filtered(rules, item: .blocklist("x"), currentUserID: me).map(\.id), ["a", "b"])
    }
    func testTheEntryFilterAppliesOnlyToBlocklists() {
        var disabled = rule("off")
        disabled.enabled = false
        let rows = [row(rule("used"), useCount: 2), row(disabled), row(rule("new"), approved: false)]
        var query = RuleListQuery(item: .blocklist("x"))
        query.sort = .natural
        query.entryFilter = .used
        XCTAssertEqual(query.arranged(rows, item: .blocklist("x")).map(\.id), ["used"])
        query.entryFilter = .disabled
        XCTAssertEqual(query.arranged(rows, item: .blocklist("x")).map(\.id), ["off"])
        query.entryFilter = .unapproved
        XCTAssertEqual(query.arranged(rows, item: .blocklist("x")).map(\.id), ["new"])
        XCTAssertEqual(query.arranged(rows, item: .all).count, 3)
        query.entryFilter = .all
        XCTAssertEqual(query.arranged(rows, item: .blocklist("x")).count, 3)
    }
    func testEachSortOrdersTheRows() {
        let early = Date(timeIntervalSince1970: 10)
        let late = Date(timeIntervalSince1970: 20)
        let a = row(rule("a", action: .deny), useCount: 1, modified: early, lastUsed: late)
        let b = row(rule("b", action: .allow), useCount: 5, modified: late)
        var query = RuleListQuery(item: .all)
        XCTAssertEqual(query.arranged([a, b], item: .all).map(\.id), ["a", "b"], "natural keeps the query's order")
        query.sort = .modified
        XCTAssertEqual(query.arranged([a, b], item: .all).map(\.id), ["b", "a"])
        query.sort = .lastUsed
        XCTAssertEqual(query.arranged([a, b], item: .all).map(\.id), ["a", "b"], "never used comes last")
        query.sort = .usage
        XCTAssertEqual(query.arranged([a, b], item: .all).map(\.id), ["b", "a"])
        query.sort = .action
        XCTAssertEqual(query.arranged([a, b], item: .all).map(\.id), ["b", "a"])
    }
    func testOnlyTheFirstRowOfAClusterShowsItsProcess() {
        let rows = [row(rule("a", path: "/bin/x")), row(rule("b", path: "/bin/x")), row(rule("c", path: "/bin/y"))]
        XCTAssertEqual(RuleEntry.entries(rows, sort: .natural, item: .all).map(\.showProcess), [true, false, true])
        XCTAssertEqual(RuleEntry.entries(rows, sort: .usage, item: .all).map(\.showProcess), [true, true, true], "another sort breaks the clusters")
        XCTAssertEqual(RuleEntry.entries(rows, sort: .natural, item: .recentlyUsed).map(\.showProcess), [true, true, true], "lists by date never cluster")
    }
    func testSortNamesFollowTheList() {
        XCTAssertEqual(RuleSort.natural.title(dateOrdered: true), tr("Date"))
        XCTAssertEqual(RuleSort.natural.title(dateOrdered: false), tr("Process Name"))
    }
    func testRowTextsComeFromTheRule() {
        var r = rule("a")
        r.priority = 2
        XCTAssertEqual(row(r, useCount: 3, approved: false).status, "Unapproved · Priority · Used 3×")
        XCTAssertEqual(row(rule("a", kind: .domain)).endpoint, "example.com")
        XCTAssertEqual(row(rule("a", kind: .domain)).endpointSymbol, "globe")
        XCTAssertEqual(row(rule("a", kind: .host)).endpointSymbol, "server.rack")
        XCTAssertEqual(row(rule("a", kind: .cidr)).endpointSymbol, "network")
        XCTAssertEqual(row(rule("a")).endpointSymbol, "asterisk")
    }
}
