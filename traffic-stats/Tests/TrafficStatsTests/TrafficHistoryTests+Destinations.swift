import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// The destination table and its query (history-store-design.md, sections 2 and 5): pairs of program and server with their counters,
/// filtered, ordered and paged, for one user or for all of them.
extension TrafficHistoryTests {
    private var t0: Int64 { 1_800_000_000 }

    private var day: Int64 { 86_400 }

    private func history() throws -> TrafficHistory {
        var configuration = HistoryConfiguration.allTime
        configuration.maxDestinations = 100
        var h = try TrafficHistory(configuration: configuration, salt: Array(repeating: 3, count: 16))
        func apply(_ event: TrafficEvent) { #expect(h.apply(.event(event)) == nil) }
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

    @Test("destination table keeps pairs for good and drops the least recent tenth")
    func destinationTableKeepsPairsForGoodAndDropsTheLeastRecentTenth() throws {
        var configuration = HistoryConfiguration.allTime
        configuration.maxDestinations = 10
        var h = try TrafficHistory(configuration: configuration)
        for i in 0..<10 {
            #expect(
                h.apply(
                    .event(
                        .open(
                            at: t0 + Int64(i), connectionID: "c\(i)", codeIdentity: "/p", host: "h\(i).example", remoteAddress: "192.0.2.\(i)",
                            ruleID: "r", outcome: .allowed))) == nil)
        }
        #expect(h.apply(.event(.data(at: t0 + 20, connectionID: "c0", bytesIn: 5, bytesOut: 1))) == nil)
        // Long after the rows are gone, the pairs stay.
        h.apply(.advance(to: t0 + 30 * day))
        #expect(h.connectionCount == 0)
        #expect(h.destinationCount == 10)
        let p = h.partitions[0]!
        let c0 = p.destinations.entries[DestinationTable.Key(process: p.lookup(.process, "/p")!, host: p.lookup(.host, "h0.example")!)]
        #expect(c0?.counters == Counters(bytesIn: 5, bytesOut: 1, connections: 1, allowed: 1))
        #expect(c0?.lastSeen == t0 + 20)
        #expect(c0?.address == "192.0.2.0")
        // A new pair at the cap drops the least recently seen one: c1 (c0 was seen last at +20).
        #expect(h.apply(.event(.open(at: t0 + 30 * day, connectionID: "n", codeIdentity: "/p", host: "new.example", outcome: .allowed))) == nil)
        #expect(h.destinationCount == 10)
        #expect(h.evictedDestinations == 1)
        let after = h.partitions[0]!
        #expect(after.destinations.entries[DestinationTable.Key(process: after.lookup(.process, "/p")!, host: after.lookup(.host, "h1.example")!)] == nil)
        // Without a table (today's configuration) nothing is kept.
        var plain = try TrafficHistory()
        #expect(plain.apply(.event(.open(at: t0, connectionID: "c", codeIdentity: "/p", host: "h.example", outcome: .allowed))) == nil)
        #expect(plain.destinationCount == 0)
    }

    @Test("a destination was last seen when its connection was")
    func aDestinationWasLastSeenWhenItsConnectionWas() throws {
        var h = try TrafficHistory(configuration: .allTime)
        func check(_ at: Int64, _ what: Comment) {
            #expect(h.connections().map(\.lastSeen) == [at], what)
            #expect(h.destinations().map(\.lastSeen) == [at], what)
        }
        h.apply(.event(.open(at: t0, connectionID: "a", codeIdentity: "/p", host: "h.example", outcome: .allowed)))
        h.apply(.event(.data(at: t0 + 3_600, connectionID: "a", bytesIn: 0, bytesOut: 0)))
        check(t0 + 3_600, "quiet, but open")
        h.apply(.event(.close(at: t0 + 5_000, connectionID: "a")))
        check(t0 + 5_000, "closed")
        // A program that asks again for a blocked site opens the row it has.
        h.apply(.event(.open(at: t0 + 6_000, connectionID: "a", codeIdentity: "/p", host: "h.example", outcome: .allowed)))
        check(t0 + 6_000, "opened again")
        #expect(h.destinations().first?.connections == 1)
        // A late report does not take it back.
        h.apply(.event(.data(at: t0 + 5_500, connectionID: "a", bytesIn: 0, bytesOut: 0)))
        check(t0 + 6_000, "a late report")
    }

    @Test("hiding a connection takes it out of its destination")
    func hidingAConnectionTakesItOutOfItsDestination() throws {
        var h = try TrafficHistory(configuration: .allTime)
        for (id, address) in [("a", "192.0.2.1"), ("b", "192.0.2.2")] {
            #expect(h.apply(.event(.open(at: t0, connectionID: id, codeIdentity: "/p", host: "h.example", remoteAddress: address, outcome: .allowed))) == nil)
            #expect(h.apply(.event(.data(at: t0, connectionID: id, bytesIn: 10, bytesOut: 0))) == nil)
        }
        #expect(h.hide(connectionIDs: ["b"]) == 1)
        let p = h.partitions[0]!
        let entry = p.destinations.entries.values.first
        #expect(entry?.counters == Counters(bytesIn: 10, connections: 1, allowed: 1))
        #expect(entry?.address == nil, "the hidden connection's address does not stay")
        #expect(h.hide(connectionIDs: ["a"]) == 1)
        #expect(h.destinationCount == 0, "a pair with no connection left goes")
        #expect(String(decoding: h.encodeSnapshot(), as: UTF8.self).range(of: "192.0.2.") == nil)
    }

    @Test("a pair carries its counter and the last rule and address")
    func aPairCarriesItsCounterAndTheLastRuleAndAddress() throws {
        let rows = try history().destinations(scope: .user(0))
        let curl = try #require(rows.first { $0.codeIdentity == "/usr/bin/curl" })
        #expect(curl.host == "a.example")
        #expect(curl.firstSeen == t0)
        #expect(curl.lastSeen == t0 + 101)
        #expect(curl.connections == 2)
        #expect(curl.allowed == 2)
        #expect(curl.denied == 0)
        #expect(curl.bytesIn == 200)
        #expect(curl.bytesOut == 100)
        #expect(curl.remoteAddress == "203.0.113.2", "the latest connection's address")
        #expect(curl.ruleID == nil, "the latest connection matched no rule")
        #expect(curl.userID == 0)
    }

    @Test("destinations are ordered by each sort and ties are broken by name")
    func destinationsAreOrderedByEachSortAndTiesAreBrokenByName() throws {
        let h = try history()
        #expect(
            names(h.destinations(sort: .lastSeenDescending, scope: .user(0))) == [
                "/usr/bin/curl > a.example", "/Applications/Safari.app > B.Example", "/Applications/Safari.app > a.example"
            ])
        #expect(
            names(h.destinations(sort: .totalBytesDescending, scope: .user(0))) == [
                "/Applications/Safari.app > a.example", "/usr/bin/curl > a.example", "/Applications/Safari.app > B.Example"
            ])
        #expect(
            names(h.destinations(sort: .connectionsDescending, scope: .user(0))) == [
                "/usr/bin/curl > a.example", "/Applications/Safari.app > B.Example", "/Applications/Safari.app > a.example"
            ], "two connections first, then the tie by program and server name")
        #expect(
            names(h.destinations(sort: .firstSeenAscending, scope: .user(0))) == [
                "/usr/bin/curl > a.example", "/Applications/Safari.app > a.example", "/Applications/Safari.app > B.Example"
            ])
    }

    @Test("destination filters narrow the list")
    func destinationFiltersNarrowTheList() throws {
        let h = try history()
        var filter = DestinationFilter()
        filter.codeIdentity = "/Applications/Safari.app"
        #expect(h.destinations(matching: filter, scope: .user(0)).count == 2)
        filter = DestinationFilter()
        filter.hostContains = "b.EXAMPLE"
        #expect(names(h.destinations(matching: filter, scope: .user(0))) == ["/Applications/Safari.app > B.Example"], "case does not matter")
        filter = DestinationFilter()
        filter.outcome = .denied
        #expect(names(h.destinations(matching: filter, scope: .user(0))) == ["/Applications/Safari.app > B.Example"], "a pair with a denied connection")
        filter.outcome = .allowed
        #expect(h.destinations(matching: filter, scope: .user(0)).count == 2)
        filter = DestinationFilter()
        filter.seenSince = t0 + 100
        #expect(names(h.destinations(matching: filter, scope: .user(0))) == ["/usr/bin/curl > a.example"], "last seen at or after the time")
    }

    @Test("paging and scopes limit the destinations listed")
    func pagingAndScopesLimitTheDestinationsListed() throws {
        let h = try history()
        #expect(h.destinations(limit: 2, scope: .user(0)).count == 2)
        #expect(names(h.destinations(limit: 5, offset: 2, scope: .user(0))) == ["/Applications/Safari.app > a.example"])
        #expect(h.destinations(limit: 5, offset: 9, scope: .user(0)).isEmpty)
        #expect(h.destinations(limit: 0, scope: .user(0)).isEmpty)
        #expect(h.destinations(limit: 5, offset: -1, scope: .user(0)).isEmpty)
        #expect(h.destinations(scope: .user(99)).isEmpty, "a user with no partition")
        let all = h.destinations(scope: .all)
        #expect(all.count == 4, "the other user's pair is listed on its own, not merged")
        #expect(all.first?.userID == 7, "newest first across users")
        #expect(h.destinations(limit: 1, offset: 1, scope: .all).first?.userID == 0)
    }

    @Test("a hidden connection leaves the counters of its pair")
    func aHiddenConnectionLeavesTheCountersOfItsPair() throws {
        var h = try history()
        #expect(h.hide(connectionIDs: ["c1"], userID: 0) == 1)
        let curl = try #require(h.destinations(scope: .user(0)).first { $0.codeIdentity == "/usr/bin/curl" })
        #expect(curl.connections == 1)
        #expect(curl.bytesIn == 100)
        #expect(curl.bytesOut == 50)
        #expect(h.hide(connectionIDs: ["c2"], userID: 0) == 1)
        #expect(h.destinations(scope: .user(0)).first { $0.codeIdentity == "/usr/bin/curl" } == nil, "the pair goes with its last connection")
    }

    @Test("hiding the latest connection of a pair takes its rule with it")
    func hidingTheLatestConnectionOfAPairTakesItsRuleWithIt() throws {
        var h = try TrafficHistory(configuration: .allTime)
        for (id, rule) in [("a", "kept"), ("b", "gone")] {
            #expect(h.apply(.event(.open(at: t0, connectionID: id, codeIdentity: "/p", host: "h.example", ruleID: rule, outcome: .allowed))) == nil)
        }
        #expect(h.hide(connectionIDs: ["b"]) == 1)
        // The next rule takes the name slot the hidden one had.
        #expect(h.apply(.event(.open(at: t0, connectionID: "c", codeIdentity: "/p", host: "i.example", ruleID: "next", outcome: .allowed))) == nil)
        let pair = try #require(h.destinations().first { $0.host == "h.example" })
        #expect(pair.ruleID == nil)
    }

    @Test("a pair does not tell when a hidden connection was there")
    func aPairDoesNotTellWhenAHiddenConnectionWasThere() throws {
        var h = try TrafficHistory(configuration: .allTime)
        for (id, at) in [("first", t0), ("a", t0 + 100), ("b", t0 + 200), ("last", t0 + 900)] {
            #expect(h.apply(.event(.open(at: at, connectionID: id, codeIdentity: "/p", host: "h.example", outcome: .allowed))) == nil)
        }
        #expect(h.hide(connectionIDs: ["last"]) == 1)
        #expect(h.destinations().map(\.lastSeen) == [t0 + 200])
        #expect(h.destinations().map(\.firstSeen) == [t0])
        #expect(h.hide(connectionIDs: ["first"]) == 1)
        #expect(h.destinations().map(\.firstSeen) == [t0 + 100])
        #expect(h.destinations().map(\.lastSeen) == [t0 + 200])
    }

    /// Rows are kept for three days and pairs for good: with no row left nothing but the charts knows when the others were there.
    @Test("a pair whose other connections have no row any more does not tell when the hidden one was there", arguments: [true, false])
    func aPairWithoutRowsDoesNotTellEither(hiddenIsFirst: Bool) throws {
        let day: Int64 = 86_400
        var h = try TrafficHistory(configuration: .allTime)
        func apply(_ event: TrafficEvent) { #expect(h.apply(.event(event)) == nil) }
        // The hidden one is open from the start in one case, and opens at the end in the other.
        if hiddenIsFirst { apply(openEv(t0, "hidden")) }
        apply(openEv(t0 + 2 * day, "old"))
        apply(.close(at: t0 + 2 * day + 50, connectionID: "old"))
        for d in 3...9 where hiddenIsFirst { apply(dataEv(t0 + Int64(d) * day, "hidden", 1, 1)) }
        apply(openEv(t0 + 9 * day, "elsewhere", host: "other.example"))
        if !hiddenIsFirst { apply(openEv(t0 + 9 * day + 77, "hidden")) }
        #expect(h.hide(connectionIDs: ["hidden"]) == 1)
        let pair = try #require(h.destinations().first { $0.host == "cdn.example.com" })
        #expect(pair.connections == 1)
        #expect(abs(pair.lastSeen - (t0 + 2 * day)) <= 3_600, "the hour that the charts still know of the old one")
        #expect(abs(pair.firstSeen - (t0 + 2 * day)) <= 3_600)
        #expect(pair.firstSeen <= pair.lastSeen)
    }

    /// At the cap rows go before they are three days old.
    @Test("a pair whose other rows went at the cap keeps the time of the last one of them")
    func aPairWhoseRowsWentAtTheCapKeepsItsTime() throws {
        var configuration = HistoryConfiguration.allTime
        configuration.maxConnections = 10
        var h = try TrafficHistory(configuration: configuration)
        func apply(_ event: TrafficEvent) { #expect(h.apply(.event(event)) == nil) }
        func short(_ at: Int64, _ id: String, _ host: String) {
            apply(openEv(at, id, host: host))
            apply(.close(at: at + 5, connectionID: id))
        }
        let (day, hour): (Int64, Int64) = (86_400, 3_600)
        short(t0, "older", "h.example")
        short(t0 + day, "old", "h.example")
        for i in 0..<12 { short(t0 + day + 2 * hour + Int64(i), "filler \(i)", "other.example") }
        apply(openEv(t0 + 2 * day, "hidden", host: "h.example"))
        #expect(h.hide(connectionIDs: ["hidden"]) == 1)
        let pair = try #require(h.destinations().first { $0.host == "h.example" })
        #expect(pair.connections == 2 && pair.firstSeen == t0)
        #expect(abs(pair.lastSeen - (t0 + day)) <= hour)
    }

    @Test("a store without a destination table has no rows")
    func aStoreWithoutADestinationTableHasNoRows() throws {
        var h = try TrafficHistory()
        #expect(h.apply(.event(.open(at: t0, connectionID: "c", codeIdentity: "/a", host: "h.example", outcome: .allowed))) == nil)
        #expect(h.destinations(scope: .all).isEmpty)
    }
}
