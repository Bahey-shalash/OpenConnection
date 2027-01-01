import CoreGraphics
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

    /// The window could not be lower than 692 points, and its end was under the Dock of a MacBook Neo.
    @Test("the lowest window fits between the menu bar and the Dock of a 13-inch screen")
    func lowestWindowFitsA13InchScreen() {
        let toolbar: CGFloat = 52
        let menuBar: CGFloat = 30
        let dock: CGFloat = 80
        #expect(WindowLayout.mainHeight + toolbar <= 753 - menuBar - dock)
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
