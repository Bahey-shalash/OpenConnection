import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// The one-million-event run (TST-MON-03): it takes seconds, so it is tagged `.integration` and left out of `--skip IntegrationTests`.
/// It feeds one million seeded events (about 40 hours of traffic from 50 programs and 2,000 hosts) through one `TrafficHistory`,
/// then checks that nothing is rejected, that the in and out bytes of every event are still in the all-time totals and in the 3-day
/// window, and that the finest tier stays at its bound. It prints the throughput. The 50,000-event conservation test, which checks
/// the same at the key caps, stays in `TrafficHistoryTests+AllTimeTiers`.
@Suite(.tags(.integration))
struct TrafficHistoryIntegrationTests {
    private let base: Int64 = 1_800_000_000
    @Test("one million synthetic events conserve their bytes and stay bounded")
    func oneMillionSyntheticEventsConserveTheirBytesAndStayBounded() throws {
        var h = try TrafficHistory(configuration: HistoryConfiguration(), salt: Array(repeating: 7, count: 16))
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
        #expect(rejected == 0)
        #expect(h.counters(.all).bytesIn == inSum)
        #expect(h.counters(.all).bytesOut == outSum)
        let span = h.now - base
        #expect(h.counters(.all, windowSeconds: span + 1).bytesIn == inSum, "all data still inside the 3 day tier")
        #expect(h.bucketCountsPerTier[0] <= 301)
        let q = ContinuousClock.now
        _ = h.topProcesses(windowSeconds: 3600)
        _ = h.topDomains(windowSeconds: 86_400)
        _ = h.connections(limit: 100)
        print("PERF queries (top processes 1h, top domains 1d, connection list) in \(q.duration(to: .now))")
    }
}
