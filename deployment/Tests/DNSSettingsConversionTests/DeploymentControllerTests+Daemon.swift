import Foundation
import OpenConnectionKit
import PolicyWire
import Testing

@testable import DNSSettingsConversion

/// Registering the policy daemon, and learning what is already installed after a relaunch.
extension DeploymentControllerTests {
    /// What the controller shows for one status of the daemon's registration after `register()`.
    struct Registration: Sendable, CustomTestStringConvertible {
        let title: String
        let reported: DeploymentStep?
        let step: DeploymentStep
        let status: String

        var testDescription: String { title }
    }

    /// A daemon step before a refresh, how it came about, and what the system reports at the refresh.
    struct DaemonRefresh: Sendable, CustomTestStringConvertible {
        let title: String
        let initial: DeploymentStep
        let reported: DeploymentStep?
        let expected: DeploymentStep

        var testDescription: String { title }
    }

    /// The installed versions of the extension that a lookup reports (`nil`: the lookup failed), and the step the refresh derives.
    struct InstalledVersions: Sendable, CustomTestStringConvertible {
        /// One installed version.
        struct Version: Sendable {
            enum Kind: Sendable { case enabled, awaitingApproval, removing, disabledRemoving }
            let kind: Kind

            init(_ kind: Kind) { self.kind = kind }

            var state: ExtensionState {
                switch kind {
                case .enabled: ExtensionState(isEnabled: true, isUninstalling: false, isAwaitingUserApproval: false)
                case .awaitingApproval: ExtensionState(isEnabled: false, isUninstalling: false, isAwaitingUserApproval: true)
                case .removing: ExtensionState(isEnabled: true, isUninstalling: true, isAwaitingUserApproval: false)
                case .disabledRemoving: ExtensionState(isEnabled: false, isUninstalling: true, isAwaitingUserApproval: false)
                }
            }
        }

        let title: String
        let states: [Version]?
        let expected: DeploymentStep

        var testDescription: String { title }
    }

    /// One saved configuration as the refresh finds it: whether it exists, is switched on, or fails to load.
    struct SavedConfiguration: Sendable, CustomTestStringConvertible {
        let title: String
        let configured: Bool
        let enabled: Bool
        let loadFails: Bool
        let expected: DeploymentStep

        var testDescription: String { title }
    }

    @Test("registering the daemon reads the status again after the registration")
    func registeringTheDaemonRegistersBeforeItReadsTheStatus() throws {
        daemon.reportedStep = .completed
        try controller.registerPolicyDaemon()
        #expect(log.entries == ["daemon.step", "daemon.register", "daemon.step"])
    }

    @Test(
        "registering the daemon sets the step from the registration status, not from the call",
        arguments: [
            Registration(title: "enabled", reported: .completed, step: .completed, status: "Daemon registered and enabled."),
            Registration(
                title: "approval pending", reported: .awaitingApproval, step: .awaitingApproval,
                status: "Approve the daemon in System Settings (Login Items) to continue."),
            Registration(
                title: "not registered", reported: nil, step: .failed("macOS did not start the background service."),
                status: "Daemon registration was requested but macOS reports it as not registered.")
        ])
    func registeringTheDaemonSetsTheStepFromTheStatus(row: Registration) throws {
        daemon.reportedStep = row.reported
        try controller.registerPolicyDaemon()
        #expect(controller.daemonStep == row.step)
        #expect(controller.status == row.status)
    }

    @Test("a registration the system refuses throws and leaves the step alone", arguments: [DeploymentStep?.none, .some(.completed)])
    func refusedRegistrationThrowsAndLeavesTheStepAlone(reported: DeploymentStep?) {
        daemon.registerFailure = FakeFailure(message: "not allowed")
        daemon.reportedStep = reported
        #expect(throws: FakeFailure(message: "not allowed")) { try controller.registerPolicyDaemon() }
        #expect(log.entries == ["daemon.step", "daemon.register", "daemon.step"])
        #expect(controller.daemonStep == .idle)
        #expect(controller.status == "Deployment has not been requested.")
    }

    @Test("a registration refused only because the approval is pending waits for the approval and is no failure")
    func registrationRefusedForPendingApprovalWaits() async throws {
        daemon.registerFailure = FakeFailure(message: "Operation not permitted")
        daemon.reportedStep = .awaitingApproval
        try controller.registerPolicyDaemon()
        #expect(controller.daemonStep == .awaitingApproval)
        #expect(controller.status == "Approve the daemon in System Settings (Login Items) to continue.")
        daemon.reportedStep = .completed
        await controller.refreshInstalledState()
        #expect(controller.daemonStep == .completed)
    }

    @Test("a daemon that has gone is taken out of macOS's list and put in again, and the login item stays as it was")
    func restartingTheDaemonRegistersItAfresh() async throws {
        daemon.reportedStep = .completed
        try await controller.restartPolicyDaemon()
        #expect(log.entries == ["daemon.unregister", "daemon.register", "daemon.step"])
        #expect(controller.daemonStep == .completed)
        #expect(loginItem.step == nil)
    }

    @Test("a restart asks again while macOS still refuses, and says why when it never takes the daemon")
    func restartAsksAgainWhileMacOSRefuses() async throws {
        daemon.registerFailure = FakeFailure(message: "not yet")
        daemon.registerFailures = 2
        daemon.reportedStep = .completed
        let restart = Task { try await controller.restartPolicyDaemon() }
        for _ in 0..<2 {
            await clock.waitForSleepers()
            clock.advance(by: 1)
        }
        try await restart.value
        #expect(log.count(of: "daemon.register") == 3)

        daemon.registerFailures = .max
        let refused = Task { try await controller.restartPolicyDaemon() }
        for _ in 0..<4 {
            await clock.waitForSleepers()
            clock.advance(by: 1)
        }
        await #expect(throws: FakeFailure(message: "not yet")) { try await refused.value }
        #expect(controller.daemonStep == .failed(errorText(FakeFailure(message: "not yet"))))
    }

    /// Found in the test VM: after an update launchd still waited 10 s between two starts, as the job of the first installation said.
    @Test("a job that an earlier version of the app described is registered again, once")
    func aJobOfAnEarlierVersionIsRegisteredAgain() async {
        daemon.reportedStep = .completed
        daemon.isOutdated = true
        await controller.refreshInstalledState()
        await controller.renewOutdatedDaemon()
        await controller.renewOutdatedDaemon()
        #expect(log.count(of: "daemon.unregister") == 1)
        #expect(log.count(of: "daemon.register") == 1)
        #expect(controller.daemonStep == .completed)
    }

    @Test(
        "a current job is left alone, and so is one that is not installed or not approved",
        arguments: [(.completed, false), (nil, true), (.awaitingApproval, true)] as [(DeploymentStep?, Bool)])
    func aJobIsNotRegisteredAgainWithoutNeed(reported: DeploymentStep?, isOutdated: Bool) async {
        daemon.reportedStep = reported
        daemon.isOutdated = isOutdated
        await controller.refreshInstalledState()
        await controller.renewOutdatedDaemon()
        #expect(!log.contains("daemon.unregister") && !log.contains("daemon.register"))
    }

    /// Seen on a Mac: macOS refuses the first register() until the person allows the service, and 16 s after they did the app took it out again.
    @Test("a job registered by this app while the approval was pending is not registered again")
    func aJobRegisteredWhileWaitingIsNotRenewed() async throws {
        daemon.isOutdated = true  // Nothing is remembered yet.
        daemon.registering = .awaitingApproval
        daemon.registerFailure = FakeFailure(message: "Operation not permitted")
        try controller.registerPolicyDaemon()
        daemon.reportedStep = .completed
        await controller.refreshInstalledState()
        await controller.renewOutdatedDaemon()
        #expect(!log.contains("daemon.unregister"))
    }

    @Test("registering a job that macOS already lists does not count as bringing it up to date")
    func aListedJobStaysOutdated() throws {
        daemon.reportedStep = .completed
        daemon.isOutdated = true
        try controller.registerPolicyDaemon()
        #expect(daemon.isOutdated)
    }

    /// Without this the Mac would stay without the service: nothing else puts in a job that macOS does not list.
    @Test("an app that ended while it renewed the job puts it in again at its next start")
    func anInterruptedRenewalIsFinished() async throws {
        daemon.isBeingRenewed = true
        daemon.registering = .completed
        await controller.refreshInstalledState()
        await controller.renewOutdatedDaemon()
        #expect(log.count(of: "daemon.register") == 1)
        #expect(controller.daemonStep == .completed && !daemon.isBeingRenewed)
    }

    @Test("a renewal is noted before the job is taken out, and stays noted while macOS does not list it")
    func aRenewalIsNoted() async throws {
        daemon.reportedStep = nil
        let restart = Task { try await controller.restartPolicyDaemon() }
        for _ in 0..<4 {
            await clock.waitForSleepers()
            clock.advance(by: 1)
        }
        try await restart.value
        #expect(daemon.isBeingRenewed)
        daemon.unregisterFailure = FakeFailure(message: "not listed")
        let run = UninstallRun(controller)
        let requests = try await deactivations()
        service.finish(requests.filter)
        service.finish(requests.endpointSecurity)
        await settle()
        #expect(run.isFinished)
        #expect(!daemon.isBeingRenewed, "someone who uninstalls does not get it back")
    }

    @Test("a filter that does not answer is switched off and on, which has macOS start it again")
    func restartingTheFilterSwitchesItOffAndOn() async {
        filter.isConfigured = true
        filter.isEnabled = true
        await controller.restartFilter()
        #expect(log.entries == ["filter.load", "filter.saveDisabled", "filter.load", "filter.save"])
        #expect(controller.filterConfigurationStep == .completed)
        #expect(filter.isEnabled)
    }

    @Test(
        "the daemon step follows what macOS reports, except after a failure",
        arguments: [
            DaemonRefresh(title: "idle, now enabled", initial: .idle, reported: .completed, expected: .completed),
            DaemonRefresh(title: "idle, now waiting for approval", initial: .idle, reported: .awaitingApproval, expected: .awaitingApproval),
            DaemonRefresh(title: "idle, not registered", initial: .idle, reported: nil, expected: .idle),
            DaemonRefresh(title: "waiting, approved since", initial: .awaitingApproval, reported: .completed, expected: .completed),
            DaemonRefresh(title: "waiting, still not registered", initial: .awaitingApproval, reported: nil, expected: .awaitingApproval),
            DaemonRefresh(title: "completed, still on", initial: .completed, reported: .completed, expected: .completed),
            DaemonRefresh(title: "completed, taken out since", initial: .completed, reported: nil, expected: .idle),
            DaemonRefresh(title: "completed, turned off in System Settings", initial: .completed, reported: .awaitingApproval, expected: .awaitingApproval),
            DaemonRefresh(
                title: "failed stays", initial: .failed("macOS did not start the background service."), reported: .completed,
                expected: .failed("macOS did not start the background service."))
        ])
    func daemonStepFollowsWhatMacOSReports(row: DaemonRefresh) async throws {
        switch row.initial {
        case .awaitingApproval, .completed:
            daemon.reportedStep = row.initial
            try controller.registerPolicyDaemon()
        case .failed:
            daemon.reportedStep = nil
            try controller.registerPolicyDaemon()
        case .idle, .requested: break
        }
        daemon.reportedStep = row.reported
        await controller.refreshInstalledState()
        #expect(controller.daemonStep == row.expected)
    }

    @Test(
        "after a relaunch the extension's step comes from the installed versions, the enabled one winning",
        arguments: [
            InstalledVersions(title: "the lookup failed", states: nil, expected: .idle),
            InstalledVersions(title: "nothing is installed", states: [], expected: .idle),
            InstalledVersions(title: "enabled", states: [.init(.enabled)], expected: .completed),
            InstalledVersions(title: "waiting for approval", states: [.init(.awaitingApproval)], expected: .awaitingApproval),
            InstalledVersions(title: "enabled but being removed", states: [.init(.removing)], expected: .idle),
            InstalledVersions(title: "an old version being removed, the new one enabled", states: [.init(.removing), .init(.enabled)], expected: .completed),
            InstalledVersions(
                title: "a version waiting for approval, another enabled", states: [.init(.awaitingApproval), .init(.enabled)], expected: .completed),
            InstalledVersions(
                title: "none enabled: the first one listed decides", states: [.init(.disabledRemoving), .init(.awaitingApproval)], expected: .idle)
        ])
    func extensionStepComesFromTheInstalledVersions(row: InstalledVersions) async {
        if let states = row.states { service.installed[ServiceNames.filterBundleIdentifier] = states.map(\.state) }
        await controller.refreshInstalledState()
        #expect(controller.extensionStep == row.expected)
        #expect(service.lookups == [ServiceNames.filterBundleIdentifier], "only the filter's extension is looked up")
    }

    @Test(
        "after a relaunch a saved configuration counts only when it loads, exists and is switched on",
        arguments: [
            SavedConfiguration(title: "saved and on", configured: true, enabled: true, loadFails: false, expected: .completed),
            SavedConfiguration(title: "saved and off", configured: true, enabled: false, loadFails: false, expected: .idle),
            SavedConfiguration(title: "not saved", configured: false, enabled: true, loadFails: false, expected: .idle),
            SavedConfiguration(title: "saved and on, but unreadable", configured: true, enabled: true, loadFails: true, expected: .idle)
        ])
    func savedConfigurationCountsOnlyWhenItLoadsExistsAndIsOn(row: SavedConfiguration) async {
        for store in [filter, dnsProxy] as [FakeConfigurationStore] {
            store.isConfigured = row.configured
            store.isEnabled = row.enabled
            store.loadFailure = row.loadFails ? FakeFailure(message: "unreadable") : nil
        }
        await controller.refreshInstalledState()
        #expect(controller.filterConfigurationStep == row.expected, "filter")
        #expect(controller.dnsProxyConfigurationStep == row.expected, "DNS proxy")
    }

    @Test("a refresh leaves a step with a request in flight alone, and reads a finished configuration again")
    func refreshLeavesStepsWithARequestInFlightAlone() async throws {
        controller.dnsProxySettings = proxySettings()
        try controller.activateFilter()
        await controller.refreshInstalledState()
        #expect(controller.extensionStep == .requested)
        #expect(service.lookups.isEmpty)

        service.finish(try filterActivation())
        await settle()
        let loads = (log.count(of: "filter.load"), log.count(of: "dnsProxy.load"))
        await controller.refreshInstalledState()
        #expect(controller.extensionStep == .completed)
        #expect(service.lookups.isEmpty)
        #expect(
            (loads.0 + 1, loads.1 + 1) == (log.count(of: "filter.load"), log.count(of: "dnsProxy.load")), "they can be turned off in System Settings")
        #expect(controller.filterConfigurationStep == .completed)
        #expect(controller.dnsProxyConfigurationStep == .completed)
    }
}
