import XCTest
import Foundation
import CryptoKit
import PolicyCore
import ProcessIdentityBoundary
@testable import PolicyService

/// Two keys the tests can tell apart; any other identifier is unknown to the provider.
struct TwoKeys: ConfigurationKeyProvider {
    func key(for identifier: String) throws -> SymmetricKey {
        switch identifier {
        case "k1": return SymmetricKey(data: Data(repeating: 3, count: 32))
        case "k2": return SymmetricKey(data: Data(repeating: 9, count: 32))
        default: throw ConfigurationStoreError.invalidKey
        }
    }
}

final class RecryptLogLifecycleTests: XCTestCase, @unchecked Sendable {
    private func expectFailure(_ expected: ServiceReplyError, _ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch let error as ServiceReplyError { XCTAssertEqual(error, expected, file: file, line: line) } catch {
            XCTFail("Unexpected \(error)", file: file, line: line)
        }
    }
    private func envelopeKey(_ directory: URL, _ name: String) throws -> String? {
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["keyIdentifier"] as? String
    }
    private let work = Profile(id: "work", name: "Work", mode: .silentDeny)

    // MARK: re-encryption

    func testRecryptRewritesEveryStoreUnderTheNewKeyAndTheServiceKeepsWorking() async throws {
        let h = try await ServiceHarness.make(rules: [Rule(id: "r1", action: .allow)], profiles: [work], keys: TwoKeys())
        let agent = h.connectAgent()
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: 0, data: Data(#"{"schema":1,"settings":{}}"#.utf8)))
        _ = try await h.configuration.setActiveProfile("work")
        let before = await h.configuration.snapshot()
        let payload = try ConfigurationWire.encoder.encode(RecryptRequest(expectedRevision: before.revision, newKeyIdentifier: "k2"))
        let result = try await h.agentDecode(RecryptResult.self, agent) { $0.recryptConfiguration(payload: payload, withReply: $1) }
        XCTAssertEqual(result.keyIdentifier, "k2")
        XCTAssertEqual(result.previousKeyIdentifier, "k1")
        XCTAssertEqual(result.rewritten, ["configuration", "settings", "state"])
        XCTAssertEqual(result.revision, before.revision + 1)
        for name in ["configuration.enc", "settings.enc", "state.enc"] { XCTAssertEqual(try envelopeKey(h.directory, name), "k2", name) }
        let current = await h.configuration.currentKeyIdentifier()
        XCTAssertEqual(current, "k2")
        // Content is unchanged and the service still writes (under the new key).
        let after = await h.configuration.snapshot()
        XCTAssertEqual(after.configuration.policy.rules.map(\.id), ["r1"])
        XCTAssertEqual(after.activeProfileID, "work")
        let change = try ConfigurationWire.encoder.encode(
            ConfigurationChange(expectedRevision: after.revision, operations: [.upsertRule(Rule(id: "r2", action: .deny))]))
        _ = try await h.agentCall(agent) { $0.updateConfiguration(payload: change, withReply: $1) }
        XCTAssertEqual(try envelopeKey(h.directory, "configuration.enc"), "k2")
        await h.shutdown(keepFiles: true)
        // A restart that knows only the new key opens everything.
        let again = try await ServiceHarness.make(directory: h.directory, keys: TwoKeys(), keyID: "k2")
        let reopened = await again.configuration.snapshot()
        XCTAssertEqual(Set(reopened.configuration.policy.rules.map(\.id)), ["r1", "r2"])
        let settings = await again.configuration.settings()
        XCTAssertFalse(settings.data.isEmpty)
        await again.shutdown()
    }

    func testRecryptRefusesUnknownKeyStaleRevisionSameKeyAndNonAdministrators() async throws {
        let h = try await ServiceHarness.make(keys: TwoKeys())
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let revision = await h.configuration.snapshot().revision
        func send(_ request: RecryptRequest) async throws -> RecryptResult {
            try await h.agentDecode(RecryptResult.self, agent) {
                $0.recryptConfiguration(payload: try! ConfigurationWire.encoder.encode(request), withReply: $1)
            }
        }
        await expectFailure(.invalid("Unknown or unusable key")) { _ = try await send(RecryptRequest(expectedRevision: revision, newKeyIdentifier: "k9")) }
        await expectFailure(.revisionConflict(current: revision)) { _ = try await send(RecryptRequest(expectedRevision: revision + 5, newKeyIdentifier: "k2")) }
        await expectFailure(.invalid("A different, valid key identifier is required")) {
            _ = try await send(RecryptRequest(expectedRevision: revision, newKeyIdentifier: "k1"))
        }
        await expectFailure(.invalid("A different, valid key identifier is required")) {
            _ = try await send(RecryptRequest(expectedRevision: revision, newKeyIdentifier: ""))
        }
        XCTAssertEqual(try envelopeKey(h.directory, "configuration.enc"), "k1", "a refused request writes nothing")
        let standard = try await ServiceHarness.make(writers: [geteuid() &+ 1], keys: TwoKeys())
        defer { Task { await standard.shutdown() } }
        let other = standard.connectAgent()
        let payload = try ConfigurationWire.encoder.encode(RecryptRequest(expectedRevision: 1, newKeyIdentifier: "k2"))
        await expectFailure(.unauthorized) { _ = try await standard.agentCall(other) { $0.recryptConfiguration(payload: payload, withReply: $1) } }
        XCTAssertEqual(try envelopeKey(standard.directory, "configuration.enc"), "k1")
    }

    func testAFailingKeyRotationHandlerRollsEverythingBackUnderTheOldKey() async throws {
        let h = try await ServiceHarness.make(profiles: [work], keys: TwoKeys())
        defer { Task { await h.shutdown() } }
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: 0, data: Data(#"{"schema":1,"settings":{}}"#.utf8)))
        _ = try await h.configuration.setActiveProfile("work")
        struct Refused: Error {}
        await h.configuration.setKeyRotationHandler { _ in throw Refused() }
        let revision = await h.configuration.snapshot().revision
        do {
            _ = try await h.configuration.recrypt(RecryptRequest(expectedRevision: revision, newKeyIdentifier: "k2"))
            XCTFail("must fail")
        } catch { XCTAssertEqual(error as? ServiceError, .storageFailure) }
        for name in ["configuration.enc", "settings.enc", "state.enc"] { XCTAssertEqual(try envelopeKey(h.directory, name), "k1", name) }
        let key = await h.configuration.currentKeyIdentifier()
        XCTAssertEqual(key, "k1")
        // Still fully usable under the old key, and a later successful rotation reports the new identifier to the handler.
        let called = LockedBox<String?>(nil)
        await h.configuration.setKeyRotationHandler { id in called.set(id) }
        let now = await h.configuration.snapshot().revision
        _ = try await h.configuration.recrypt(RecryptRequest(expectedRevision: now, newKeyIdentifier: "k2"))
        XCTAssertEqual(called.value, "k2")
        let settings = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: settings.revision, data: Data(#"{"schema":1,"settings":{"a":1}}"#.utf8)))
        XCTAssertEqual(try envelopeKey(h.directory, "settings.enc"), "k2")
    }

    // MARK: logging

    func testLogCategoriesCanBeInspectedAndChangedByAnAdministratorOnly() async throws {
        let log = ServiceLog.shared
        let saved = Dictionary(uniqueKeysWithValues: LogCategory.allCases.map { ($0, log.level(of: $0)) })
        defer { for (category, level) in saved { log.setLevel(level, for: category) } }
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let listed = try await h.agentDecode([LogCategoryInfo].self, agent) { $0.logCategories(withReply: $1) }
        XCTAssertEqual(Set(listed.map(\.name)), Set(["policy", "prompts", "dns", "filter", "subscriptions", "statistics", "config", "ipc"]))
        XCTAssertTrue(listed.allSatisfy { $0.subsystem == "local.openconnection" })
        let set = try ConfigurationWire.encoder.encode(LogCategoryChange(name: "dns", level: .debug))
        let changed = try await h.agentDecode([LogCategoryInfo].self, agent) { $0.setLogCategory(payload: set, withReply: $1) }
        XCTAssertEqual(changed.first { $0.name == "dns" }?.level, .debug)
        XCTAssertEqual(log.level(of: .dns), .debug)
        XCTAssertEqual(log.level(of: .policy), saved[.policy])
        let all = try ConfigurationWire.encoder.encode(LogCategoryChange(name: "*", level: .off))
        _ = try await h.agentCall(agent) { $0.setLogCategory(payload: all, withReply: $1) }
        XCTAssertTrue(LogCategory.allCases.allSatisfy { log.level(of: $0) == .off })
        let unknown = try ConfigurationWire.encoder.encode(LogCategoryChange(name: "nope", level: .info))
        await expectFailure(.invalid("Unknown log category")) { _ = try await h.agentCall(agent) { $0.setLogCategory(payload: unknown, withReply: $1) } }
        let standard = try await ServiceHarness.make(writers: [geteuid() &+ 1])
        defer { Task { await standard.shutdown() } }
        let other = standard.connectAgent()
        await expectFailure(.unauthorized) { _ = try await standard.agentCall(other) { $0.logCategories(withReply: $1) } }
        await expectFailure(.unauthorized) { _ = try await standard.agentCall(other) { $0.setLogCategory(payload: set, withReply: $1) } }
    }

    func testLevelsGateMessagesAndPrivateDetailNeverSharesTheMessage() async throws {
        let log = ServiceLog(subsystem: "local.openconnection.test")
        let seen = LockedBox<[(LogCategory, LogLevel, String, String?)]>([])
        log.setSink { c, l, m, d in seen.mutate { $0.append((c, l, m, d)) } }
        log.debug(.policy, "quiet")
        log.info(.policy, "quiet")
        log.notice(.policy, "heard")
        log.error(.policy, "heard too")
        XCTAssertEqual(seen.value.map(\.2), ["heard", "heard too"], "default level is notice")
        log.setLevel(.debug, for: .policy)
        log.debug(.policy, "decision", detail: "/Applications/Secret.app -> 203.0.113.9")
        XCTAssertEqual(seen.value.last?.2, "decision")
        XCTAssertEqual(seen.value.last?.3, "/Applications/Secret.app -> 203.0.113.9")
        log.setLevel(.off, for: .policy)
        let count = seen.value.count
        log.error(.policy, "never")
        XCTAssertEqual(seen.value.count, count)
        XCTAssertEqual(LogRedaction.url("https://user:hunter2@lists.example.com:8443/path/list.txt?token=abc#frag"), "https://lists.example.com:8443")
        XCTAssertEqual(LogRedaction.url("not a url"), "<url>")
    }

    func testPolicyDecisionsAreLoggedWithTheAddressOnlyInTheDetail() async throws {
        let log = ServiceLog.shared
        let saved = log.level(of: .policy)
        defer {
            log.setLevel(saved, for: .policy)
            log.setSink(nil)
        }
        let seen = LockedBox<[(LogCategory, LogLevel, String, String?)]>([])
        log.setSink { c, l, m, d in seen.mutate { $0.append((c, l, m, d)) } }
        log.setLevel(.debug, for: .policy)
        let h = try await ServiceHarness.make(rules: [Rule(id: "allow-all", action: .allow)])
        defer { Task { await h.shutdown() } }
        let flow = try await h.admit(h.connectProvider(), address: "203.0.113.77")
        XCTAssertEqual(flow.evaluation.decision?.action, .allow)
        let entries = seen.value.filter { $0.0 == .policy }
        XCTAssertFalse(entries.isEmpty)
        XCTAssertTrue(entries.allSatisfy { !$0.2.contains("203.0.113.77") }, "addresses never appear in the public message text")
        XCTAssertTrue(entries.contains { $0.3?.contains("203.0.113.77") == true })
    }

    // MARK: DNS profile

    func testProviderRoleLearnsTheActiveProfileAndNothingElse() async throws {
        let h = try await ServiceHarness.make(profiles: [work, Profile(id: "home", name: "Home")])
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        func fetch() async throws -> ActiveDNSProfileReply {
            try ConfigurationWire.decoder.decode(ActiveDNSProfileReply.self, from: try await h.providerCall(provider) { $0.activeDNSProfile(withReply: $1) })
        }
        let first = try await fetch()
        XCTAssertNil(first.profileID)
        let change = try ConfigurationWire.encoder.encode(ActiveProfileChange(profileID: "work"))
        _ = try await h.agentCall(agent) { $0.setActiveProfile(payload: change, withReply: $1) }
        let second = try await fetch()
        XCTAssertEqual(second.profileID, "work")
        XCTAssertNotNil(second.changedAt)
        let clear = try ConfigurationWire.encoder.encode(ActiveProfileChange(profileID: nil))
        _ = try await h.agentCall(agent) { $0.setActiveProfile(payload: clear, withReply: $1) }
        let third = try await fetch()
        XCTAssertNil(third.profileID, "clearing is reported as nil, distinct from an error")
        // The reply carries only the id and time: no mode, no rules.
        let raw = String(decoding: try await h.providerCall(provider) { $0.activeDNSProfile(withReply: $1) }, as: UTF8.self)
        XCTAssertFalse(raw.contains("silentDeny") || raw.contains("rules"))
    }

    func testProviderCallFailsInsteadOfAnsweringNilWhenTheServiceCannotAnswer() async throws {
        // A coordinator without a configuration service has no profile source: the provider must see an error, not "no profile".
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(identity.codeDirectoryHash))
        let listener = AuthenticatedProviderListener(listener: .anonymous(), pin: pin, coordinator: coordinator)
        listener.activate()
        defer { listener.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: listener.listener.endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: ProviderRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let answer: (Data?, String?) = await withCheckedContinuation { continuation in
            (connection.remoteObjectProxyWithErrorHandler { _ in continuation.resume(returning: (nil, "transport")) } as! ProviderRPC).activeDNSProfile {
                continuation.resume(returning: ($0, $1))
            }
        }
        XCTAssertNil(answer.0)
        XCTAssertEqual(answer.1, ServiceReplyError.unavailable.wire)
    }

    // MARK: lifecycle

    private func token(pid: Int32, version: UInt32) throws -> Data {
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
        throw XCTSkip("could not derive a second pid version")
    }

    func testTrackerSeparatesProcessInstancesAndOnlyTrustsExit() throws {
        let tracker = ProcessLifecycleTracker()
        let mine = try AuditProcessIdentity.currentProcessAuditToken()
        let reused = try token(pid: 0, version: 1)
        XCTAssertNotEqual(ProcessInstanceKey(token: mine), ProcessInstanceKey(token: reused))
        let myID = "audit-token:" + mine.base64EncodedString()
        let reusedID = "audit-token:" + reused.base64EncodedString()
        XCTAssertNil(tracker.hasEnded(instanceID: myID), "unknown is not alive and not ended")
        let exec = ProcessLifecycleEvent(
            kind: .exec, auditToken: mine, path: "/usr/bin/true", signingID: "com.apple.true", teamID: nil, cdHash: Data(repeating: 7, count: 20),
            isPlatformBinary: true, sequence: 1)
        XCTAssertEqual(tracker.ingest(ProcessLifecycleBatch(events: [exec])), 1)
        XCTAssertNil(tracker.hasEnded(instanceID: myID), "an exec does not end anything")
        let key = try XCTUnwrap(ProcessInstanceKey(token: mine))
        XCTAssertEqual(tracker.image(for: key)?.signingID, "com.apple.true")
        XCTAssertEqual(tracker.image(for: key)?.isPlatformBinary, true)
        _ = tracker.ingest(ProcessLifecycleBatch(events: [ProcessLifecycleEvent(kind: .exit, auditToken: mine, exitStatus: 0, sequence: 1)]))
        XCTAssertEqual(tracker.hasEnded(instanceID: myID), true)
        XCTAssertNil(tracker.hasEnded(instanceID: reusedID), "same pid, other pid version: another process instance, not ended")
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
        XCTAssertEqual(stats.rejected, before + 3)
        XCTAssertEqual(stats.droppedByExtension, 4)
        XCTAssertNil(tracker.hasEnded(instanceID: reusedID))
    }

    func testTrackerStaysBoundedAndEvictsEndedProcessesFirst() throws {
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
        let index = try XCTUnwrap(pidIndex)
        var events: [ProcessLifecycleEvent] = []
        for n in 1...60 {
            base[index] = UInt8(n)
            events.append(ProcessLifecycleEvent(kind: n % 2 == 0 ? .exit : .exec, auditToken: base, path: "/bin/p\(n)"))
        }
        for chunk in stride(from: 0, to: events.count, by: 20) {
            tracker.ingest(ProcessLifecycleBatch(events: Array(events[chunk..<min(chunk + 20, events.count)])))
        }
        XCTAssertLessThanOrEqual(tracker.statistics.tracked, 32)
        XCTAssertGreaterThan(tracker.statistics.evicted, 0)
    }

    func testExitEventEndsAPromptThroughTheCoordinatorEvenWhenSecCodeSaysAlive() async throws {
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
        XCTAssertTrue(ready)
        let flow = h.manualFlow("lifecycle-flow", path: "/usr/bin/curl", instance: instance)
        guard case .pending(let prompt) = try await h.coordinator.evaluate(flow, principal: h.principal) else { return XCTFail("expected a prompt") }
        await h.coordinator.refreshProcessLiveness()
        let waiting = await h.coordinator.outstandingPrompts(for: h.principal)
        XCTAssertEqual(waiting.first?.processEnded, false)
        do {
            _ = try await h.coordinator.cancelPrompt(token: prompt.token, principal: h.principal)
            XCTFail("running process")
        } catch { XCTAssertEqual(error as? ServiceError, .processStillRunning) }
        let payload = try ConfigurationWire.encoder.encode(
            ProcessLifecycleBatch(events: [ProcessLifecycleEvent(kind: .exit, auditToken: h.token, exitStatus: 0, sequence: 1)]))
        let accepted = await call({ $0.report(payload: payload, withReply: $1) }, fallback: false)
        XCTAssertTrue(accepted)
        let cancelled = try await h.coordinator.cancelPrompt(token: prompt.token, principal: h.principal)
        XCTAssertEqual(cancelled, [prompt.token])
        // Oversized and malformed reports are refused.
        let big = try ConfigurationWire.encoder.encode(
            ProcessLifecycleBatch(
                events: Array(repeating: ProcessLifecycleEvent(kind: .exit, auditToken: h.token), count: ProcessLifecycleBatch.maximumEvents + 1)))
        let refusedBig = await call({ $0.report(payload: big, withReply: $1) }, fallback: false)
        XCTAssertFalse(refusedBig)
        let refusedJunk = await call({ $0.report(payload: Data("{".utf8), withReply: $1) }, fallback: false)
        XCTAssertFalse(refusedJunk)
    }

    func testLifecycleListenerRejectsAPeerThatIsNotTheExtension() async throws {
        let tracker = ProcessLifecycleTracker()
        let wrong = try PeerCodePin.codeDirectoryHash(Data(repeating: 0x42, count: 20))
        let listener = AuthenticatedLifecycleListener(listener: .anonymous(), pin: wrong, tracker: tracker)
        listener.activate()
        defer { listener.invalidate() }
        let mine = try AuditProcessIdentity.currentProcessAuditToken()
        let own = try PeerCodePin.codeDirectoryHash(XCTUnwrap(AuditProcessIdentity.resolveTrustedAuditToken(mine).codeDirectoryHash))
        let connection = NSXPCConnection(listenerEndpoint: listener.listener.endpoint)
        connection.setCodeSigningRequirement(own.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: LifecycleRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let payload = try ConfigurationWire.encoder.encode(ProcessLifecycleBatch(events: [ProcessLifecycleEvent(kind: .exit, auditToken: mine)]))
        let accepted: Bool = await withCheckedContinuation { continuation in
            (connection.remoteObjectProxyWithErrorHandler { _ in continuation.resume(returning: false) } as! LifecycleRPC).report(payload: payload) {
                continuation.resume(returning: $0)
            }
        }
        XCTAssertFalse(accepted)
        XCTAssertEqual(tracker.statistics.exits, 0)
    }
}

final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
    func set(_ value: Value) {
        lock.lock()
        stored = value
        lock.unlock()
    }
    func mutate(_ body: (inout Value) -> Void) {
        lock.lock()
        body(&stored)
        lock.unlock()
    }
}
