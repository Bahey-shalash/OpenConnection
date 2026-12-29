import Testing

@testable import OpenConnectionKit

struct WindowLayoutTests {
    /// The Activity page asked for 900 points and the sidebar for 200 in a window that could shrink to 1000, so the sidebar lost its left edge.
    @Test("the smallest window holds the widest sidebar and every column of the monitor")
    func smallestWindowHoldsTheWidestSidebarAndEveryColumnOfTheMonitor() {
        #expect(WindowLayout.monitorList + WindowLayout.monitorMap <= WindowLayout.monitor)
        #expect(WindowLayout.monitorList + WindowLayout.monitorLog + WindowLayout.monitorInspector <= WindowLayout.monitor)
        #expect(WindowLayout.sidebar.upperBound + WindowLayout.monitor <= WindowLayout.main)
        #expect(WindowLayout.main <= 1280, "still fits the smallest Mac screen in use")
    }
}
