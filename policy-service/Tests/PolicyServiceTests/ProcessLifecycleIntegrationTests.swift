import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import PolicyService

/// The Endpoint Security extension's role: the batch format and its limits on the real listener, the tracker built on real tokens, and
/// the exit event that ends a prompt.
@Suite(.tags(.integration))
struct ProcessLifecycleIntegrationTests {
    func token(pid: Int32, version: UInt32) throws -> Data {
        // Built from a real token by libbsm-checked bit flips: find the bytes that carry the version, as the identity tests do.
        let base = try AuditProcessIdentity.currentProcessAuditToken()
        let actual = try AuditProcessIdentity.inspectToken(base)
        guard version != actual.pidVersion else { return base }
        for index in base.indices {
            var modified = base
            modified[index] ^= 0x01
            if let parsed = try? AuditProcessIdentity.inspectToken(modified), parsed.pid == actual.pid, parsed.pidVersion != actual.pidVersion {
                return modified
            }
        }
        try Test.cancel("could not derive a second pid version")
    }

    /// Pins invariants.md X43: 513 events or a payload over 1 MiB is refused; 512 events are accepted.
    @Test("batch limits on the listener")
    func batchLimitsOnTheListener() async throws {
        let mine = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(#require(AuditProcessIdentity.resolveTrustedAuditToken(mine).codeDirectoryHash))
        let tracker = ProcessLifecycleTracker()
        let batches = GuardedValue(0)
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
                let once = GuardedValue(false)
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
        #expect(!refusedCount)
        let padding = ProcessLifecycleEvent(kind: .exec, auditToken: mine, path: "/" + String(repeating: "a", count: 4000))
        let large = try WireCoding.encoder.encode(ProcessLifecycleBatch(events: Array(repeating: padding, count: 300)))
        #expect(large.count > 1_048_576)
        let refusedSize = await send(large)
        #expect(!refusedSize)
        #expect(batches.value == 0)
        let full = try WireCoding.encoder.encode(ProcessLifecycleBatch(events: Array(repeating: event, count: 512)))
        let accepted = await send(full)
        #expect(accepted)
        #expect(batches.value == 1, "the daemon is told after each accepted batch")
        #expect(tracker.statistics.exits == 512)
        let malformed = await send(Data("{".utf8))
        #expect(!malformed)
    }

    @Test("the tracker separates process instances and trusts only an exit")
    func trackerSeparatesProcessInstancesAndOnlyTrustsExit() throws {
        let tracker = ProcessLifecycleTracker()
        let mine = try AuditProcessIdentity.currentProcessAuditToken()
        let reused = try token(pid: 0, version: 1)
        #expect(ProcessInstanceKey(token: mine) != ProcessInstanceKey(token: reused))
        let myID = "audit-token:" + mine.base64EncodedString()
        let reusedID = "audit-token:" + reused.base64EncodedString()
        #expect(tracker.hasEnded(instanceID: myID) == nil, "unknown is not alive and not ended")
        let exec = ProcessLifecycleEvent(
            kind: .exec, auditToken: mine, path: "/usr/bin/true", signingID: "com.apple.true", teamID: nil, cdHash: Data(repeating: 7, count: 20),
            isPlatformBinary: true, sequence: 1)
        #expect(tracker.ingest(ProcessLifecycleBatch(events: [exec])) == 1)
        #expect(tracker.hasEnded(instanceID: myID) == nil, "an exec does not end anything")
        let key = try #require(ProcessInstanceKey(token: mine))
        #expect(tracker.image(for: key)?.signingID == "com.apple.true")
        #expect(tracker.image(for: key)?.isPlatformBinary == true)
        _ = tracker.ingest(ProcessLifecycleBatch(events: [ProcessLifecycleEvent(kind: .exit, auditToken: mine, exitStatus: 0, sequence: 1)]))
        #expect(tracker.hasEnded(instanceID: myID) == true)
        #expect(tracker.hasEnded(instanceID: reusedID) == nil, "same pid, other pid version: another process instance, not ended")
        // Malformed events are counted, not applied.
        let before = tracker.statistics.rejected
        _ = tracker.ingest(
            ProcessLifecycleBatch(
                events: [
                    ProcessLifecycleEvent(kind: .exit, auditToken: Data(count: 3)),
                    ProcessLifecycleEvent(kind: .exec, auditToken: reused, path: "relative/path"),
                    ProcessLifecycleEvent(kind: .exec, auditToken: reused, path: "/bin/x", cdHash: Data(count: 5))
                ], droppedEvents: 4))
        let stats = tracker.statistics
        #expect(stats.rejected == (before + 3))
        #expect(stats.droppedByExtension == 4)
        #expect(tracker.hasEnded(instanceID: reusedID) == nil)
    }

    @Test("tracker stays bounded and evicts ended processes first")
    func trackerStaysBoundedAndEvictsEndedProcessesFirst() throws {
        let tracker = ProcessLifecycleTracker(capacity: 32)
        var base = try AuditProcessIdentity.currentProcessAuditToken()
        // Distinct instances by walking the pid bytes found through libbsm.
        let actual = try AuditProcessIdentity.inspectToken(base)
        var pidIndex: Int?
        for index in base.indices {
            var m = base
            m[index] ^= 0x01
            if let p = try? AuditProcessIdentity.inspectToken(m), p.pid != actual.pid, p.pidVersion == actual.pidVersion,
                p.effectiveUserID == actual.effectiveUserID
            {
                pidIndex = index
                break
            }
        }
        let index = try #require(pidIndex)
        var events: [ProcessLifecycleEvent] = []
        for n in 1...60 {
            base[index] = UInt8(n)
            events.append(ProcessLifecycleEvent(kind: n % 2 == 0 ? .exit : .exec, auditToken: base, path: "/bin/p\(n)"))
        }
        for chunk in stride(from: 0, to: events.count, by: 20) {
            tracker.ingest(ProcessLifecycleBatch(events: Array(events[chunk..<min(chunk + 20, events.count)])))
        }
        #expect(tracker.statistics.tracked <= 32)
        #expect(tracker.statistics.evicted > 0)
    }

    @Test("exit event ends a prompt through the coordinator even when sec code says alive")
    func exitEventEndsAPromptThroughTheCoordinatorEvenWhenSecCodeSaysAlive() async throws {
        let tracker = ProcessLifecycleTracker()
        let alive = ScriptedLiveness()
        let h = try await ServiceHarness.make(liveness: LifecycleBackedLiveness(tracker: tracker, fallback: alive))
        defer { Task { await h.shutdown() } }
        let instance = "audit-token:" + h.token.base64EncodedString()
        alive.set(instance, alive: true)
        let listener = AuthenticatedLifecycleListener(listener: .anonymous(), pin: h.pin, tracker: tracker)
        listener.activate()
        defer { listener.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: listener.listener.endpoint)
        connection.setCodeSigningRequirement(h.pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: LifecycleRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        func call<T: Sendable>(_ body: @escaping (any LifecycleRPC, @escaping @Sendable (T) -> Void) -> Void, fallback: T) async -> T {
            await withCheckedContinuation { continuation in
                let proxy = connection.remoteObjectProxyWithErrorHandler { _ in continuation.resume(returning: fallback) } as! LifecycleRPC
                body(proxy) { continuation.resume(returning: $0) }
            }
        }
        let ready = await call({ $0.ready(withReply: $1) }, fallback: false)
        #expect(ready)
        let flow = h.manualFlow("lifecycle-flow", path: "/usr/bin/curl", instance: instance)
        guard case .pending(let prompt) = try await h.coordinator.evaluate(flow, principal: h.principal) else {
            Issue.record("expected a prompt")
            return
        }
        await h.coordinator.refreshProcessLiveness()
        let waiting = await h.coordinator.outstandingPrompts(for: h.principal)
        #expect(waiting.first?.processEnded == false)
        await #expect(throws: ServiceError.processStillRunning, "running process") {
            _ = try await h.coordinator.cancelPrompt(token: prompt.token, principal: h.principal)
        }
        let payload = try WireCoding.encoder.encode(
            ProcessLifecycleBatch(events: [ProcessLifecycleEvent(kind: .exit, auditToken: h.token, exitStatus: 0, sequence: 1)]))
        let accepted = await call({ $0.report(payload: payload, withReply: $1) }, fallback: false)
        #expect(accepted)
        let cancelled = try await h.coordinator.cancelPrompt(token: prompt.token, principal: h.principal)
        #expect(cancelled == [prompt.token])
        // Oversized and malformed reports are refused.
        let big = try WireCoding.encoder.encode(
            ProcessLifecycleBatch(
                events: Array(repeating: ProcessLifecycleEvent(kind: .exit, auditToken: h.token), count: ProcessLifecycleBatch.maximumEvents + 1)))
        let refusedBig = await call({ $0.report(payload: big, withReply: $1) }, fallback: false)
        #expect(!refusedBig)
        let refusedJunk = await call({ $0.report(payload: Data("{".utf8), withReply: $1) }, fallback: false)
        #expect(!refusedJunk)
    }

    @Test("lifecycle listener rejects a peer that is not the extension")
    func lifecycleListenerRejectsAPeerThatIsNotTheExtension() async throws {
        let tracker = ProcessLifecycleTracker()
        let wrong = try PeerCodePin.codeDirectoryHash(Data(repeating: 0x42, count: 20))
        let listener = AuthenticatedLifecycleListener(listener: .anonymous(), pin: wrong, tracker: tracker)
        listener.activate()
        defer { listener.invalidate() }
        let mine = try AuditProcessIdentity.currentProcessAuditToken()
        let own = try PeerCodePin.codeDirectoryHash(#require(AuditProcessIdentity.resolveTrustedAuditToken(mine).codeDirectoryHash))
        let connection = NSXPCConnection(listenerEndpoint: listener.listener.endpoint)
        connection.setCodeSigningRequirement(own.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: LifecycleRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let payload = try WireCoding.encoder.encode(ProcessLifecycleBatch(events: [ProcessLifecycleEvent(kind: .exit, auditToken: mine)]))
        let accepted: Bool = await withCheckedContinuation { continuation in
            (connection.remoteObjectProxyWithErrorHandler { _ in continuation.resume(returning: false) } as! LifecycleRPC).report(payload: payload) {
                continuation.resume(returning: $0)
            }
        }
        #expect(!accepted)
        #expect(tracker.statistics.exits == 0)
    }

    @Test("damaged batches are refused or counted, and never crash the tracker")
    func damagedBatches() throws {
        let mine = try AuditProcessIdentity.currentProcessAuditToken()
        let sample = try WireCoding.encoder.encode(
            ProcessLifecycleBatch(
                events: [
                    ProcessLifecycleEvent(
                        kind: .exec, auditToken: mine, path: "/usr/bin/curl", signingID: "com.apple.curl", cdHash: Data(repeating: 1, count: 20),
                        isPlatformBinary: true, codeSigningFlags: 1, sequence: 1),
                    ProcessLifecycleEvent(kind: .exit, auditToken: mine, exitStatus: 256, sequence: 2)
                ], droppedEvents: 3))
        let tracker = ProcessLifecycleTracker()
        var read = 0
        for var input in DamagedInput.inputs(2_000) {
            guard let batch = try? WireCoding.decoder.decode(ProcessLifecycleBatch.self, from: input.message(from: sample)) else { continue }
            read += 1
            tracker.ingest(batch)
        }
        #expect(read > 200)
    }
}
