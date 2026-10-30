import XCTest

@testable import TrafficStats

/// The destination table as a query (history-store-design.md, section 5): pairs of program and server with their counters, filtered,
/// ordered and paged, for one user or for all of them.
final class DestinationQueryTests: XCTestCase {
    private let t0: Int64 = 1_800_000_000

    private func history() throws -> TrafficHistory {
        var configuration = HistoryConfiguration.allTime
        configuration.maxDestinations = 100
        var h = try TrafficHistory(configuration: configuration, salt: Array(repeating: 3, count: 16))
        func apply(_ event: TrafficEvent) { XCTAssertNil(h.apply(.event(event))) }
        // curl to a.example: two connections, allowed, 300 bytes in all, the second from another address.
        apply(
            .open(at: t0, connectionID: "c1", codeIdentity: "/usr/bin/curl", host: "a.example", remoteAddress: "203.0.113.1", ruleID: "r1", outcome: .allowed))
        apply(.data(at: t0 + 1, connectionID: "c1", bytesIn: 100, bytesOut: 50))
        apply(.open(at: t0 + 100, connectionID: "c2", codeIdentity: "/usr/bin/curl", host: "a.example", remoteAddress: "203.0.113.2", outcome: .allowed))
        apply(.data(at: t0 + 101, connectionID: "c2", bytesIn: 100, bytesOut: 50))
        // Safari to b.example: one denied connection, no bytes.
        apply(.open(at: t0 + 50, connectionID: "c3", codeIdentity: "/Applications/Safari.app", host: "B.Example", outcome: .denied))
        // Safari to a.example, 5,000 bytes: the most traffic.
        apply(.open(at: t0 + 10, connectionID: "c4", codeIdentity: "/Applications/Safari.app", host: "a.example", outcome: .allowed))
        apply(.data(at: t0 + 11, connectionID: "c4", bytesIn: 5_000, bytesOut: 0))
        // Another user's curl to a.example.
        apply(.open(at: t0 + 200, connectionID: "c5", codeIdentity: "/usr/bin/curl", host: "a.example", outcome: .allowed, userID: 7))
        return h
    }

    private func names(_ rows: [DestinationSummary]) -> [String] { rows.map { "\($0.codeIdentity) > \($0.host)" } }

    func testAPairCarriesItsCounterAndTheLastRuleAndAddress() throws {
        let rows = try history().destinations(scope: .user(0))
        let curl = try XCTUnwrap(rows.first { $0.codeIdentity == "/usr/bin/curl" })
        XCTAssertEqual(curl.host, "a.example")
        XCTAssertEqual(curl.firstSeen, t0)
        XCTAssertEqual(curl.lastSeen, t0 + 101)
        XCTAssertEqual(curl.connections, 2)
        XCTAssertEqual(curl.allowed, 2)
        XCTAssertEqual(curl.denied, 0)
        XCTAssertEqual(curl.bytesIn, 200)
        XCTAssertEqual(curl.bytesOut, 100)
        XCTAssertEqual(curl.remoteAddress, "203.0.113.2", "the latest connection's address")
        XCTAssertNil(curl.ruleID, "the latest connection matched no rule")
        XCTAssertEqual(curl.userID, 0)
    }

    func testTheOrdersAndTheirTies() throws {
        let h = try history()
        XCTAssertEqual(
            names(h.destinations(sort: .lastSeenDescending, scope: .user(0))),
            ["/usr/bin/curl > a.example", "/Applications/Safari.app > B.Example", "/Applications/Safari.app > a.example"])
        XCTAssertEqual(
            names(h.destinations(sort: .totalBytesDescending, scope: .user(0))),
            ["/Applications/Safari.app > a.example", "/usr/bin/curl > a.example", "/Applications/Safari.app > B.Example"])
        XCTAssertEqual(
            names(h.destinations(sort: .connectionsDescending, scope: .user(0))),
            ["/usr/bin/curl > a.example", "/Applications/Safari.app > B.Example", "/Applications/Safari.app > a.example"],
            "two connections first, then the tie by program and server name")
        XCTAssertEqual(
            names(h.destinations(sort: .firstSeenAscending, scope: .user(0))),
            ["/usr/bin/curl > a.example", "/Applications/Safari.app > a.example", "/Applications/Safari.app > B.Example"])
    }

    func testTheFilters() throws {
        let h = try history()
        var filter = DestinationFilter()
        filter.codeIdentity = "/Applications/Safari.app"
        XCTAssertEqual(h.destinations(matching: filter, scope: .user(0)).count, 2)
        filter = DestinationFilter()
        filter.hostContains = "b.EXAMPLE"
        XCTAssertEqual(names(h.destinations(matching: filter, scope: .user(0))), ["/Applications/Safari.app > B.Example"], "case does not matter")
        filter = DestinationFilter()
        filter.outcome = .denied
        XCTAssertEqual(names(h.destinations(matching: filter, scope: .user(0))), ["/Applications/Safari.app > B.Example"], "a pair with a denied connection")
        filter.outcome = .allowed
        XCTAssertEqual(h.destinations(matching: filter, scope: .user(0)).count, 2)
        filter = DestinationFilter()
        filter.seenSince = t0 + 100
        XCTAssertEqual(names(h.destinations(matching: filter, scope: .user(0))), ["/usr/bin/curl > a.example"], "last seen at or after the time")
    }

    func testPagingAndTheScopes() throws {
        let h = try history()
        XCTAssertEqual(h.destinations(limit: 2, scope: .user(0)).count, 2)
        XCTAssertEqual(names(h.destinations(limit: 5, offset: 2, scope: .user(0))), ["/Applications/Safari.app > a.example"])
        XCTAssertTrue(h.destinations(limit: 5, offset: 9, scope: .user(0)).isEmpty)
        XCTAssertTrue(h.destinations(limit: 0, scope: .user(0)).isEmpty)
        XCTAssertTrue(h.destinations(limit: 5, offset: -1, scope: .user(0)).isEmpty)
        XCTAssertTrue(h.destinations(scope: .user(99)).isEmpty, "a user with no partition")
        let all = h.destinations(scope: .all)
        XCTAssertEqual(all.count, 4, "the other user's pair is listed on its own, not merged")
        XCTAssertEqual(all.first?.userID, 7, "newest first across users")
        XCTAssertEqual(h.destinations(limit: 1, offset: 1, scope: .all).first?.userID, 0)
    }

    func testAHiddenConnectionLeavesItsPairsCounters() throws {
        var h = try history()
        XCTAssertEqual(h.hide(connectionIDs: ["c1"], userID: 0), 1)
        let curl = try XCTUnwrap(h.destinations(scope: .user(0)).first { $0.codeIdentity == "/usr/bin/curl" })
        XCTAssertEqual(curl.connections, 1)
        XCTAssertEqual(curl.bytesIn, 100)
        XCTAssertEqual(curl.bytesOut, 50)
        XCTAssertEqual(h.hide(connectionIDs: ["c2"], userID: 0), 1)
        XCTAssertNil(h.destinations(scope: .user(0)).first { $0.codeIdentity == "/usr/bin/curl" }, "the pair goes with its last connection")
    }

    func testAStoreWithoutADestinationTableHasNoRows() throws {
        var h = try TrafficHistory()
        XCTAssertNil(h.apply(.event(.open(at: t0, connectionID: "c", codeIdentity: "/a", host: "h.example", outcome: .allowed))))
        XCTAssertTrue(h.destinations(scope: .all).isEmpty)
    }
}
