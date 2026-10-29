import XCTest
import Foundation
import Clocks
import EndpointSecurity
import PolicyCore
import PolicyService
import PortsTestSupport
import ProcessIdentityBoundary
@testable import EndpointSecurityPlatform
import PolicyWire

/// Source-level tests of the Endpoint Security extension. Nothing here needs, or has, the endpoint-security.client entitlement:
/// events come from a fake source or from es_message_t structures built by hand.
final class EndpointSecurityPlatformTests: XCTestCase {
    // MARK: helpers

    private func auditToken(_ data: Data) -> audit_token_t { data.withUnsafeBytes { $0.loadUnaligned(as: audit_token_t.self) } }
    private func token(_ n: Int32) throws -> Data {
        // Distinct instances derived from the real token by libbsm-checked byte changes of the pid field.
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
        throw XCTSkip("could not derive distinct tokens")
    }
    /// Endpoint Security structs have no Swift initializers (they hold unions), so they are built in zeroed memory.
    private func zeroed<T>(_ type: T.Type) -> UnsafeMutablePointer<T> {
        UnsafeMutableRawPointer(calloc(1, MemoryLayout<T>.size)!).bindMemory(to: T.self, capacity: 1)
    }
    private func setHash(_ process: UnsafeMutablePointer<es_process_t>, _ value: UInt8) {
        withUnsafeMutableBytes(of: &process.pointee.cdhash) { for i in 0..<$0.count { $0[i] = value } }
    }

    private func execMessage(
        _ token: Data, path: String, signingID: String, team: String?, platform: Bool, hash: UInt8, sequence: UInt64,
        _ body: (UnsafePointer<es_message_t>) -> Void
    ) {
        let cPath = strdup(path)!
        let cSigning = strdup(signingID)!
        let cTeam = team.map { strdup($0)! }
        let file = zeroed(es_file_t.self)
        let target = zeroed(es_process_t.self)
        let message = zeroed(es_message_t.self)
        defer {
            free(cPath)
            free(cSigning)
            if let cTeam { free(cTeam) }
            free(file)
            free(target)
            free(message)
        }
        file.pointee.path = es_string_token_t(length: path.utf8.count, data: UnsafePointer(cPath))
        target.pointee.audit_token = auditToken(token)
        target.pointee.executable = file
        target.pointee.signing_id = es_string_token_t(length: signingID.utf8.count, data: UnsafePointer(cSigning))
        target.pointee.team_id = team.map { es_string_token_t(length: $0.utf8.count, data: UnsafePointer(cTeam!)) } ?? es_string_token_t(length: 0, data: nil)
        target.pointee.is_platform_binary = platform
        target.pointee.codesigning_flags = 0x2000_0001
        setHash(target, hash)
        message.pointee.event_type = ES_EVENT_TYPE_NOTIFY_EXEC
        message.pointee.seq_num = sequence
        message.pointee.event.exec.target = target
        body(UnsafePointer(message))
    }
    private func exitMessage(_ token: Data, status: Int32, sequence: UInt64, _ body: (UnsafePointer<es_message_t>) -> Void) {
        let process = zeroed(es_process_t.self)
        let message = zeroed(es_message_t.self)
        defer {
            free(process)
            free(message)
        }
        process.pointee.audit_token = auditToken(token)
        message.pointee.event_type = ES_EVENT_TYPE_NOTIFY_EXIT
        message.pointee.seq_num = sequence
        message.pointee.process = process
        message.pointee.event.exit.stat = status
        body(UnsafePointer(message))
    }

    // MARK: conversion

    func testExecMessageBecomesAnEventWithTheKernelsSigningFacts() throws {
        let tokenBytes = try token(41)
        var converted: ProcessLifecycleEvent?
        execMessage(tokenBytes, path: "/usr/bin/curl", signingID: "com.apple.curl", team: nil, platform: true, hash: 0xAB, sequence: 7) {
            converted = ESEventConversion.event(from: $0)
        }
        let event = try XCTUnwrap(converted)
        XCTAssertEqual(event.kind, .exec)
        XCTAssertEqual(event.auditToken, tokenBytes)
        XCTAssertEqual(event.path, "/usr/bin/curl")
        XCTAssertEqual(event.signingID, "com.apple.curl")
        XCTAssertNil(event.teamID, "an empty ES string means not present")
        XCTAssertEqual(event.cdHash, Data(repeating: 0xAB, count: 20))
        XCTAssertEqual(event.isPlatformBinary, true)
        XCTAssertEqual(event.codeSigningFlags, 0x2000_0001)
        XCTAssertEqual(event.sequence, 7)
        var third: ProcessLifecycleEvent?
        execMessage(
            tokenBytes, path: "/Applications/X.app/Contents/MacOS/X", signingID: "com.example.x", team: "ABCDE12345", platform: false, hash: 0, sequence: 8
        ) { third = ESEventConversion.event(from: $0) }
        XCTAssertEqual(third?.teamID, "ABCDE12345")
        XCTAssertNil(third?.cdHash, "all zeros means no code directory")
    }

    func testExitMessageBecomesAnEventForTheExitingProcess() throws {
        let tokenBytes = try token(42)
        var converted: ProcessLifecycleEvent?
        exitMessage(tokenBytes, status: 0x100, sequence: 9) { converted = ESEventConversion.event(from: $0) }
        XCTAssertEqual(converted, ProcessLifecycleEvent(kind: .exit, auditToken: tokenBytes, exitStatus: 0x100, sequence: 9))
    }

    func testOtherEventTypesAreIgnored() {
        let message = zeroed(es_message_t.self)
        defer { free(message) }
        message.pointee.event_type = ES_EVENT_TYPE_NOTIFY_FORK
        XCTAssertNil(ESEventConversion.event(from: UnsafePointer(message)))
        XCTAssertEqual(ESProcessLifecycleSource.subscribedEvents, [ES_EVENT_TYPE_NOTIFY_EXEC, ES_EVENT_TYPE_NOTIFY_EXIT])
    }

    func testWithoutTheEntitlementTheRealClientFailsWithATypedErrorAndStartsNothing() {
        let source = ESProcessLifecycleSource()
        XCTAssertThrowsError(try source.start { _ in XCTFail("no event can arrive without a client") }) { error in
            // Which one depends on the run: not root, not entitled, or not approved. Never success.
            let allowed: [ProcessLifecycleSourceError] = [.notEntitled, .notPrivileged, .notPermitted]
            XCTAssertTrue(allowed.contains(error as? ProcessLifecycleSourceError ?? .internalError), "\(error)")
        }
        source.stop()
        XCTAssertEqual(ESProcessLifecycleSource.error(for: ES_NEW_CLIENT_RESULT_ERR_NOT_ENTITLED), .notEntitled)
        XCTAssertEqual(ESProcessLifecycleSource.error(for: ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED), .notPermitted)
        XCTAssertEqual(ESProcessLifecycleSource.error(for: ES_NEW_CLIENT_RESULT_ERR_TOO_MANY_CLIENTS), .tooManyClients)
    }

    // MARK: relay

    private final class RecordingSender: ProcessLifecycleSender, @unchecked Sendable {
        private let lock = NSLock()
        private var accept = true
        private(set) var batches: [ProcessLifecycleBatch] = []
        func setAccepting(_ value: Bool) {
            lock.lock()
            accept = value
            lock.unlock()
        }
        func send(_ batch: ProcessLifecycleBatch) async -> Bool {
            lock.withLock {
                if accept { batches.append(batch) }
                return accept
            }
        }
        var all: [ProcessLifecycleEvent] {
            lock.lock()
            defer { lock.unlock() }
            return batches.flatMap(\.events)
        }
    }
    private func exitEvent(_ n: Int32, sequence: UInt64? = nil) throws -> ProcessLifecycleEvent {
        ProcessLifecycleEvent(kind: .exit, auditToken: try token(n), exitStatus: 0, sequence: sequence)
    }

    func testRelayBatchesInOrderAndRespectsTheBatchLimit() async throws {
        let sender = RecordingSender()
        let relay = ProcessLifecycleRelay(sender: sender, capacity: 100, batchSize: 10)
        for n in 1...25 { relay.submit(try exitEvent(Int32(n))) }
        let delivered = await relay.flush()
        XCTAssertTrue(delivered)
        XCTAssertEqual(sender.batches.map(\.events.count), [10, 10, 5])
        XCTAssertEqual(sender.all.map { $0.auditToken }, try (1...25).map { try token(Int32($0)) })
        XCTAssertEqual(relay.statistics.sent, 25)
        XCTAssertEqual(relay.statistics.buffered, 0)
    }

    func testFullBufferDropsTheOldestAndTheNextBatchReportsTheLoss() async throws {
        let sender = RecordingSender()
        let relay = ProcessLifecycleRelay(sender: sender, capacity: 5, batchSize: 100)
        for n in 1...8 { relay.submit(try exitEvent(Int32(n))) }
        XCTAssertEqual(relay.statistics.dropped, 3)
        _ = await relay.flush()
        XCTAssertEqual(sender.batches.first?.droppedEvents, 3)
        XCTAssertEqual(sender.all.map { $0.auditToken }, try (4...8).map { try token(Int32($0)) }, "the oldest were dropped, the newest kept")
        relay.submit(try exitEvent(9))
        _ = await relay.flush()
        XCTAssertEqual(sender.batches.last?.droppedEvents, 0, "a loss is reported once, after an accepted batch")
    }

    func testAFailedBatchIsKeptAndRetriedAndSequenceGapsCountAsLoss() async throws {
        let sender = RecordingSender()
        sender.setAccepting(false)
        let relay = ProcessLifecycleRelay(sender: sender, capacity: 50, batchSize: 10)
        relay.submit(try exitEvent(1, sequence: 1))
        relay.submit(try exitEvent(2, sequence: 2))
        relay.submit(try exitEvent(3, sequence: 6))
        XCTAssertEqual(relay.statistics.dropped, 3, "sequence 3, 4 and 5 never arrived")
        let first = await relay.flush()
        XCTAssertFalse(first)
        XCTAssertEqual(relay.statistics.buffered, 3)
        XCTAssertEqual(relay.statistics.failedBatches, 1)
        sender.setAccepting(true)
        let second = await relay.flush()
        XCTAssertTrue(second)
        XCTAssertEqual(sender.all.count, 3)
        XCTAssertEqual(sender.batches.first?.droppedEvents, 3)
        XCTAssertEqual(sender.all.compactMap(\.sequence), [1, 2, 6], "order is kept across a retry")
    }

    // MARK: runtime

    func testRuntimeStartsRelayThenSourceAndStopsBoth() async throws {
        let source = FakeProcessLifecycleSource()
        let sender = RecordingSender()
        let clock = ManualClock()
        let runtime = EndpointSecurityRuntime(source: source, relay: ProcessLifecycleRelay(sender: sender, interval: 0.01, clock: clock))
        try runtime.start()
        XCTAssertTrue(source.isStarted)
        XCTAssertThrowsError(try runtime.start())
        XCTAssertTrue(source.emit(try exitEvent(5)))
        await advancing(clock, by: 0.01, until: "the relay delivers the event") { !sender.all.isEmpty }
        XCTAssertEqual(sender.all.count, 1, "the background loop delivers without an explicit flush")
        runtime.stop()
        XCTAssertFalse(source.isStarted)
        XCTAssertFalse(source.emit(try exitEvent(6)))
    }

    func testRuntimeThatCannotStartTheSourceReportsTheErrorAndLeavesNothingRunning() throws {
        let source = FakeProcessLifecycleSource(startError: .notEntitled)
        let runtime = EndpointSecurityRuntime(source: source, relay: ProcessLifecycleRelay(sender: RecordingSender()))
        XCTAssertThrowsError(try runtime.start()) { XCTAssertEqual($0 as? ProcessLifecycleSourceError, .notEntitled) }
        XCTAssertFalse(source.isStarted)
        runtime.stop()
    }

    // MARK: through the real pinned XPC boundary into the service

    private func rig() throws -> (pin: PeerCodePin, tracker: ProcessLifecycleTracker, listener: AuthenticatedLifecycleListener) {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        let tracker = ProcessLifecycleTracker()
        let listener = AuthenticatedLifecycleListener(listener: .anonymous(), pin: pin, tracker: tracker)
        listener.activate()
        return (pin, tracker, listener)
    }

    func testEventsFlowFromTheSourceThroughXPCIntoTheServicesTrackerAndLiveness() async throws {
        let rig = try rig()
        defer { rig.listener.invalidate() }
        let clock = ManualClock()  // the relay's loop only; the sender's call deadline stays on the live clock
        let sender = XPCLifecycleSender(endpoint: rig.listener.listener.endpoint, servicePin: rig.pin)
        defer { sender.invalidate() }
        let source = FakeProcessLifecycleSource()
        let runtime = EndpointSecurityRuntime(source: source, relay: ProcessLifecycleRelay(sender: sender, interval: 0.01, clock: clock))
        try runtime.start()
        defer { runtime.stop() }
        let running = try token(60)
        let finished = try token(61)
        source.emit(
            ProcessLifecycleEvent(
                kind: .exec, auditToken: finished, path: "/usr/bin/true", signingID: "com.apple.true", cdHash: Data(repeating: 1, count: 20),
                isPlatformBinary: true, sequence: 1))
        source.emit(ProcessLifecycleEvent(kind: .exit, auditToken: finished, exitStatus: 0, sequence: 1))
        await advancing(clock, by: 0.01, until: "the service tracks the exit") { rig.tracker.statistics.exits > 0 }
        let finishedID = "audit-token:" + finished.base64EncodedString()
        let runningID = "audit-token:" + running.base64EncodedString()
        XCTAssertEqual(rig.tracker.hasEnded(instanceID: finishedID), true)
        XCTAssertNil(rig.tracker.hasEnded(instanceID: runningID))
        XCTAssertEqual(rig.tracker.image(for: try XCTUnwrap(ProcessInstanceKey(token: finished)))?.signingID, "com.apple.true")
        struct Alive: ProcessLivenessChecking { func isAlive(instanceID: String) -> Bool? { true } }
        let liveness = LifecycleBackedLiveness(tracker: rig.tracker, fallback: Alive())
        XCTAssertEqual(liveness.isAlive(instanceID: finishedID), false)
        XCTAssertEqual(liveness.isAlive(instanceID: runningID), true, "alive always comes from the SecCode check, never from the absence of an exit")
    }

    func testSenderRefusesAServiceThatIsNotThePinnedDaemonAndSurvivesADeadService() async throws {
        let rig = try rig()
        let wrong = try PeerCodePin.codeDirectoryHash(Data(repeating: 0x42, count: 20))
        let impostor = XPCLifecycleSender(endpoint: rig.listener.listener.endpoint, servicePin: wrong, requestTimeout: 1)
        defer { impostor.invalidate() }
        let batch = ProcessLifecycleBatch(events: [try exitEvent(70)])
        let refused = await impostor.send(batch)
        XCTAssertFalse(refused)
        XCTAssertEqual(rig.tracker.statistics.exits, 0)
        let endpoint = rig.listener.listener.endpoint
        rig.listener.invalidate()
        let orphan = XPCLifecycleSender(endpoint: endpoint, servicePin: rig.pin, requestTimeout: 0.3, retryInterval: 30)
        defer { orphan.invalidate() }
        let started = Date()
        let dead = await orphan.send(batch)
        XCTAssertFalse(dead)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        let backedOff = await orphan.send(batch)
        XCTAssertFalse(backedOff)
        XCTAssertThrowsError(try XPCLifecycleSender(serviceName: "bad name!", servicePin: rig.pin))
        XCTAssertThrowsError(try XPCLifecycleSender.fromBundle(Bundle(for: EndpointSecurityPlatformTests.self), clock: SystemClock()))
    }
}
