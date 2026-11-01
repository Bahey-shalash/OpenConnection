import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// The tiers past 3 days, their capped deterministic roll-up and the replay of a store under the caps (history-store-design.md,
/// section 2, plan step 5).
extension TrafficHistoryTests {
    private var t0: Int64 { 1_800_000_000 }

    private var day: Int64 { 86_400 }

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

    /// Feeds a 60-day stream through a store (a compaction a third of the way, the rest only in the journal), reopens it and checks
    /// that the replayed state equals the live one byte for byte. Returns the live state.
    private func replayed(_ configuration: HistoryConfiguration) async throws -> TrafficHistory {
        let dir = try scratch.storeDirectory()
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
        #expect(bucketSum(live, .process).bytesIn > 0)
        let reopened = try PersistentTrafficHistory(
            directory: dir, key: key, configuration: configuration, durable: false, compactionThresholdBytes: 1 << 30, clock: clock)
        let recovery = await reopened.recovery
        #expect(recovery.replayedRecords > 10)
        #expect(recovery.foldedNames == live.foldedNames)
        let replayed = await reopened.history
        #expect(replayed.encodeSnapshot() == live.encodeSnapshot(), "replay builds the same state byte for byte")
        return live
    }

    @Test("400 days conserve every byte across the tiers")
    func fourHundredDaysConserveEveryByteAcrossTheTiers() throws {
        var h = try TrafficHistory(configuration: capped, salt: Array(repeating: 1, count: 16))
        var bytesIn: UInt64 = 0
        var connections: UInt64 = 0
        for e in stream(days: 400, step: 900, names: 60) {
            #expect(h.apply(.event(e)) == nil)
            bytesIn += e.bytesIn
            if e.kind == .open { connections += 1 }
        }
        #expect(h.counters(.all).bytesIn == bytesIn)
        // The forever tier keeps everything, so the buckets of every kind (with "(other)") add up to what came in.
        for kind in [CounterKind.all, .process, .host, .domain, .rule] {
            let sum = bucketSum(h, kind)
            #expect(sum.bytesIn == bytesIn, "\(kind)")
            #expect(sum.connections == connections, "\(kind)")
        }
        #expect(h.counters(.all, windowSeconds: 1_000 * day).bytesIn == bytesIn, "an all-time window reads every tier")
        #expect((h.top(.process, windowSeconds: 1_000 * day, limit: 100).first { $0.name == "(other)" }?.counters.bytesIn ?? 0) > 0)
    }

    @Test("buckets per tier and keys per bucket stay bounded")
    func bucketsPerTierAndKeysPerBucketStayBounded() throws {
        var h = try TrafficHistory(configuration: capped, salt: Array(repeating: 1, count: 16))
        for e in stream(days: 420, step: 900, names: 60) { h.apply(.event(e)) }
        let counts = h.bucketCountsPerTier
        let specs = capped.tiers
        for (i, spec) in specs.enumerated() where !spec.keepsForever {
            #expect(counts[i] <= Int(spec.retentionSeconds / spec.bucketSeconds) + 1, "tier \(i)")
        }
        #expect(counts[6] <= Int(420 / 30) + 1, "the forever tier grows one bucket per 30 days")
        for (i, spec) in specs.enumerated() {
            guard let cap = spec.bucketKeyCap else { continue }
            for bucket in h.tiers[i].buckets.values {
                for kind in [CounterKind.process, .host, .domain, .rule] {
                    #expect(TierBuckets.namedKeys(of: kind, in: bucket) <= cap, "tier \(i) \(kind)")
                }
            }
        }
    }

    @Test("journal replay equals the live state under the caps and the sweep")
    func journalReplayEqualsTheLiveStateUnderTheCapsAndTheSweep() async throws {
        // Without the destination table the drifting names fill the tables and the sweep folds them; with it, the sweep first drops
        // the pairs that hold them (`DestinationSweepTests`).
        var sweeping = capped
        sweeping.maxKeysPerKind = 40
        sweeping.maxDestinations = 0
        let swept = try await replayed(sweeping)
        #expect(swept.foldedNames > 0, "the stream fills the key tables")
        var withDestinations = capped
        withDestinations.maxDestinations = 200
        let paired = try await replayed(withDestinations)
        #expect(paired.evictedDestinations > 0, "the stream fills the destination table")
    }

    /// A late event older than 3 days lands in the hour tier instead of being refused (a named difference of the seven tiers).
    @Test("an event older than three days lands in the hour tier")
    func anEventOlderThanThreeDaysLandsInTheHourTier() throws {
        var h = try TrafficHistory(configuration: .allTime)
        #expect(h.apply(.event(.open(at: t0 + 5 * day, connectionID: "c", codeIdentity: "/p", outcome: .allowed))) == nil)
        #expect(h.apply(.event(.data(at: t0, connectionID: "c", bytesIn: 3, bytesOut: 0))) == nil)
        #expect((h.tiers[4].buckets[floorDiv(t0, 3_600)]?[UserTrafficHistory.allKey]?.bytesIn) == 3)
        var old = try TrafficHistory()
        #expect(old.apply(.event(.open(at: t0 + 5 * day, connectionID: "c", codeIdentity: "/p", outcome: .allowed))) == nil)
        #expect(old.apply(.event(.data(at: t0, connectionID: "c", bytesIn: 3, bytesOut: 0))) == .tooOld)
    }

    @Test("fifty thousand events conserve their bytes")
    func fiftyThousandEventsConserveTheirBytes() throws {
        var h = try TrafficHistory(configuration: capped, salt: Array(repeating: 1, count: 16))
        var bytes: UInt64 = 0
        let events = stream(days: 50, step: 230, names: 400)
        #expect(events.count >= 50_000)
        for e in events {
            #expect(h.apply(.event(e)) == nil)
            bytes += e.bytesIn + e.bytesOut
        }
        #expect(h.counters(.all).totalBytes == bytes)
        #expect(bucketSum(h, .all).totalBytes == bytes)
        #expect(bucketSum(h, .process).totalBytes == bytes)
        #expect(bucketSum(h, .host).totalBytes == bytes)
    }
}
