import CryptoKit
import XCTest

@testable import TrafficStats

/// The fixed input behind `Golden/TrafficStore/v4/`: the seven tiers with every one holding data, rows with detail, report state and
/// overflow shares, two users and the destination table. One compaction, then four journal records with the two new tags.
enum TrafficStoreV4Fixture {
    static let key = TrafficStoreFixture.key
    static let clock = TrafficStoreFixture.clock
    static let t0: Int64 = 1_800_000_000
    static let day: Int64 = 86_400
    static let topic = "TrafficStore/v4"
    static let files = ["traffic.snapshot", "traffic.log", "traffic.generation"]

    /// The seven tiers with a bucket bound of four keys, so the fixture holds overflow shares.
    static var configuration: HistoryConfiguration {
        var configuration = HistoryConfiguration.allTime
        configuration.maxKeysPerBucket = 4
        return configuration
    }

    static func detail(_ instance: String, at: Int64) -> ConnectionDetail {
        ConnectionDetail(
            processInstanceID: instance, assertedHostname: "asserted.example.org", verifiedHostnames: ["a.example.org", "b.example.org"],
            transport: .tcp, direction: .outgoing, startedAt: at)
    }

    static func open(_ id: String, at: Int64, user: UInt32 = 0, process: String = "/Applications/A.app", detail: Bool = true) -> TrafficEvent {
        .open(
            at: at, connectionID: id, codeIdentity: process, host: "\(id).example.org", remoteAddress: "203.0.113.\(id.count)", remotePort: 443,
            ruleID: "r-\(user)", outcome: .allowed, userID: user, via: id == "c1" ? "/usr/libexec/helper" : nil,
            detail: detail ? self.detail("audit-token:\(id)", at: at) : nil)
    }

    /// Before the compaction: data that has aged into every tier by the last event, and fresh rows of both users.
    static let beforeSnapshot: [HistoryOperation] = [
        .event(open("c1", at: t0)), .event(.data(at: t0 + 1, connectionID: "c1", bytesIn: 100, bytesOut: 10)),
        .report(connectionID: "c1", state: ReportState(disposition: .allowed, sequence: 1, reportedAt: t0 + 1)),
        .event(open("c2", at: t0, user: 501, process: "/usr/bin/b")), .event(.data(at: t0 + 2, connectionID: "c2", bytesIn: 7, bytesOut: 3, userID: 501)),
        .event(.close(at: t0 + 3, connectionID: "c2", userID: 501)),
        .event(open("c4", at: t0 + 300 * day, detail: false)), .event(.data(at: t0 + 300 * day, connectionID: "c4", bytesIn: 40, bytesOut: 4)),
        .event(open("c5", at: t0 + 420 * day, process: "/usr/bin/e")), .event(.data(at: t0 + 420 * day + 9, connectionID: "c5", bytesIn: 50, bytesOut: 5)),
        .event(open("c8", at: t0 + 448 * day, detail: false)),
        .event(.data(at: t0 + 450 * day - 7_200, connectionID: "c8", bytesIn: 8, bytesOut: 1)),
        .event(.data(at: t0 + 450 * day - 1_800, connectionID: "c8", bytesIn: 9, bytesOut: 1)),
        .event(open("c3", at: t0 + 450 * day)), .event(.data(at: t0 + 450 * day + 1, connectionID: "c3", bytesIn: 30, bytesOut: 3))
    ]
    static let record3: [HistoryOperation] = [
        .event(open("c6", at: t0 + 450 * day + 5)), .event(.data(at: t0 + 450 * day + 6, connectionID: "c6", bytesIn: 60, bytesOut: 6))
    ]
    static let record4: [HistoryOperation] = [
        .report(connectionID: "c3", state: ReportState(disposition: .denied, sequence: 2, reportedAt: t0 + 450 * day + 7))
    ]
    static let record5: [HistoryOperation] = [.event(open("c7", at: t0 + 450 * day + 8, user: 501, process: "/usr/bin/b"))]
    static let record6: [HistoryOperation] = [
        .report(connectionID: "c7", state: ReportState(disposition: .allowed, sequence: 1, reportedAt: t0 + 450 * day + 9), userID: 501)
    ]

    static func events(_ ops: [HistoryOperation]) -> [TrafficEvent] { ops.compactMap { if case .event(let e) = $0 { e } else { nil } } }

    /// Writes `ops` to `store` the way the service would: events in one batch, each report on its own.
    static func write(_ ops: [HistoryOperation], to store: PersistentTrafficHistory) async throws {
        var batch: [TrafficEvent] = []
        for op in ops {
            switch op {
            case .event(let e): batch.append(e)
            case .report(let id, let state, let user):
                if !batch.isEmpty { try await store.ingest(batch) }
                batch = []
                let refused = try await store.recordReport(connectionID: id, state: state, userID: user)
                XCTAssertNil(refused)
            default: XCTFail("not in the fixture")
            }
        }
        if !batch.isEmpty { try await store.ingest(batch) }
    }

    static func build(in directory: URL) async throws {
        let store = try PersistentTrafficHistory(directory: directory, key: key, configuration: configuration, durable: false, clock: clock)
        try await write(beforeSnapshot, to: store)
        try await store.compact()
        for record in [record3, record4, record5, record6] { try await write(record, to: store) }
    }

    static func recordIfRequested() async throws {
        guard GoldenFile.isRecording else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("octgolden-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try await build(in: dir)
        for name in files { try GoldenFile.record(Data(contentsOf: dir.appendingPathComponent(name)), topic, name) }
    }

    static func copyOfGoldenStore() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("octgolden-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for name in files { try GoldenFile.read(topic, name).write(to: dir.appendingPathComponent(name)) }
        return dir
    }
}

/// Version 4 goldens: the per-user snapshot payload, and a store whose journal holds the open-with-detail and report-state tags.
final class TrafficStoreV4GoldenTests: XCTestCase {
    private typealias F = TrafficStoreV4Fixture

    override func setUp() async throws {
        try await F.recordIfRequested()
    }

    private func fixedHistory() throws -> TrafficHistory {
        var history = try TrafficHistory(configuration: F.configuration, salt: Array(repeating: 7, count: 16))
        for op in F.beforeSnapshot + F.record3 + F.record4 + F.record5 + F.record6 { XCTAssertNil(history.apply(op), "\(op)") }
        return history
    }

    /// Pins the version 4 layout: every tier holds data, rows carry detail, report state and overflow shares, and both users have
    /// destinations.
    func testEncodingMatchesTheCommittedVersion4Payload() throws {
        let history = try fixedHistory()
        XCTAssertTrue(history.bucketCountsPerTier.allSatisfy { $0 > 0 }, "\(history.bucketCountsPerTier)")
        XCTAssertTrue(history.partitions.values.allSatisfy { $0.encodeSnapshot().first == 4 })
        XCTAssertTrue(history.partitions[0]!.connections.values.contains { !$0.overflowed.isEmpty })
        XCTAssertEqual(history.destinationCount, 8)
        let encoded = Data(history.encodeSnapshot())
        try GoldenFile.record(encoded, F.topic, "snapshot-payload.bin")
        let committed = try GoldenFile.read(F.topic, "snapshot-payload.bin")
        XCTAssertEqual(encoded, committed)
        let back = try TrafficHistory.decodeSnapshot([UInt8](committed), configuration: F.configuration)
        XCTAssertEqual(back.encodeSnapshot(), [UInt8](committed), "decode then encode is the identity")
        let c3 = back.connections(scope: .user(0)).first { $0.connectionID == "c3" }
        XCTAssertEqual(c3?.detail, F.detail("audit-token:c3", at: F.t0 + 450 * F.day))
        XCTAssertEqual(c3?.report, ReportState(disposition: .denied, sequence: 2, reportedAt: F.t0 + 450 * F.day + 7))
        XCTAssertEqual(back.counters(.all).bytesIn, 304)
    }

    func testCommittedVersion4StoreOpensAndReplaysItsJournal() async throws {
        let dir = try F.copyOfGoldenStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try PersistentTrafficHistory(directory: dir, key: F.key, configuration: F.configuration, durable: false, clock: F.clock)
        let recovery = await store.recovery
        XCTAssertEqual(recovery.replayedRecords, 4)
        XCTAssertEqual(recovery.discardedTailBytes, 0)
        XCTAssertFalse(recovery.generationCounterInitialized)
        let history = await store.history
        // The stored state is the fixed history's but for the store's own salt.
        let fixed = try fixedHistory()
        XCTAssertEqual(history.users, fixed.users)
        XCTAssertEqual(history.bucketCountsPerTier, fixed.bucketCountsPerTier)
        XCTAssertEqual(history.connections(), fixed.connections())
        for kind in CounterKind.allCases { XCTAssertEqual(history.top(kind, windowSeconds: nil, limit: 50), fixed.top(kind, windowSeconds: nil, limit: 50)) }
        XCTAssertEqual(history.destinationCount, fixed.destinationCount)
    }

    func testVersion4JournalTags() throws {
        let data = [UInt8](try GoldenFile.read(F.topic, "traffic.log"))
        XCTAssertEqual(Array(data.prefix(8)), Array("OCTLOG01".utf8))
        var pos = 8
        var tags: [UInt8] = []
        var decoded: [[HistoryOperation]] = []
        while pos < data.count {
            let length = Int(data[pos]) | Int(data[pos + 1]) << 8 | Int(data[pos + 2]) << 16 | Int(data[pos + 3]) << 24
            var seq: UInt64 = 0
            for i in 0..<8 { seq |= UInt64(data[pos + 4 + i]) << UInt64(8 * i) }
            var aad = Data("OCTLOG01".utf8)
            for i in 0..<8 { aad.append(UInt8((seq >> UInt64(8 * i)) & 0xff)) }
            let box = try AES.GCM.SealedBox(combined: Data(data[(pos + 12)..<(pos + 12 + length)]))
            let plain = [UInt8](try AES.GCM.open(box, using: F.key, authenticating: aad))
            var reader = ByteReader(plain)
            let count = try reader.count()
            tags.append(plain[1])
            decoded.append(try (0..<count).map { _ in try HistoryOperation.decode(from: &reader) })
            pos += 12 + length
        }
        XCTAssertEqual(tags, [81, 4, 97, 5], "open with detail and report state, for user 0 and with a user ID")
        XCTAssertEqual(decoded, [F.record3, F.record4, F.record5, F.record6])
    }
}
