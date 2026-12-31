import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// The size budget of a seven-tier partition (history-store-design.md, section 2 B, plan step 5): a 30-day typical profile stays
/// under 40 MB, and the worst case at the key caps is printed per tier.
struct UserTrafficHistoryTests {
    private var t0: Int64 { 1_800_000_000 }

    private var day: Int64 { 86_400 }

    private var megabyte: Double { 1_048_576.0 }

    /// 27 quiet days of 120 connections an hour (30 programs, 1,500 new hosts a day on 400 sites, 50 rules: about 360 keys an
    /// hour and 1,500 a day), then 3 busy days of a connection every 5 seconds, which fill the 50,000 rows.
    private func typicalProfile() -> [TrafficEvent] {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        var events: [TrafficEvent] = []
        var n = 0
        var at = t0
        while at < t0 + 30 * day {
            seed ^= seed << 13
            seed ^= seed >> 7
            seed ^= seed << 17
            let r = seed
            let today = UInt64((at - t0) / day)
            let host = today * 1_500 + (r >> 8) % 1_500
            let id = "00000000-0000-4000-8000-\(String(format: "%012d", n))"
            events.append(
                .open(
                    at: at, connectionID: id, codeIdentity: "/Applications/App\(r % 30).app/Contents/MacOS/App\(r % 30)",
                    host: "h\(host).site\(host % 400).com", remoteAddress: "198.51.100.\(r % 250)", remotePort: 443, ruleID: "rule-\((r >> 30) % 50)",
                    outcome: r % 9 == 0 ? .denied : .allowed))
            events.append(.data(at: at + 1, connectionID: id, bytesIn: (r >> 20) % 50_000, bytesOut: (r >> 40) % 5_000))
            events.append(.close(at: at + 2, connectionID: id))
            n += 1
            at += at < t0 + 27 * day ? 30 : 5
        }
        return events
    }

    @Test("thirty day typical profile stays under the budget")
    func thirtyDayTypicalProfileStaysUnderTheBudget() throws {
        var history = try UserTrafficHistory(configuration: .allTime, salt: Array(repeating: 1, count: 16))
        for e in typicalProfile() { history.apply(.event(e)) }
        let size = history.encodeSnapshot().count
        var tiers = ""
        for (i, tier) in history.tiers.enumerated() {
            var w = ByteWriter()
            tier.encode(into: &w)
            tiers += String(format: " tier %d: %.2f MB (%d buckets);", i + 1, Double(w.bytes.count) / megabyte, tier.buckets.count)
        }
        print(
            String(
                format: "Typical 30-day partition: %.2f MB, %d rows, %d destinations;", Double(size) / megabyte, history.connectionCount,
                history.destinations.entries.count) + tiers)
        #expect(history.connectionCount > 45_000, "the rows are near their cap of 50,000 (a full table drops a tenth)")
        #expect(size < 40 * 1_048_576)
    }

    @Test("the worst case at the key caps still decodes and is printed")
    func worstCaseAtTheKeyCapsStillDecodesAndIsPrinted() throws {
        let configuration = HistoryConfiguration.allTime
        var lines: [String] = []
        for (i, spec) in configuration.tiers.enumerated() {
            guard let cap = spec.bucketKeyCap else { continue }
            // One full bucket: the cap of named keys for each of the four named kinds, their "(other)" keys, `all` and `hidden`.
            var bucket: [UInt32: Counters] = [:]
            let big = Counters(bytesIn: 1 << 40, bytesOut: 1 << 36, connections: 1 << 20, allowed: 1 << 20, denied: 1 << 12)
            for kind in CounterKind.allCases {
                let slots = kind.isSingleKey ? 0...0 : 0...cap
                for slot in slots { bucket[UserTrafficHistory.key(kind, UInt32(slot) * 997 % 100_000)] = big }
            }
            var tier = TierBuckets()
            tier.buckets[1] = CounterMap(bucket)
            var w = ByteWriter()
            tier.encode(into: &w)
            let perBucket = Double(w.bytes.count)
            if spec.keepsForever {
                lines.append(String(format: "tier %d: %.2f MB per year (%.0f buckets)", i + 1, perBucket * 365 / 30 / megabyte, 365.0 / 30))
            } else {
                let buckets = Double(spec.retentionSeconds / spec.bucketSeconds)
                lines.append(String(format: "tier %d: %.2f MB (%.0f buckets)", i + 1, perBucket * buckets / megabyte, buckets))
            }
            #expect(bucket.count <= TierBuckets.maxEntries(under: .perKind(cap)), "a full bucket still decodes")
        }
        print("Worst case at the key caps: " + lines.joined(separator: ", "))
        #expect(lines.count == 3)
    }
}
