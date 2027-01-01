import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// `TrafficHistory`: the tiers and their roll-up, the counters and queries, hidden connections and the snapshot. The topics that
/// need more setup are extensions in `TrafficHistoryTests+<Topic>.swift`.
struct TrafficHistoryTests {
    let scratch = ScratchFolder("traffic")
    let base: Int64 = 1_800_000_000  // aligned to 600 s: 1_800_000_000 / 600 = 3_000_000

    init() async throws { try await GoldenRecording.shared.recordOnce() }

    func make(_ cfg: HistoryConfiguration = HistoryConfiguration(), salt: UInt8 = 7) throws -> TrafficHistory {
        try TrafficHistory(configuration: cfg, salt: Array(repeating: salt, count: 16))
    }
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

    @Test("default tiers match vendor file names")
    func defaultTiersMatchVendorFileNames() throws {
        let t = HistoryConfiguration().tiers
        #expect(t.map(\.bucketSeconds) == [1, 10, 60, 600])
        #expect(t.map(\.retentionSeconds) == [300, 3600, 86_400, 259_200])
    }

    @Test("an invalid configuration is rejected")
    func invalidConfigurationIsRejected() {
        var c = HistoryConfiguration()
        c.tiers = [TierSpec(bucketSeconds: 10, retentionSeconds: 100), TierSpec(bucketSeconds: 15, retentionSeconds: 300)]
        #expect(throws: (any Error).self) { try TrafficHistory(configuration: c) }
        c.tiers = []
        #expect(throws: (any Error).self) { try TrafficHistory(configuration: c) }
        c = HistoryConfiguration()
        c.tiers[1].retentionSeconds = 250
        #expect(throws: (any Error).self) { try TrafficHistory(configuration: c) }
        c = HistoryConfiguration()
        c.tiers[0].bucketSeconds = 7
        #expect(throws: (any Error).self) { try TrafficHistory(configuration: c) }
    }

    @Test("roll up preserves totals across tiers")
    func rollUpPreservesTotalsAcrossTiers() throws {
        var h = try make()
        h.apply(.event(openEv(base, "c1")))
        // One data event per second for 2 hours; each 100 in / 10 out.
        for s in 0..<7200 { #expect(h.apply(.event(dataEv(base + Int64(s), "c1", 100, 10))) == nil) }
        let now = h.now
        #expect(now == base + 7199)
        // Tier occupancy is bounded by retention / bucket size.
        let b = h.bucketCountsPerTier
        #expect(b[0] <= 301)
        #expect(b[1] <= 361)
        #expect(b[2] > 0)
        // Sum over the full retained span equals total: nothing lost or double counted by roll-up.
        let all = h.counters(.all, windowSeconds: 3 * 86_400)
        #expect(all.bytesIn == 720_000)
        #expect(all.bytesOut == 72_000)
        #expect(all.connections == 1)
        #expect(h.counters(.all) == all)
        // Recent minute is exact at 1 s resolution.
        #expect(h.counters(.process, name: "team.app", windowSeconds: 60).bytesIn == 6000)
        // Series regrouped to 60 s is consistent with the finer data.
        let s = h.timeSeries(.process, name: "team.app", from: now - 3599, to: now, step: 60)
        #expect(s.reduce(0) { $0 + $1.counters.bytesIn } == 360_000)
    }

    @Test("boundary rollover between tier 0 and tier 1")
    func boundaryRolloverBetweenTier0AndTier1() throws {
        var h = try make()
        h.apply(.event(openEv(base, "c1")))
        h.apply(.event(dataEv(base + 5, "c1", 5, 0)))  // same 10 s bucket as +0, different 1 s bucket
        #expect(h.bucketCountsPerTier[0] == 2)
        // Second +5 ends at +6; it leaves tier 0 when now - 300 >= base + 6, i.e. now = base + 306.
        h.apply(.advance(to: base + 305))
        #expect(h.bucketCountsPerTier[0] == 1, "second +5 still retained; +0 already folded")
        #expect((h.tiers[1].buckets[floorDiv(base, 10)]?[TrafficHistory.allKey]?.connections) == 1)
        h.apply(.advance(to: base + 306))
        #expect(h.bucketCountsPerTier[0] == 0)
        #expect(h.bucketCountsPerTier[1] == 1, "+0 and +10 share the 10 s bucket after roll-up")
        #expect((h.tiers[1].buckets[floorDiv(base, 10)]?[TrafficHistory.allKey]?.bytesIn) == 5)
        #expect(h.counters(.all).bytesIn == 5)
    }

    @Test("late event lands in coarser tier and too old is rejected")
    func lateEventLandsInCoarserTierAndTooOldIsRejected() throws {
        var h = try make()
        h.apply(.event(openEv(base, "c1")))
        h.apply(.advance(to: base + 1000))
        #expect(h.apply(.event(dataEv(base + 100, "c1", 7, 0))) == nil)  // 900 s old: tier 1
        #expect(h.tiers[1].buckets[floorDiv(base + 100, 10)] != nil)
        h.apply(.advance(to: base + 3 * 86_400 + 5_000))
        h.apply(.event(openEv(base + 3 * 86_400 + 5_000, "c2")))
        #expect(h.apply(.event(dataEv(base, "c2", 1, 1))) == .tooOld)
    }

    @Test("retention evicts buckets details and keeps totals")
    func retentionEvictsBucketsDetailsAndKeepsTotals() throws {
        var h = try make()
        h.apply(.event(openEv(base, "c1")))
        h.apply(.event(dataEv(base, "c1", 10, 20)))
        h.apply(.event(.close(at: base + 1, connectionID: "c1")))
        h.apply(.advance(to: base + 3 * 86_400 + 700))
        #expect(h.bucketCountsPerTier == [0, 0, 0, 0])
        #expect(h.counters(.all, windowSeconds: 4 * 86_400).totalBytes == 0, "series aged out of the last tier")
        #expect(h.counters(.all).totalBytes == 30, "all-time totals survive")
        #expect(h.connectionCount == 0, "closed detail expired after the detail retention")
    }

    @Test("memory stays bounded over long run")
    func memoryStaysBoundedOverLongRun() throws {
        var h = try make()
        for s in stride(from: 0, to: 6 * 86_400, by: 7) {
            let t = base + Int64(s)
            h.apply(.event(openEv(t, "c\(s)", proc: "p\(s % 13)", host: "h\(s % 97).example.org")))
            h.apply(.event(dataEv(t, "c\(s)", 10, 1)))
            h.apply(.event(.close(at: t, connectionID: "c\(s)")))
        }
        let b = h.bucketCountsPerTier
        #expect(b[0] <= 301)
        #expect(b[1] <= 361)
        #expect(b[2] <= 1441)
        #expect(b[3] <= 433)
        #expect(h.connectionCount <= 3 * 86_400 / 7 + 100)
    }

    /// The filter opens a connection again that runs on after the service restarted. It stays one row and one connection.
    @Test("a connection opened again after its close goes on in the same row")
    func aConnectionOpenedAgainGoesOnInTheSameRow() throws {
        var h = try make()
        #expect(h.apply(.event(openEv(base, "c1"))) == nil)
        #expect(h.apply(.event(.data(at: base, connectionID: "c1", bytesIn: 10, bytesOut: 1))) == nil)
        #expect(h.apply(.event(.close(at: base + 1, connectionID: "c1"))) == nil)
        #expect(h.apply(.event(.data(at: base + 2, connectionID: "c1", bytesIn: 5, bytesOut: 5))) == .closedConnection)
        var other = openEv(base + 3, "c1")
        other.remotePort = 1
        #expect(h.apply(.event(other)) == .duplicateOpen, "another connection under a used identifier")
        #expect(h.apply(.event(openEv(base + 3, "c1"))) == nil)
        #expect(h.apply(.event(openEv(base + 3, "c1"))) == .duplicateOpen)
        #expect(h.apply(.event(.data(at: base + 4, connectionID: "c1", bytesIn: 20, bytesOut: 2))) == nil)
        let row = h.connections(limit: 10).first
        #expect(h.connections(limit: 10).count == 1)
        #expect(row?.bytesIn == 30 && row?.bytesOut == 3)
        #expect(h.counters(.all).connections == 1)
    }

    @Test("forward jump and invalid events rejected")
    func forwardJumpAndInvalidEventsRejected() throws {
        var h = try make()
        h.apply(.event(openEv(base, "c1")))
        #expect(h.apply(.event(openEv(40_000_000_000, "c2"))) == .invalid, "beyond year 3000")
        #expect(h.apply(.event(openEv(-5, "c3"))) == .invalid)
        #expect(h.apply(.event(dataEv(base, "nope", 1, 1))) == .unknownConnection)
        #expect(h.apply(.event(openEv(base, "c1"))) == .duplicateOpen)
        h.apply(.event(.close(at: base, connectionID: "c1")))
        #expect(h.apply(.event(dataEv(base, "c1", 1, 1))) == .closedConnection)
        #expect(h.counters(.all).totalBytes == 0, "rejected events change nothing")
    }

    @Test("counters add up per process, domain, host, rule and outcome")
    func countersAddUpPerProcessDomainHostRuleAndOutcome() throws {
        var h = try make()
        populate(&h)
        #expect(h.counters(.process, name: "app.A").bytesIn == 1500)
        #expect(h.counters(.process, name: "app.A").connections == 2)
        #expect(h.counters(.process, name: "app.B").denied == 1)
        #expect(h.counters(.process, name: "app.B").allowed == 1)
        #expect(h.counters(.domain, name: "example.com").bytesIn == 10_500)
        #expect(h.counters(.domain, name: "example.com").connections == 3)
        #expect(h.counters(.host, name: "api.example.com").bytesOut == 50)
        #expect(h.counters(.rule, name: "r2").denied == 1)
        #expect(h.counters(.rule, name: "r1").connections == 2)
        #expect(h.counters(.all).connections == 4)
        #expect(h.counters(.all).allowed == 3)
        #expect(h.counters(.all).denied == 1)
        #expect(h.counters(.process, name: "unknown") == Counters())
    }

    @Test("top processes and domains are ranked over each window")
    func topProcessesAndDomainsAreRankedOverEachWindow() throws {
        var h = try make()
        populate(&h)
        var top = h.topProcesses(windowSeconds: 60)
        #expect(top.map(\.name) == ["app.B", "app.A"])
        top = h.topProcesses(windowSeconds: nil, metric: .bytesOut, limit: 1)
        #expect(top.first?.name == "app.A")
        #expect(h.topDomains(windowSeconds: 60, limit: 5).first?.name == "example.com")
        #expect(h.topProcesses(windowSeconds: 60, metric: .connections).count == 2)
        // A window that ends before the traffic excludes it.
        #expect(h.topProcesses(windowSeconds: 1, now: base - 100).isEmpty)
        // Later activity pushes old traffic out of a short window but not out of all-time.
        h.apply(.event(openEv(base + 500, "c9", proc: "app.C", host: "x.org", rule: nil)))
        h.apply(.event(dataEv(base + 500, "c9", 1, 1)))
        #expect(h.topProcesses(windowSeconds: 30).map(\.name) == ["app.C"])
        #expect(h.topProcesses(windowSeconds: nil).count == 3)
    }

    @Test("time series fills gaps and regroups")
    func timeSeriesFillsGapsAndRegroups() throws {
        var h = try make()
        populate(&h)
        let s = h.timeSeries(.process, name: "app.A", from: base, to: base + 4, step: 1)
        #expect(s.count == 5)
        #expect(s[2].counters.bytesIn == 1000)
        #expect(s[3].counters.bytesIn == 500)
        #expect(s[4].counters.bytesIn == 0)
        let coarse = h.timeSeries(.process, name: "app.A", from: base, to: base + 59, step: 60)
        #expect(coarse.count == 1)
        #expect(coarse[0].counters.bytesIn == 1500)
        #expect(h.timeSeries(.process, name: "ghost", from: base, to: base + 5, step: 1).isEmpty)
        #expect(h.timeSeries(.all, from: base, to: base + 4, step: 2, fillGaps: false).count == 2)
    }

    @Test("rule usage counts matches and keeps the latest")
    func ruleUsageCountsMatchesAndKeepsTheLatest() throws {
        var h = try make()
        populate(&h)
        #expect(h.ruleUsage("r1") == RuleUsage(lastMatch: base, matchCount: 2))
        #expect(h.ruleUsage("r2") == RuleUsage(lastMatch: base + 1, matchCount: 1))
        #expect(h.ruleUsage("r3") == nil)
        #expect(h.recordRuleMatch(ruleID: "r3", at: base + 20) == nil)
        #expect(h.recordRuleMatch(ruleID: "r1", at: base + 30) == nil)
        #expect(h.ruleUsage("r1") == RuleUsage(lastMatch: base + 30, matchCount: 3))
        #expect(h.ruleUsage("r3")?.matchCount == 1)
        h.forgetRules(["r3"])
        #expect(h.ruleUsage("r3") == nil)
        // Out-of-order older match never moves lastMatch back.
        #expect(h.recordRuleMatch(ruleID: "r1", at: base + 5) == nil)
        #expect(h.ruleUsage("r1")?.lastMatch == base + 30)
    }

    @Test("the connection list finds a part of an address, a helper or a name that was claimed, and a direction")
    func connectionListFindsWhatARowIsKnownBy() throws {
        var h = try make()
        func open(_ id: String, address: String, via: String? = nil, detail: ConnectionDetail? = nil) {
            let event = TrafficEvent.open(
                at: base, connectionID: id, codeIdentity: "app.A", host: "a.example.com", remoteAddress: address, outcome: .allowed, via: via, detail: detail)
            h.apply(.event(event))
        }
        open("old version", address: "192.0.2.7")
        open("in", address: "198.51.100.1", detail: ConnectionDetail(processInstanceID: "1", direction: .incoming, startedAt: base))
        open(
            "out", address: "198.51.100.2", via: "/usr/bin/ssh",
            detail: ConnectionDetail(processInstanceID: "2", assertedHostname: "claimed.example.net", startedAt: base))
        func found(_ change: (inout ConnectionFilter) -> Void) -> Set<String> {
            var filter = ConnectionFilter()
            change(&filter)
            return Set(h.connections(matching: filter).map(\.connectionID))
        }
        #expect(found { $0.text = "198.51.100." } == ["in", "out"])
        #expect(found { $0.text = "bin/SSH" } == ["out"])
        #expect(found { $0.text = "claimed" } == ["out"])
        #expect(found { $0.text = "192.0.2.8" }.isEmpty)
        #expect(found { $0.direction = .incoming } == ["in"])
        #expect(found { $0.direction = .outgoing } == ["out"], "a row of an old version is neither")
    }

    @Test("the connection list filters, sorts and pages")
    func connectionListFiltersSortsAndPages() throws {
        var h = try make()
        populate(&h)
        #expect(h.connections().count == 4)
        #expect(h.connections().first?.connectionID == "a2", "most recently seen first (closed at +4)")
        var f = ConnectionFilter()
        f.codeIdentity = "app.B"
        #expect(Set(h.connections(matching: f).map(\.connectionID)) == ["b1", "b2"])
        f = ConnectionFilter()
        f.outcome = .denied
        #expect(h.connections(matching: f).map(\.connectionID) == ["b1"])
        f = ConnectionFilter()
        f.activeOnly = true
        #expect(h.connections(matching: f).count == 3)
        f = ConnectionFilter()
        f.hostContains = "EXAMPLE"
        #expect(h.connections(matching: f).count == 3)
        f = ConnectionFilter()
        f.text = "APP.b"
        #expect(Set(h.connections(matching: f).map(\.connectionID)) == ["b1", "b2"], "a part of the program")
        f = ConnectionFilter()
        f.domain = "example.com"
        f.minTotalBytes = 1000
        #expect(Set(h.connections(matching: f).map(\.connectionID)) == ["a1", "b2"])
        #expect(h.connections(sort: .totalBytesDescending, limit: 1).first?.connectionID == "b2")
        #expect(h.connections(sort: .firstSeenAscending, limit: 2, offset: 1).count == 2)
        #expect(h.connections(limit: 2, offset: 3).count == 1)
        let a2 = h.connections().first { $0.connectionID == "a2" }
        #expect(a2?.closedAt == base + 4)
    }

    @Test("snapshot round trip is exact")
    func snapshotRoundTripIsExact() throws {
        var h = try make()
        populate(&h)
        h.hide(connectionIDs: ["b1"])
        h.apply(.advance(to: base + 5000))
        let d = try TrafficHistory.decodeSnapshot(h.encodeSnapshot(), configuration: HistoryConfiguration())
        #expect(d.encodeSnapshot() == h.encodeSnapshot())
        #expect(d.topProcesses(windowSeconds: nil) == h.topProcesses(windowSeconds: nil))
        // Trailing garbage and truncation are rejected, never crash.
        #expect(throws: (any Error).self) { try TrafficHistory.decodeSnapshot(h.encodeSnapshot() + [0], configuration: HistoryConfiguration()) }
        let enc = h.encodeSnapshot()
        for cut in stride(from: 0, to: enc.count, by: max(1, enc.count / 40)) {
            #expect(throws: (any Error).self) { try TrafficHistory.decodeSnapshot(Array(enc[0..<cut]), configuration: HistoryConfiguration()) }
        }
        var other = HistoryConfiguration()
        other.tiers[0].retentionSeconds = 600
        #expect(throws: TrafficStatsError.configurationMismatch) { try TrafficHistory.decodeSnapshot(enc, configuration: other) }
    }
}
