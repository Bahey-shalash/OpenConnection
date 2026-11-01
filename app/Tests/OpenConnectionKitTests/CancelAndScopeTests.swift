import PortsTestSupport
import XCTest
import PolicyCore
import PolicyService
import AgentClient
import TrafficStats
@testable import OpenConnectionKit
import PolicyWire

// MARK: cancel through the service, monitor scope and statistics problems

actor CancelSource: PromptSource {
    var requests: [AlertRequest]
    var cancelled: [(UUID, Bool)] = []
    var refuse: ServiceReplyError?
    init(_ r: [AlertRequest]) { requests = r }
    func setRefuse(_ e: ServiceReplyError?) { refuse = e }
    func fetchRequests() async throws -> [AlertRequest] { requests }
    func respond(to request: AlertRequest, action: Action) async throws { requests.removeAll { $0.id == request.id } }
    func cancelsViaService(_ request: AlertRequest) async -> Bool { true }
    func cancel(_ request: AlertRequest, includeOthers: Bool) async throws -> [UUID] {
        if let refuse { throw AgentClientError.service(refuse) }
        cancelled.append((request.id, includeOthers))
        let ids = requests.filter { $0.id == request.id || (includeOthers && $0.processPath == request.processPath && $0.processEnded == true) }.map(\.id)
        requests.removeAll { ids.contains($0.id) }
        return ids
    }
    func cancelAllEnded() async throws -> [UUID] {
        let ids = requests.filter { $0.processEnded == true }.map(\.id)
        requests.removeAll { ids.contains($0.id) }
        return ids
    }
}

@MainActor final class CancelAndScopeTests: XCTestCase {
    func req(_ host: String, ended: Bool?, path: String = "/usr/bin/curl") -> AlertRequest {
        AlertRequest(
            flowID: UUID().uuidString, processPath: path, remoteAddress: "203.0.113.1", remotePort: 443, verifiedHostnames: [host], serviceFillsTokens: true,
            processEnded: ended)
    }
    func testServiceSaysTheProcessEndedAndCancelGoesThroughTheService() async {
        let a = req("a.example.com", ended: true)
        let b = req("b.example.com", ended: true)
        let c = req("c.example.com", ended: false)
        let d = req("d.example.com", ended: nil)
        let source = CancelSource([a, b, c, d])
        let coordinator = AlertCoordinator()
        coordinator.context.source = source
        coordinator.context.settings = { AppSettings.Alert() }
        await coordinator.refresh()
        XCTAssertTrue(coordinator.cancellation.isTerminated(a))
        XCTAssertFalse(coordinator.cancellation.isTerminated(c))
        XCTAssertFalse(coordinator.cancellation.isTerminated(d), "unknown is not ended")
        coordinator.cancellation.processDidTerminate("/usr/bin/curl")
        XCTAssertFalse(coordinator.cancellation.isTerminated(c), "the service's word beats a local guess")
        XCTAssertTrue(coordinator.cancellation.isTerminated(d), "with no service answer a local report counts")
        XCTAssertTrue(coordinator.cancellation.hasEnded)
        await coordinator.cancel(all: true)
        XCTAssertEqual(Set(coordinator.queue.pending.map(\.id)), [c.id, d.id])
        XCTAssertTrue(coordinator.status.contains("Cancelled 2"))
        let calls = await source.cancelled
        XCTAssertEqual(calls.first?.1, true)
    }
    func testCancelAllEndedAndTheStillRunningRefusal() async {
        let a = req("a.example.com", ended: true)
        let b = req("b.example.com", ended: true)
        let c = req("c.example.com", ended: false)
        let source = CancelSource([a, b, c])
        let coordinator = AlertCoordinator()
        coordinator.context.source = source
        coordinator.context.settings = { AppSettings.Alert() }
        await coordinator.refresh()
        await source.setRefuse(.invalid("process-running"))
        await coordinator.cancel(all: false)
        XCTAssertEqual(coordinator.queue.pending.count, 3)
        XCTAssertTrue(coordinator.status.contains("still running"))
        await source.setRefuse(nil)
        await coordinator.cancelAllEnded()
        XCTAssertEqual(coordinator.queue.pending.map(\.id), [c.id])
        XCTAssertTrue(coordinator.status.contains("Cancelled 2"))
    }
    func testMonitorAsksForOtherUsersOnlyWhenTheScopeSaysSo() async throws {
        let t = FakeTraffic()
        let m = MonitorScreenModel()
        m.feed.trafficSource = t
        m.feed.clock = ManualClock()
        var prefs = AppSettings.Monitor()
        prefs.range = .all
        m.feed.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        await m.refresh()
        XCTAssertNil(t.lastQuery?.includeOtherUsers)
        m.userScope = .all
        await m.refresh()
        XCTAssertEqual(t.lastQuery?.includeOtherUsers, true)
        XCTAssertTrue(m.feed.status.contains("all users"))
        t.rows = [
            try FakeBackend.decode([
                "connectionID": "1", "process": "/bin/a", "remotePort": 443, "outcome": "allowed", "firstSeen": 1, "lastSeen": 1_800_000_000, "bytesIn": 1,
                "bytesOut": 1, "userID": 502, "remoteAddress": "203.0.113.1"
            ])
        ]
        await m.refresh()
        XCTAssertEqual(m.feed.connections.first?.userID, 502)
    }
    func testStatisticsProblemsAreShownAsProblemsNotJustErrors() async {
        let t = FakeTraffic()
        t.failure = AgentClientError.service(.invalid("statistics-rollback-detected"))
        let m = MonitorScreenModel()
        m.feed.trafficSource = t
        await m.refresh()
        XCTAssertTrue(m.feed.statisticsProblem?.contains("rollback") == true)
        XCTAssertFalse(m.feed.hasData)
        t.failure = nil
        await m.refresh()
        XCTAssertNil(m.feed.statisticsProblem, "it clears when statistics work again")
    }
}
