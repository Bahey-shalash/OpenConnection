import AppKit
import PortsTestSupport
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// Live numbers are fetched for a page that somebody can see, and not for one behind other windows.
@MainActor struct SightTests {
    @Test("it runs while the page is there and seen, and starts and stops once each")
    func runsWhileThereAndSeen() {
        let sight = Sight()
        var log: [String] = []
        sight.start = { log.append("start") }
        sight.stop = { log.append("stop") }
        sight.windowIsSeen(true)
        #expect(log.isEmpty, "the page is not there yet")
        sight.appeared()
        sight.appeared()
        #expect(log == ["start"])
        sight.windowIsSeen(false)
        sight.windowIsSeen(false)
        #expect(log == ["start", "stop"], "covered or minimised")
        sight.windowIsSeen(true)
        #expect(log == ["start", "stop", "start"])
        sight.windowIsSeen(false)
        sight.disappeared()
        #expect(log == ["start", "stop", "start", "stop"], "leaving a page nobody saw stops nothing twice")
        sight.windowIsSeen(true)
        #expect(log.count == 4)
    }

    @Test("the window's own news is heard, and no other window's")
    func windowsNewsIsHeard() {
        func window() -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            return window
        }
        let (mine, other) = (window(), window())
        let view = WindowSightView()
        var seen: [Bool] = []
        view.onChange = { seen.append($0) }
        mine.contentView?.addSubview(view)
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: other)
        #expect(seen.isEmpty)
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: mine)
        #expect(seen == [false], "a window that was never put on screen is not seen")
        view.removeFromSuperview()
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: mine)
        #expect(seen.count == 1)
    }

    /// The app rests, and may be replaced by a fresh copy, only while nobody watches the live numbers.
    @Test("a page stops watching when its window goes out of sight, once, and watches again after a rest")
    func pageStopsWatchingWithItsWindow() async {
        let clock = ManualClock()
        let graph = AppGraph.testing(clock: clock)
        graph.monitor.feed.watch()  // Another view, which must not lose its numbers.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ReleasedAtRest(rest: graph.rest) { HomeView(open: { _ in }).appParts(graph) })
        func laidOut(until watchers: Int) async {
            await until("\(watchers) watch") {
                window.layoutIfNeeded()
                return graph.monitor.feed.watchers == watchers
            }
        }
        await laidOut(until: 2)
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(graph.monitor.feed.watchers == 1, "closed, minimised or covered")
        graph.rest.windowsChanged(open: false)
        await until("the app rests") {
            clock.advance(by: BackgroundRest.release)
            return graph.rest.isResting
        }
        for _ in 0..<5 {
            window.layoutIfNeeded()
            await Task.yield()
        }
        #expect(graph.monitor.feed.watchers == 1, "leaving the closed window takes nobody else's numbers")
        graph.rest.wake()
        await laidOut(until: 2)
        window.contentView = nil
    }
}
