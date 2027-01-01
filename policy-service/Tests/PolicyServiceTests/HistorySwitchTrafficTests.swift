import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

/// What a connection moves while the history is switched off, on again or erased belongs to the totals, and counts once.
struct HistorySwitchTrafficTests {
    private let scratch = ScratchFolder("history-switch")

    /// Connections, bytes received and bytes sent.
    private func total(_ rig: FeedRig) async throws -> [UInt64] {
        let all = try #require(try await rig.hub?.wholeHistory()).counters(.all)
        return [all.connections, all.bytesIn, all.bytesOut]
    }

    @Test("a connection that began while the history was off goes on counting when it is switched on")
    func bytesAfterTheHistoryIsSwitchedOnCount() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let id = UUID()
        rig.hub?.setRecording(false)
        try await rig.admit(id)
        try await rig.report(id, sequence: 1, sent: 5, received: 5)
        rig.hub?.setRecording(true)
        rig.clock.advance(by: 5)
        try await rig.report(id, sequence: 2, sent: 1_005, received: 2_005)
        #expect(try await total(rig) == [1, 2_005, 1_005])
        #expect(try await rig.rows().isEmpty, "what began while nothing was recorded is not named afterwards")
    }

    @Test("a connection goes on counting after the history was erased, and stays erased")
    func bytesAfterAnEraseCount() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let id = UUID()
        try await rig.admit(id)
        try await rig.report(id, sequence: 1, sent: 5, received: 5)
        _ = try await rig.hub?.eraseHistory(EraseHistoryRequest())
        rig.clock.advance(by: 5)
        try await rig.report(id, sequence: 2, sent: 1_005, received: 2_005)
        #expect(try await total(rig) == [0, 2_000, 1_000])
        #expect(try await rig.rows().isEmpty)
    }

    @Test("a hidden connection counts once, and what comes after a close not at all")
    func hiddenAndClosedConnectionsCountAsBefore() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try #require(rig.hub)
        let (hidden, closed) = (UUID(), UUID())
        for id in [hidden, closed] {
            try await rig.admit(id)
            try await rig.report(id, sequence: 1, sent: 5, received: 5, closed: id == closed)
        }
        try await hub.hide(userID: rig.user, flowIDs: [hidden.uuidString])
        try await rig.report(hidden, sequence: 2, sent: 15, received: 25)
        hub.recordTraffic(userID: rig.user, flowID: closed.uuidString, bytesIn: 100, bytesOut: 100, closed: false)
        #expect(try await total(rig) == [2, 30, 20])
        #expect(try await rig.rows().map(\.connectionID) == [closed.uuidString])
    }

    @Test("with the history off a connection counts once, however often the filter connects anew, and a new one counts")
    func aRunningConnectionCountsOnceWithTheHistoryOff() async throws {
        let rule = Rule(id: "allow", action: .allow)
        let rig = try FeedRig.make(scratch: scratch, rules: [rule])
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try #require(rig.hub)
        hub.setRecording(false)
        let (known, unseen) = (UUID(), UUID())
        try await rig.admit(known)
        try await rig.report(known, sequence: 1, sent: 5, received: 5)
        await rig.session.close()
        let next = ProviderFlowSession(admission: rig.coordinator, flowResolver: .ownProcess, traffic: hub)
        try await rig.admit(known, running: .allowed, over: next)
        try await rig.report(known, sequence: 2, sent: 5, received: 5, over: next)
        #expect(try await total(rig) == [1, 5, 5])
        #expect(try await hub.settled().live?.connections(limit: 10, scope: .user(rig.user)).map(\.closedAt) == [nil], "the monitor shows it as open")
        // Let through while the service was away, so nobody has counted it.
        try await rig.admit(unseen, running: .undecided, over: next)
        #expect(try await total(rig) == [2, 5, 5])
        #expect(try await hub.settledStore().ruleUsage("allow")?.matchCount == 2)
        await next.close()
    }

    @Test("with the history off the monitor goes on showing connections after a clock that ran ahead is set back")
    func theMonitorGoesOnAfterTheClockIsSetBack() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try #require(rig.hub)
        hub.setRecording(false)
        let (right, ahead, after) = (rig.clock.now(), UUID(), UUID())
        rig.clock.advance(by: 30 * 86_400)
        try await rig.admit(ahead)
        _ = try await hub.settled()
        rig.clock.setWallClock(to: right)
        try await rig.admit(after)
        let live = try #require(try await hub.settled().live)
        #expect(Set(live.connections(limit: 10, scope: .user(rig.user)).map(\.connectionID)) == [ahead.uuidString, after.uuidString])
        #expect(live.now == Int64(right.timeIntervalSince1970))
    }

    @Test("a connection whose row was closed while the history was off goes on counting when it is switched on")
    func bytesOfARowClosedMeanwhileCount() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try #require(rig.hub)
        let id = UUID()
        try await rig.admit(id)
        try await rig.report(id, sequence: 1, sent: 5, received: 5)
        hub.setRecording(false)
        await rig.session.close()
        let next = ProviderFlowSession(admission: rig.coordinator, flowResolver: .ownProcess, traffic: hub)
        try await rig.admit(id, running: .allowed, over: next)
        // The first report on a new connection of the filter only says how far it is.
        try await rig.report(id, sequence: 2, sent: 5, received: 5, over: next)
        hub.setRecording(true)
        rig.clock.advance(by: 5)
        try await rig.report(id, sequence: 3, sent: 1_005, received: 2_005, over: next)
        #expect(try await total(rig) == [1, 2_005, 1_005])
        try await rig.report(id, sequence: 4, sent: 1_006, received: 2_005, closed: true, over: next)
        #expect(try await total(rig) == [1, 2_005, 1_006], "the last bytes come with the close")
        hub.recordTraffic(userID: rig.user, flowID: id.uuidString, bytesIn: 100, bytesOut: 100, closed: false)
        #expect(try await total(rig) == [1, 2_005, 1_006], "nothing comes after it")
        await next.close()
    }

    @Test("a connection counted before is not counted again when the filter announces it with the history on, and gets its row", arguments: [true, false])
    func aCountedConnectionGetsItsRowUncounted(erased: Bool) async throws {
        let rig = try FeedRig.make(scratch: scratch, rules: [Rule(id: "allow", action: .allow)])
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try #require(rig.hub)
        let (known, unseen) = (UUID(), UUID())
        if !erased { hub.setRecording(false) }
        try await rig.admit(known)
        try await rig.report(known, sequence: 1, sent: 5, received: 5)
        if erased { _ = try await hub.eraseHistory(EraseHistoryRequest()) } else { hub.setRecording(true) }
        let before = try await total(rig)
        await rig.session.close()
        let next = ProviderFlowSession(admission: rig.coordinator, flowResolver: .ownProcess, traffic: hub)
        try await rig.admit(known, running: .allowed, over: next)
        #expect(try await total(rig) == before)
        #expect(try await hub.settledStore().ruleUsage("allow")?.matchCount == 1)
        try await rig.report(known, sequence: 2, sent: 5, received: 5, over: next)
        try await rig.report(known, sequence: 3, sent: 15, received: 25, over: next)
        let row = try #require(try await rig.rows().first)
        #expect(row.connectionID == known.uuidString && row.closedAt == nil)
        #expect([row.bytesIn, row.bytesOut] == [20, 10])
        // Let through while the service was away, so nobody has counted it.
        try await rig.admit(unseen, running: .undecided, over: next)
        #expect(try await total(rig) == [before[0] + 1, before[1] + 20, before[2] + 10])
        #expect(try await hub.settledStore().ruleUsage("allow")?.matchCount == 2)
        await next.close()
    }

    @Test("with the history off a quiet connection stays in the monitor for what it transfers later, and a closed one goes after minutes")
    func aQuietConnectionStaysInTheMonitorWithTheHistoryOff() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try #require(rig.hub)
        hub.setRecording(false)
        let (quiet, busy, hidden, closed) = (UUID(), UUID(), UUID(), UUID())
        for id in [quiet, busy, hidden, closed] {
            try await rig.admit(id)
            try await rig.report(id, sequence: 1, sent: 5, received: 5, closed: id == closed)
        }
        try await hub.hide(userID: rig.user, flowIDs: [hidden.uuidString])
        for minute in UInt64(1)...21 {
            rig.clock.advance(by: 60)
            try await rig.report(busy, sequence: 1 + minute, sent: 5 + minute, received: 5)
        }
        for id in [quiet, hidden] { try await rig.report(id, sequence: 2, sent: 1_000, received: 5) }
        let rows = try await hub.connections(userID: rig.user, TrafficConnectionsQuery())
        #expect(rows.reduce(into: [:]) { $0[$1.connectionID] = $1.bytesOut } == [quiet.uuidString: 1_000, busy.uuidString: 26])
        #expect(try await hub.overview(userID: rig.user).hidden.bytesOut == 1_000)
    }
}
