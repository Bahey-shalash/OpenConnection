import Foundation
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import OpenConnectionKit

/// A traffic source that holds the first answer of one kind back until the test lets it go.
private final class HeldTraffic: TrafficSource, @unchecked Sendable {
    enum Held { case rows, places }
    let base = FakeTraffic()
    let asked = Occurrence()
    let gate = AsyncStream<Void>.makeStream()
    private let held: Held
    private let lock = NSLock()
    private var isFirst: [Held: Bool] = [:]
    private var windows: [Int64?] = [], since: [Int64?] = []
    var placeWindows: [Int64?] { lock.withLock { windows } }
    var rowsSince: [Int64?] { lock.withLock { since } }

    init(_ held: Held) { self.held = held }
    private func holdIfFirst(_ kind: Held) async {
        let hold = lock.withLock { () -> Bool in
            defer { isFirst[kind] = false }
            return kind == held && isFirst[kind] ?? true
        }
        guard hold else { return }
        asked.fulfill()
        for await _ in gate.stream { break }
    }
    func overview() async throws -> TrafficOverview { try await base.overview() }
    func connections(_ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] {
        if query.outcome == nil { lock.withLock { since.append(query.seenSince) } }
        // The service answers with what it has when it is asked; only the way back takes long.
        let answer = try await base.connections(query)
        await holdIfFirst(.rows)
        return answer
    }
    func series(_ query: TrafficSeriesQuery) async throws -> [TrafficSeriesPoint] { try await base.series(query) }
    func hide(flowIDs: [String]) async throws -> HideResult { try await base.hide(flowIDs: flowIDs) }
    func geoSummary(_ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary {
        lock.withLock { windows.append(query.windowSeconds) }
        await holdIfFirst(.places)
        return try await base.geoSummary(query)
    }
}

/// Refreshes and changes that fall into a poll that is still reading.
extension MonitorScreenModelTests {
    private func polled(_ traffic: HeldTraffic) -> MonitorScreenModel {
        let model = MonitorScreenModel(clock: ManualClock(now: Date(timeIntervalSince1970: 1_000_000)))
        var preferences = AppSettings.Monitor()
        preferences.range = .day
        model.feed.readPreferences = { preferences }
        model.writePreferences = { preferences = $0 }
        model.feed.trafficSource = traffic
        model.geo.source = traffic
        model.geo.visible = true
        model.feed.watch()
        return model
    }

    @Test("after the history is erased, nothing read before stays, not even the answer of a poll that was reading")
    func erasedConnectionsDoNotComeBack() async throws {
        let traffic = HeldTraffic(.rows)
        let row = try FakeTraffic.row(
            "a", process: "/usr/bin/curl", host: "a.example.com", domain: "example.com", outcome: .denied, lastSeen: 1_000_000)
        traffic.base.rows = [row]
        let model = polled(traffic)
        let poll = Task { await model.refresh(background: true) }
        await traffic.asked.wait(timeout: .seconds(60))
        model.feed.forget()
        traffic.gate.continuation.finish()
        await poll.value
        #expect(model.feed.connections.isEmpty)
        #expect(model.feed.denials.isEmpty)
        await model.refresh()
        #expect(model.feed.connections.count == 1, "what the service still has is read again")
        traffic.base.rows = []
        model.feed.forget()
        #expect(model.feed.connections.isEmpty)
        #expect(model.feed.denials.isEmpty)
        #expect(model.feed.daily == DailySummary())
    }

    @Test("a time range picked while a poll is reading is fetched after it", arguments: [true, false])
    func rangePickedDuringAPoll(whileTheRowsAreRead: Bool) async throws {
        let traffic = HeldTraffic(whileTheRowsAreRead ? .rows : .places)
        traffic.base.geo = try GeoMapFakes.standard()
        let model = polled(traffic)
        let poll = Task { await model.refresh(background: true) }
        await traffic.asked.wait(timeout: .seconds(60))
        model.range = .hour
        let asked = Task { await model.refresh() }
        for _ in 0..<200 { await Task.yield() }
        traffic.gate.continuation.finish()
        await poll.value
        await asked.value
        #expect(traffic.rowsSince.last == 1_000_000 - 3600)
        #expect(traffic.placeWindows.last == 3600)
    }

    @Test("connections that were just hidden do not come back with a poll that began before")
    func hiddenConnectionsStayHidden() async throws {
        let traffic = HeldTraffic(.rows)
        traffic.base.rows = [
            try FakeTraffic.row("secret", process: "/usr/bin/curl", host: "secret.example", domain: nil, outcome: .denied, lastSeen: 999_990),
            try FakeTraffic.row("other", process: "/usr/bin/curl", host: "other.example", domain: nil, lastSeen: 999_990)
        ]
        let model = polled(traffic)
        let poll = Task { await model.refresh(background: true) }
        await traffic.asked.wait(timeout: .seconds(60))
        await model.feed.hide(flowIDs: ["secret"])
        traffic.gate.continuation.finish()
        await poll.value
        #expect(model.feed.connections.map(\.id) == ["other"])
        #expect(model.feed.denials.isEmpty)
    }
}
