import Foundation
import PolicyService
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

extension MonitorScreenModelTests {
    @Test("the direction filters are offered only when a row has a direction")
    func directionFiltersAreOfferedOnlyWhenARowHasADirection() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let model = MonitorScreenModel()
        let traffic = FakeTraffic()
        traffic.rows = [try FakeTraffic.row("a", process: "/bin/a", host: nil, domain: nil, lastSeen: Int64(now.timeIntervalSince1970))]
        model.feed.trafficSource = traffic
        model.feed.clock = ManualClock(now: now)
        var prefs = AppSettings.Monitor()
        prefs.range = .all
        model.feed.readPreferences = { prefs }
        await model.refresh()
        #expect(model.availableFilters == [.all, .allowed, .denied], "service rows carry no direction")
        model.feed.source = nil
        let local = MonitorScreenModel()
        #expect(local.availableFilters.count == 3)
    }
}
