import Foundation
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

extension MonitorScreenModelTests {
    /// Pins invariants.md U05: the Private Relay pill counts only ingress hosts, exists only while some are counted, and its filter
    /// lists only them.
    @Test("the Private Relay pill is counted from ingress hosts and filters the list")
    func privateRelayPillIsCountedFromIngressHostsAndFiltersTheList() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let t = Int64(now.timeIntervalSince1970)
        let traffic = FakeTraffic()
        traffic.rows = [
            try FakeTraffic.row("relay", process: "/bin/a", host: "mask.icloud.com", domain: "icloud.com", lastSeen: t - 10),
            try FakeTraffic.row("plain", process: "/bin/a", host: "www.example.com", domain: "example.com", lastSeen: t - 10)
        ]
        let model = MonitorScreenModel()
        model.feed.trafficSource = traffic
        model.feed.clock = ManualClock(now: now)
        var prefs = AppSettings.Monitor()
        prefs.range = .hour
        model.feed.readPreferences = { prefs }
        model.writePreferences = { prefs = $0 }
        #expect(model.privateRelayCount == 0, "no pill before anything is counted")
        await model.refresh()
        #expect(model.privateRelayCount == 1)
        #expect(model.records.count == 2)
        model.onlyPrivateRelay = true
        #expect(model.records.map(\.id) == ["relay"])
        model.onlyPrivateRelay.toggle()
        #expect(model.records.count == 2)
    }
}
