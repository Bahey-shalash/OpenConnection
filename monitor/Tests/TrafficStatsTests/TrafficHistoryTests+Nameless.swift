import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// What the service needs to feed the one store (history-store-design.md, sections 3 and 5): nameless traffic while the recording
/// switch is off, and a connection's ledger for the `history` reply.
extension TrafficHistoryTests {
    private var t0: Int64 { 1_800_000_000 }

    @Test("nameless traffic counts in all only")
    func namelessTrafficCountsInAllOnly() throws {
        var h = try TrafficHistory()
        #expect(h.apply(.event(.nameless(.open, at: t0, outcome: .allowed, userID: 501))) == nil)
        #expect(h.apply(.event(.nameless(.open, at: t0 + 1, outcome: .denied, userID: 501))) == nil)
        #expect(h.apply(.event(.nameless(.data, at: t0 + 2, bytesIn: 300, bytesOut: 20, userID: 501))) == nil)
        #expect(h.counters(.all, scope: .user(501)) == Counters(bytesIn: 300, bytesOut: 20, connections: 2, allowed: 1, denied: 1))
        #expect(h.counters(.all, windowSeconds: 60, scope: .user(501)).bytesIn == 300, "it lands in the time buckets")
        #expect(h.connectionCount == 0, "no row")
        let p = try #require(h.partitions[501])
        #expect(p.totals.keys.map { UserTrafficHistory.kindOf($0) } == [.all], "no other key")
        for kind in [CounterKind.process, .host, .domain, .rule] { #expect(p.interns[Int(kind.rawValue)].used == 1, "no name of \(kind)") }
        #expect(h.allRuleUsage().isEmpty)
    }

    @Test("nameless events with a name or a close are invalid")
    func namelessEventsWithANameOrACloseAreInvalid() throws {
        var h = try TrafficHistory()
        var named = TrafficEvent.nameless(.open, at: t0, outcome: .allowed)
        named.codeIdentity = "/bin/app"
        #expect(h.apply(.event(named)) == .invalid)
        var hosted = TrafficEvent.nameless(.data, at: t0, bytesIn: 1)
        hosted.host = "a.example"
        #expect(h.apply(.event(hosted)) == .invalid)
        #expect(h.apply(.event(.close(at: t0, connectionID: ""))) == .invalid)
        #expect(h.users.isEmpty)
    }

    @Test("the ledger of a connection is its contribution per second")
    func theLedgerOfAConnectionIsItsContributionPerSecond() throws {
        var h = try TrafficHistory()
        #expect(h.apply(.event(.open(at: t0, connectionID: "c", codeIdentity: "/bin/app", outcome: .allowed, userID: 501))) == nil)
        #expect(h.apply(.event(.data(at: t0 + 3, connectionID: "c", bytesIn: 10, bytesOut: 1, userID: 501))) == nil)
        #expect(h.apply(.event(.data(at: t0 + 3, connectionID: "c", bytesIn: 5, bytesOut: 0, userID: 501))) == nil)
        let ledger = try #require(h.ledger(of: "c", userID: 501))
        #expect(
            ledger == [
                SeriesPoint(start: t0, counters: Counters(connections: 1, allowed: 1)), SeriesPoint(start: t0 + 3, counters: Counters(bytesIn: 15, bytesOut: 1))
            ])
        #expect(h.ledger(of: "c", userID: 502) == nil, "scoped to its user")
        h.hide(connectionIDs: ["c"], userID: 501)
        #expect(h.ledger(of: "c", userID: 501) == nil, "a hidden connection has none")
    }
}
