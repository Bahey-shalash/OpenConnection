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

    /// Coming back from the log to the map, the list stayed at its minimum and cut its names to "Pri…lay".
    @Test("the list gets its width back beside the map, and only where there is room for both")
    func listGetsItsWidthBackBesideTheMap() {
        #expect(WindowLayout.monitorListWithBars < WindowLayout.monitorListIdeal)
        #expect(WindowLayout.monitorList < WindowLayout.monitorListWithBars)
        let both = WindowLayout.monitorListIdeal + WindowLayout.monitorMap
        #expect(!WindowLayout.listHasRoomBesideMap(in: both - 1))
        #expect(WindowLayout.listHasRoomBesideMap(in: both + WindowLayout.dividers))
    }
}
