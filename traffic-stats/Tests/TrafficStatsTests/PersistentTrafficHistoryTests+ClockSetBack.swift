import CryptoKit
import Foundation
import PortsTestSupport
import Testing

@testable import TrafficStats

/// The clock ran ahead for a while and was corrected: an empty battery, or a date set by hand.
extension PersistentTrafficHistoryTests {
    private func store(_ clock: ManualClock) throws -> PersistentTrafficHistory {
        try PersistentTrafficHistory(
            directory: URL(fileURLWithPath: "/store"), key: key, configuration: .allTime, durable: false, compactionThresholdBytes: 1 << 20,
            generationProtection: .directoryFile, allowRollback: false, clock: { Int64(clock.now().timeIntervalSince1970) }, fileSystem: files,
            journals: journals)
    }
    /// One connection of ten seconds and 100 bytes, as the service records it.
    private func connect(_ id: String, _ app: String, at time: Int64, in store: PersistentTrafficHistory) async throws {
        try await store.record([.event(openEv(time, id, proc: app, host: "\(app).example", rule: "rule-\(app)"))])
        try await store.record([.event(dataEv(time + 5, id, 60, 40)), .event(.close(at: time + 10, connectionID: id))])
    }

    @Test("the charts go on by the minute after a clock that ran ahead is set back", arguments: [7_200, 30 * 86_400, 500 * 86_400] as [Int64])
    func theChartsGoOnAfterTheClockIsSetBack(ahead: Int64) async throws {
        let clock = ManualClock(now: Date(timeIntervalSince1970: TimeInterval(base)))
        let store = try store(clock)
        try await connect("before", "first", at: base - 600, in: store)
        clock.setWallClock(to: Date(timeIntervalSince1970: TimeInterval(base + ahead)))
        try await connect("ahead", "second", at: base + ahead - 20, in: store)
        clock.setWallClock(to: Date(timeIntervalSince1970: TimeInterval(base + 60)))
        try await connect("after", "third", at: base + 40, in: store)
        let again = try self.store(clock)
        for history in [await store.history, await again.history] {
            let series = history.timeSeries(.process, name: "third", from: base, to: base + 60, step: 10)
            #expect(series.filter { $0.counters.totalBytes > 0 }.map(\.start) == [base + 40])
            #expect(history.now == base + 60)
            #expect(Set(history.connections(matching: ConnectionFilter(), limit: 10).map(\.connectionID)).isSuperset(of: ["ahead", "after"]))
            #expect(history.counters(.all).totalBytes == 300)
        }
    }

    @Test("connections from both sides of a clock that is set back can be hidden without a trace")
    func hidingWorksAcrossASetBack() async throws {
        let clock = ManualClock(now: Date(timeIntervalSince1970: TimeInterval(base)))
        let store = try store(clock)
        // Long enough to roll up what came before, and short enough to keep its row.
        let ahead: Int64 = 2 * 86_400
        try await connect("before", "first", at: base - 600, in: store)
        clock.setWallClock(to: Date(timeIntervalSince1970: TimeInterval(base + ahead)))
        try await connect("ahead", "second", at: base + ahead - 20, in: store)
        clock.setWallClock(to: Date(timeIntervalSince1970: TimeInterval(base + 60)))
        try await connect("after", "third", at: base + 40, in: store)
        let ids = Set(await store.history.connections(matching: ConnectionFilter(), limit: 10).map(\.connectionID))
        #expect(ids == ["before", "ahead", "after"])
        #expect(try await store.hide(connectionIDs: ["before", "ahead", "after"]) == 3)
        let history = await store.history
        for window in [nil, 60 * 86_400] as [Int64?] {
            #expect(history.topProcesses(windowSeconds: window, now: base + ahead + 60).isEmpty)
            #expect(history.counters(.hidden, windowSeconds: window, now: base + ahead + 60).totalBytes == 300)
        }
    }

    @Test("a small correction of the clock writes nothing anew")
    func aSmallCorrectionChangesNothing() async throws {
        let clock = ManualClock(now: Date(timeIntervalSince1970: TimeInterval(base)))
        let store = try store(clock)
        try await connect("before", "first", at: base - 10, in: store)
        clock.setWallClock(to: Date(timeIntervalSince1970: TimeInterval(base - 200)))
        let generation = await store.generation
        try await connect("after", "second", at: base - 210, in: store)
        #expect(await store.generation == generation + 2)
        #expect(await store.history.watermark == base)
    }

    @Test("a clock that is far behind for a while loses nothing that was recorded before")
    func aClockFarBehindLosesNothing() async throws {
        let clock = ManualClock(now: Date(timeIntervalSince1970: TimeInterval(base)))
        let store = try store(clock)
        try await connect("before", "first", at: base - 600, in: store)
        let behind = base - 3_000 * 86_400
        clock.setWallClock(to: Date(timeIntervalSince1970: TimeInterval(behind)))
        try await connect("behind", "second", at: behind - 20, in: store)
        clock.setWallClock(to: Date(timeIntervalSince1970: TimeInterval(base + 60)))
        try await connect("after", "third", at: base + 40, in: store)
        let again = try self.store(clock)
        for history in [await store.history, await again.history] {
            let day = Set(history.topProcesses(windowSeconds: 86_400, now: base + 60).map(\.name))
            #expect(day == ["first", "third"])
            #expect(Set(history.connections(matching: ConnectionFilter(), limit: 10).map(\.connectionID)).isSuperset(of: ["before", "after"]))
            #expect(history.counters(.all).totalBytes == 300)
        }
    }
}
