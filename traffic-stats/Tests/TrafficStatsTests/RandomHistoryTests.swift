import Foundation
import Testing

@testable import TrafficStats

struct RandomHistorySeed: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Seeded random events and hides, small caps included: every count stays in one bucket under one key of each kind, and a reloaded
/// snapshot goes on like the live history.
@Suite struct RandomHistoryTests {
    static func configuration(small: Bool) -> HistoryConfiguration {
        var c = HistoryConfiguration()
        c.tiers = [
            TierSpec(bucketSeconds: 1, retentionSeconds: 20), TierSpec(bucketSeconds: 10, retentionSeconds: 100),
            TierSpec(bucketSeconds: 50, retentionSeconds: 500, bucketKeyCap: small ? 2 : 100, foldsSweptNames: true),
            .forever(bucketSeconds: 500, bucketKeyCap: small ? 3 : 100)
        ]
        c.maxKeysPerKind = small ? 6 : 1000
        c.maxKeysPerBucket = small ? 8 : 1000
        c.maxDestinations = small ? 7 : 1000
        c.maxConnections = small ? 12 : 1000
        c.connectionRetentionSeconds = 120
        c.maxHiddenDigests = small ? 5 : 1000
        return c
    }

    static func operation(_ g: inout RandomHistorySeed, now: inout Int64) -> HistoryOperation {
        now += Int64.random(in: 0...12, using: &g) * (Int.random(in: 0..<20, using: &g) == 0 ? 20 : 1)
        let at = max(0, now - (Int.random(in: 0..<8, using: &g) == 0 ? Int64.random(in: 0...200, using: &g) : 0))
        let id = "c\(Int.random(in: 0..<30, using: &g))"
        let user = UInt32.random(in: 0...1, using: &g)
        switch Int.random(in: 0..<10, using: &g) {
        case 0..<4:
            let n = Int.random(in: 0..<9, using: &g)
            return .event(
                .open(
                    at: at, connectionID: id, codeIdentity: "p\(Int.random(in: 0..<9, using: &g))", host: n == 0 ? nil : "h\(n).example\(n % 3).com",
                    remoteAddress: "1.2.3.\(n)", remotePort: 443, ruleID: Bool.random(using: &g) ? "r\(n)" : nil,
                    outcome: Bool.random(using: &g) ? .allowed : .denied, userID: user))
        case 4..<7:
            return .event(.data(at: at, connectionID: id, bytesIn: .random(in: 0...50, using: &g), bytesOut: .random(in: 0...50, using: &g), userID: user))
        case 7: return .event(.close(at: at, connectionID: id, userID: user))
        case 8: return .advance(to: at)
        default: return .event(.data(at: at, connectionID: id, bytesIn: 1, bytesOut: 0, userID: user))
        }
    }

    /// Every byte and connection is in exactly one bucket, under one key of each kind it has.
    static func check(_ h: TrafficHistory, _ note: String) -> String? {
        for (user, p) in h.partitions {
            var sums: [UInt32: Counters] = [:]
            for tier in p.tiers { for bucket in tier.buckets.values { for (k, c) in bucket { sums[k, default: Counters()].add(c) } } }
            for kind in CounterKind.allCases {
                var buckets = Counters()
                var totals = Counters()
                for (k, c) in sums where UserTrafficHistory.kindOf(k) == kind { buckets.add(c) }
                for (k, c) in p.totals where UserTrafficHistory.kindOf(k) == kind { totals.add(c) }
                if buckets.bytesIn != totals.bytesIn || buckets.bytesOut != totals.bytesOut || buckets.connections != totals.connections {
                    return "\(note) user \(user) kind \(kind): buckets \(buckets) totals \(totals)"
                }
            }
            for (k, c) in sums where UserTrafficHistory.isNamed(k) {
                let total = p.totals[k] ?? Counters()
                guard total.bytesIn < c.bytesIn || total.connections < c.connections else { continue }
                return "\(note) user \(user) key \(k) \(p.name(of: k)): bucket \(c) total \(total)"
            }
            for (k, _) in p.totals where UserTrafficHistory.isNamed(k) && p.name(of: k).isEmpty { return "\(note) total of a free slot" }
            for (key, entry) in p.destinations.entries {
                let rule = entry.ruleKey == UserTrafficHistory.none ? "-" : p.name(of: entry.ruleKey)
                if p.name(of: key.process).isEmpty || p.name(of: key.host).isEmpty || rule.isEmpty {
                    return "\(note) destination of a free slot"
                }
            }
            for (id, row) in p.connections {
                if row.hostKey != UserTrafficHistory.none, p.name(of: row.hostKey).isEmpty { return "\(note) row \(id) of a free slot" }
                if let host = row.host, row.hostKey & UserTrafficHistory.slotMask != 0, p.name(of: row.hostKey) != host {
                    return "\(note) row \(id) host \(host) counted as \(p.name(of: row.hostKey))"
                }
                if row.processKey & UserTrafficHistory.slotMask != 0, p.name(of: row.processKey) != row.codeIdentity {
                    return "\(note) row \(id) program \(row.codeIdentity) counted as \(p.name(of: row.processKey))"
                }
            }
        }
        return nil
    }

    @Test(arguments: [false, true])
    func everyCountStaysInOneBucket(small: Bool) throws {
        for seed in 0..<16 {
            var g = RandomHistorySeed(state: UInt64(seed))
            var h = try TrafficHistory(configuration: Self.configuration(small: small), salt: Array(repeating: 1, count: 16))
            var now: Int64 = 1000
            var copy: TrafficHistory?
            for step in 0..<200 {
                if Int.random(in: 0..<15, using: &g) == 0 {
                    let ids = (0..<3).map { _ in "c\(Int.random(in: 0..<30, using: &g))" }
                    h.hide(connectionIDs: ids)
                    copy?.hide(connectionIDs: ids)
                } else {
                    let op = Self.operation(&g, now: &now)
                    let a = h.apply(op)
                    if copy != nil {
                        let b = copy!.apply(op)
                        try #require(a == b, "seed \(seed) step \(step) \(op) after reload")
                    }
                }
                if let why = Self.check(h, "seed \(seed) step \(step)") { try #require(Bool(false), "\(why)") }
                if Int.random(in: 0..<40, using: &g) == 0, h.users.count == 2 {
                    h.endNameSweepPauses()
                    copy = try TrafficHistory.decodeSnapshot(h.encodeSnapshot(), configuration: h.configuration)
                }
                if let copy {
                    try #require(copy.encodeSnapshot().count == h.encodeSnapshot().count, "seed \(seed) step \(step) reload diverges")
                    try #require(copy.top(.host, windowSeconds: nil, limit: 100) == h.top(.host, windowSeconds: nil, limit: 100), "seed \(seed) step \(step)")
                    let (old, new) = (copy.top(.process, windowSeconds: 400, limit: 100), h.top(.process, windowSeconds: 400, limit: 100))
                    try #require(old == new, "seed \(seed) step \(step)")
                    try #require(copy.connections() == h.connections(), "seed \(seed) step \(step)")
                }
            }
        }
    }
}
