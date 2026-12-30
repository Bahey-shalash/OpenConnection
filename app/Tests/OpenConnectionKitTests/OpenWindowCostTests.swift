import AppKit
import Foundation
import PolicyWire
import PortsTestSupport
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// What an open window costs per poll, for comparing two versions by hand:
/// `OPENCONNECTION_BENCHMARK=1 swift test --filter OpenWindowCostTests`. It checks nothing: the times depend on the Mac.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["OPENCONNECTION_BENCHMARK"] == "1"), .serialized)
@MainActor struct OpenWindowCostTests {
    private static let start: Int64 = 1_800_000_000
    private static let polls = 200

    private func rows(_ poll: Int) throws -> [TrafficConnectionRow] { try (0..<1_000).map { try row($0, poll: poll) } }
    private func row(_ i: Int, poll: Int) throws -> TrafficConnectionRow {
        // Twenty of the thousand go on sending, as on a Mac that somebody uses.
        let steps = i < 20 ? poll : 0
        let domain = "example\(i % 60).com"
        let lastSeen = Self.start - Int64(i) + Int64(steps * 5)
        let bytes = UInt64(1_000 + i + steps * 700)
        return try FakeTraffic.row(
            "c\(i)", process: "/Applications/App\(i % 40).app/Contents/MacOS/App\(i % 40)", host: "h\(i % 300).\(domain)", domain: domain,
            outcome: i % 9 == 0 ? .denied : .allowed, lastSeen: lastSeen, bytesIn: bytes, location: location(i % 60))
    }
    private func latitude(_ i: Int) -> Double { Double(i % 12) * 9 - 45 }
    private func longitude(_ i: Int) -> Double { Double(i) * 5.5 - 160 }
    private func location(_ i: Int) -> [String: Any] {
        ["kind": "located", "countryCode": "DE", "city": "City\(i)", "latitude": latitude(i), "longitude": longitude(i)]
    }
    private func places(_ poll: Int) throws -> TrafficGeoSummary { try GeoMapFakes.summary((0..<60).map { place($0, poll: poll) }) }
    private func place(_ i: Int, poll: Int) -> [String: Any] {
        let bytes = 1_000_000 - i * 10_000 + (i < 5 ? poll * 700 : 0)
        return GeoMapFakes.group(
            "DE||City\(i)", country: "DE", city: "City\(i)", lat: latitude(i), lon: longitude(i), connections: 17, bytesIn: UInt64(bytes))
    }

    /// Seconds of processor time of the whole process.
    private func spent() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    private func measure(_ name: String, isBusy: Bool, map: Bool, _ page: (AppGraph) -> some View) async throws {
        let clock = ManualClock(now: Date(timeIntervalSince1970: TimeInterval(Self.start)))
        let graph = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        graph.store.settings.general.welcomeShown = true
        let traffic = FakeTraffic()
        traffic.alignsSeries = true
        traffic.rows = try rows(0)
        traffic.geo = try places(0)
        graph.monitor.feed.trafficSource = traffic
        graph.monitor.geo.source = traffic
        graph.monitor.geo.visible = map
        let host = NSHostingView(rootView: page(graph).frame(width: 1200, height: 800))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        await graph.monitor.refresh(background: false)
        for _ in 0..<10 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
        }
        let contents = try (1...Self.polls).map { try (rows(isBusy ? $0 : 0), places(isBusy ? $0 : 0)) }
        graph.monitor.feed.watch()
        var total = 0.0
        for (rows, places) in contents {
            traffic.rows = rows
            traffic.geo = places
            clock.advance(by: 5)
            let before = spent()
            await graph.monitor.refresh(background: true)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
            host.layoutSubtreeIfNeeded()
            total += spent() - before
        }
        window.contentView = nil
        print("COST \(name), \(isBusy ? "busy" : "quiet"): \(String(format: "%.1f", total / Double(Self.polls) * 1_000)) ms per poll")
    }

    @Test("Home", arguments: [false, true]) func home(isBusy: Bool) async throws {
        try await measure("Home", isBusy: isBusy, map: false) { HomeView(open: { _ in }).appParts($0) }
    }
    @Test("the Map page", arguments: [false, true]) func mapPage(isBusy: Bool) async throws {
        try await measure("Map page", isBusy: isBusy, map: true) { MonitorWindowView(embedded: true).appParts($0) }
    }
    /// The lists alone, read as often as the page's views read them in one layout.
    @Test("the lists alone") func listsAlone() async throws {
        let model = MonitorScreenModel(clock: ManualClock(now: Date(timeIntervalSince1970: TimeInterval(Self.start))))
        let traffic = FakeTraffic()
        traffic.alignsSeries = true
        model.feed.trafficSource = traffic
        model.geo.source = traffic
        model.geo.visible = true
        model.filter = .allowed
        let contents = try (1...Self.polls).map { try rows($0) }
        traffic.geo = try places(0)
        var total = 0.0
        for rows in contents {
            traffic.rows = rows
            await model.refresh()
            let before = spent()
            _ = (model.rows, model.records, model.chart, model.totals, model.privateRelayCount, model.availableFilters, model.geo.caption)
            for _ in 0..<8 { _ = model.geo.placed }
            _ = (model.geo.unplaced, model.geo.maximumBytes, model.geo.markers)
            total += spent() - before
        }
        print("COST lists of the Map page with a filter: \(String(format: "%.1f", total / Double(Self.polls) * 1_000)) ms per layout")
    }
}
