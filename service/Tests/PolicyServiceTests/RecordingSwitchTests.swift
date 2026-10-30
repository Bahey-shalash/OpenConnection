import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import TrafficStats
import XCTest

@testable import PolicyService

/// The `settings.monitor.recordHistory` switch (history-store-design.md, section 3, owner answer 1). Off: nothing that names a
/// program or a server is written to disk; the nameless totals and the rule usage go on, and the monitor works from memory.
final class RecordingSwitchTests: XCTestCase {
    func testTheSettingIsParsedAndAMissingKeyIsOn() {
        let table: [(String, Bool)] = [
            (#"{"schema":1,"settings":{}}"#, true), (#"{"schema":1,"settings":{"monitor":{}}}"#, true),
            (#"{"schema":1,"settings":{"monitor":{"recordHistory":false}}}"#, false), (#"{"schema":1,"settings":{"monitor":{"recordHistory":true}}}"#, true),
            (#"{"schema":1,"settings":{"monitor":{"recordHistory":"no"}}}"#, true), (#"{"recordHistory":false}"#, true), ("not json", true)
        ]
        XCTAssertTrue(ServiceSettings().recordHistory)
        for (json, on) in table { XCTAssertEqual(ServiceSettings(json: Data(json.utf8)).recordHistory, on, json) }
    }

    /// A copy of the store's files opened on its own: what is on disk, not what the hub holds in memory.
    private func onDisk(_ rig: FeedRig) async throws -> TrafficHistory {
        let copy = try makeTestDirectory()
        defer { try? FileManager.default.removeItem(at: copy) }
        await rig.hub?.drain()
        let source = rig.directory.appendingPathComponent("traffic")
        for name in try FileManager.default.contentsOfDirectory(atPath: source.path) {
            try FileManager.default.copyItem(at: source.appendingPathComponent(name), to: copy.appendingPathComponent(name))
        }
        let store = try PersistentTrafficHistory(
            directory: copy, key: SymmetricKey(data: Data(repeating: 3, count: 32)), configuration: .allTime, durable: false, clock: { 1_900_000_000 })
        return await store.history
    }

    func testOffKeepsNoNameOnDiskButTheTotalsTheRuleUsageAndTheLiveView() async throws {
        let rig = try FeedRig.make()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try XCTUnwrap(rig.hub)
        try await rig.coordinator.replacePolicy(Policy(rules: [Rule(id: "allow-all", action: .allow)], mode: .silentDeny))
        // Recorded while on: stays readable while off.
        let before = UUID()
        try await rig.admit(before)
        try await rig.report(before, sequence: 1, sent: 1, received: 2, closed: true)
        hub.setRecording(false)
        let isOn = await hub.isRecording()
        XCTAssertFalse(isOn)
        let during = UUID()
        rig.clock.advance(by: 10)
        try await rig.admit(during)
        try await rig.report(during, sequence: 1, sent: 30, received: 40)
        XCTAssertEqual(rig.verifier.status().reportsChecked, 2, "the verifier compares whatever is recorded")

        let disk = try await onDisk(rig)
        XCTAssertEqual(disk.connections(limit: 10).map(\.connectionID), [before.uuidString], "no row of the flow while off")
        XCTAssertEqual(disk.counters(.all, scope: .user(rig.user)), Counters(bytesIn: 42, bytesOut: 31, connections: 2, allowed: 2), "nameless totals")
        XCTAssertEqual(disk.allRuleUsage()["allow-all"]?.matchCount, 2, "rule usage goes on")
        XCTAssertEqual(disk.top(.process, windowSeconds: nil, limit: 10).first?.counters.bytesIn, 2, "only the flow recorded while on is named")
        XCTAssertEqual(disk.destinationCount, 1, "the pair of the flow recorded while on, nothing more")

        // The live view while off: both flows, the totals once.
        let rows = try await hub.connections(userID: rig.user, TrafficConnectionsQuery())
        XCTAssertEqual(Set(rows.map(\.connectionID)), [before.uuidString, during.uuidString])
        let overview = try await hub.overview(userID: rig.user)
        XCTAssertEqual(overview.all.bytesIn, 42, "the live store's own count of `all` is not added again")
        XCTAssertEqual(overview.activeConnections, 1)
        let top = try await hub.top(userID: rig.user, TrafficTopQuery(dimension: .process, windowSeconds: nil))
        XCTAssertEqual(top.first?.totals.bytesIn, 42)
        let history = try await hub.historySnapshot(userID: rig.user)
        XCTAssertEqual(history.connections.map(\.descriptor.flowID), [before.uuidString, during.uuidString])
        XCTAssertEqual(history.totalTraffic, TrafficCounter(sent: 31, received: 42))
        let usage = try await hub.ruleUsage(userID: rig.user)
        XCTAssertEqual(usage.first?.matchCount, 2)
    }

    func testSwitchingOnAgainResumesAndForgetsTheLiveView() async throws {
        let rig = try FeedRig.make()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try XCTUnwrap(rig.hub)
        hub.setRecording(false)
        let off = UUID()
        try await rig.admit(off)
        hub.setRecording(true)
        let on = UUID()
        try await rig.admit(on)
        try await rig.report(on, sequence: 1, sent: 3, received: 4)
        let rows = try await hub.connections(userID: rig.user, TrafficConnectionsQuery())
        XCTAssertEqual(rows.map(\.connectionID), [on.uuidString], "the memory-only rows are gone, new ones are recorded")
        let disk = try await onDisk(rig)
        XCTAssertEqual(disk.connections(limit: 10).map(\.connectionID), [on.uuidString])
        XCTAssertEqual(disk.counters(.all, scope: .user(rig.user)).connections, 2, "the flow decided while off is still counted, nameless")
    }

    func testTheSettingIsAppliedByTheConfigurationAndOnlyWritersMayChangeIt() async throws {
        let h = try await ServiceHarness.make(writers: [])
        defer { Task { await h.shutdown() } }
        let isOnAtStart = await h.hub.isRecording()
        XCTAssertTrue(isOnAtStart, "on by default")
        let off = Data(#"{"schema":1,"settings":{"monitor":{"recordHistory":false}}}"#.utf8)
        let current = await h.configuration.settings()
        do {
            _ = try await h.configuration.updateSettings(
                SettingsChange(expectedRevision: current.revision, data: off), as: ConfigurationActor(userID: 501, isAdministrator: false))
            XCTFail("a user who is not a writer changed the setting")
        } catch {}
        let stillOn = await h.hub.isRecording()
        XCTAssertTrue(stillOn)
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: current.revision, data: off))
        let nowOff = await h.hub.isRecording()
        XCTAssertFalse(nowOff)
    }
}
