import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

extension ScratchFolder {
    /// A directory that does not exist yet, inside a fresh one of the scratch folder: the place a store creates itself in.
    func storeDirectory() throws -> URL { try directory().appendingPathComponent("store") }
}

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

    static let files = ["traffic.snapshot", "traffic.log", "traffic.generation"]

    /// Builds the three store files in `directory` with the fixed key.
    static func build(in directory: URL) async throws {
        let store = try PersistentTrafficHistory(directory: directory, key: key, durable: false, clock: clock)
        try await store.ingest(beforeSnapshot)
        try await store.compact()
        try await store.ingest(record3.compactMap { if case .event(let e) = $0 { e } else { nil } })
        try await store.recordRuleMatch(ruleID: "r1", at: t0 + 5)
    }

    /// The history the committed `snapshot-payload.bin` encodes: two users, a helper path and one rule match.
    static func fixedHistory() throws -> TrafficHistory {
        var history = try TrafficHistory(configuration: HistoryConfiguration(), salt: Array(repeating: 7, count: 16))
        for event in beforeSnapshot + record3.compactMap({ if case .event(let e) = $0 { e } else { nil } }) {
            #expect(history.apply(.event(event)) == nil)
        }
        history.apply(.ruleMatch(ruleID: "r1", at: t0 + 5))
        return history
    }

    /// A writable copy of the committed store at `directory`, which does not exist yet.
    static func copyOfGoldenStore(at directory: URL, filePath: String = #filePath) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for name in files { try GoldenFile.read(topic, name, filePath: filePath).write(to: directory.appendingPathComponent(name)) }
        return directory
    }
}
