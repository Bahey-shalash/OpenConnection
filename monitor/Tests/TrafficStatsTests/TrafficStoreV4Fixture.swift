import CryptoKit
import Foundation
import SharedTestSupport
import Testing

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
                #expect(refused == nil)
            default: Issue.record("not in the fixture")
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

    /// The history the committed `snapshot-payload.bin` of the version 4 store encodes.
    static func fixedHistory() throws -> TrafficHistory {
        var history = try TrafficHistory(configuration: configuration, salt: Array(repeating: 7, count: 16))
        for op in beforeSnapshot + record3 + record4 + record5 + record6 { #expect(history.apply(op) == nil, "\(op)") }
        return history
    }

    /// A writable copy of the committed store at `directory`, which does not exist yet.
    static func copyOfGoldenStore(at directory: URL, filePath: String = #filePath) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for name in files { try GoldenFile.read(topic, name, filePath: filePath).write(to: directory.appendingPathComponent(name)) }
        return directory
    }
}
