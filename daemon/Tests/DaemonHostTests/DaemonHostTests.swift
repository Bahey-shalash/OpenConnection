import XCTest
import FileSystemPort
import CryptoKit
import PolicyCore
import ConnectionHistory
@testable import DaemonHost

private final class RecordingKeychain: KeychainReadBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [KeychainReadRequest] = []
    let bytes: Data
    let failure: KeyProviderError?
    init(bytes: Data = Data(repeating: 7, count: 32), failure: KeyProviderError? = nil) {
        self.bytes = bytes
        self.failure = failure
    }
    func read(_ request: KeychainReadRequest) throws -> Data {
        lock.lock()
        stored.append(request)
        lock.unlock()
        if let failure { throw failure }
        return bytes
    }
    var requests: [KeychainReadRequest] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

private actor HeldCheckpointWriter: HistoryCheckpointWriter {
    let earlyFinal: XCTestExpectation
    private var firstStarted = false
    private var released = false
    private var startedWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    private(set) var calls = 0
    init(earlyFinal: XCTestExpectation) { self.earlyFinal = earlyFinal }
    func save(history: ConnectionHistoryStore, to url: URL, using key: SymmetricKey) async throws {
        calls += 1
        if calls == 1 {
            firstStarted = true
            let ready = startedWaiters
            startedWaiters.removeAll()
            for waiter in ready { waiter.resume() }
            if !released { await withCheckedContinuation { releaseWaiter = $0 } }
        } else if !released {
            earlyFinal.fulfill()
        }
    }
    func waitForFirst() async { if !firstStarted { await withCheckedContinuation { startedWaiters.append($0) } } }
    func release() {
        released = true
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}
private actor RetryingCheckpointWriter: HistoryCheckpointWriter {
    enum Failure: Error { case simulatedIO }
    private(set) var calls = 0
    func save(history: ConnectionHistoryStore, to url: URL, using key: SymmetricKey) async throws {
        calls += 1
        if calls == 1 { throw Failure.simulatedIO }
    }
}

final class DaemonHostTests: XCTestCase, @unchecked Sendable {
    func directory() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/daemon-host-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return url
    }
    func settings(_ directory: URL, profile: String? = nil, service: String = "local.openconnection.provider") -> DaemonSettings {
        DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.provider", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.agent", providerMachService: service, agentMachService: "local.openconnection.agent",
            configurationPath: directory.appendingPathComponent("configuration.enc").path, historyPath: directory.appendingPathComponent("history.enc").path,
            keychainAccount: "master-v1", keyIdentifier: "configuration-v1", activeProfileID: profile)
    }
    func testExactReadOnlyNamespaceAndFailClosedKeyErrors() throws {
        let backend = RecordingKeychain()
        let provider = try KeychainKeyProvider(account: "master-v1", keyIdentifier: "configuration-v1", backend: backend)
        XCTAssertEqual(try provider.key(for: "configuration-v1").bitCount, 256)
        XCTAssertEqual(backend.requests.count, 1)
        XCTAssertEqual(backend.requests.first?.service, "local.openconnection.daemon.configuration")
        XCTAssertEqual(backend.requests.first?.account, "master-v1")
        XCTAssertEqual(backend.requests.first?.denyInteraction, true)
        XCTAssertEqual(backend.requests.first?.allowSynchronizable, false)
        XCTAssertThrowsError(try provider.key(for: "other-product-secret"))
        XCTAssertEqual(backend.requests.count, 1)
        XCTAssertThrowsError(try KeychainKeyProvider(account: "credential/other", keyIdentifier: "v1", backend: backend))
        let denied = try KeychainKeyProvider(account: "v1", keyIdentifier: "v1", backend: RecordingKeychain(failure: .accessDenied))
        XCTAssertThrowsError(try denied.key(for: "v1")) { XCTAssertEqual($0 as? KeyProviderError, .accessDenied) }
        let short = try KeychainKeyProvider(account: "v1", keyIdentifier: "v1", backend: RecordingKeychain(bytes: Data(repeating: 0, count: 31)))
        XCTAssertThrowsError(try short.key(for: "v1"))
    }
    func testHistoryKeyIsStableAndDomainSeparated() throws {
        let master = SymmetricKey(data: Data(repeating: 9, count: 32))
        let a = try HistoryKeyDerivation.derive(master: master, keyIdentifier: "v1")
        let b = try HistoryKeyDerivation.derive(master: master, keyIdentifier: "v1")
        let c = try HistoryKeyDerivation.derive(master: master, keyIdentifier: "v2")
        XCTAssertEqual(a.withUnsafeBytes { Data($0) }, b.withUnsafeBytes { Data($0) })
        XCTAssertNotEqual(a.withUnsafeBytes { Data($0) }, master.withUnsafeBytes { Data($0) })
        XCTAssertNotEqual(a.withUnsafeBytes { Data($0) }, c.withUnsafeBytes { Data($0) })
    }
    func testSettingsRejectUnpinnedAndCollidingRoles() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertNoThrow(try settings(folder).validate())
        XCTAssertThrowsError(try settings(folder, service: "arbitrary.other-product").validate())
        let invalid = DaemonSettings(
            providerTeam: "*", providerBundleIdentifier: "*", agentTeam: "A1B2C3D4E5", agentBundleIdentifier: "local.agent",
            providerMachService: "local.openconnection.p", agentMachService: "local.openconnection.a", configurationPath: "/tmp/c", historyPath: "/tmp/h",
            keychainAccount: "v1", keyIdentifier: "v1")
        XCTAssertThrowsError(try invalid.validate())
    }
    func testProfileProjectionIsExplicitAndDoesNotMutateStoredConfig() throws {
        var work = Rule(id: "work-rule", action: .deny)
        work.profileID = "work"
        var home = Rule(id: "home-rule", action: .allow)
        home.profileID = "home"
        let config = Configuration(
            policy: Policy(rules: [Rule(id: "global", action: .ask), work, home]),
            profiles: [Profile(id: "work", name: "Work", mode: .silentDeny), Profile(id: "home", name: "Home")])
        let selected = try DaemonRuntime.effectivePolicy(configuration: config, activeProfileID: "work")
        XCTAssertEqual(selected.rules.map(\.id), ["global", "work-rule"])
        XCTAssertTrue(selected.rules.allSatisfy { $0.profileID == nil })
        XCTAssertEqual(selected.mode, .silentDeny)
        XCTAssertEqual(config.policy.rules[1].profileID, "work")
        XCTAssertThrowsError(try DaemonRuntime.effectivePolicy(configuration: config, activeProfileID: "unknown"))
    }
    func testEncryptedPreparationCheckpointAndRestoreWithoutListeners() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let configuration = Configuration(policy: Policy(rules: []))
        let opts = settings(folder)
        let backend = RecordingKeychain()
        let keys = try KeychainKeyProvider(account: opts.keychainAccount, keyIdentifier: opts.keyIdentifier, backend: backend)
        let store = EncryptedConfigurationStore(url: URL(fileURLWithPath: opts.configurationPath), keys: keys)
        _ = try await store.save(configuration, keyIdentifier: opts.keyIdentifier, expectedRevision: nil)
        let runtime = try await DaemonRuntime.prepare(settings: opts, keys: keys, environment: .testing())
        let status = await runtime.status()
        XCTAssertFalse(status.listenersActive)
        XCTAssertEqual(status.configurationRevision, 1)
        try await runtime.flushHistory()
        let bytes = try Data(contentsOf: URL(fileURLWithPath: opts.historyPath))
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("connectionsOpened"))
        let restored = try await DaemonRuntime.prepare(settings: opts, keys: keys, environment: .testing())
        let restoredStatus = await restored.status()
        XCTAssertFalse(restoredStatus.listenersActive)
        try await runtime.stop()
        try await restored.stop()
        let wrong = SymmetricKey(data: Data(repeating: 6, count: 32))
        XCTAssertThrowsError(try ConnectionHistoryStore.loadEncrypted(from: URL(fileURLWithPath: opts.historyPath), using: wrong))
    }
    /// End to end on the live file system: the boundary reads a symbolic link itself, not what it points to. The permission rules are
    /// pinned without a disk by `LocalStorageBoundaryTests`.
    func testSymlinkStorageRejected() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let real = folder.appendingPathComponent("real")
        try Data("x".utf8).write(to: real)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: real.path)
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let boundary = LocalStorageBoundary(fileSystem: LiveFileSystem())
        XCTAssertNoThrow(try boundary.validateFile(real, required: true))
        XCTAssertThrowsError(try boundary.validateFile(link, required: true))
    }
    func testConcurrentStopWaitsForPriorCheckpointAndWritesFinalExactlyOnce() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let opts = settings(folder)
        let keys = try KeychainKeyProvider(account: opts.keychainAccount, keyIdentifier: opts.keyIdentifier, backend: RecordingKeychain())
        let store = EncryptedConfigurationStore(url: URL(fileURLWithPath: opts.configurationPath), keys: keys)
        _ = try await store.save(Configuration(policy: Policy(rules: [])), keyIdentifier: opts.keyIdentifier, expectedRevision: nil)
        let earlyFinal = expectation(description: "Final archive cannot start before admitted checkpoint finishes")
        earlyFinal.isInverted = true
        let writer = HeldCheckpointWriter(earlyFinal: earlyFinal)
        let runtime = try await DaemonRuntime.prepare(settings: opts, keys: keys, checkpointWriter: writer, environment: .testing())
        let flush = Task { try await runtime.flushHistory() }
        await writer.waitForFirst()
        let first = Task { try await runtime.stop() }
        let second = Task { try await runtime.stop() }
        for _ in 0..<1000 {
            if await runtime.status().stoppingOrStopped { break }
            await Task.yield()
        }
        let stopping = await runtime.status()
        XCTAssertTrue(stopping.stoppingOrStopped)
        await fulfillment(of: [earlyFinal], timeout: 0.1)
        await writer.release()
        try await flush.value
        try await first.value
        try await second.value
        try await runtime.stop()
        let calls = await writer.calls
        XCTAssertEqual(calls, 2, "One prior checkpoint and exactly one final checkpoint")
        do {
            try await runtime.flushHistory()
            XCTFail("Stopped host admitted checkpoint")
        } catch { XCTAssertEqual(error as? DaemonHostError, .lifecycle("Daemon stopped")) }
    }
    func testFinalCheckpointFailureCanBeRetriedWithoutRestartingHost() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let opts = settings(folder)
        let keys = try KeychainKeyProvider(account: opts.keychainAccount, keyIdentifier: opts.keyIdentifier, backend: RecordingKeychain())
        let store = EncryptedConfigurationStore(url: URL(fileURLWithPath: opts.configurationPath), keys: keys)
        _ = try await store.save(Configuration(policy: Policy(rules: [])), keyIdentifier: opts.keyIdentifier, expectedRevision: nil)
        let writer = RetryingCheckpointWriter()
        let runtime = try await DaemonRuntime.prepare(settings: opts, keys: keys, checkpointWriter: writer, environment: .testing())
        do {
            try await runtime.stop()
            XCTFail("Simulated archive failure ignored")
        } catch {}
        try await runtime.stop()
        try await runtime.stop()
        let calls = await writer.calls
        XCTAssertEqual(calls, 2)
        do {
            try await runtime.start()
            XCTFail("Stopped host restarted")
        } catch {}
    }

}
