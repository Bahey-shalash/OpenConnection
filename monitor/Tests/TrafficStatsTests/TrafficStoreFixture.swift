import CryptoKit
import Foundation

@testable import TrafficStats

/// The fixed input behind `Golden/TrafficStore/`: one compaction (snapshot at sequence 2) and two journal records (3 and 4).
enum TrafficStoreFixture {
    static let key = SymmetricKey(data: Data(repeating: 0x01, count: 32))
    static let clock: @Sendable () -> Int64 = { 1_900_000_000 }
    static let t0: Int64 = 1_800_000_000
    static let topic = "TrafficStore"

    static let beforeSnapshot: [TrafficEvent] = [
        .open(
            at: t0, connectionID: "c1", codeIdentity: "team.app.A", host: "a.example.com", remoteAddress: "203.0.113.5", remotePort: 443,
            ruleID: "r1", outcome: .allowed),
        .data(at: t0 + 1, connectionID: "c1", bytesIn: 10, bytesOut: 5)
    ]
    static let record3: [HistoryOperation] = [
        .event(
            .open(
                at: t0 + 2, connectionID: "c2", codeIdentity: "team.app.B", host: "b.example.com", remoteAddress: "198.51.100.7", remotePort: 8443,
                outcome: .denied, userID: 7, via: "/usr/bin/helper")),
        .event(.data(at: t0 + 3, connectionID: "c2", bytesIn: 20, bytesOut: 0, userID: 7))
    ]
    static let record4: [HistoryOperation] = [.ruleMatch(ruleID: "r1", at: t0 + 5)]

    /// Builds the three store files in `directory` with the fixed key.
    static func build(in directory: URL) async throws {
        let store = try PersistentTrafficHistory(directory: directory, key: key, durable: false, clock: clock)
        try await store.ingest(beforeSnapshot)
        try await store.compact()
        try await store.ingest(record3.compactMap { if case .event(let e) = $0 { e } else { nil } })
        try await store.recordRuleMatch(ruleID: "r1", at: t0 + 5)
    }

    static let files = ["traffic.snapshot", "traffic.log", "traffic.generation"]

    /// Records the goldens when requested.
    static func recordIfRequested(file: String = #filePath) async throws {
        guard GoldenFile.isRecording else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("octgolden-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try await build(in: dir)
        for name in files { try GoldenFile.record(Data(contentsOf: dir.appendingPathComponent(name)), topic, name, file: file) }
    }

    /// A writable copy of the committed store.
    static func copyOfGoldenStore(file: String = #filePath) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("octgolden-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for name in files { try GoldenFile.read(topic, name, file: file).write(to: dir.appendingPathComponent(name)) }
        return dir
    }
}
