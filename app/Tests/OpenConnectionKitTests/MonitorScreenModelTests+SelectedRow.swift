import Foundation
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// The row the map and the inspector follow.
extension MonitorScreenModelTests {
    @Test("the selected row is there with its latest numbers while the list is held")
    func selectedRowOfAHeldList() async throws {
        let traffic = FakeTraffic()
        let clock = ManualClock()
        let model = MonitorScreenModel(clock: clock)
        model.feed.trafficSource = traffic
        func fetch(bytes: UInt64) async throws {
            let now = Int64(clock.now().timeIntervalSince1970)
            traffic.rows = [
                try FakeTraffic.row("a", process: "/usr/bin/curl", host: "h.example.com", domain: "example.com", lastSeen: now, bytesIn: bytes)
            ]
            await model.refresh()
        }
        try await fetch(bytes: 10)
        var list = MonitorListState()
        #expect(model.selectedRow(of: list, held: nil) == nil)
        let held = model.rows
        list.selection = try #require(held.first).id
        try await fetch(bytes: 30)
        #expect(model.selectedRow(of: list, held: held)?.received == 30)
        #expect(model.selectedRow(of: list, held: nil)?.received == 30)
        list.selection = "gone"
        #expect(model.selectedRow(of: list, held: held) == nil)
    }
}
