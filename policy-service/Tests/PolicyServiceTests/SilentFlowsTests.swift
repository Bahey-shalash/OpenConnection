import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

/// Connections macOS never reports: they ended while they waited for their verdict.
struct SilentFlowsTests {
    private let scratch = ScratchFolder("silent-flows")
    private let start: Int64 = 1_800_000_000

    private func open(_ id: String, by owner: String, helper: String? = nil, in rig: FeedRig) async throws {
        var flow = Flow(
            id: id, process: ProcessIdentity(path: "/Applications/Mail.app", instanceID: owner), userID: rig.user, direction: .outgoing, transport: .tcp,
            remoteAddress: "203.0.113.10", remotePort: 443, timestamp: rig.clock.now())
        flow.helper = helper.map { ProcessIdentity(path: "/usr/bin/curl", instanceID: $0) }
        let decision = ServiceDecision(flowID: id, action: .allow, ruleID: nil, reason: "test", hideFromMonitor: false)
        try #require(rig.hub).decisionMade(DecisionEvent(flow: flow, decision: decision, source: .policy, at: rig.clock.now()))
        // As the tick of the host does within a second.
        await rig.hub?.drain()
    }
    private func closedAt(_ rig: FeedRig) async throws -> [String: Int64?] {
        Dictionary(uniqueKeysWithValues: try await rig.rows().map { ($0.connectionID, $0.closedAt) })
    }

    @Test("a connection that never reported ends with its process, when it was last heard of")
    func aSilentConnectionEndsWithItsProcess() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try #require(rig.hub)
        try await open("gone", by: "ended", in: rig)
        try await open("runs", by: "running", in: rig)
        try await open("unknown", by: "no answer", in: rig)
        try await open("gone-helper", by: "running", helper: "ended", in: rig)
        try await open("running-helper", by: "ended", helper: "running", in: rig)
        try await open("reported", by: "ended", in: rig)
        hub.recordReport(userID: rig.user, flowID: "reported", disposition: .allow, sequence: 1, bytesIn: 1, bytesOut: 1, closed: false)
        let liveness = ScriptedLiveness(["ended": false, "running": true])
        rig.clock.advance(by: 30)
        await hub.closeEndedConnections(liveness: liveness)
        #expect(try await closedAt(rig).values.allSatisfy { $0 == nil }, "one this young may still report")
        rig.clock.advance(by: 1_800)
        await hub.closeEndedConnections(liveness: liveness)
        let ended = try await closedAt(rig)
        #expect(ended.filter { $0.value != nil } == ["gone": start, "gone-helper": start])
        #expect(ended.count == 6)
        #expect(try await hub.overview(userID: rig.user).activeConnections == 4)
    }

    /// The process handed its socket to another one before it ended.
    @Test("a connection that reports after all is open again and keeps its bytes")
    func aConnectionThatReportsAfterAllIsOpenAgain() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try #require(rig.hub)
        try await open("handed-on", by: "ended", in: rig)
        rig.clock.advance(by: 600)
        await hub.closeEndedConnections(liveness: ScriptedLiveness(["ended": false]))
        #expect(try await closedAt(rig) == ["handed-on": start])
        hub.recordReport(userID: rig.user, flowID: "handed-on", disposition: .allow, sequence: 1, bytesIn: 70, bytesOut: 7, closed: false)
        #expect(try await closedAt(rig) == ["handed-on": nil])
        rig.clock.advance(by: 600)
        await hub.closeEndedConnections(liveness: ScriptedLiveness(["ended": false]))
        let row = try #require(try await rig.rows().first)
        #expect([row.bytesIn, row.bytesOut] == [70, 7])
        #expect(row.closedAt == nil)
        #expect(try await #require(hub.wholeHistory()).counters(.all).connections == 1)
    }

    @Test("with the history off such a connection ends too, in the list and in what was recorded before", arguments: [false, true])
    func itEndsWithTheHistoryOff(beganBefore: Bool) async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let hub = try #require(rig.hub)
        if !beganBefore { hub.setRecording(false) }
        try await open("gone", by: "ended", in: rig)
        if beganBefore { hub.setRecording(false) }
        rig.clock.advance(by: 2 * 86_400)
        await hub.closeEndedConnections(liveness: ScriptedLiveness(["ended": false]))
        #expect(try await hub.overview(userID: rig.user).activeConnections == 0)
        #expect(try await rig.rows().allSatisfy { $0.closedAt != nil })
    }
}
