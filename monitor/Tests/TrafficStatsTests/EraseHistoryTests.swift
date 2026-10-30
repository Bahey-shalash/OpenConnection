import CryptoKit
import XCTest

@testable import TrafficStats

/// Erasing the history (history-store-design.md, section 9, answer 2): rows, buckets, the destination table and the stored names go,
/// rule usage stays unless asked for, and the erase is durable, so a restart finds nothing of it.
final class EraseHistoryTests: XCTestCase {
    private let t0: Int64 = 1_800_000_000
    private let clock: @Sendable () -> Int64 = { 1_900_000_000 }

    private var configuration: HistoryConfiguration {
        var configuration = HistoryConfiguration.allTime
        configuration.maxDestinations = 100
        return configuration
    }

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("octerase-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func openStore(_ dir: URL) throws -> PersistentTrafficHistory {
        try PersistentTrafficHistory(
            directory: dir, key: TrafficStoreFixture.key, configuration: configuration, durable: false, clock: clock)
    }

    /// Two users with traffic, a hidden connection, a destination and two rules in use.
    private var events: [TrafficEvent] {
        [
            .open(
                at: t0, connectionID: "c1", codeIdentity: "/usr/bin/secret-tool", host: "tracker.example", remoteAddress: "203.0.113.5", remotePort: 443,
                ruleID: "r1", outcome: .allowed),
            .data(at: t0 + 1, connectionID: "c1", bytesIn: 1_000, bytesOut: 10),
            .open(at: t0 + 2, connectionID: "c2", codeIdentity: "/usr/bin/secret-tool", host: "other.example", ruleID: "r2", outcome: .denied, userID: 7),
            .open(at: t0 + 3, connectionID: "c3", codeIdentity: "/usr/bin/hidden-tool", host: "hidden.example", outcome: .allowed),
            .nameless(.data, at: t0 + 4, bytesIn: 5, bytesOut: 5)
        ]
    }

    private func filled() throws -> TrafficHistory {
        var h = try TrafficHistory(configuration: configuration, salt: Array(repeating: 9, count: 16))
        for e in events { XCTAssertNil(h.apply(.event(e))) }
        XCTAssertEqual(h.hide(connectionIDs: ["c3"], userID: 0), 1)
        XCTAssertNil(h.recordRuleMatch(ruleID: "r1", at: t0 + 5))
        return h
    }

    private func assertNothingNamedIsLeft(_ h: TrafficHistory, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(h.connectionCount, 0, file: file, line: line)
        XCTAssertEqual(h.hiddenCount, 0, "the digests of hidden connections are identities too", file: file, line: line)
        XCTAssertEqual(h.destinationCount, 0, file: file, line: line)
        XCTAssertEqual(h.counters(.all), Counters(), file: file, line: line)
        XCTAssertEqual(h.counters(.hidden), Counters(), file: file, line: line)
        XCTAssertTrue(h.top(.process, windowSeconds: nil).isEmpty, file: file, line: line)
        XCTAssertTrue(h.top(.host, windowSeconds: 1_000_000_000).isEmpty, file: file, line: line)
        XCTAssertEqual(h.bucketCountsPerTier, Array(repeating: 0, count: h.configuration.tiers.count), file: file, line: line)
        XCTAssertTrue(h.destinations(scope: .all).isEmpty, file: file, line: line)
        let bytes = String(decoding: h.encodeSnapshot(), as: UTF8.self)
        for word in ["secret-tool", "tracker.example", "other.example", "hidden-tool", "203.0.113.5"] {
            XCTAssertFalse(bytes.contains(word), "\(word) is still in the serialized state", file: file, line: line)
        }
    }

    func testEraseRemovesEverythingButRuleUsageAndCountsWhatWentAway() throws {
        var h = try filled()
        let erased = h.eraseHistory(includingRuleUsage: false)
        XCTAssertEqual(erased, ErasedHistory(connections: 2, destinations: 2, ruleUsage: 0))
        assertNothingNamedIsLeft(h)
        XCTAssertEqual(h.ruleUsage("r1")?.matchCount, 2, "the open and the extra match")
        XCTAssertEqual(h.ruleUsage("r2")?.matchCount, 1)
        XCTAssertEqual(h.users, [0, 7], "a user with rule usage keeps its partition")
    }

    func testEraseCanTakeTheRuleUsageToo() throws {
        var h = try filled()
        let erased = h.eraseHistory(includingRuleUsage: true)
        XCTAssertEqual(erased, ErasedHistory(connections: 2, destinations: 2, ruleUsage: 2))
        assertNothingNamedIsLeft(h)
        XCTAssertTrue(h.allRuleUsage().isEmpty)
        XCTAssertEqual(h.users, [], "no partition is left with nothing in it")
    }

    func testTheClockStaysAndNewTrafficIsRecordedAfterwards() throws {
        var h = try filled()
        let watermark = h.now
        _ = h.eraseHistory(includingRuleUsage: false)
        XCTAssertEqual(h.now, watermark, "erasing does not turn the clock back")
        XCTAssertNil(h.apply(.event(.open(at: t0 + 10, connectionID: "c1", codeIdentity: "/new", host: "new.example", outcome: .allowed))))
        XCTAssertEqual(h.connectionCount, 1, "a flow ID of the erased history is free to be used again")
        XCTAssertEqual(h.destinations(scope: .all).map(\.codeIdentity), ["/new"])
        XCTAssertEqual(h.counters(.all).connections, 1)
    }

    func testAnEraseOfAnEmptyStoreChangesNothing() throws {
        var h = try TrafficHistory(configuration: configuration, salt: Array(repeating: 9, count: 16))
        XCTAssertEqual(h.eraseHistory(includingRuleUsage: true), ErasedHistory(connections: 0, destinations: 0, ruleUsage: 0))
        XCTAssertEqual(h.users, [])
    }

    func testAfterAnEraseAndARestartNothingIsLeftExceptTheRuleUsage() async throws {
        let dir = tempDir()
        let store = try openStore(dir)
        try await store.ingest(events)
        try await store.hide(connectionIDs: ["c3"], userID: 0)
        try await store.recordRuleMatch(ruleID: "r1", at: t0 + 5)
        let before = await store.generation
        let erased = try await store.eraseHistory(includingRuleUsage: false)
        XCTAssertEqual(erased.connections, 2)
        let after = await store.generation
        XCTAssertGreaterThan(after, before, "the erase takes a generation, so an older copy of the store is detected")
        let journal = await store.journalBytes
        XCTAssertEqual(journal, 8, "the journal holds no record of the erased history")
        let reopened = try openStore(dir)
        let h = await reopened.history
        assertNothingNamedIsLeft(h)
        XCTAssertEqual(h.ruleUsage("r1")?.matchCount, 2)
        XCTAssertEqual(h.ruleUsage("r2")?.matchCount, 1)
    }

    func testAfterAnEraseOfTheRuleUsageAndARestartTheStoreIsEmpty() async throws {
        let dir = tempDir()
        let store = try openStore(dir)
        try await store.ingest(events)
        _ = try await store.eraseHistory(includingRuleUsage: true)
        let h = await (try openStore(dir)).history
        assertNothingNamedIsLeft(h)
        XCTAssertTrue(h.allRuleUsage().isEmpty)
    }

    func testTheOlderStoreFilesAreRefusedAfterTheErase() async throws {
        let dir = tempDir()
        let store = try openStore(dir)
        try await store.ingest(events)
        let snapshot = try Data(contentsOf: dir.appendingPathComponent("traffic.snapshot"))
        let log = try Data(contentsOf: dir.appendingPathComponent("traffic.log"))
        _ = try await store.eraseHistory(includingRuleUsage: false)
        try snapshot.write(to: dir.appendingPathComponent("traffic.snapshot"))
        try log.write(to: dir.appendingPathComponent("traffic.log"))
        XCTAssertThrowsError(try openStore(dir)) { error in
            guard case TrafficStatsError.rollbackDetected? = error as? TrafficStatsError else { return XCTFail("expected a rollback, got \(error)") }
        }
    }

    func testTrafficAfterTheEraseIsKeptAcrossARestart() async throws {
        let dir = tempDir()
        let store = try openStore(dir)
        try await store.ingest(events)
        _ = try await store.eraseHistory(includingRuleUsage: false)
        try await store.ingest([.open(at: t0 + 20, connectionID: "n1", codeIdentity: "/after", host: "after.example", outcome: .allowed)])
        let h = await (try openStore(dir)).history
        XCTAssertEqual(h.connections(scope: .all).map(\.connectionID), ["n1"])
        XCTAssertEqual(h.destinations(scope: .all).map(\.host), ["after.example"])
    }
}
