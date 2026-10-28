import XCTest
import CryptoKit
@testable import TrafficStats

private func openEv(
    _ t: Int64, _ id: String, proc: String = "team.app", host: String? = "cdn.example.com", rule: String? = "r1",
    outcome: Outcome = .allowed, addr: String = "203.0.113.5"
) -> TrafficEvent {
    .open(at: t, connectionID: id, codeIdentity: proc, host: host, remoteAddress: addr, remotePort: 443, ruleID: rule, outcome: outcome)
}
private func dataEv(_ t: Int64, _ id: String, _ i: UInt64, _ o: UInt64) -> TrafficEvent { .data(at: t, connectionID: id, bytesIn: i, bytesOut: o) }

let clk: @Sendable () -> Int64 = { 1_900_000_000 }

func XCTAssertThrowsErrorAsync(_ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        try await body()
        XCTFail("expected a throw", file: file, line: line)
    } catch {}
}

final class TrafficStatsTests: XCTestCase {
    let base: Int64 = 1_800_000_000  // aligned to 600 s: 1_800_000_000 / 600 = 3_000_000

    func make(_ cfg: HistoryConfiguration = HistoryConfiguration()) throws -> TrafficHistory {
        try TrafficHistory(configuration: cfg, salt: Array(repeating: 7, count: 16))
    }
    func tempDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("octstats-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: u) }
        return u
    }

    // MARK: Tiers

    func testDefaultTiersMatchVendorFileNames() throws {
        let t = HistoryConfiguration().tiers
        XCTAssertEqual(t.map(\.bucketSeconds), [1, 10, 60, 600])
        XCTAssertEqual(t.map(\.retentionSeconds), [300, 3600, 86_400, 259_200])
    }

    func testInvalidConfigurationRejected() {
        var c = HistoryConfiguration()
        c.tiers = [TierSpec(bucketSeconds: 10, retentionSeconds: 100), TierSpec(bucketSeconds: 15, retentionSeconds: 300)]
        XCTAssertThrowsError(try TrafficHistory(configuration: c))
        c.tiers = []
        XCTAssertThrowsError(try TrafficHistory(configuration: c))
        c = HistoryConfiguration()
        c.tiers[1].retentionSeconds = 250
        XCTAssertThrowsError(try TrafficHistory(configuration: c))
        c = HistoryConfiguration()
        c.tiers[0].bucketSeconds = 7
        XCTAssertThrowsError(try TrafficHistory(configuration: c))
    }

    func testRollUpPreservesTotalsAcrossTiers() throws {
        var h = try make()
        h.apply(.event(openEv(base, "c1")))
        // One data event per second for 2 hours; each 100 in / 10 out.
        for s in 0..<7200 { XCTAssertNil(h.apply(.event(dataEv(base + Int64(s), "c1", 100, 10)))) }
        let now = h.now
        XCTAssertEqual(now, base + 7199)
        // Tier occupancy is bounded by retention / bucket size.
        let b = h.bucketCountsPerTier
        XCTAssertLessThanOrEqual(b[0], 301)
        XCTAssertLessThanOrEqual(b[1], 361)
        XCTAssertGreaterThan(b[2], 0)
        // Sum over the full retained span equals total: nothing lost or double counted by roll-up.
        let all = h.counters(.all, windowSeconds: 3 * 86_400)
        XCTAssertEqual(all.bytesIn, 720_000)
        XCTAssertEqual(all.bytesOut, 72_000)
        XCTAssertEqual(all.connections, 1)
        XCTAssertEqual(h.counters(.all), all)
        // Recent minute is exact at 1 s resolution.
        XCTAssertEqual(h.counters(.process, name: "team.app", windowSeconds: 60).bytesIn, 6000)
        // Series regrouped to 60 s is consistent with the finer data.
        let s = h.timeSeries(.process, name: "team.app", from: now - 3599, to: now, step: 60)
        XCTAssertEqual(s.reduce(0) { $0 + $1.counters.bytesIn }, 360_000)
    }

    func testBoundaryRolloverBetweenTier0AndTier1() throws {
        var h = try make()
        h.apply(.event(openEv(base, "c1")))
        h.apply(.event(dataEv(base + 5, "c1", 5, 0)))  // same 10 s bucket as +0, different 1 s bucket
        XCTAssertEqual(h.bucketCountsPerTier[0], 2)
        // Second +5 ends at +6; it leaves tier 0 when now - 300 >= base + 6, i.e. now = base + 306.
        h.apply(.advance(to: base + 305))
        XCTAssertEqual(h.bucketCountsPerTier[0], 1, "second +5 still retained; +0 already folded")
        XCTAssertEqual(h.tiers[1].buckets[floorDiv(base, 10)]?[TrafficHistory.allKey]?.connections, 1)
        h.apply(.advance(to: base + 306))
        XCTAssertEqual(h.bucketCountsPerTier[0], 0)
        XCTAssertEqual(h.bucketCountsPerTier[1], 1, "+0 and +10 share the 10 s bucket after roll-up")
        XCTAssertEqual(h.tiers[1].buckets[floorDiv(base, 10)]?[TrafficHistory.allKey]?.bytesIn, 5)
        XCTAssertEqual(h.counters(.all).bytesIn, 5)
    }

    func testLateEventLandsInCoarserTierAndTooOldIsRejected() throws {
        var h = try make()
        h.apply(.event(openEv(base, "c1")))
        h.apply(.advance(to: base + 1000))
        XCTAssertNil(h.apply(.event(dataEv(base + 100, "c1", 7, 0))))  // 900 s old: tier 1
        XCTAssertNotNil(h.tiers[1].buckets[floorDiv(base + 100, 10)])
        h.apply(.advance(to: base + 3 * 86_400 + 5_000))
        h.apply(.event(openEv(base + 3 * 86_400 + 5_000, "c2")))
        XCTAssertEqual(h.apply(.event(dataEv(base, "c2", 1, 1))), .tooOld)
    }

    func testRetentionEvictsBucketsDetailsAndKeepsTotals() throws {
        var h = try make()
        h.apply(.event(openEv(base, "c1")))
        h.apply(.event(dataEv(base, "c1", 10, 20)))
        h.apply(.event(.close(at: base + 1, connectionID: "c1")))
        h.apply(.advance(to: base + 3 * 86_400 + 700))
        XCTAssertEqual(h.bucketCountsPerTier, [0, 0, 0, 0])
        XCTAssertEqual(h.counters(.all, windowSeconds: 4 * 86_400).totalBytes, 0, "series aged out of the last tier")
        XCTAssertEqual(h.counters(.all).totalBytes, 30, "all-time totals survive")
        XCTAssertEqual(h.connectionCount, 0, "closed detail expired after the detail retention")
    }

    func testMemoryStaysBoundedOverLongRun() throws {
        var h = try make()
        for s in stride(from: 0, to: 6 * 86_400, by: 7) {
            let t = base + Int64(s)
            h.apply(.event(openEv(t, "c\(s)", proc: "p\(s % 13)", host: "h\(s % 97).example.org")))
            h.apply(.event(dataEv(t, "c\(s)", 10, 1)))
            h.apply(.event(.close(at: t, connectionID: "c\(s)")))
        }
        let b = h.bucketCountsPerTier
        XCTAssertLessThanOrEqual(b[0], 301)
        XCTAssertLessThanOrEqual(b[1], 361)
        XCTAssertLessThanOrEqual(b[2], 1441)
        XCTAssertLessThanOrEqual(b[3], 433)
        XCTAssertLessThanOrEqual(h.connectionCount, 3 * 86_400 / 7 + 100)
    }

    func testForwardJumpAndInvalidEventsRejected() throws {
        var h = try make()
        h.apply(.event(openEv(base, "c1")))
        XCTAssertEqual(h.apply(.event(openEv(40_000_000_000, "c2"))), .invalid, "beyond year 3000")
        XCTAssertEqual(h.apply(.event(openEv(-5, "c3"))), .invalid)
        XCTAssertEqual(h.apply(.event(dataEv(base, "nope", 1, 1))), .unknownConnection)
        XCTAssertEqual(h.apply(.event(openEv(base, "c1"))), .duplicateOpen)
        h.apply(.event(.close(at: base, connectionID: "c1")))
        XCTAssertEqual(h.apply(.event(dataEv(base, "c1", 1, 1))), .closedConnection)
        XCTAssertEqual(h.counters(.all).totalBytes, 0, "rejected events change nothing")
    }

    // MARK: Counters and queries

    func populate(_ h: inout TrafficHistory) {
        h.apply(.event(openEv(base, "a1", proc: "app.A", host: "www.example.com", rule: "r1", outcome: .allowed)))
        h.apply(.event(openEv(base, "a2", proc: "app.A", host: "api.example.com", rule: "r1", outcome: .allowed)))
        h.apply(.event(openEv(base + 1, "b1", proc: "app.B", host: "tracker.evil.net", rule: "r2", outcome: .denied, addr: "198.51.100.77")))
        h.apply(.event(openEv(base + 1, "b2", proc: "app.B", host: "files.example.com", rule: nil, outcome: .allowed, addr: "198.51.100.78")))
        h.apply(.event(dataEv(base + 2, "a1", 1000, 100)))
        h.apply(.event(dataEv(base + 3, "a2", 500, 50)))
        h.apply(.event(dataEv(base + 3, "b2", 9000, 10)))
        h.apply(.event(.close(at: base + 4, connectionID: "a2")))
    }

    func testCountersPerProcessDomainHostRuleAndOutcome() throws {
        var h = try make()
        populate(&h)
        XCTAssertEqual(h.counters(.process, name: "app.A").bytesIn, 1500)
        XCTAssertEqual(h.counters(.process, name: "app.A").connections, 2)
        XCTAssertEqual(h.counters(.process, name: "app.B").denied, 1)
        XCTAssertEqual(h.counters(.process, name: "app.B").allowed, 1)
        XCTAssertEqual(h.counters(.domain, name: "example.com").bytesIn, 10_500)
        XCTAssertEqual(h.counters(.domain, name: "example.com").connections, 3)
        XCTAssertEqual(h.counters(.host, name: "api.example.com").bytesOut, 50)
        XCTAssertEqual(h.counters(.rule, name: "r2").denied, 1)
        XCTAssertEqual(h.counters(.rule, name: "r1").connections, 2)
        XCTAssertEqual(h.counters(.all).connections, 4)
        XCTAssertEqual(h.counters(.all).allowed, 3)
        XCTAssertEqual(h.counters(.all).denied, 1)
        XCTAssertEqual(h.counters(.process, name: "unknown"), Counters())
    }

    func testTopProcessesAndDomainsOverWindows() throws {
        var h = try make()
        populate(&h)
        var top = h.topProcesses(windowSeconds: 60)
        XCTAssertEqual(top.map(\.name), ["app.B", "app.A"])
        top = h.topProcesses(windowSeconds: nil, metric: .bytesOut, limit: 1)
        XCTAssertEqual(top.first?.name, "app.A")
        XCTAssertEqual(h.topDomains(windowSeconds: 60, limit: 5).first?.name, "example.com")
        XCTAssertEqual(h.topProcesses(windowSeconds: 60, metric: .connections).count, 2)
        // A window that ends before the traffic excludes it.
        XCTAssertTrue(h.topProcesses(windowSeconds: 1, now: base - 100).isEmpty)
        // Later activity pushes old traffic out of a short window but not out of all-time.
        h.apply(.event(openEv(base + 500, "c9", proc: "app.C", host: "x.org", rule: nil)))
        h.apply(.event(dataEv(base + 500, "c9", 1, 1)))
        XCTAssertEqual(h.topProcesses(windowSeconds: 30).map(\.name), ["app.C"])
        XCTAssertEqual(h.topProcesses(windowSeconds: nil).count, 3)
    }

    func testTimeSeriesFillsGapsAndRegroups() throws {
        var h = try make()
        populate(&h)
        let s = h.timeSeries(.process, name: "app.A", from: base, to: base + 4, step: 1)
        XCTAssertEqual(s.count, 5)
        XCTAssertEqual(s[2].counters.bytesIn, 1000)
        XCTAssertEqual(s[3].counters.bytesIn, 500)
        XCTAssertEqual(s[4].counters.bytesIn, 0)
        let coarse = h.timeSeries(.process, name: "app.A", from: base, to: base + 59, step: 60)
        XCTAssertEqual(coarse.count, 1)
        XCTAssertEqual(coarse[0].counters.bytesIn, 1500)
        XCTAssertTrue(h.timeSeries(.process, name: "ghost", from: base, to: base + 5, step: 1).isEmpty)
        XCTAssertEqual(h.timeSeries(.all, from: base, to: base + 4, step: 2, fillGaps: false).count, 2)
    }

    func testRuleUsageStatistics() throws {
        var h = try make()
        populate(&h)
        XCTAssertEqual(h.ruleUsage("r1"), RuleUsage(lastMatch: base, matchCount: 2))
        XCTAssertEqual(h.ruleUsage("r2"), RuleUsage(lastMatch: base + 1, matchCount: 1))
        XCTAssertNil(h.ruleUsage("r3"))
        XCTAssertNil(h.recordRuleMatch(ruleID: "r3", at: base + 20))
        XCTAssertNil(h.recordRuleMatch(ruleID: "r1", at: base + 30))
        XCTAssertEqual(h.ruleUsage("r1"), RuleUsage(lastMatch: base + 30, matchCount: 3))
        XCTAssertEqual(h.ruleUsage("r3")?.matchCount, 1)
        h.forgetRule("r3")
        XCTAssertNil(h.ruleUsage("r3"))
        // Out-of-order older match never moves lastMatch back.
        XCTAssertNil(h.recordRuleMatch(ruleID: "r1", at: base + 5))
        XCTAssertEqual(h.ruleUsage("r1")?.lastMatch, base + 30)
    }

    func testConnectionListFilterSortPaging() throws {
        var h = try make()
        populate(&h)
        XCTAssertEqual(h.connections().count, 4)
        XCTAssertEqual(h.connections().first?.connectionID, "a2", "most recently seen first (closed at +4)")
        var f = ConnectionFilter()
        f.codeIdentity = "app.B"
        XCTAssertEqual(Set(h.connections(matching: f).map(\.connectionID)), ["b1", "b2"])
        f = ConnectionFilter()
        f.outcome = .denied
        XCTAssertEqual(h.connections(matching: f).map(\.connectionID), ["b1"])
        f = ConnectionFilter()
        f.activeOnly = true
        XCTAssertEqual(h.connections(matching: f).count, 3)
        f = ConnectionFilter()
        f.hostContains = "EXAMPLE"
        XCTAssertEqual(h.connections(matching: f).count, 3)
        f = ConnectionFilter()
        f.domain = "example.com"
        f.minTotalBytes = 1000
        XCTAssertEqual(Set(h.connections(matching: f).map(\.connectionID)), ["a1", "b2"])
        XCTAssertEqual(h.connections(sort: .totalBytesDescending, limit: 1).first?.connectionID, "b2")
        XCTAssertEqual(h.connections(sort: .firstSeenAscending, limit: 2, offset: 1).count, 2)
        XCTAssertEqual(h.connections(limit: 2, offset: 3).count, 1)
        let a2 = h.connections().first { $0.connectionID == "a2" }
        XCTAssertEqual(a2?.closedAt, base + 4)
    }

    // MARK: Hidden connections

    func testHideMovesTrafficToAnonymousAggregateConsistently() throws {
        var h = try make()
        populate(&h)
        let allBefore = h.counters(.all)
        XCTAssertEqual(h.hide(connectionIDs: ["b1", "b2", "missing"]), 2)
        XCTAssertEqual(h.counters(.all), allBefore, "total traffic is unchanged")
        XCTAssertEqual(h.counters(.process, name: "app.B"), Counters(), "process attribution removed")
        XCTAssertEqual(h.counters(.rule, name: "r2"), Counters())
        XCTAssertEqual(h.counters(.domain, name: "evil.net"), Counters())
        XCTAssertEqual(h.counters(.domain, name: "example.com").bytesIn, 1500)
        let hidden = h.counters(.hidden)
        XCTAssertEqual(hidden.bytesIn, 9000)
        XCTAssertEqual(hidden.bytesOut, 10)
        XCTAssertEqual(hidden.connections, 2)
        XCTAssertEqual(hidden.allowed + hidden.denied, 0, "verdicts are not retained for hidden traffic")
        // Windowed series agree with totals.
        XCTAssertEqual(h.counters(.hidden, windowSeconds: 60), hidden)
        XCTAssertEqual(h.counters(.process, name: "app.B", windowSeconds: 60), Counters())
        XCTAssertEqual(h.timeSeries(.hidden, from: base, to: base + 5, step: 1)[3].counters.bytesIn, 9000)
        XCTAssertEqual(h.connections().map(\.connectionID).sorted(), ["a1", "a2"])
        // Later activity of the hidden connection is aggregated, identity is not recreated.
        XCTAssertNil(h.apply(.event(dataEv(base + 10, "b2", 100, 0))))
        XCTAssertNil(h.apply(.event(openEv(base + 11, "b2", proc: "app.B", host: "files.example.com"))))
        XCTAssertEqual(h.counters(.hidden).bytesIn, 9100)
        XCTAssertEqual(h.counters(.all).bytesIn, allBefore.bytesIn + 100)
        XCTAssertEqual(h.connections().count, 2)
        XCTAssertEqual(h.counters(.process, name: "app.B"), Counters())
        // No identifying string is present in the serialized state.
        let bytes = Data(h.encodeSnapshot())
        for s in ["app.B", "tracker.evil.net", "files.example.com", "evil.net", "b1", "b2", "198.51.100.77", "198.51.100.78"] {
            XCTAssertNil(bytes.range(of: Data(s.utf8)), "\(s) must not survive hiding")
        }
        XCTAssertEqual(h.hiddenCount, 2)
        // Rule statistics are per rule, not per connection, and stay.
        XCTAssertEqual(h.ruleUsage("r2")?.matchCount, 1)
        // Released key slots are reused instead of growing the table.
        h.apply(.event(openEv(base + 20, "n1", proc: "app.N", host: "new.example.org")))
        XCTAssertEqual(h.interns[Int(CounterKind.process.rawValue)].names.count, 3)
    }

    func testHideAfterRollupSubtractsExactly() throws {
        var h = try make()
        h.apply(.event(openEv(base, "long", proc: "daemon", host: "sync.example.net", rule: "r9")))
        h.apply(.event(openEv(base, "keep", proc: "daemon", host: "sync.example.net", rule: "r9")))
        // 2 days of per-second-ish traffic from both so ledgers span every tier and get compacted.
        var t = base
        while t < base + 2 * 86_400 {
            h.apply(.event(dataEv(t, "long", 3, 1)))
            h.apply(.event(dataEv(t, "keep", 2, 2)))
            t += 37
        }
        let total = h.counters(.all)
        XCTAssertEqual(h.hide(connectionIDs: ["long"]), 1)
        let now = h.now
        let proc = h.counters(.process, name: "daemon", windowSeconds: 4 * 86_400, now: now)
        XCTAssertEqual(proc.bytesIn, (UInt64((2 * 86_400 + 36) / 37)) * 2)
        XCTAssertEqual(proc.bytesIn, h.counters(.process, name: "daemon").bytesIn, "window sum equals total, no residue in rolled-up tiers")
        XCTAssertEqual(h.counters(.all), total)
        XCTAssertEqual(h.counters(.hidden, windowSeconds: 4 * 86_400, now: now).bytesIn, h.counters(.hidden).bytesIn)
        XCTAssertEqual(h.counters(.rule, name: "r9").connections, 1)
        XCTAssertEqual(h.counters(.hidden).connections, 1)
    }

    func testHiddenDigestsExpire() throws {
        var h = try make()
        populate(&h)
        h.hide(
            matching: {
                var f = ConnectionFilter()
                f.codeIdentity = "app.B"
                return f
            }())
        XCTAssertEqual(h.hiddenCount, 2)
        h.apply(.advance(to: base + 5 * 86_400))
        XCTAssertEqual(h.hiddenCount, 0)
    }

    // MARK: Persistence

    func testSnapshotRoundTripIsExact() throws {
        var h = try make()
        populate(&h)
        h.hide(connectionIDs: ["b1"])
        h.apply(.advance(to: base + 5000))
        let d = try TrafficHistory.decodeSnapshot(h.encodeSnapshot(), configuration: HistoryConfiguration())
        XCTAssertEqual(d.encodeSnapshot(), h.encodeSnapshot())
        XCTAssertEqual(d.topProcesses(windowSeconds: nil), h.topProcesses(windowSeconds: nil))
        // Trailing garbage and truncation are rejected, never crash.
        XCTAssertThrowsError(try TrafficHistory.decodeSnapshot(h.encodeSnapshot() + [0], configuration: HistoryConfiguration()))
        let enc = h.encodeSnapshot()
        for cut in stride(from: 0, to: enc.count, by: max(1, enc.count / 40)) {
            XCTAssertThrowsError(try TrafficHistory.decodeSnapshot(Array(enc[0..<cut]), configuration: HistoryConfiguration()))
        }
        var other = HistoryConfiguration()
        other.tiers[0].retentionSeconds = 600
        XCTAssertThrowsError(try TrafficHistory.decodeSnapshot(enc, configuration: other)) { XCTAssertEqual($0 as? TrafficStatsError, .configurationMismatch) }
    }

    func testPersistentRoundTripWithJournalReplayAndCompaction() async throws {
        let dir = tempDir()
        let key = SymmetricKey(size: .bits256)
        let s1 = try PersistentTrafficHistory(directory: dir, key: key, clock: clk)
        var events: [TrafficEvent] = [openEv(base, "a", proc: "app.A"), dataEv(base + 1, "a", 10, 5), openEv(base + 2, "b", proc: "app.B")]
        var report = try await s1.ingest(events)
        XCTAssertEqual(report.accepted, 3)
        events = [dataEv(base + 3, "zzz", 1, 1)]
        report = try await s1.ingest(events)
        XCTAssertEqual(report.rejected[.unknownConnection], 1)
        try await s1.recordRuleMatch(ruleID: "r1", at: base + 4)
        let jb = await s1.journalBytes
        XCTAssertGreaterThan(jb, 8)
        let expected = await s1.history.encodeSnapshot()
        let s2 = try PersistentTrafficHistory(directory: dir, key: key, clock: clk)  // replays the journal
        let rec = await s2.recovery
        XCTAssertEqual(rec.replayedRecords, 3)
        XCTAssertEqual(rec.discardedTailBytes, 0)
        let got = await s2.history.encodeSnapshot()
        XCTAssertEqual(got, expected)
        try await s2.compact()
        let jb2 = await s2.journalBytes
        XCTAssertEqual(jb2, 8)
        let s3 = try PersistentTrafficHistory(directory: dir, key: key, clock: clk)
        let got3 = await s3.history.encodeSnapshot()
        XCTAssertEqual(got3, expected)
        // Files are owner-only ciphertext.
        for f in ["traffic.snapshot", "traffic.log"] {
            let attrs = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(f).path)
            XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        }
        let raw = try Data(contentsOf: dir.appendingPathComponent("traffic.snapshot"))
        XCTAssertNil(raw.range(of: Data("app.A".utf8)))
    }

    func testAutomaticCompactionBoundsJournal() async throws {
        let dir = tempDir()
        let key = SymmetricKey(size: .bits256)
        let s = try PersistentTrafficHistory(directory: dir, key: key, durable: false, compactionThresholdBytes: 8192, clock: clk)
        for i in 0..<400 { try await s.ingest([openEv(base + Int64(i), "c\(i)", host: "h\(i % 5).example.com"), dataEv(base + Int64(i), "c\(i)", 100, 1)]) }
        let jb = await s.journalBytes
        XCTAssertLessThan(jb, 16_000)
        let reopened = try PersistentTrafficHistory(directory: dir, key: key, clock: clk)
        let a = await reopened.history.counters(.all)
        let b = await s.history.counters(.all)
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.bytesIn, 40_000)
    }

    func testCorruptedTailIsDiscardedAndEarlierDataSurvives() async throws {
        for damage in ["garbage", "truncate", "bitflip", "partialHeader"] {
            let dir = tempDir()
            let key = SymmetricKey(size: .bits256)
            let s = try PersistentTrafficHistory(directory: dir, key: key, generationProtection: .none, clock: clk)
            try await s.ingest([openEv(base, "a"), dataEv(base, "a", 10, 0)])
            let afterTwo = await s.history.encodeSnapshot()
            let good = try Data(contentsOf: dir.appendingPathComponent("traffic.log")).count
            try await s.ingest([dataEv(base + 1, "a", 99, 0)])
            let log = dir.appendingPathComponent("traffic.log")
            var d = try Data(contentsOf: log)
            switch damage {
            case "garbage":
                d.append(contentsOf: [
                    1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37,
                    38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48
                ])
                d = d.prefix(good) + Data(d.dropFirst(good))  // keep third record intact so the garbage follows it
            case "truncate": d = d.prefix(d.count - 9)
            case "bitflip": d[d.count - 5] ^= 0x40
            default: d = d.prefix(good) + Data([0x10, 0x00])
            }
            try d.write(to: log)
            let r = try PersistentTrafficHistory(directory: dir, key: key, generationProtection: .none, clock: clk)
            let info = await r.recovery
            let snap = await r.history.encodeSnapshot()
            if damage == "garbage" {
                XCTAssertEqual(info.replayedRecords, 2)
                XCTAssertEqual(info.discardedTailBytes, 48)
                let v1 = await r.history.counters(.all).bytesIn
                XCTAssertEqual(v1, 109)
            } else {
                XCTAssertEqual(info.replayedRecords, 1, damage)
                XCTAssertGreaterThan(info.discardedTailBytes, 0, damage)
                XCTAssertEqual(snap, afterTwo, damage)
            }
            let size = try Data(contentsOf: log).count
            XCTAssertEqual(size, good + (damage == "garbage" ? (size - good) : 0), damage)
            // The recovered store keeps working and its new records survive another restart.
            try await r.ingest([dataEv(base + 2, "a", 1, 0)])
            let again = try PersistentTrafficHistory(directory: dir, key: key, generationProtection: .none, clock: clk)
            let expectIn: UInt64 = damage == "garbage" ? 110 : 11
            let v2 = await again.history.counters(.all).bytesIn
            XCTAssertEqual(v2, expectIn, damage)
            let v3 = await again.recovery.discardedTailBytes
            XCTAssertEqual(v3, 0, damage)
        }
    }

    func testFutureTimestampsAreRefusedBeforeJournaling() async throws {
        let dir = tempDir()
        let key = SymmetricKey(size: .bits256)
        let s = try PersistentTrafficHistory(directory: dir, key: key, clock: { 1_800_000_100 })
        let r = try await s.ingest([openEv(base + 100, "ok"), openEv(base + 100_000, "bogus")])
        XCTAssertEqual(r.accepted, 1)
        XCTAssertEqual(r.rejected[.timeOutOfRange], 1)
        let now = await s.history.now
        XCTAssertEqual(now, base + 100, "a bogus timestamp cannot roll the clock forward")
        await XCTAssertThrowsErrorAsync { try await s.advance(to: base + 100_000) }
        let again = try PersistentTrafficHistory(directory: dir, key: key, clock: { 1_800_000_100 })
        let n = await again.history.connectionCount
        XCTAssertEqual(n, 1)
    }

    func testWrongKeyDoesNotDamageFiles() async throws {
        let dir = tempDir()
        let key = SymmetricKey(size: .bits256)
        let s = try PersistentTrafficHistory(directory: dir, key: key, clock: clk)
        try await s.ingest([openEv(base, "a")])
        let before = try Data(contentsOf: dir.appendingPathComponent("traffic.log"))
        XCTAssertThrowsError(try PersistentTrafficHistory(directory: dir, key: SymmetricKey(size: .bits256), clock: clk)) {
            XCTAssertEqual($0 as? TrafficStatsError, .wrongKeyOrCorrupt)
        }
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("traffic.log")), before)
        XCTAssertThrowsError(try PersistentTrafficHistory(directory: tempDir(), key: SymmetricKey(size: .bits128)))
    }

    func testCrashBetweenSnapshotAndJournalResetIsSafe() async throws {
        let dir = tempDir()
        let key = SymmetricKey(size: .bits256)
        let s = try PersistentTrafficHistory(directory: dir, key: key, clock: clk)
        try await s.ingest([openEv(base, "a"), dataEv(base, "a", 10, 0)])
        try await s.ingest([dataEv(base + 1, "a", 5, 0)])
        let staleLog = try Data(contentsOf: dir.appendingPathComponent("traffic.log"))
        try await s.compact()
        try staleLog.write(to: dir.appendingPathComponent("traffic.log"))  // simulate crash before the journal swap
        let r = try PersistentTrafficHistory(directory: dir, key: key, clock: clk)
        let v4 = await r.recovery.skippedStaleRecords
        XCTAssertEqual(v4, 2)
        let v5 = await r.history.counters(.all).bytesIn
        XCTAssertEqual(v5, 15, "stale records are not applied twice")
        try await r.ingest([dataEv(base + 2, "a", 1, 0)])
        let r2 = try PersistentTrafficHistory(directory: dir, key: key, clock: clk)
        let v6 = await r2.history.counters(.all).bytesIn
        XCTAssertEqual(v6, 16)
    }

    func testRecordsCannotBeReorderedOrSpliced() async throws {
        let dir = tempDir()
        let key = SymmetricKey(size: .bits256)
        let s = try PersistentTrafficHistory(directory: dir, key: key, generationProtection: .none, clock: clk)
        try await s.ingest([openEv(base, "a")])
        try await s.ingest([dataEv(base, "a", 1, 0)])
        try await s.ingest([dataEv(base, "a", 2, 0)])
        let log = dir.appendingPathComponent("traffic.log")
        var d = try Data(contentsOf: log)
        // Swap the 2nd and 3rd records (equal length framing by construction).
        let first = 8 + 12 + Int(d[8]) + Int(d[9]) << 8
        let l2 = 12 + Int(d[first]) + Int(d[first + 1]) << 8
        let second = d.subdata(in: first..<first + l2)
        let third = d.subdata(in: first + l2..<d.count)
        d = d.prefix(first) + third + second
        try d.write(to: log)
        let r = try PersistentTrafficHistory(directory: dir, key: key, generationProtection: .none, clock: clk)
        let v7 = await r.recovery.replayedRecords
        XCTAssertEqual(v7, 1, "reordered records fail authentication")
        let v8 = await r.history.counters(.all).bytesIn
        XCTAssertEqual(v8, 0)
    }

    func testPersistentHideRemovesDetailsFromDiskState() async throws {
        let dir = tempDir()
        let key = SymmetricKey(size: .bits256)
        let s = try PersistentTrafficHistory(directory: dir, key: key, clock: clk)
        try await s.ingest([openEv(base, "secret-id", proc: "app.S", host: "private.example.org"), dataEv(base, "secret-id", 50, 5)])
        let v9 = try await s.hide(connectionIDs: ["secret-id"])
        XCTAssertEqual(v9, 1)
        let jb = await s.journalBytes
        XCTAssertEqual(jb, 8, "journal with the original detail was replaced")
        let r = try PersistentTrafficHistory(directory: dir, key: key, clock: clk)
        let h = await r.history
        XCTAssertEqual(h.connectionCount, 0)
        XCTAssertEqual(h.counters(.hidden).bytesIn, 50)
        XCTAssertEqual(h.counters(.process, name: "app.S"), Counters())
        try await r.ingest([dataEv(base + 5, "secret-id", 7, 0)])
        let r2 = try PersistentTrafficHistory(directory: dir, key: key, clock: clk)
        let v10 = await r2.history.counters(.hidden).bytesIn
        XCTAssertEqual(v10, 57, "digest survives restart and keeps aggregating")
    }

    // MARK: Performance

    func testIngestOneMillionSyntheticEvents() throws {
        var h = try make()
        let total = 1_000_000
        var events: [TrafficEvent] = []
        events.reserveCapacity(total)
        let rng = SystemRandomNumberGenerator()
        _ = rng
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func next() -> UInt64 {
            seed ^= seed << 13
            seed ^= seed >> 7
            seed ^= seed << 17
            return seed
        }
        let procs = (0..<50).map { "team.app\($0)" }
        let hosts = (0..<2000).map { "h\($0).site\($0 % 300).example.com" }
        var open: [String] = []
        var nextID = 0
        var inSum: UInt64 = 0
        var outSum: UInt64 = 0
        var t = base
        while events.count < total {
            if events.count % 7 == 0 { t += 1 }  // ~7 events per second over ~40 hours
            let r = next() % 100
            if r < 15 || open.isEmpty {
                let id = "conn-\(nextID)"
                nextID += 1
                events.append(
                    openEv(
                        t, id, proc: procs[Int(next() % 50)], host: hosts[Int(next() % 2000)], rule: "rule\(next() % 200)",
                        outcome: next() % 10 == 0 ? .denied : .allowed))
                open.append(id)
            } else if r < 25 {
                let i = Int(next() % UInt64(open.count))
                events.append(.close(at: t, connectionID: open[i]))
                open.swapAt(i, open.count - 1)
                open.removeLast()
            } else {
                let a = next() % 5000
                let b = next() % 500
                inSum += a
                outSum += b
                events.append(dataEv(t, open[Int(next() % UInt64(open.count))], a, b))
            }
        }
        let start = ContinuousClock.now
        var rejected = 0
        for e in events { if h.apply(.event(e)) != nil { rejected += 1 } }
        let elapsed = start.duration(to: .now)
        let secs = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        print(
            "PERF ingest \(total) events in \(String(format: "%.3f", secs)) s (\(Int(Double(total) / secs)) events/s), rejected=\(rejected), "
                + "connections=\(h.connectionCount), buckets=\(h.bucketCountsPerTier)"
        )
        XCTAssertEqual(rejected, 0)
        XCTAssertEqual(h.counters(.all).bytesIn, inSum)
        XCTAssertEqual(h.counters(.all).bytesOut, outSum)
        let span = h.now - base
        XCTAssertEqual(h.counters(.all, windowSeconds: span + 1).bytesIn, inSum, "all data still inside the 3 day tier")
        XCTAssertLessThanOrEqual(h.bucketCountsPerTier[0], 301)
        let q = ContinuousClock.now
        _ = h.topProcesses(windowSeconds: 3600)
        _ = h.topDomains(windowSeconds: 86_400)
        _ = h.connections(limit: 100)
        print("PERF queries (top processes 1h, top domains 1d, connection list) in \(q.duration(to: .now))")
    }
}
