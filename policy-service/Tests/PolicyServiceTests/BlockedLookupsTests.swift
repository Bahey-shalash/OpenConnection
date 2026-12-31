import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

/// What a list stops at the name lookup never becomes a connection. It is in the history all the same, without filling it.
struct BlockedLookupsTests {
    private let scratch = ScratchFolder("lookups")
    private let start: Int64 = 1_800_000_000

    private func lookup(_ name: String = "ads.example", by path: String = "/bin/a") -> BlockedLookup {
        BlockedLookup(name: name, ruleID: "list-1", processPath: path, userID: 501)
    }
    private func store() throws -> PersistentTrafficHistory {
        try PersistentTrafficHistory(
            directory: try scratch.privateDirectory(), key: SymmetricKey(data: Data(repeating: 6, count: 32)), configuration: .allTime, durable: false,
            clock: { 1_800_000_000 })
    }

    @Test("the lookups of one name by one app within an hour are one row, written at most once a minute")
    func oneRowAnHour() {
        var lookups = BlockedLookups(run: "r")
        #expect(lookups.place(of: lookup(), at: start) == .new(id: "lookup-r-1"))
        #expect(lookups.place(of: lookup(), at: start + 59) == .written)
        #expect(lookups.place(of: lookup(), at: start + 60) == .again(id: "lookup-r-1"))
        #expect(lookups.place(of: lookup(by: "/bin/b"), at: start + 61) == .new(id: "lookup-r-2"), "another app")
        #expect(lookups.place(of: lookup("other.example"), at: start + 61) == .new(id: "lookup-r-3"), "another name")
        #expect(lookups.place(of: lookup(), at: start + 3_600) == .new(id: "lookup-r-4"), "an hour later")
        #expect(lookups.place(of: lookup(), at: start) == .new(id: "lookup-r-5"), "the clock was set back")
    }

    @Test("names without end do not take memory without end")
    func rememberedRowsAreLimited() {
        var lookups = BlockedLookups(run: "r")
        for number in 0..<(BlockedLookups.limit * 3) { _ = lookups.place(of: lookup("n\(number).example"), at: start) }
        #expect(lookups.count <= BlockedLookups.limit)
    }

    @Test("a refused lookup is one denied connection of the app, and every one counts for the rule")
    func aRefusedLookupIsInTheHistory() async throws {
        let store = try store()
        let recorder = TrafficRecorder(store: store, clock: ManualClock())
        for seconds in [0, 1, 2, 90] as [Int64] { recorder.enqueue(.blockedLookup(lookup(), at: start + seconds)) }
        await recorder.drain()
        let history = await store.history
        let row = try #require(history.connections(limit: 10, scope: .all).first)
        #expect(history.connections(limit: 10, scope: .all).count == 1)
        #expect(row.host == "ads.example" && row.codeIdentity == "/bin/a" && row.outcome == .denied && row.ruleID == "list-1")
        #expect(row.remoteAddress == nil && row.firstSeen == start && row.lastSeen == start + 90 && row.closedAt != nil)
        #expect(history.counters(.all) == Counters(connections: 1, denied: 1))
        #expect(history.ruleUsage("list-1")?.matchCount == 4)
        #expect(await recorder.droppedJobs == 0)
    }

    private func decision(_ id: String, to address: String, _ action: PolicyCore.Action, by path: String = "/bin/a") -> TrafficRecorder.Job {
        let at = Date(timeIntervalSince1970: TimeInterval(start + 1))
        let flow = Flow(
            id: id, process: ProcessIdentity(path: path), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: address, remotePort: 443,
            timestamp: at)
        let decision = ServiceDecision(flowID: id, action: action, ruleID: "list-1", reason: "", hideFromMonitor: false)
        return .decision(DecisionEvent(flow: flow, decision: decision, source: .policy, at: at))
    }

    /// curl connects to 0.0.0.0 after a blocked lookup, Safari does not: one stopped site is one row either way.
    @Test("the connection to nowhere that follows a refused lookup is not a second row")
    func theConnectionToNowhereIsNotASecondRow() async throws {
        let store = try store()
        let recorder = TrafficRecorder(store: store, clock: ManualClock())
        recorder.enqueue(.blockedLookup(lookup(), at: start))
        for job in [
            decision("echo4", to: "0.0.0.0", .deny), decision("echo6", to: "::", .deny), decision("other app", to: "0.0.0.0", .deny, by: "/bin/b"),
            decision("allowed", to: "0.0.0.0", .allow), decision("server", to: "192.0.2.1", .deny)
        ] {
            recorder.enqueue(job)
        }
        recorder.enqueue(.report(FlowReport(userID: 501, flowID: "echo4", bytesIn: 0, bytesOut: 0, closed: true, disposition: .denied), at: start + 2))
        await recorder.drain()
        let rows = await store.history.connections(limit: 10, scope: .all).map(\.connectionID)
        #expect(rows.filter { !$0.hasPrefix("lookup-") }.sorted() == ["allowed", "other app", "server"] && rows.count == 4)
        #expect(await store.history.ruleUsage("list-1")?.matchCount == 4, "the lookup and the three, not the two that repeat it")
        #expect(await recorder.droppedJobs == 0)
    }

    @Test("while nothing is recorded, the name stays out of the files and shows in the live monitor")
    func namesStayOutOfTheFilesWhileRecordingIsOff() async throws {
        let store = try store()
        let recorder = TrafficRecorder(store: store, clock: ManualClock())
        recorder.enqueue(.recording(false))
        recorder.enqueue(.blockedLookup(lookup(), at: start))
        await recorder.drain()
        let history = await store.history
        #expect(history.connections(limit: 10, scope: .all).isEmpty)
        #expect(history.counters(.all).denied == 1)
        #expect(history.ruleUsage("list-1")?.matchCount == 1)
        #expect(await recorder.live?.connections(limit: 10, scope: .all).map(\.host) == ["ads.example"])
    }
}
