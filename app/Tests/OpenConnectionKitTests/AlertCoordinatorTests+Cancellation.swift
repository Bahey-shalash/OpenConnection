import PortsTestSupport
import PolicyCore
import PolicyService
import AgentClient
import TrafficStats
@testable import OpenConnectionKit
import PolicyWire
import Foundation
import Testing

/// Cancelling alerts through the service: which ones count as ended, and what a refusal leaves.
extension AlertCoordinatorTests {
    private func req(_ host: String, ended: Bool?, path: String = "/usr/bin/curl") -> AlertRequest {
        AlertRequest(
            flowID: UUID().uuidString, processPath: path, remoteAddress: "203.0.113.1", remotePort: 443, verifiedHostnames: [host], serviceFillsTokens: true,
            processEnded: ended)
    }

    @Test("the service's word decides which alerts ended and cancelling goes through the service")
    func serviceWordDecidesWhichAlertsEndedAndCancelGoesThroughIt() async {
        let a = req("a.example.com", ended: true)
        let b = req("b.example.com", ended: true)
        let c = req("c.example.com", ended: false)
        let d = req("d.example.com", ended: nil)
        let source = CancelSource([a, b, c, d])
        let coordinator = AlertCoordinator()
        coordinator.context.source = source
        coordinator.context.settings = { AppSettings.Alert() }
        await coordinator.refresh()
        #expect(coordinator.cancellation.isTerminated(a))
        #expect(!coordinator.cancellation.isTerminated(c))
        #expect(!coordinator.cancellation.isTerminated(d), "unknown is not ended")
        coordinator.cancellation.processDidTerminate("/usr/bin/curl")
        #expect(!coordinator.cancellation.isTerminated(c), "the service's word beats a local guess")
        #expect(coordinator.cancellation.isTerminated(d), "with no service answer a local report counts")
        #expect(coordinator.cancellation.hasEnded)
        await coordinator.cancel(all: true)
        #expect(Set(coordinator.queue.pending.map(\.id)) == [c.id, d.id])
        #expect(coordinator.status.contains("Cancelled 2"))
        let calls = await source.cancelled
        #expect(calls.first?.1 == true)
    }

    @Test("cancelling all ended alerts works and a still-running refusal keeps them")
    func cancelAllEndedAndTheStillRunningRefusal() async {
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
        #expect(coordinator.queue.pending.count == 3)
        #expect(coordinator.status.contains("still running"))
        await source.setRefuse(nil)
        await coordinator.cancelAllEnded()
        #expect(coordinator.queue.pending.map(\.id) == [c.id])
        #expect(coordinator.status.contains("Cancelled 2"))
    }
}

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
