import XCTest
import Clocks
import Foundation
import PolicyCore
import CryptoKit
import TrafficStats
import ProcessIdentityBoundary
@testable import PolicyService
import PolicyWire
import Synchronization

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
        let directory = try makeTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = try TrafficStatsHub(directory: directory, key: SymmetricKey(data: Data(repeating: 4, count: 32)), durable: false)
        let coordinator = try PolicyCoordinator(policy: Policy(rules: [], mode: .silentAllow), observer: hub)
        let session = ProviderFlowSession(admission: coordinator, flowResolver: .ownProcess, traffic: hub)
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
        let atClose = try await hub.historySnapshot(userID: owner.effectiveUserID)
        for task in tasks { await task.value }
        let afterTasks = try await hub.historySnapshot(userID: owner.effectiveUserID)
        XCTAssertEqual(atClose, afterTasks)
        do {
            _ = try await session.evaluate(envelope)
            XCTFail("Closed provider admitted work")
        } catch { XCTAssertEqual(error as? ServiceError, .stopped) }
    }

    /// The flow session and the DNS handler of one provider connection share its operation gate: closing the connection waits for a
    /// DNS call in flight, and a DNS call after the close is refused with `stopped`, as it was when both lived in one session.
    func testProviderCloseWaitsForDNSCallsAndRefusesThemAfterwards() async throws {
        let coordinator = try PolicyCoordinator(policy: Policy(rules: [], mode: .silentAllow))
        let gate = ListenerOperationGate()
        let session = ProviderFlowSession(admission: coordinator, flowResolver: .ownProcess, gate: gate)
        let release = AsyncStream<Void>.makeStream()
        let entered = AsyncStream<Void>.makeStream()
        let services = ProviderDNSHandler.Services(
            policy: coordinator, attribution: nil, telemetry: nil, traffic: nil, bootID: nil,
            processResolver: AuditDNSProcessResolver(identity: ProcessIdentityResolver.live, clock: SystemClock()),
            queryIdentity: TrustedDNSQueryIdentityResolver(resolver: .ownProcess, clock: SystemClock()),
            proxySettings: {
                entered.continuation.yield()
                for await _ in release.stream { break }
                return Data("{}".utf8)
            }, dnsBlockingEnabled: nil)
        let dns = ProviderDNSHandler(services: services, gate: gate)
        let inFlight = Task { try await dns.dnsProxySettings() }
        for await _ in entered.stream { break }
        let closed = Mutex(false)
        let closing = Task {
            await session.close()
            closed.withLock { $0 = true }
        }
        // Let the close task reach the gate while the DNS call is held.
        for _ in 0..<100 { await Task.yield() }
        XCTAssertTrue(gate.isClosed)
        XCTAssertFalse(closed.withLock { $0 }, "close returned while a DNS call was in flight")
        release.continuation.yield()
        let settings = try await inFlight.value
        XCTAssertEqual(settings, Data("{}".utf8))
        await closing.value
        do {
            _ = try await dns.dnsProxySettings()
            XCTFail("A closed connection answered a DNS call")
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
