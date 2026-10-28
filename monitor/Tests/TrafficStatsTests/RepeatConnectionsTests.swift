import XCTest

@testable import TrafficStats

/// Owner report from the VM: after its first few connections a process (`prltoolsd`) stops getting new rows, for example when it
/// connects to a new IPv4 address. The statistics store has no per-process cap, no dedup on process or address and no coalescing window:
/// every new connection ID is one row. These tests pin that, so a regression here is not mistaken for the cause of the report.
final class RepeatConnectionsTests: XCTestCase {
    private let t0: Int64 = 1_800_000_000
    private let process = "/Library/Parallels Guest Tools/prltoolsd"

    private func open(_ i: Int, address: String, at: Int64, rule: String? = nil) -> TrafficEvent {
        .open(
            at: at, connectionID: "flow-\(i)", codeIdentity: process, host: address, remoteAddress: address, remotePort: 443, ruleID: rule,
            outcome: .allowed, userID: 501)
    }

    func testEveryRepeatConnectionOfOneProcessIsListedEvenToANewAddressEachTime() throws {
        var history = try TrafficHistory()
        for i in 0..<1_500 {
            // A new IPv4 address per connection, opened one second apart, some under the same rule and some under none.
            XCTAssertNil(history.apply(.event(open(i, address: "10.211.\(i / 250).\(i % 250)", at: t0 + Int64(i), rule: i % 2 == 0 ? "r1" : nil))))
        }
        XCTAssertEqual(history.connectionCount(scope: .user(501)), 1_500)
        // The app asks for the newest 1,000 rows by last activity. The newest connection is first and every row is a different connection.
        let rows = history.connections(sort: .lastSeenDescending, limit: 1_000, scope: .user(501))
        XCTAssertEqual(rows.count, 1_000)
        XCTAssertEqual(rows.first?.connectionID, "flow-1499")
        XCTAssertEqual(rows.last?.connectionID, "flow-500")
        XCTAssertEqual(Set(rows.map(\.connectionID)).count, 1_000)
    }

    func testNewConnectionsKeepArrivingThroughASnapshotJournalAndReopen() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("octrepeat-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let clock: @Sendable () -> Int64 = { 1_800_100_000 }
        var next = 0
        for round in 0..<3 {
            let store = try PersistentTrafficHistory(
                directory: dir, key: TrafficStoreFixture.key, durable: false, generationProtection: .none, clock: clock)
            for _ in 0..<40 {
                let report = try await store.ingest([open(next, address: "10.211.55.\(next % 250)", at: t0 + Int64(next))])
                XCTAssertEqual(report.accepted, 1, "connection \(next) of round \(round)")
                next += 1
            }
            if round == 1 { try await store.compact() }
            let listed = await store.history.connectionCount(scope: .user(501))
            XCTAssertEqual(listed, next)
        }
    }
}
