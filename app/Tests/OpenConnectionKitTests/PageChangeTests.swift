import AppKit
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// What a page does that was not there when the window opened. macOS (27.3) dropped the keyboard focus on such a page, and then the title.
@MainActor struct PageChangeTests {
    private final class KeyWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }
    private func openedOnHome() async throws -> (graph: AppGraph, window: NSWindow) {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.store.settings.general.welcomeShown = true
        try graph.store.repository.importBlocklist(Data("ads.example.com\n".utf8), name: "List")
        for i in 0..<12 { try graph.store.repository.allowSite("site\(i).example.com") }
        let size = NSSize(width: 1200, height: 800)
        let window = KeyWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let controller = NSHostingController(rootView: MainWindowView().appParts(graph))
        controller.sceneBridgingOptions = .all
        window.contentViewController = controller
        window.orderBack(nil)
        window.setContentSize(size)
        try await settle(window)
        return (graph, window)
    }
    private func settle(_ window: NSWindow) async throws {
        for _ in 0..<20 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    private func click(at point: NSPoint, in window: NSWindow) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            NSApp.sendEvent(try #require(event))
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private func color(at point: NSPoint, in window: NSWindow) throws -> NSColor {
        let view = try #require(window.contentView)
        let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        let scale = Double(picture.pixelsWide) / view.bounds.width
        return try #require(picture.colorAt(x: Int(point.x * scale), y: Int((view.bounds.height - point.y) * scale)))
    }

    @Test("a row that is clicked keeps the keyboard")
    func clickedRowKeepsFocus() async throws {
        let (graph, window) = try await openedOnHome()
        defer { window.close() }
        graph.navigator.open(.blocklists)
        try await settle(window)
        var kept = 0
        for y in stride(from: 400.0, to: 200, by: -40) {
            let point = NSPoint(x: 860, y: y)
            let before = try color(at: point, in: window)
            try await click(at: point, in: window)
            try await settle(window)
            if try color(at: point, in: window) != before { kept += 1 }
        }
        #expect(kept >= 3)
    }

    @Test("the window says the title of the page it shows")
    func titleFollowsPage() async throws {
        let (graph, window) = try await openedOnHome()
        defer { window.close() }
        let list = try #require(graph.store.repository.blocklists.first).id
        let stops: [(MainDestination, String)] = [
            (.blocklists, "Blocking"), (.profiles, "Profiles"), (.home, "Home"), (.rules(.all), "Rules"), (.rules(.blocklist(list)), "List"),
            (.rules(.proposed), "Rules"), (.dns, "DNS"), (.home, "Home")
        ]
        for (stop, title) in stops {
            graph.navigator.open(stop)
            try await settle(window)
            #expect(window.title == title)
        }
    }

    @Test("a group that is gone is passed on the way back")
    func aGoneGroupIsPassedOnTheWayBack() async throws {
        let (graph, window) = try await openedOnHome()
        defer { window.close() }
        let group = try graph.store.repository.addGroup(name: "Gone")
        for stop: MainDestination in [.rules(.group(group.id)), .dns] {
            graph.navigator.open(stop)
            try await settle(window)
        }
        try graph.store.repository.deleteGroup(group.id, deleteRules: true)
        graph.navigator.open(.back)
        try await settle(window)
        #expect(window.title == "Rules")
        #expect(!graph.navigator.trail.ahead.isEmpty, "the way forward is not lost")
        graph.navigator.open(.back)
        try await settle(window)
        #expect(window.title == "Home")
    }
}
