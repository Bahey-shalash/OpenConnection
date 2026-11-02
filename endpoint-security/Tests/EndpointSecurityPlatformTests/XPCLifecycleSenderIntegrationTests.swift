import Clocks
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import EndpointSecurityPlatform

/// Real anonymous XPC listeners that pin the peer's code signature, and the real audit token of this process. The sender's own call
/// deadline stays on the live clock, so these two tests also wait a little real time.
@Suite(.tags(.integration))
struct XPCLifecycleSenderIntegrationTests {
    /// Distinct instances derived from the real token by libbsm-checked byte changes of the pid field.
    private func derivedToken(_ n: Int32) throws -> Data {
        var base = try AuditProcessIdentity.currentProcessAuditToken()
        let actual = try AuditProcessIdentity.inspectToken(base)
        for index in base.indices {
            var probe = base
            probe[index] ^= 0x01
            if let parsed = try? AuditProcessIdentity.inspectToken(probe), parsed.pid != actual.pid, parsed.pidVersion == actual.pidVersion,
                parsed.effectiveUserID == actual.effectiveUserID
            {
                base[index] = UInt8(truncatingIfNeeded: n)
                return base
            }
        }
        try Test.cancel("could not derive distinct tokens")
    }
    private func derivedExitEvent(_ n: Int32) throws -> ProcessLifecycleEvent {
        ProcessLifecycleEvent(kind: .exit, auditToken: try derivedToken(n), exitStatus: 0, sequence: nil)
    }

    private func rig() throws -> (pin: PeerCodePin, tracker: ProcessLifecycleTracker, listener: AuthenticatedLifecycleListener) {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(#require(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        let tracker = ProcessLifecycleTracker()
        let listener = AuthenticatedLifecycleListener(listener: .anonymous(), pin: pin, tracker: tracker)
        listener.activate()
        return (pin, tracker, listener)
    }

    @Test("events flow from the source through XPC into the service's tracker and liveness")
    func eventsFlowFromTheSourceThroughXPCIntoTheServicesTrackerAndLiveness() async throws {
        let rig = try rig()
        defer { rig.listener.invalidate() }
        let clock = ManualClock()  // the relay's loop only; the sender's call deadline stays on the live clock
        let sender = XPCLifecycleSender(endpoint: rig.listener.listener.endpoint, servicePin: rig.pin)
        defer { sender.invalidate() }
        let source = FakeProcessLifecycleSource()
        let runtime = EndpointSecurityRuntime(source: source, relay: ProcessLifecycleRelay(sender: sender, interval: 0.01, clock: clock))
        try runtime.start()
        defer { runtime.stop() }
        let running = try derivedToken(60)
        let finished = try derivedToken(61)
        source.emit(
            ProcessLifecycleEvent(
                kind: .exec, auditToken: finished, path: "/usr/bin/true", signingID: "com.apple.true", cdHash: Data(repeating: 1, count: 20),
                isPlatformBinary: true, sequence: 1))
        source.emit(ProcessLifecycleEvent(kind: .exit, auditToken: finished, exitStatus: 0, sequence: 1))
        await advancing(clock, by: 0.01, until: "the service tracks the exit") { rig.tracker.statistics.exits > 0 }
        let finishedID = "audit-token:" + finished.base64EncodedString()
        let runningID = "audit-token:" + running.base64EncodedString()
        #expect(rig.tracker.hasEnded(instanceID: finishedID) == true)
        #expect(rig.tracker.hasEnded(instanceID: runningID) == nil)
        #expect(try rig.tracker.image(for: #require(ProcessInstanceKey(token: finished)))?.signingID == "com.apple.true")
        struct Alive: ProcessLivenessChecking { func isAlive(instanceID: String) -> Bool? { true } }
        let liveness = LifecycleBackedLiveness(tracker: rig.tracker, fallback: Alive())
        #expect(liveness.isAlive(instanceID: finishedID) == false)
        #expect(liveness.isAlive(instanceID: runningID) == true, "alive always comes from the SecCode check, never from the absence of an exit")
    }

    @Test("sender refuses a service that is not the pinned daemon and survives a dead service")
    func senderRefusesAServiceThatIsNotThePinnedDaemonAndSurvivesADeadService() async throws {
        let rig = try rig()
        let wrong = try PeerCodePin.codeDirectoryHash(Data(repeating: 0x42, count: 20))
        let impostor = XPCLifecycleSender(endpoint: rig.listener.listener.endpoint, servicePin: wrong, requestTimeout: 1)
        defer { impostor.invalidate() }
        let batch = ProcessLifecycleBatch(events: [try derivedExitEvent(70)])
        let refused = await impostor.send(batch)
        #expect(!refused)
        #expect(rig.tracker.statistics.exits == 0)
        let endpoint = rig.listener.listener.endpoint
        rig.listener.invalidate()
        // The orphan's call deadline and back-off run on a manual clock: the call ends once the clock passes its 0.3 s timeout.
        let clock = ManualClock()
        let orphan = XPCLifecycleSender(endpoint: endpoint, servicePin: rig.pin, requestTimeout: 0.3, retryInterval: 30, clock: clock)
        defer { orphan.invalidate() }
        let ended = LockedBox(false)
        let sending = Task {
            let result = await orphan.send(batch)
            ended.value = true
            return result
        }
        await advancing(clock, by: 0.3, until: "the call to the dead service ends") { ended.value }
        let dead = await sending.value
        #expect(!dead)
        #expect(clock.uptime() < 3, "the call ends on its own timeout, not after a long wait")
        let backedOff = await orphan.send(batch)
        #expect(!backedOff)
        #expect(throws: (any Error).self) { try XPCLifecycleSender(serviceName: "bad name!", servicePin: rig.pin) }
        #expect(throws: (any Error).self) { try XPCLifecycleSender.fromBundle(Bundle(for: BundleAnchor.self), clock: SystemClock()) }
    }
}

private final class BundleAnchor {}
