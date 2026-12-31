import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

/// The recorder writes jobs together, keeps their order and does not grow without limit.
struct TrafficRecorderBatchTests {
    private let scratch = ScratchFolder("recorder")
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    private func store(maximumConnections: Int = 50_000) throws -> PersistentTrafficHistory {
        var configuration = HistoryConfiguration.allTime
        configuration.maxConnections = maximumConnections
        return try PersistentTrafficHistory(
            directory: try scratch.privateDirectory(), key: SymmetricKey(data: Data(repeating: 6, count: 32)), configuration: configuration, durable: false,
            clock: { 1_800_000_000 })
    }
    private func decision(_ id: String, rule: String? = nil, hide: Bool = false) -> TrafficRecorder.Job {
        let flow = Flow(
            id: id, process: ProcessIdentity(path: "/bin/a"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.7",
            remotePort: 443, timestamp: at)
        let decision = ServiceDecision(flowID: id, action: .allow, ruleID: rule, reason: "", hideFromMonitor: hide)
        return .decision(DecisionEvent(flow: flow, decision: decision, source: .policy, at: at))
    }

    @Test("a burst is a few journal records, and every connection of it is there")
    func aBurst() async throws {
        let store = try store()
        let recorder = TrafficRecorder(store: store, clock: ManualClock())
        let before = await store.generation
        for number in 0..<2_000 {
            recorder.enqueue(decision("c\(number)"))
            let report = FlowReport(userID: 501, flowID: "c\(number)", bytesIn: 2, bytesOut: 1, closed: true, disposition: .allowed, sequence: 1)
            recorder.enqueue(.report(report, at: 1_800_000_000))
        }
        await recorder.drain()
        let history = await store.history
        #expect(history.counters(.all) == Counters(bytesIn: 4_000, bytesOut: 2_000, connections: 2_000, allowed: 2_000))
        #expect(await store.generation - before <= 40, "4,000 jobs one by one were 4,000 records")
        #expect(await recorder.droppedJobs == 0)
    }

    /// A rule that hides a busy program would otherwise rewrite the whole history every second.
    @Test("hides show at once, and reach the files once a minute and at a stop")
    func hidesAreWrittenOnceAMinute() async throws {
        let store = try store()
        let clock = ManualClock()
        let recorder = TrafficRecorder(store: store, clock: clock)
        func hideOne(_ id: String, atStop: Bool = false) async -> Bool {
            recorder.enqueue(decision(id, hide: true))
            await recorder.settle(writingHides: atStop)
            #expect(await store.history.connections(limit: 10, scope: .all).isEmpty, "\(id) shows")
            return await !store.hasUnwrittenChanges
        }
        #expect(await hideOne("first"))
        for number in 1..<60 {
            clock.advance(by: 1)
            #expect(await !hideOne("c\(number)"))
            #expect(await recorder.secondsUntilDue() == 60 - TimeInterval(number))
        }
        clock.advance(by: 1)
        #expect(await hideOne("after a minute"))
        #expect(await !hideOne("before the stop"))
        #expect(await hideOne("at the stop", atStop: true))
        let written = await store.generation
        await recorder.settle(writingHides: true)
        #expect(await store.generation == written, "nothing to hide, nothing to write")
        #expect(await recorder.secondsUntilDue() == nil)
    }

    /// Pins R-31: what a person hides or deletes is one rewrite of the history, however many items it is and whatever rules hid just before.
    @Test("deleting many rules is one rewrite, and hiding many connections another")
    func manyAtOnceIsOneRewrite() async throws {
        let hub = try TrafficStatsHub(
            directory: try scratch.privateDirectory(), key: SymmetricKey(data: Data(repeating: 6, count: 32)), clock: ManualClock(now: at))
        func generation() async -> UInt64 { await hub.status().generation ?? 0 }
        func decide(_ job: TrafficRecorder.Job) { if case .decision(let event) = job { hub.decisionMade(event) } }
        for number in 0..<300 { decide(decision("c\(number)", rule: "r\(number)")) }
        await hub.settle()
        var before = await generation()
        hub.forgetRules((0..<300).map { "r\($0)" })
        await hub.settle()
        #expect(await generation() == before + 1)
        #expect(try await hub.ruleUsage().isEmpty)
        decide(decision("by a rule", hide: true))
        await hub.drain()
        before = await generation()
        #expect(try await hub.hide(userID: 501, flowIDs: (0..<300).map { "c\($0)" }) == 300)
        #expect(await generation() == before + 1)
        #expect(try await hub.connections(userID: 501, TrafficConnectionsQuery()).isEmpty)
    }

    @Test("the switch takes effect between the jobs around it")
    func theSwitchKeepsItsPlace() async throws {
        let store = try store()
        let recorder = TrafficRecorder(store: store, clock: ManualClock())
        for job in [decision("named"), .recording(false), decision("nameless"), .recording(true), decision("again")] { recorder.enqueue(job) }
        await recorder.drain()
        let history = await store.history
        #expect(Set(history.connections(limit: 10, scope: .all).map(\.connectionID)) == ["named", "again"])
        #expect(history.counters(.all).connections == 3)
    }

    /// Pins that the monitor does not show connections as open for days when they ended while the history was off. Nothing of the time while
    /// it was off is written, so the row ends when recording did.
    @Test("a recorded connection that ends while recording is off is closed, one that lives on goes on")
    func aConnectionEndsWhileRecordingIsOff() async throws {
        let store = try store()
        let recorder = TrafficRecorder(store: store, clock: ManualClock(now: at.addingTimeInterval(5)))
        for id in ["reported", "left open", "lives on"] { recorder.enqueue(decision(id)) }
        recorder.enqueue(.recording(false))
        recorder.enqueue(decision("nameless"))
        for id in ["reported", "nameless"] {
            let report = FlowReport(userID: 501, flowID: id, bytesIn: 2, bytesOut: 1, closed: true, disposition: .allowed, sequence: 1)
            recorder.enqueue(.report(report, at: 1_800_000_060))
        }
        recorder.enqueue(.close(userID: 501, flowIDs: ["left open"], at: 1_800_000_070))
        await recorder.drain()
        func rows() async -> [String: Int64?] {
            Dictionary(uniqueKeysWithValues: await store.history.connections(limit: 10, scope: .all).map { ($0.connectionID, $0.closedAt) })
        }
        #expect(await rows() == ["reported": 1_800_000_005, "left open": 1_800_000_005, "lives on": nil])
        recorder.enqueue(.recording(true))
        let report = FlowReport(userID: 501, flowID: "lives on", bytesIn: 2, bytesOut: 1, closed: true, disposition: .allowed, sequence: 1)
        recorder.enqueue(.report(report, at: 1_800_000_090))
        await recorder.drain()
        #expect(await rows()["lives on"] == 1_800_000_090)
        #expect(await recorder.droppedJobs == 0)
    }

    @Test("the rule of a connection the store refuses is counted once all the same")
    func aRefusedConnection() async throws {
        let store = try store(maximumConnections: 1)
        let recorder = TrafficRecorder(store: store, clock: ManualClock())
        for id in ["kept", "refused"] { recorder.enqueue(decision(id, rule: "r")) }
        await recorder.drain()
        let history = await store.history
        #expect(history.connections(limit: 10, scope: .all).map(\.connectionID) == ["kept"])
        #expect(history.ruleUsage("r")?.matchCount == 2)
    }

    @Test("one job waits for the tick, a full batch does not")
    func aFullBatchDoesNotWait() async throws {
        let store = try store()
        let recorder = TrafficRecorder(store: store, clock: ManualClock())
        let before = await store.generation
        for number in 1..<TrafficRecorder.batchLimit { recorder.enqueue(decision("c\(number)")) }
        #expect(await store.generation == before)
        recorder.enqueue(decision("last"))
        for _ in 0..<200 where await store.generation == before { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await store.generation == before + 1)
    }

    @Test("a full queue turns connections away and counts them, never a person's change")
    func aFullQueue() {
        let queue = TrafficJobQueue(limit: 3, batch: 2)
        #expect(queue.push(decision("a")) == .first)
        #expect(queue.push(decision("b")) == .batchIsFull)
        #expect(queue.push(decision("c")) == .queued)
        #expect(queue.push(decision("d")) == .dropped)
        #expect(queue.push(.recording(false)) == .queued)
        #expect(queue.push(.forgetRules(["r"])) == .queued)
        #expect(queue.dropped == 1)
        #expect(queue.takeAll().count == 5)
        #expect(queue.isEmpty)
        #expect(queue.push(decision("e")) == .first)
    }
}
