import CryptoKit
import PolicyCore
import PolicyService
import SubscriptionUpdater
import TrafficStats
import XCTest
import PortsTestSupport
import FileSystemPort

@testable import DaemonHost
import PolicyWire

/// Thread-safe counter for the retry tests.
private final class DefectCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    @discardableResult func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class DefectRecorder<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func add(_ item: T) {
        lock.lock()
        items.append(item)
        lock.unlock()
    }
    var all: [T] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

/// A key provider that is refused (EPERM, as before the first unlock) for the first `failures` calls.
private struct LockedThenReadableKeys: ConfigurationKeyProvider {
    let failures: Int
    let calls: DefectCounter
    func key(for identifier: String) throws -> SymmetricKey {
        if calls.next() <= failures { throw DataProtectionRetryTests.permissionError() }
        return SymmetricKey(data: Data(repeating: 7, count: 32))
    }
}

/// Startup while the data-protected stores cannot be read yet: wait and retry, never exit, never change a store.
final class DataProtectionRetryTests: XCTestCase, @unchecked Sendable {
    static func permissionError() -> NSError {
        NSError(
            domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))])
    }

    func testOnlyAnEPERMReadRefusalCountsAsNotReadableYet() {
        XCTAssertTrue(DataProtectionRetry.isUnreadableUntilUnlock(Self.permissionError()))
        XCTAssertTrue(DataProtectionRetry.isUnreadableUntilUnlock(NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))))
        XCTAssertFalse(DataProtectionRetry.isUnreadableUntilUnlock(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))))
        XCTAssertFalse(DataProtectionRetry.isUnreadableUntilUnlock(NSError(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError)))
        XCTAssertFalse(DataProtectionRetry.isUnreadableUntilUnlock(ConfigurationStoreError.malformedEnvelope))
        XCTAssertFalse(
            DataProtectionRetry.isUnreadableUntilUnlock(
                NSError(
                    domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError,
                    userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))])))
        // The stores that read through the file-system port report a refused read as `permissionDenied`.
        XCTAssertTrue(DataProtectionRetry.isUnreadableUntilUnlock(FileSystemError.permissionDenied("/var/oc/history.enc")))
        XCTAssertFalse(DataProtectionRetry.isUnreadableUntilUnlock(FileSystemError.notFound("/var/oc/history.enc")))
        XCTAssertFalse(DataProtectionRetry.isUnreadableUntilUnlock(FileSystemError.io("/var/oc/history.enc", code: EIO)))
    }

    /// The daemon's form: the pauses are elapsed time on the host's clock, so a test moves the clock instead of waiting.
    func testRetriesWaitOnTheClock() async throws {
        let clock = ManualClock()
        let calls = DefectCounter()
        let opening = Task {
            try await DataProtectionRetry.run(clock: clock, onWait: { _, _ in }) {
                if calls.next() <= 2 { throw Self.permissionError() }
                return "opened"
            }
        }
        await clock.waitForSleepers(1)
        clock.advance(by: 1.9)
        XCTAssertEqual(clock.sleeperCount, 1, "the first pause is two seconds")
        clock.advance(by: 0.1)
        await clock.waitForSleepers(1)
        clock.advance(by: 4)
        let value = try await opening.value
        XCTAssertEqual(value, "opened")
        XCTAssertEqual(calls.count, 3)
    }

    func testRetriesWithGrowingCappedWaitsUntilTheReadWorks() async throws {
        let calls = DefectCounter()
        let waits = DefectRecorder<TimeInterval>()
        let value: String = try await DataProtectionRetry.run(
            sleep: { waits.add($0) }, onWait: { _, _ in },
            {
                if calls.next() <= 7 { throw Self.permissionError() }
                return "opened"
            })
        XCTAssertEqual(value, "opened")
        XCTAssertEqual(waits.all, [2, 4, 8, 16, 30, 30, 30])
    }

    func testAnyOtherErrorEndsStartupAtOnce() async {
        let calls = DefectCounter()
        do {
            let _: Int = try await DataProtectionRetry.run(
                sleep: { _ in XCTFail("must not wait") }, onWait: { _, _ in },
                {
                    calls.next()
                    throw ConfigurationStoreError.malformedEnvelope
                })
            XCTFail("expected an error")
        } catch { XCTAssertEqual(error as? ConfigurationStoreError, .malformedEnvelope) }
        XCTAssertEqual(calls.count, 1)
    }

    /// The real startup path: the key provider (and so the first store read) is refused twice, then the host comes up with the saved rules.
    func testPrepareSucceedsAfterTheStoresBecomeReadable() async throws {
        let folder = URL(fileURLWithPath: "/private/tmp/daemon-protection-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.provider", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.agent", providerMachService: "local.openconnection.provider",
            agentMachService: "local.openconnection.agent", configurationPath: folder.appendingPathComponent("configuration.enc").path,
            historyPath: folder.appendingPathComponent("history.enc").path, keychainAccount: "master-v1", keyIdentifier: "configuration-v1")
        let setup = LockedThenReadableKeys(failures: 0, calls: DefectCounter())
        let rule = Rule(id: "r1", action: .deny, destination: Destination(.domain, "ads.example.com"))
        _ = try await EncryptedConfigurationStore(url: URL(fileURLWithPath: settings.configurationPath), keys: setup)
            .save(Configuration(policy: Policy(rules: [rule])), keyIdentifier: settings.keyIdentifier, expectedRevision: nil)
        let before = try Data(contentsOf: URL(fileURLWithPath: settings.configurationPath))
        let calls = DefectCounter()
        let keys = LockedThenReadableKeys(failures: 2, calls: calls)
        let waits = DefectRecorder<TimeInterval>()
        var seams = HostEnvironment.testing()
        seams.networkSource = FakePathSource()
        seams.wifiNames = NoWiFiNames()
        seams.generationCounter = InMemoryGenerationCounter()
        seams.originClassifier = FixedClientOrigin(.direct)
        let environment = seams
        let runtime = try await DataProtectionRetry.run(sleep: { waits.add($0) }, onWait: { _, _ in }) {
            try await DaemonRuntime.prepare(settings: settings, keys: keys, environment: environment)
        }
        XCTAssertEqual(waits.all, [2, 4])
        let snapshot = await runtime.configuration.snapshot()
        XCTAssertEqual(snapshot.configuration.policy.rules.map { $0.id }, ["r1"])
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: settings.configurationPath)), before, "waiting never rewrites the store")
    }
}

/// BUG-DMN-01 and BUG-DMN-02.
final class SubscriptionHostDefectTests: XCTestCase, @unchecked Sendable {
    private struct Host {
        var folder: URL
        var runtime: DaemonRuntime
        var settings: DaemonSettings
        var network: StubNetwork
    }
    private func host() async throws -> Host {
        let folder = URL(fileURLWithPath: "/private/tmp/daemon-subs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let settings = DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.provider", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.agent", providerMachService: "local.openconnection.provider",
            agentMachService: "local.openconnection.agent", configurationPath: folder.appendingPathComponent("configuration.enc").path,
            historyPath: folder.appendingPathComponent("history.enc").path, keychainAccount: "master-v1", keyIdentifier: "configuration-v1")
        let keys = try KeychainKeyProvider(account: settings.keychainAccount, keyIdentifier: settings.keyIdentifier, backend: FixedKeychain())
        _ = try await EncryptedConfigurationStore(url: URL(fileURLWithPath: settings.configurationPath), keys: keys)
            .save(Configuration(policy: Policy(rules: [])), keyIdentifier: settings.keyIdentifier, expectedRevision: nil)
        let network = StubNetwork()
        var environment = HostEnvironment.testing(network: network)
        environment.networkSource = FakePathSource()
        environment.wifiNames = NoWiFiNames()
        environment.generationCounter = InMemoryGenerationCounter()
        environment.originClassifier = FixedClientOrigin(.direct)
        let runtime = try await DaemonRuntime.prepare(settings: settings, keys: keys, environment: environment)
        return Host(folder: folder, runtime: runtime, settings: settings, network: network)
    }
    private let descriptor = SubscriptionDescriptor(
        id: "ads", url: "https://lists.example.com/ads.txt", kind: .blocklist, groupID: "ads-group", updateIntervalSeconds: 3600)

    /// BUG-DMN-01: when the rules cannot be deleted the list stays registered, so a retry is possible and nothing is half removed.
    func testRemoveWithDeleteRulesKeepsTheListWhenTheRulesCannotBeDeleted() async throws {
        let h = try await host()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.folder.path)
            try? FileManager.default.removeItem(at: h.folder)
        }
        h.network.reset { _ in .init(status: 200, headers: ["Content-Type": "text/plain", "ETag": "\"v1\""], body: Data("ads.example.com\n".utf8)) }
        let manager = try XCTUnwrap(h.runtime.subscriptionManager)
        _ = try await manager.add(descriptor)
        let updated = try await manager.update(id: "ads", force: true)
        XCTAssertTrue(updated.applied)
        // The configuration folder is read-only: the group delete cannot be saved.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: h.folder.path)
        do {
            try await manager.remove(id: "ads", deleteRules: true)
            XCTFail("the delete must fail")
        } catch {}
        let listed = try await manager.list()
        XCTAssertEqual(listed.map(\.descriptor.id), ["ads"], "the list is still registered")
        let rules = await h.runtime.configuration.snapshot().configuration.policy.rules
        XCTAssertEqual(rules.filter { $0.groupID == "ads-group" }.count, 1)
        // Storage works again: the same call now removes the list and its rules.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.folder.path)
        try await manager.remove(id: "ads", deleteRules: true)
        let after = try await manager.list()
        XCTAssertTrue(after.isEmpty)
        let left = await h.runtime.configuration.snapshot().configuration.policy.rules
        XCTAssertTrue(left.filter { $0.groupID == "ads-group" }.isEmpty)
    }

    /// BUG-DMN-02: an unreadable list store is reported as such, and the scheduled pass logs it.
    func testUnreadableSubscriptionStoreIsReportedNotTreatedAsNoLists() async throws {
        let h = try await host()
        defer { try? FileManager.default.removeItem(at: h.folder) }
        let manager = try XCTUnwrap(h.runtime.subscriptionManager)
        let scheduler = try XCTUnwrap(h.runtime.subscriptions)
        _ = try await manager.add(descriptor)
        let records = URL(fileURLWithPath: h.settings.resolvedSubscriptionsPath).appendingPathComponent("subscriptions.json")
        try Data("not json".utf8).write(to: records)
        let logged = DefectRecorder<String>()
        ServiceLog.shared.setSink { category, level, text, _ in if category == .subscriptions, level == .error { logged.add(text) } }
        defer { ServiceLog.shared.setSink(nil) }
        let runs = await scheduler.runDue()
        XCTAssertTrue(runs.isEmpty)
        XCTAssertEqual(logged.all.count, 1, "the scheduled pass says why nothing was updated")
        let run = await scheduler.updateNow(id: "ads")
        XCTAssertEqual(run.outcome, .failed("The online list store is unreadable"))
    }
}
