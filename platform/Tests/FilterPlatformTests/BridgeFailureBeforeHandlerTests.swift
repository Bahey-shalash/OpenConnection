import XCTest
import Foundation
import Darwin
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
@testable import FilterPlatform
import PolicyWire

/// BUG-PLAT-02: the provider sets the failure handler one queue hop after the bridge reports it started. A bridge that fails
/// in that window must still reach the handler, or the provider keeps a dead bridge and lets every flow through until restart.
final class BridgeFailureBeforeHandlerTests: XCTestCase {
    private func runningBridge() async throws -> (XPCDecisionBridge, AuthenticatedProviderListener, Data) {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(identity.codeDirectoryHash))
        let listener = AuthenticatedProviderListener(listener: .anonymous(), pin: pin, coordinator: try PolicyCoordinator(policy: Policy(rules: [])))
        listener.activate()
        let bridge = try XPCDecisionBridge(endpoint: listener.listener.endpoint, daemonPin: pin, handshakeDuration: 1, udpDuration: 1, tcpDuration: 1)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            bridge.start { error in if let error { continuation.resume(throwing: error) } else { continuation.resume() } }
        }
        return (bridge, listener, token)
    }

    func testFailureBeforeTheHandlerIsSetIsReportedWhenTheHandlerIsSet() async throws {
        let (bridge, listener, _) = try await runningBridge()
        defer { listener.invalidate() }
        bridge.stop()  // Runs on the bridge queue before the handler below is stored.
        let reported = expectation(description: "failure reaches a handler set after it")
        bridge.setFailureHandler { _ in reported.fulfill() }
        await fulfillment(of: [reported], timeout: 1)
        let again = expectation(description: "the failure is reported once")
        again.isInverted = true
        bridge.setFailureHandler { _ in again.fulfill() }
        await fulfillment(of: [again], timeout: 0.2)
    }

    func testServiceLossBeforeTheHandlerIsSetStillReachesTheHandler() async throws {
        let (bridge, listener, token) = try await runningBridge()
        listener.invalidate()
        // The decision completes only once the bridge has seen the lost connection, so the failure precedes the handler.
        let flow = CapturedFlow(
            id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .tcp,
            socketFamily: AF_INET, socketType: SOCK_STREAM, socketProtocol: IPPROTO_TCP,
            remote: CapturedEndpoint(host: "192.0.2.7", port: 443), observedAt: testObservedAt)
        let verdict = await withCheckedContinuation { continuation in bridge.decide(flow) { continuation.resume(returning: $0) } }
        XCTAssertEqual(verdict, XPCDecisionBridge.serviceUnavailableVerdict)
        let reported = expectation(description: "service loss reaches a handler set after it")
        bridge.setFailureHandler { error in
            if case XPCBridgeError.transportFailure? = error as? XPCBridgeError { reported.fulfill() }
        }
        await fulfillment(of: [reported], timeout: 2)
    }
}
