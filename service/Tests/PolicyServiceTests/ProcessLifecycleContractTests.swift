import XCTest
import Foundation
import ProcessIdentityBoundary
@testable import PolicyService
import PolicyWire

/// The Endpoint Security extension's role: the batch format and its limits on the real listener.
final class ProcessLifecycleContractTests: XCTestCase, @unchecked Sendable {
    /// Pins invariants.md X43: 513 events or a payload over 1 MiB is refused; 512 events are accepted.
    func testBatchLimitsOnTheListener() async throws {
        let mine = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(AuditProcessIdentity.resolveTrustedAuditToken(mine).codeDirectoryHash))
        let tracker = ProcessLifecycleTracker()
        let batches = LockedBox(0)
        let listener = AuthenticatedLifecycleListener(listener: .anonymous(), pin: pin, tracker: tracker) { batches.mutate { $0 += 1 } }
        listener.activate()
        defer { listener.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: listener.listener.endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: LifecycleRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        func send(_ payload: Data) async -> Bool {
            await withCheckedContinuation { continuation in
                let once = LockedBox(false)
                let proxy =
                    connection.remoteObjectProxyWithErrorHandler { _ in
                        var first = false
                        once.mutate {
                            first = !$0
                            $0 = true
                        }
                        if first { continuation.resume(returning: false) }
                    } as! LifecycleRPC
                proxy.report(payload: payload) { accepted in
                    var first = false
                    once.mutate {
                        first = !$0
                        $0 = true
                    }
                    if first { continuation.resume(returning: accepted) }
                }
            }
        }
        let event = ProcessLifecycleEvent(kind: .exit, auditToken: mine, exitStatus: 0)
        let tooMany = try WireCoding.encoder.encode(ProcessLifecycleBatch(events: Array(repeating: event, count: 513)))
        let refusedCount = await send(tooMany)
        XCTAssertFalse(refusedCount)
        let padding = ProcessLifecycleEvent(kind: .exec, auditToken: mine, path: "/" + String(repeating: "a", count: 4000))
        let large = try WireCoding.encoder.encode(ProcessLifecycleBatch(events: Array(repeating: padding, count: 300)))
        XCTAssertGreaterThan(large.count, 1_048_576)
        let refusedSize = await send(large)
        XCTAssertFalse(refusedSize)
        XCTAssertEqual(batches.value, 0)
        let full = try WireCoding.encoder.encode(ProcessLifecycleBatch(events: Array(repeating: event, count: 512)))
        let accepted = await send(full)
        XCTAssertTrue(accepted)
        XCTAssertEqual(batches.value, 1, "the daemon is told after each accepted batch")
        XCTAssertEqual(tracker.statistics.exits, 512)
        let malformed = await send(Data("{".utf8))
        XCTAssertFalse(malformed)
    }
}
