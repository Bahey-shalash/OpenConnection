import XCTest
import Clocks
import Foundation
import PolicyCore
import ConnectionHistory
import ProcessIdentityBoundary
@testable import PolicyService
import PolicyWire

final class ServiceLifecycleTests: XCTestCase, @unchecked Sendable {
    func testOperationGateWaitsForAdmittedWorkAndRejectsAfterClose() async {
        let gate = ListenerOperationGate()
        XCTAssertTrue(gate.begin())
        let ended = XCTestExpectation(description: "close waits for operation")
        let closing = Task {
            await gate.closeAndWait()
            ended.fulfill()
        }
        // Let the close task enter its continuation while the single admitted operation is held.
        for _ in 0..<100 { await Task.yield() }
        gate.end()
        await closing.value
        XCTAssertFalse(gate.begin())
        await gate.closeAndWait()  // idempotent close; no stranded waiter
        await fulfillment(of: [ended], timeout: 1)
    }

    func testProviderCloseDrainsReportsAndIsIdempotent() async throws {
        let coordinator = try PolicyCoordinator(policy: Policy(rules: [], mode: .silentAllow))
        let history = try ConnectionHistoryStore()
        let session = ProviderSession(
            coordinator: coordinator, history: history, flowResolver: .ownProcess,
            processResolver: AuditDNSProcessResolver(identity: ProcessIdentityResolver.live, clock: SystemClock()),
            queryIdentity: TrustedDNSQueryIdentityResolver(resolver: .ownProcess, clock: SystemClock()))
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let owner = try AuditProcessIdentity.inspectToken(token)
        let id = UUID()
        let timestamp = Date().addingTimeInterval(-2)
        let envelope = ProviderFlowEnvelope(
            id: id, sourceAppAuditToken: token, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.10", remotePort: 443, observedAt: timestamp)
        _ = try await session.evaluate(envelope)
        let tasks = (1...64).map { sequence in
            Task {
                let report = ProviderReport(
                    flowID: id, disposition: .allow,
                    observation: TrafficObservation(
                        sequence: UInt64(sequence), observedAt: timestamp.addingTimeInterval(1), sent: UInt64(sequence), received: 0))
                try? await session.report(report)
            }
        }
        async let first: Void = session.close()
        async let second: Void = session.close()
        _ = await (first, second)
        let atClose = try await history.snapshot(viewerUID: owner.effectiveUserID)
        for task in tasks { await task.value }
        let afterTasks = try await history.snapshot(viewerUID: owner.effectiveUserID)
        XCTAssertEqual(atClose, afterTasks)
        do {
            _ = try await session.evaluate(envelope)
            XCTFail("Closed provider admitted work")
        } catch { XCTAssertEqual(error as? ServiceError, .stopped) }
    }

    func testListenerStopRejectsLaterDirectAdmissionWithoutActivation() async throws {
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        let pin = try PeerCodePin.developer(team: "A1B2C3D4E5", bundleIdentifier: "local.openconnection.provider")
        let provider = AuthenticatedProviderListener(listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, flowResolver: .ownProcess)
        let agent = AuthenticatedAgentListener(listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, writers: .listed([]))
        await provider.stop()
        await agent.stop()
        provider.activate()
        agent.activate()  // stopped listeners cannot be reactivated
        let unused = NSXPCConnection(listenerEndpoint: NSXPCListener.anonymous().endpoint)
        XCTAssertFalse(provider.listener(provider.listener, shouldAcceptNewConnection: unused))
        XCTAssertFalse(agent.listener(agent.listener, shouldAcceptNewConnection: unused))
        unused.invalidate()
    }
}
