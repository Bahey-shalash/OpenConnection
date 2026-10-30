import XCTest

@testable import TrafficStats

/// The sweep rule for a full destination table (decided after plan step 5): when every old name is still held by a destination
/// pair, the sweep drops pairs least recently seen first, the order of the table's cap, so a new name gets its own key instead of
/// "(other)".
final class DestinationSweepTests: XCTestCase {
    private let t0: Int64 = 1_800_000_000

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

    func testANewNameFreesTheLeastRecentlySeenPairsName() throws {
        var h = try TrafficHistory(configuration: configuration, salt: Array(repeating: 5, count: 16))
        // Ten programs, each with its own server; /old1 was seen first and moved the most bytes.
        for i in 1...10 {
            let at = t0 + Int64(i)
            XCTAssertNil(h.apply(.event(.open(at: at, connectionID: "c\(i)", codeIdentity: "/old\(i)", host: "h\(i).example", outcome: .allowed))))
            XCTAssertNil(h.apply(.event(.data(at: at, connectionID: "c\(i)", bytesIn: UInt64(1_100 - i * 100), bytesOut: 0))))
            XCTAssertNil(h.apply(.event(.close(at: at, connectionID: "c\(i)"))))
        }
        XCTAssertEqual(h.destinationCount, 10)
        let before = h.counters(.all)
        XCTAssertNil(h.apply(.event(.open(at: t0 + 1_000, connectionID: "n", codeIdentity: "/new", host: "h1.example", outcome: .allowed))))
        let p = try XCTUnwrap(h.partitions[0])
        XCTAssertNotNil(p.lookup(.process, "/new"), "the new name has its own key")
        XCTAssertNil(p.lookup(.process, "/old1"), "the least recently seen pair's name went, whatever its bytes")
        XCTAssertNotNil(p.lookup(.process, "/old2"))
        XCTAssertEqual(h.foldedNames, 1)
        XCTAssertEqual(h.evictedDestinations, 1, "its pair is counted as evicted")
        XCTAssertEqual(h.destinationCount, 10, "nine old pairs and the new one")
        XCTAssertEqual(p.totals[UserTrafficHistory.key(.process, 0)]?.bytesIn, 1_000, "its bytes are under \"(other)\"")
        XCTAssertEqual(h.counters(.all).bytesIn, before.bytesIn, "nothing is lost")
    }

    func testTheReplayOfAStoreSweepsTheSamePairs() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("octsweep-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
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
        XCTAssertGreaterThan(live.evictedDestinations, 0)
        let reopened = try PersistentTrafficHistory(
            directory: dir, key: TrafficStoreFixture.key, configuration: configuration, durable: false, compactionThresholdBytes: 1 << 30, clock: clock)
        let replayed = await reopened.history
        XCTAssertEqual(replayed.encodeSnapshot(), live.encodeSnapshot())
    }
}
