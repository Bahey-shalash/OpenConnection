import FileSystemPort
import Foundation
import PolicyCore
import PolicyService
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import DaemonHost

/// Startup while the data-protected stores cannot be read yet: wait and retry, never exit, never change a store.
struct DataProtectionRetryTests {
    private let scratch = ScratchFolder("daemon-protection")

    @Test("only an EPERM read refusal counts as not readable yet")
    func onlyAnEPERMReadRefusalCountsAsNotReadableYet() {
        #expect(DataProtectionRetry.isUnreadableUntilUnlock(permissionRefusal()))
        #expect(DataProtectionRetry.isUnreadableUntilUnlock(NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))))
        #expect(!DataProtectionRetry.isUnreadableUntilUnlock(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))))
        #expect(!DataProtectionRetry.isUnreadableUntilUnlock(NSError(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError)))
        #expect(!DataProtectionRetry.isUnreadableUntilUnlock(ConfigurationStoreError.malformedEnvelope))
        #expect(
            !DataProtectionRetry.isUnreadableUntilUnlock(
                NSError(
                    domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError,
                    userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))])))
        // The stores that read through the file-system port report a refused read as `permissionDenied`.
        #expect(DataProtectionRetry.isUnreadableUntilUnlock(FileSystemError.permissionDenied("/var/oc/history.enc")))
        #expect(!DataProtectionRetry.isUnreadableUntilUnlock(FileSystemError.notFound("/var/oc/history.enc")))
        #expect(!DataProtectionRetry.isUnreadableUntilUnlock(FileSystemError.io("/var/oc/history.enc", code: EIO)))
    }

    /// The daemon's form: the pauses are elapsed time on the host's clock, so a test moves the clock instead of waiting.
    @Test("the pauses between retries are waited out on the clock")
    func pausesBetweenRetriesAreWaitedOutOnTheClock() async throws {
        let clock = ManualClock()
        let calls = CallCounter()
        let opening = Task {
            try await DataProtectionRetry.run(clock: clock, onWait: { _, _ in }) {
                if calls.next() <= 2 { throw permissionRefusal() }
                return "opened"
            }
        }
        await clock.waitForSleepers(1)
        clock.advance(by: 1.9)
        #expect(clock.sleeperCount == 1, "the first pause is two seconds")
        clock.advance(by: 0.1)
        await clock.waitForSleepers(1)
        clock.advance(by: 4)
        let value = try await opening.value
        #expect(value == "opened")
        #expect(calls.count == 3)
    }

    @Test("retries wait longer each time, up to a cap, until the read works")
    func retriesWaitLongerEachTimeUpToACapUntilTheReadWorks() async throws {
        let calls = CallCounter()
        let waits = ValueRecorder<TimeInterval>()
        let value: String = try await DataProtectionRetry.run(
            sleep: { waits.add($0) }, onWait: { _, _ in },
            {
                if calls.next() <= 7 { throw permissionRefusal() }
                return "opened"
            })
        #expect(value == "opened")
        #expect(waits.all == [2, 4, 8, 16, 30, 30, 30])
    }

    @Test("any other error ends startup at once")
    func anyOtherErrorEndsStartupAtOnce() async {
        let calls = CallCounter()
        await #expect(throws: ConfigurationStoreError.malformedEnvelope, "expected an error") {
            let _: Int = try await DataProtectionRetry.run(
                sleep: { _ in Issue.record("must not wait") }, onWait: { _, _ in },
                {
                    calls.next()
                    throw ConfigurationStoreError.malformedEnvelope
                })
        }
        #expect(calls.count == 1)
    }

    /// The real startup path: the key provider (and so the first store read) is refused twice, then the host comes up with the saved rules.
    @Test("the host comes up with its saved rules once the stores become readable")
    func hostComesUpWithItsSavedRulesOnceTheStoresBecomeReadable() async throws {
        let folder = try scratch.privateDirectory()
        let settings = DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.provider", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.agent", providerMachService: "local.openconnection.provider",
            agentMachService: "local.openconnection.agent", configurationPath: folder.appendingPathComponent("configuration.enc").path,
            historyPath: folder.appendingPathComponent("history.enc").path, keychainAccount: "master-v1", keyIdentifier: "configuration-v1")
        let setup = LockedThenReadableKeys(failures: 0, calls: CallCounter())
        let rule = Rule(id: "r1", action: .deny, destination: Destination(.domain, "ads.example.com"))
        _ = try await EncryptedConfigurationStore(url: URL(fileURLWithPath: settings.configurationPath), keys: setup)
            .save(Configuration(policy: Policy(rules: [rule])), keyIdentifier: settings.keyIdentifier, expectedRevision: nil)
        let before = try Data(contentsOf: URL(fileURLWithPath: settings.configurationPath))
        let calls = CallCounter()
        let keys = LockedThenReadableKeys(failures: 2, calls: calls)
        let waits = ValueRecorder<TimeInterval>()
        let environment = HostEnvironment.quiet()
        let runtime = try await DataProtectionRetry.run(sleep: { waits.add($0) }, onWait: { _, _ in }) {
            try await DaemonRuntime.prepare(settings: settings, keys: keys, environment: environment)
        }
        #expect(waits.all == [2, 4])
        let snapshot = await runtime.configuration.snapshot()
        #expect(snapshot.configuration.policy.rules.map { $0.id } == ["r1"])
        #expect(try Data(contentsOf: URL(fileURLWithPath: settings.configurationPath)) == before, "waiting never rewrites the store")
    }
}
