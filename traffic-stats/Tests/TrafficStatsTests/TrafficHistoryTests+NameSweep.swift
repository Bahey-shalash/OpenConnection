import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// The name sweep (history-store-design.md, section 2 and the decision after plan step 5): the least used old names fold into
/// "(other)", and when every old name is held by a destination pair the least recently seen pairs go first.
extension TrafficHistoryTests {
    private var t0: Int64 { 1_800_000_000 }

    private var day: Int64 { 86_400 }

    /// Short tiers so names leave the protected ones quickly, ten names per kind, and room for every pair.
    private var configuration: HistoryConfiguration {
        var configuration = HistoryConfiguration()
        configuration.tiers = [
            TierSpec(bucketSeconds: 1, retentionSeconds: 10), TierSpec(bucketSeconds: 10, retentionSeconds: 100),
            TierSpec(bucketSeconds: 100, retentionSeconds: 1_000, bucketKeyCap: 50, foldsSweptNames: true),
            .forever(bucketSeconds: 1_000, bucketKeyCap: 50)
        ]
        configuration.maxKeysPerKind = 11
        configuration.maxDestinations = 100
        configuration.connectionRetentionSeconds = 20
        return configuration
    }

    @Test("name sweep folds the least used old names and keeps recent ones")
    func nameSweepFoldsTheLeastUsedOldNamesAndKeepsRecentOnes() throws {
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
            #expect(h.apply(.event(.open(at: at, connectionID: id, codeIdentity: process, outcome: .allowed))) == nil)
            #expect(h.apply(.event(.data(at: at, connectionID: id, bytesIn: bytes, bytesOut: 0))) == nil)
            #expect(h.apply(.event(.close(at: at, connectionID: id))) == nil)
        }
        // Ten old names, the busier the higher the number.
        for i in 1...10 { connect("old\(i)", process: "/old\(i)", at: t0, bytes: UInt64(i * 100)) }
        let before = h.counters(.all)
        // Long after: every old name has left the protected tiers and the rows. A new name finds the table full.
        connect("new", process: "/new", at: t0 + 600, bytes: 7)
        #expect(h.foldedNames == 1, "a tenth of ten candidates")
        let p = h.partitions[0]!
        #expect(p.lookup(.process, "/old1") == nil, "the least used old name went")
        #expect(p.lookup(.process, "/old2") != nil)
        #expect(h.counters(.process, name: "/new").bytesIn == 7, "the new name got its own key")
        #expect(p.totals[UserTrafficHistory.key(.process, 0)]?.bytesIn == 100, "the swept name's total is under \"(other)\"")
        #expect(h.counters(.all).bytesIn == before.bytesIn + 7, "nothing is lost")
        #expect(h.top(.process, windowSeconds: 10_000, limit: 20).first { $0.name == "(other)" }?.counters.bytesIn == 100)
        // A name in a protected tier or a row is never a candidate: with only such names, a new one is "(other)" as before.
        var fresh = try TrafficHistory(configuration: configuration, salt: Array(repeating: 5, count: 16))
        for i in 1...10 { #expect(fresh.apply(.event(.open(at: t0, connectionID: "r\(i)", codeIdentity: "/r\(i)", outcome: .allowed))) == nil) }
        #expect(fresh.apply(.event(.open(at: t0 + 1, connectionID: "x", codeIdentity: "/x", outcome: .allowed))) == nil)
        #expect(fresh.foldedNames == 0)
        #expect(fresh.partitions[0]!.lookup(.process, "/x") == nil)
        #expect(fresh.partitions[0]!.totals[UserTrafficHistory.key(.process, 0)]?.connections == 1)
    }

    @Test("a sweep that frees nothing is not tried again for an hour, unless a snapshot is written")
    func aSweepThatFreesNothingIsNotTriedAgain() throws {
        var h = try TrafficHistory(configuration: configuration, salt: Array(repeating: 5, count: 16))
        func open(_ name: String, _ after: Int64) {
            #expect(h.apply(.event(.open(at: t0 + after, connectionID: name, codeIdentity: "/" + name, outcome: .allowed))) == nil)
        }
        for i in 1...10 { open("r\(i)", 0) }
        open("early", 1)
        #expect(h.partitions[0]?.nameSweepPause == [.process: t0 + 1 + 3_600])
        // The ten names could go by now, but the sweep is not tried.
        open("paused", 2_000)
        #expect(h.foldedNames == 0)
        #expect(h.partitions[0]?.lookup(.process, "/paused") == nil)
        var written = h
        written.endNameSweepPauses()
        #expect(written.apply(.event(.open(at: t0 + 2_001, connectionID: "w", codeIdentity: "/w", outcome: .allowed))) == nil)
        #expect(written.foldedNames == 1)
        open("later", 3_601)
        #expect(h.foldedNames == 1)
        #expect(h.partitions[0]?.lookup(.process, "/later") != nil)
        #expect(h.partitions[0]?.nameSweepPause == [:])
        #expect(h.counters(.all).connections == 13, "every connection is counted all the same")
    }

    @Test("today's tiers never sweep")
    func todaysTiersNeverSweep() throws {
        var configuration = HistoryConfiguration()
        configuration.maxKeysPerKind = 3
        var h = try TrafficHistory(configuration: configuration)
        for i in 0..<5 { #expect(h.apply(.event(.open(at: t0 + Int64(i) * day, connectionID: "c\(i)", codeIdentity: "/p\(i)", outcome: .allowed))) == nil) }
        #expect(h.foldedNames == 0)
        #expect(h.interns[Int(CounterKind.process.rawValue)].names == ["(other)", "/p0", "/p1"], "new names fold into \"(other)\" as before")
    }

    @Test("a new name frees the name of the least recently seen pair")
    func aNewNameFreesTheNameOfTheLeastRecentlySeenPair() throws {
        var h = try TrafficHistory(configuration: configuration, salt: Array(repeating: 5, count: 16))
        // Ten programs, each with its own server; /old1 was seen first and moved the most bytes.
        for i in 1...10 {
            let at = t0 + Int64(i)
            #expect(h.apply(.event(.open(at: at, connectionID: "c\(i)", codeIdentity: "/old\(i)", host: "h\(i).example", outcome: .allowed))) == nil)
            #expect(h.apply(.event(.data(at: at, connectionID: "c\(i)", bytesIn: UInt64(1_100 - i * 100), bytesOut: 0))) == nil)
            #expect(h.apply(.event(.close(at: at, connectionID: "c\(i)"))) == nil)
        }
        #expect(h.destinationCount == 10)
        let before = h.counters(.all)
        #expect(h.apply(.event(.open(at: t0 + 1_000, connectionID: "n", codeIdentity: "/new", host: "h1.example", outcome: .allowed))) == nil)
        let p = try #require(h.partitions[0])
        #expect(p.lookup(.process, "/new") != nil, "the new name has its own key")
        #expect(p.lookup(.process, "/old1") == nil, "the least recently seen pair's name went, whatever its bytes")
        #expect(p.lookup(.process, "/old2") != nil)
        #expect(h.foldedNames == 1)
        #expect(h.evictedDestinations == 1, "its pair is counted as evicted")
        #expect(h.destinationCount == 10, "nine old pairs and the new one")
        #expect(p.totals[UserTrafficHistory.key(.process, 0)]?.bytesIn == 1_000, "its bytes are under \"(other)\"")
        #expect(h.counters(.all).bytesIn == before.bytesIn, "nothing is lost")
    }

    @Test("the replay of a store sweeps the same pairs")
    func theReplayOfAStoreSweepsTheSamePairs() async throws {
        let dir = try scratch.storeDirectory()
        let clock: @Sendable () -> Int64 = { 1_800_100_000 }
        let store = try PersistentTrafficHistory(
            directory: dir, key: TrafficStoreFixture.key, configuration: configuration, durable: false, compactionThresholdBytes: 1 << 30, clock: clock)
        for round in 0..<6 {
            var events: [TrafficEvent] = []
            for i in 0..<10 {
                let at = t0 + Int64(round * 600 + i)
                events.append(.open(at: at, connectionID: "c\(round)-\(i)", codeIdentity: "/p\(round)-\(i)", host: "h\(round)-\(i).example", outcome: .allowed))
                events.append(.close(at: at, connectionID: "c\(round)-\(i)"))
            }
            try await store.ingest(events)
        }
        let live = await store.history
        #expect(live.evictedDestinations > 0)
        let reopened = try PersistentTrafficHistory(
            directory: dir, key: TrafficStoreFixture.key, configuration: configuration, durable: false, compactionThresholdBytes: 1 << 30, clock: clock)
        let replayed = await reopened.history
        #expect(replayed.encodeSnapshot() == live.encodeSnapshot())
    }
}
