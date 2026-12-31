import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// Hidden connections: their traffic moves to the anonymous aggregate, exactly and consistently, and their digests expire.
extension TrafficHistoryTests {
    @Test("hide moves traffic to anonymous aggregate consistently")
    func hideMovesTrafficToAnonymousAggregateConsistently() throws {
        var h = try make()
        populate(&h)
        let allBefore = h.counters(.all)
        #expect(h.hide(connectionIDs: ["b1", "b2", "missing"]) == 2)
        #expect(h.counters(.all) == allBefore, "total traffic is unchanged")
        #expect(h.counters(.process, name: "app.B") == Counters(), "process attribution removed")
        #expect(h.counters(.rule, name: "r2") == Counters())
        #expect(h.counters(.domain, name: "evil.net") == Counters())
        #expect(h.counters(.domain, name: "example.com").bytesIn == 1500)
        let hidden = h.counters(.hidden)
        #expect(hidden.bytesIn == 9000)
        #expect(hidden.bytesOut == 10)
        #expect(hidden.connections == 2)
        #expect(hidden.allowed + hidden.denied == 0, "verdicts are not retained for hidden traffic")
        // Windowed series agree with totals.
        #expect(h.counters(.hidden, windowSeconds: 60) == hidden)
        #expect(h.counters(.process, name: "app.B", windowSeconds: 60) == Counters())
        #expect(h.timeSeries(.hidden, from: base, to: base + 5, step: 1)[3].counters.bytesIn == 9000)
        #expect(h.connections().map(\.connectionID).sorted() == ["a1", "a2"])
        // Later activity of the hidden connection is aggregated, identity is not recreated.
        #expect(h.apply(.event(dataEv(base + 10, "b2", 100, 0))) == nil)
        #expect(h.apply(.event(openEv(base + 11, "b2", proc: "app.B", host: "files.example.com"))) == nil)
        #expect(h.counters(.hidden).bytesIn == 9100)
        #expect(h.counters(.all).bytesIn == allBefore.bytesIn + 100)
        #expect(h.connections().count == 2)
        #expect(h.counters(.process, name: "app.B") == Counters())
        // No identifying string is present in the serialized state.
        let bytes = Data(h.encodeSnapshot())
        for s in ["app.B", "tracker.evil.net", "files.example.com", "evil.net", "b1", "b2", "198.51.100.77", "198.51.100.78"] {
            #expect(bytes.range(of: Data(s.utf8)) == nil, "\(s) must not survive hiding")
        }
        #expect(h.hiddenCount == 2)
        // Rule statistics are per rule, not per connection, and stay.
        #expect(h.ruleUsage("r2")?.matchCount == 1)
        // Released key slots are reused instead of growing the table.
        h.apply(.event(openEv(base + 20, "n1", proc: "app.N", host: "new.example.org")))
        #expect(h.interns[Int(CounterKind.process.rawValue)].names.count == 3)
    }

    @Test("a connection that goes on after an erase keeps its names and its destination when another one is hidden")
    func aConnectionFromBeforeAnEraseKeepsItsNames() throws {
        var h = try TrafficHistory(configuration: .allTime)
        var running = openEv(base, "running", proc: "app.A", host: "a.example.com", rule: "r1")
        #expect(h.apply(.event(running)) == nil)
        h.eraseHistory(includingRuleUsage: false)
        running.at = base + 1
        running.wasCounted = true
        running.detail = ConnectionDetail(processInstanceID: "p", startedAt: base)
        #expect(h.apply(.event(running)) == nil)
        #expect(h.apply(.event(openEv(base + 2, "secret", proc: "app.A", host: "a.example.com", rule: "r1"))) == nil)
        #expect(h.hide(connectionIDs: ["secret"]) == 1)
        // It would take the slots of the names, were they free.
        #expect(h.apply(.event(openEv(base + 3, "other", proc: "app.B", host: "b.example.org", rule: "r2"))) == nil)
        #expect(h.apply(.event(dataEv(base + 4, "running", 500, 5))) == nil)
        #expect(h.counters(.process, name: "app.A").bytesIn == 500)
        #expect(h.counters(.process, name: "app.B").bytesIn == 0)
        #expect(h.counters(.rule, name: "r2").bytesIn == 0)
        #expect(h.destinations().first { $0.host == "a.example.com" }?.bytesIn == 500)
        // Hidden itself, it leaves nothing.
        #expect(h.hide(connectionIDs: ["running"]) == 1)
        #expect(h.destinations().map(\.host) == ["b.example.org"])
        #expect(Data(h.encodeSnapshot()).range(of: Data("app.A".utf8)) == nil)
    }

    @Test("when the hidden digests are full the ones touched longest ago make room for the connection hidden now")
    func theNewestHiddenConnectionKeepsItsDigest() throws {
        var configuration = HistoryConfiguration()
        configuration.maxHiddenDigests = 2
        var h = try TrafficHistory(configuration: configuration)
        for (offset, id) in [(Int64(0), "a"), (1, "b"), (2, "c")] {
            #expect(h.apply(.event(openEv(base + offset, id, proc: "app", host: "h.example"))) == nil)
            #expect(h.hide(connectionIDs: [id]) == 1)
        }
        #expect(h.apply(.event(dataEv(base + 3, "c", 100, 0))) == nil, "its later traffic still counts, as hidden")
        #expect(h.counters(.hidden).bytesIn == 100)
        #expect(h.apply(.event(openEv(base + 4, "c", proc: "app", host: "h.example"))) == nil)
        #expect(h.connectionCount == 0, "and it does not come back")
        #expect(h.hiddenCount <= 2)
    }

    @Test("hide after rollup subtracts exactly")
    func hideAfterRollupSubtractsExactly() throws {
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
        #expect(h.hide(connectionIDs: ["long"]) == 1)
        let now = h.now
        let proc = h.counters(.process, name: "daemon", windowSeconds: 4 * 86_400, now: now)
        #expect(proc.bytesIn == (UInt64((2 * 86_400 + 36) / 37)) * 2)
        #expect(proc.bytesIn == h.counters(.process, name: "daemon").bytesIn, "window sum equals total, no residue in rolled-up tiers")
        #expect(h.counters(.all) == total)
        #expect(h.counters(.hidden, windowSeconds: 4 * 86_400, now: now).bytesIn == h.counters(.hidden).bytesIn)
        #expect(h.counters(.rule, name: "r9").connections == 1)
        #expect(h.counters(.hidden).connections == 1)
    }

    @Test("hidden digests expire")
    func hiddenDigestsExpire() throws {
        var h = try make()
        populate(&h)
        h.hide(
            matching: {
                var f = ConnectionFilter()
                f.codeIdentity = "app.B"
                return f
            }())
        #expect(h.hiddenCount == 2)
        h.apply(.advance(to: base + 5 * 86_400))
        #expect(h.hiddenCount == 0)
    }
}
