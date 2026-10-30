import XCTest

@testable import TrafficStats

/// What the service needs to feed the one store (history-store-design.md, sections 3 and 5): nameless traffic while the recording
/// switch is off, one journal record per provider report, and a connection's ledger for the `history` reply.
final class NamelessAndBatchTests: XCTestCase {
    private let t0: Int64 = 1_800_000_000

    func testNamelessTrafficCountsInAllOnly() throws {
        var h = try TrafficHistory()
        XCTAssertNil(h.apply(.event(.nameless(.open, at: t0, outcome: .allowed, userID: 501))))
        XCTAssertNil(h.apply(.event(.nameless(.open, at: t0 + 1, outcome: .denied, userID: 501))))
        XCTAssertNil(h.apply(.event(.nameless(.data, at: t0 + 2, bytesIn: 300, bytesOut: 20, userID: 501))))
        XCTAssertEqual(h.counters(.all, scope: .user(501)), Counters(bytesIn: 300, bytesOut: 20, connections: 2, allowed: 1, denied: 1))
        XCTAssertEqual(h.counters(.all, windowSeconds: 60, scope: .user(501)).bytesIn, 300, "it lands in the time buckets")
        XCTAssertEqual(h.connectionCount, 0, "no row")
        let p = try XCTUnwrap(h.partitions[501])
        XCTAssertEqual(p.totals.keys.map { UserTrafficHistory.kindOf($0) }, [.all], "no other key")
        for kind in [CounterKind.process, .host, .domain, .rule] { XCTAssertEqual(p.interns[Int(kind.rawValue)].used, 1, "no name of \(kind)") }
        XCTAssertTrue(h.allRuleUsage().isEmpty)
    }

    func testNamelessEventsWithANameOrACloseAreInvalid() throws {
        var h = try TrafficHistory()
        var named = TrafficEvent.nameless(.open, at: t0, outcome: .allowed)
        named.codeIdentity = "/bin/app"
        XCTAssertEqual(h.apply(.event(named)), .invalid)
        var hosted = TrafficEvent.nameless(.data, at: t0, bytesIn: 1)
        hosted.host = "a.example"
        XCTAssertEqual(h.apply(.event(hosted)), .invalid)
        XCTAssertEqual(h.apply(.event(.close(at: t0, connectionID: ""))), .invalid)
        XCTAssertTrue(h.users.isEmpty)
    }

    func testNamelessEventsUseThePlainJournalTags() throws {
        for (event, tag) in [(TrafficEvent.nameless(.open, at: t0, outcome: .denied), UInt8(17)), (.nameless(.data, at: t0, bytesIn: 5, userID: 7), 34)] {
            var w = ByteWriter()
            HistoryOperation.event(event).encode(into: &w)
            XCTAssertEqual(w.bytes.first, tag)
            var r = ByteReader(w.bytes)
            XCTAssertEqual(try HistoryOperation.decode(from: &r), .event(event))
        }
    }

    func testABatchIsOneJournalRecordAndRefusesTheFuture() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("octbatch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock: @Sendable () -> Int64 = { 1_800_000_100 }
        let store = try PersistentTrafficHistory(directory: dir, key: TrafficStoreFixture.key, durable: false, clock: clock)
        try await store.ingest([.open(at: t0, connectionID: "c", codeIdentity: "/bin/app", host: "a.example", outcome: .allowed, userID: 501)])
        let before = await store.generation
        let state = ReportState(disposition: .allowed, sequence: 3, reportedAt: t0 + 10)
        let outcome = try await store.record([
            .event(.data(at: t0 + 10, connectionID: "c", bytesIn: 40, bytesOut: 4, userID: 501)), .event(.close(at: t0 + 10, connectionID: "c", userID: 501)),
            .report(connectionID: "c", state: state, userID: 501), .event(.data(at: t0 + 10_000, connectionID: "c", bytesIn: 1, bytesOut: 1, userID: 501))
        ])
        XCTAssertEqual(outcome, [nil, nil, nil, .timeOutOfRange])
        let after = await store.generation
        XCTAssertEqual(after, before + 1, "one record for the whole batch")
        let reopened = try PersistentTrafficHistory(directory: dir, key: TrafficStoreFixture.key, durable: false, clock: clock)
        let rows = await reopened.history.connections(scope: .user(501))
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.report, state)
        XCTAssertEqual(row.closedAt, t0 + 10)
        XCTAssertEqual(row.bytesIn, 40, "the refused event was not journaled")
    }

    func testTheLedgerOfAConnectionIsItsContributionPerSecond() throws {
        var h = try TrafficHistory()
        XCTAssertNil(h.apply(.event(.open(at: t0, connectionID: "c", codeIdentity: "/bin/app", outcome: .allowed, userID: 501))))
        XCTAssertNil(h.apply(.event(.data(at: t0 + 3, connectionID: "c", bytesIn: 10, bytesOut: 1, userID: 501))))
        XCTAssertNil(h.apply(.event(.data(at: t0 + 3, connectionID: "c", bytesIn: 5, bytesOut: 0, userID: 501))))
        let ledger = try XCTUnwrap(h.ledger(of: "c", userID: 501))
        XCTAssertEqual(
            ledger,
            [SeriesPoint(start: t0, counters: Counters(connections: 1, allowed: 1)), SeriesPoint(start: t0 + 3, counters: Counters(bytesIn: 15, bytesOut: 1))])
        XCTAssertNil(h.ledger(of: "c", userID: 502), "scoped to its user")
        h.hide(connectionIDs: ["c"], userID: 501)
        XCTAssertNil(h.ledger(of: "c", userID: 501), "a hidden connection has none")
    }
}
