import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// Owner report from the VM: after its first few connections a process (`prltoolsd`) stops getting new rows, for example when it
/// connects to a new IPv4 address. The statistics store has no per-process cap, no dedup on process or address and no coalescing window:
/// every new connection ID is one row. These tests pin that, so a regression here is not mistaken for the cause of the report.
extension TrafficHistoryTests {
    private var t0: Int64 { 1_800_000_000 }

    @Test("every repeat connection of one process is listed even to a new address each time")
    func everyRepeatConnectionOfOneProcessIsListedEvenToANewAddressEachTime() throws {
        var history = try TrafficHistory()
        for i in 0..<1_500 {
            // A new IPv4 address per connection, opened one second apart, some under the same rule and some under none.
            #expect(history.apply(.event(repeatOpen(i, address: "10.211.\(i / 250).\(i % 250)", at: t0 + Int64(i), rule: i % 2 == 0 ? "r1" : nil))) == nil)
        }
        #expect(history.connectionCount(scope: .user(501)) == 1_500)
        // The app asks for the newest 1,000 rows by last activity. The newest connection is first and every row is a different connection.
        let rows = history.connections(sort: .lastSeenDescending, limit: 1_000, scope: .user(501))
        #expect(rows.count == 1_000)
        #expect(rows.first?.connectionID == "flow-1499")
        #expect(rows.last?.connectionID == "flow-500")
        #expect(Set(rows.map(\.connectionID)).count == 1_000)
    }
}

extension TrafficHistoryTests {
    @Test("rows closed in the same second leave a full table in the same order after a restart")
    func rowsClosedInTheSameSecondLeaveAFullTableInTheSameOrderAfterARestart() throws {
        var configuration = HistoryConfiguration()
        configuration.maxConnections = 40
        var live = try TrafficHistory(configuration: configuration)
        let at: Int64 = 1_800_000_000
        for i in 10..<50 {
            #expect(live.apply(.event(repeatOpen(i, address: "198.51.100.\(i)", at: at))) == nil)
            #expect(live.apply(.event(.close(at: at + 1, connectionID: "flow-\(i)", userID: 501))) == nil)
        }
        var restarted = try TrafficHistory.decodeSnapshot(live.encodeSnapshot(), configuration: configuration)
        let next = HistoryOperation.event(repeatOpen(50, address: "198.51.100.50", at: at + 2))
        #expect(live.apply(next) == nil)
        #expect(restarted.apply(next) == nil)
        // A tenth of the table makes room, the lowest identifiers first where the times are the same.
        #expect(Set(live.connections(limit: 100, scope: .user(501)).map(\.connectionID)) == Set((14...50).map { "flow-\($0)" }))
        #expect(restarted.encodeSnapshot() == live.encodeSnapshot())
    }
}
