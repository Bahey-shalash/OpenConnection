import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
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
    private func decision(_ id: String, rule: String? = nil) -> TrafficRecorder.Job {
        let flow = Flow(
            id: id, process: ProcessIdentity(path: "/bin/a"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.7",
            remotePort: 443, timestamp: at)
        let decision = ServiceDecision(flowID: id, action: .allow, ruleID: rule, reason: "", hideFromMonitor: false)
        return .decision(DecisionEvent(flow: flow, decision: decision, source: .policy, at: at))
    }

    @Test("a burst is a few journal records, and every connection of it is there")
    func aBurst() async throws {
        let store = try store()
        let recorder = TrafficRecorder(store: store)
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

    @Test("the switch takes effect between the jobs around it")
    func theSwitchKeepsItsPlace() async throws {
        let store = try store()
        let recorder = TrafficRecorder(store: store)
        for job in [decision("named"), .recording(false), decision("nameless"), .recording(true), decision("again")] { recorder.enqueue(job) }
        await recorder.drain()
        let history = await store.history
        #expect(Set(history.connections(limit: 10, scope: .all).map(\.connectionID)) == ["named", "again"])
        #expect(history.counters(.all).connections == 3)
    }

    @Test("the rule of a connection the store refuses is counted once all the same")
    func aRefusedConnection() async throws {
        let store = try store(maximumConnections: 1)
        let recorder = TrafficRecorder(store: store)
        for id in ["kept", "refused"] { recorder.enqueue(decision(id, rule: "r")) }
        await recorder.drain()
        let history = await store.history
        #expect(history.connections(limit: 10, scope: .all).map(\.connectionID) == ["kept"])
        #expect(history.ruleUsage("r")?.matchCount == 2)
    }

    @Test("one job waits for the tick, a full batch does not")
    func aFullBatchDoesNotWait() async throws {
        let store = try store()
        let recorder = TrafficRecorder(store: store)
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
        #expect(!queue.push(decision("a")))
        #expect(queue.push(decision("b")))
        #expect(!queue.push(decision("c")))
        #expect(!queue.push(decision("d")))
        #expect(!queue.push(.recording(false)))
        #expect(!queue.push(.forgetRules(["r"])))
        #expect(queue.dropped == 1)
        #expect(queue.takeAll().count == 5)
        #expect(queue.isEmpty)
        #expect(!queue.push(decision("e")))
    }
}
