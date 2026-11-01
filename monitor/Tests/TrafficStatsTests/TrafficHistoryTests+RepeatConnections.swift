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
