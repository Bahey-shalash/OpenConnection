import XCTest

@testable import TrafficStats

/// The tiers past 3 days, their capped deterministic roll-up, the name sweep and the destination table (history-store-design.md,
/// section 2, plan step 5).
final class AllTimeTiersTests: XCTestCase {
    private let t0: Int64 = 1_800_000_000
    private let day: Int64 = 86_400

    /// The seven tiers with small key caps, so a stream of a few hundred names a day reaches them.
    private var capped: HistoryConfiguration {
        var configuration = HistoryConfiguration.allTime
        configuration.tiers[4].bucketKeyCap = 3
        configuration.tiers[5].bucketKeyCap = 4
        configuration.tiers[6].bucketKeyCap = 5
        return configuration
    }

    /// A connection every `step` seconds over `days` days, each with one data event; names drawn from `names` per kind. With
    /// `drift` the names move on: each one is used for about a day and a half and then never again.
    private func stream(days: Int64, step: Int64, names: UInt64, drift: Bool = false, seed: UInt64 = 0x2545_F491_4F6C_DD1D) -> [TrafficEvent] {
        var seed = seed
        var events: [TrafficEvent] = []
        var n = 0
        for offset in stride(from: Int64(0), to: days * day, by: Int(step)) {
            seed ^= seed << 13
            seed ^= seed >> 7
            seed ^= seed << 17
            let r = seed
            let at = t0 + offset
            let id = "c\(n)"
            let base = drift ? UInt64(n / 200) : 0
            events.append(
                .open(
                    at: at, connectionID: id, codeIdentity: "/p\(base + r % names)", host: "h\(base + (r >> 10) % names).example.org",
                    remoteAddress: "192.0.2.\(r % 200)",
                    ruleID: "r\((r >> 20) % 7)", outcome: r % 5 == 0 ? .denied : .allowed))
            events.append(.data(at: at + 1, connectionID: id, bytesIn: (r >> 24) % 9_000 + 1, bytesOut: (r >> 40) % 900))
            if r % 4 != 0 { events.append(.close(at: at + 2, connectionID: id)) }
            n += 1
        }
        return events
    }

    private func bucketSum(_ h: TrafficHistory, _ kind: CounterKind) -> Counters {
        var sum = Counters()
        for tier in h.tiers { for bucket in tier.buckets.values { for (k, c) in bucket where UserTrafficHistory.kindOf(k) == kind { sum.add(c) } } }
        return sum
    }

    func test400DaysConserveEveryByteAcrossTheTiers() throws {
        var h = try TrafficHistory(configuration: capped, salt: Array(repeating: 1, count: 16))
        var bytesIn: UInt64 = 0
        var connections: UInt64 = 0
        for e in stream(days: 400, step: 900, names: 60) {
            XCTAssertNil(h.apply(.event(e)))
            bytesIn += e.bytesIn
            if e.kind == .open { connections += 1 }
        }
        XCTAssertEqual(h.counters(.all).bytesIn, bytesIn)
        // The forever tier keeps everything, so the buckets of every kind (with "(other)") add up to what came in.
        for kind in [CounterKind.all, .process, .host, .domain, .rule] {
            let sum = bucketSum(h, kind)
            XCTAssertEqual(sum.bytesIn, bytesIn, "\(kind)")
            XCTAssertEqual(sum.connections, connections, "\(kind)")
        }
        XCTAssertEqual(h.counters(.all, windowSeconds: 1_000 * day).bytesIn, bytesIn, "an all-time window reads every tier")
        XCTAssertGreaterThan(h.top(.process, windowSeconds: 1_000 * day, limit: 100).first { $0.name == "(other)" }?.counters.bytesIn ?? 0, 0)
    }

    func testBucketsPerTierAndKeysPerBucketStayBounded() throws {
        var h = try TrafficHistory(configuration: capped, salt: Array(repeating: 1, count: 16))
        for e in stream(days: 420, step: 900, names: 60) { h.apply(.event(e)) }
        let counts = h.bucketCountsPerTier
        let specs = capped.tiers
        for (i, spec) in specs.enumerated() where !spec.keepsForever {
            XCTAssertLessThanOrEqual(counts[i], Int(spec.retentionSeconds / spec.bucketSeconds) + 1, "tier \(i)")
        }
        XCTAssertLessThanOrEqual(counts[6], Int(420 / 30) + 1, "the forever tier grows one bucket per 30 days")
        for (i, spec) in specs.enumerated() {
            guard let cap = spec.bucketKeyCap else { continue }
            for bucket in h.tiers[i].buckets.values {
                for kind in [CounterKind.process, .host, .domain, .rule] {
                    XCTAssertLessThanOrEqual(TierBuckets.namedKeys(of: kind, in: bucket), cap, "tier \(i) \(kind)")
                }
            }
        }
    }

    func testJournalReplayEqualsTheLiveStateUnderTheCapsAndTheSweep() async throws {
        // Without the destination table the drifting names fill the tables and the sweep folds them; with it, the sweep first drops
        // the pairs that hold them (`DestinationSweepTests`).
        var sweeping = capped
        sweeping.maxKeysPerKind = 40
        sweeping.maxDestinations = 0
        let swept = try await replayed(sweeping)
        XCTAssertGreaterThan(swept.foldedNames, 0, "the stream fills the key tables")
        var withDestinations = capped
        withDestinations.maxDestinations = 200
        let paired = try await replayed(withDestinations)
        XCTAssertGreaterThan(paired.evictedDestinations, 0, "the stream fills the destination table")
    }

    /// Feeds a 60-day stream through a store (a compaction a third of the way, the rest only in the journal), reopens it and checks
    /// that the replayed state equals the live one byte for byte. Returns the live state.
    private func replayed(_ configuration: HistoryConfiguration) async throws -> TrafficHistory {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("octreplay-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = TrafficStoreFixture.key
        let clock: @Sendable () -> Int64 = { 2_000_000_000 }
        let store = try PersistentTrafficHistory(
            directory: dir, key: key, configuration: configuration, durable: false, compactionThresholdBytes: 1 << 30, clock: clock)
        let events = stream(days: 60, step: 600, names: 5, drift: true)
        try await store.ingest(Array(events.prefix(events.count / 3)))
        try await store.compact()
        var i = events.count / 3
        while i < events.count {
            try await store.ingest(Array(events[i..<min(i + 997, events.count)]))
            i += 997
        }
        let live = await store.history
        XCTAssertGreaterThan(bucketSum(live, .process).bytesIn, 0)
        let reopened = try PersistentTrafficHistory(
            directory: dir, key: key, configuration: configuration, durable: false, compactionThresholdBytes: 1 << 30, clock: clock)
        let recovery = await reopened.recovery
        XCTAssertGreaterThan(recovery.replayedRecords, 10)
        XCTAssertEqual(recovery.foldedNames, live.foldedNames)
        let replayed = await reopened.history
        XCTAssertEqual(replayed.encodeSnapshot(), live.encodeSnapshot(), "replay builds the same state byte for byte")
        return live
    }

    func testNameSweepFoldsTheLeastUsedOldNamesAndKeepsRecentOnes() throws {
        // Short tiers so names age out of the protected ones quickly: 1 s for 10 s, 10 s for 100 s, then two folding tiers.
        var configuration = HistoryConfiguration()
        configuration.tiers = [
            TierSpec(bucketSeconds: 1, retentionSeconds: 10), TierSpec(bucketSeconds: 10, retentionSeconds: 100),
            TierSpec(bucketSeconds: 100, retentionSeconds: 1_000, bucketKeyCap: 50, foldsSweptNames: true),
            .forever(bucketSeconds: 1_000, bucketKeyCap: 50)
        ]
        configuration.maxKeysPerKind = 11  // "(other)" and ten names
        configuration.connectionRetentionSeconds = 20
        var h = try TrafficHistory(configuration: configuration, salt: Array(repeating: 5, count: 16))
        func connect(_ id: String, process: String, at: Int64, bytes: UInt64) {
            XCTAssertNil(h.apply(.event(.open(at: at, connectionID: id, codeIdentity: process, outcome: .allowed))))
            XCTAssertNil(h.apply(.event(.data(at: at, connectionID: id, bytesIn: bytes, bytesOut: 0))))
            XCTAssertNil(h.apply(.event(.close(at: at, connectionID: id))))
        }
        // Ten old names, the busier the higher the number.
        for i in 1...10 { connect("old\(i)", process: "/old\(i)", at: t0, bytes: UInt64(i * 100)) }
        let before = h.counters(.all)
        // Long after: every old name has left the protected tiers and the rows. A new name finds the table full.
        connect("new", process: "/new", at: t0 + 600, bytes: 7)
        XCTAssertEqual(h.foldedNames, 1, "a tenth of ten candidates")
        let p = h.partitions[0]!
        XCTAssertNil(p.lookup(.process, "/old1"), "the least used old name went")
        XCTAssertNotNil(p.lookup(.process, "/old2"))
        XCTAssertEqual(h.counters(.process, name: "/new").bytesIn, 7, "the new name got its own key")
        XCTAssertEqual(p.totals[UserTrafficHistory.key(.process, 0)]?.bytesIn, 100, "the swept name's total is under \"(other)\"")
        XCTAssertEqual(h.counters(.all).bytesIn, before.bytesIn + 7, "nothing is lost")
        XCTAssertEqual(h.top(.process, windowSeconds: 10_000, limit: 20).first { $0.name == "(other)" }?.counters.bytesIn, 100)
        // A name in a protected tier or a row is never a candidate: with only such names, a new one is "(other)" as before.
        var fresh = try TrafficHistory(configuration: configuration, salt: Array(repeating: 5, count: 16))
        for i in 1...10 { XCTAssertNil(fresh.apply(.event(.open(at: t0, connectionID: "r\(i)", codeIdentity: "/r\(i)", outcome: .allowed)))) }
        XCTAssertNil(fresh.apply(.event(.open(at: t0 + 1, connectionID: "x", codeIdentity: "/x", outcome: .allowed))))
        XCTAssertEqual(fresh.foldedNames, 0)
        XCTAssertNil(fresh.partitions[0]!.lookup(.process, "/x"))
        XCTAssertEqual(fresh.partitions[0]!.totals[UserTrafficHistory.key(.process, 0)]?.connections, 1)
    }

    func testTodaysTiersNeverSweep() throws {
        var configuration = HistoryConfiguration()
        configuration.maxKeysPerKind = 3
        var h = try TrafficHistory(configuration: configuration)
        for i in 0..<5 { XCTAssertNil(h.apply(.event(.open(at: t0 + Int64(i) * day, connectionID: "c\(i)", codeIdentity: "/p\(i)", outcome: .allowed)))) }
        XCTAssertEqual(h.foldedNames, 0)
        XCTAssertEqual(h.interns[Int(CounterKind.process.rawValue)].names, ["(other)", "/p0", "/p1"], "new names fold into \"(other)\" as before")
    }

    func testDestinationTableKeepsPairsForGoodAndDropsTheLeastRecentTenth() throws {
        var configuration = HistoryConfiguration.allTime
        configuration.maxDestinations = 10
        var h = try TrafficHistory(configuration: configuration)
        for i in 0..<10 {
            XCTAssertNil(
                h.apply(
                    .event(
                        .open(
                            at: t0 + Int64(i), connectionID: "c\(i)", codeIdentity: "/p", host: "h\(i).example", remoteAddress: "192.0.2.\(i)",
                            ruleID: "r", outcome: .allowed))))
        }
        XCTAssertNil(h.apply(.event(.data(at: t0 + 20, connectionID: "c0", bytesIn: 5, bytesOut: 1))))
        // Long after the rows are gone, the pairs stay.
        h.apply(.advance(to: t0 + 30 * day))
        XCTAssertEqual(h.connectionCount, 0)
        XCTAssertEqual(h.destinationCount, 10)
        let p = h.partitions[0]!
        let c0 = p.destinations.entries[DestinationTable.Key(process: p.lookup(.process, "/p")!, host: p.lookup(.host, "h0.example")!)]
        XCTAssertEqual(c0?.counters, Counters(bytesIn: 5, bytesOut: 1, connections: 1, allowed: 1))
        XCTAssertEqual(c0?.lastSeen, t0 + 20)
        XCTAssertEqual(c0?.address, "192.0.2.0")
        // A new pair at the cap drops the least recently seen one: c1 (c0 was seen last at +20).
        XCTAssertNil(h.apply(.event(.open(at: t0 + 30 * day, connectionID: "n", codeIdentity: "/p", host: "new.example", outcome: .allowed))))
        XCTAssertEqual(h.destinationCount, 10)
        XCTAssertEqual(h.evictedDestinations, 1)
        let after = h.partitions[0]!
        XCTAssertNil(after.destinations.entries[DestinationTable.Key(process: after.lookup(.process, "/p")!, host: after.lookup(.host, "h1.example")!)])
        // Without a table (today's configuration) nothing is kept.
        var plain = try TrafficHistory()
        XCTAssertNil(plain.apply(.event(.open(at: t0, connectionID: "c", codeIdentity: "/p", host: "h.example", outcome: .allowed))))
        XCTAssertEqual(plain.destinationCount, 0)
    }

    func testHidingAConnectionTakesItOutOfItsDestination() throws {
        var h = try TrafficHistory(configuration: .allTime)
        for (id, address) in [("a", "192.0.2.1"), ("b", "192.0.2.2")] {
            XCTAssertNil(h.apply(.event(.open(at: t0, connectionID: id, codeIdentity: "/p", host: "h.example", remoteAddress: address, outcome: .allowed))))
            XCTAssertNil(h.apply(.event(.data(at: t0, connectionID: id, bytesIn: 10, bytesOut: 0))))
        }
        XCTAssertEqual(h.hide(connectionIDs: ["b"]), 1)
        let p = h.partitions[0]!
        let entry = p.destinations.entries.values.first
        XCTAssertEqual(entry?.counters, Counters(bytesIn: 10, connections: 1, allowed: 1))
        XCTAssertNil(entry?.address, "the hidden connection's address does not stay")
        XCTAssertEqual(h.hide(connectionIDs: ["a"]), 1)
        XCTAssertEqual(h.destinationCount, 0, "a pair with no connection left goes")
        XCTAssertNil(String(decoding: h.encodeSnapshot(), as: UTF8.self).range(of: "192.0.2."))
    }

    /// A late event older than 3 days lands in the hour tier instead of being refused (a named difference of the seven tiers).
    func testAnEventOlderThanThreeDaysLandsInTheHourTier() throws {
        var h = try TrafficHistory(configuration: .allTime)
        XCTAssertNil(h.apply(.event(.open(at: t0 + 5 * day, connectionID: "c", codeIdentity: "/p", outcome: .allowed))))
        XCTAssertNil(h.apply(.event(.data(at: t0, connectionID: "c", bytesIn: 3, bytesOut: 0))))
        XCTAssertEqual(h.tiers[4].buckets[floorDiv(t0, 3_600)]?[UserTrafficHistory.allKey]?.bytesIn, 3)
        var old = try TrafficHistory()
        XCTAssertNil(old.apply(.event(.open(at: t0 + 5 * day, connectionID: "c", codeIdentity: "/p", outcome: .allowed))))
        XCTAssertEqual(old.apply(.event(.data(at: t0, connectionID: "c", bytesIn: 3, bytesOut: 0))), .tooOld)
    }

    func testFiftyThousandEventsConserveTheirBytes() throws {
        var h = try TrafficHistory(configuration: capped, salt: Array(repeating: 1, count: 16))
        var bytes: UInt64 = 0
        let events = stream(days: 50, step: 230, names: 400)
        XCTAssertGreaterThanOrEqual(events.count, 50_000)
        for e in events {
            XCTAssertNil(h.apply(.event(e)))
            bytes += e.bytesIn + e.bytesOut
        }
        XCTAssertEqual(h.counters(.all).totalBytes, bytes)
        XCTAssertEqual(bucketSum(h, .all).totalBytes, bytes)
        XCTAssertEqual(bucketSum(h, .process).totalBytes, bytes)
        XCTAssertEqual(bucketSum(h, .host).totalBytes, bytes)
    }

    /// The seven tiers give today's answers for every window up to 3 days (the pinned `TrafficQueryRange` answers).
    func testSevenTiersGiveTodaysAnswersWithinThreeDays() throws {
        let committed = String(decoding: try GoldenFile.read(TrafficQueryRangeTests.topic, TrafficQueryRangeTests.fileName), as: UTF8.self)
        XCTAssertEqual(try TrafficQueryRangeTests.answers(configuration: .allTime), committed)
    }
}
