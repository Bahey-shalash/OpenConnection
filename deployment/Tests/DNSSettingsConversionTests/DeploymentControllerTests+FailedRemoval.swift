import Foundation
import PolicyWire
import Testing

@testable import DNSSettingsConversion

/// Uninstall when an extension's removal fails: the daemon stays while the extension may still run, and the status says so.
extension DeploymentControllerTests {
    /// What a lookup says about an extension after its removal failed.
    enum LookupAfterFailure: Sendable, CustomTestStringConvertible {
        case stillEnabled, stillAwaitingApproval, lookupFails

        var testDescription: String {
            switch self {
            case .stillEnabled: "the extension is still enabled"
            case .stillAwaitingApproval: "the extension still waits for approval"
            case .lookupFails: "the lookup fails"
            }
        }
        var states: [ExtensionState]? {
            switch self {
            case .stillEnabled: [ExtensionState(isEnabled: true, isUninstalling: false, isAwaitingUserApproval: false)]
            case .stillAwaitingApproval: [ExtensionState(isEnabled: false, isUninstalling: false, isAwaitingUserApproval: true)]
            case .lookupFails: nil
            }
        }
    }

    @Test(
        "an extension that could not be removed keeps the daemon registered, and uninstall says so",
        arguments: [LookupAfterFailure.stillEnabled, .stillAwaitingApproval, .lookupFails])
    func failedRemovalKeepsTheDaemonRegistered(lookup: LookupAfterFailure) async throws {
        daemon.reportedStep = .completed
        try controller.registerPolicyDaemon()
        service.installed[filterID] = lookup.states
        let run = UninstallRun(controller)
        let requests = try await deactivations()
        answer(requests.filter, .failed)
        service.finish(requests.endpointSecurity)
        await settle()
        #expect(run.isFinished)
        #expect(!log.contains("daemon.unregister"), "a filter that may still run keeps its service")
        #expect(controller.daemonStep == .completed)
        #expect(
            controller.uninstallStatus
                == "Not everything was removed. Network filter could not be removed. refused "
                + "The background service stays, so that the network filter is never left without it. Uninstall again.")
    }

    @Test(
        "a failed removal of an extension that is not installed counts as removed",
        arguments: [[], [ExtensionState(isEnabled: false, isUninstalling: true, isAwaitingUserApproval: false)]] as [[ExtensionState]])
    func failedRemovalOfAnExtensionThatIsGoneCountsAsRemoved(states: [ExtensionState]) async throws {
        try controller.activateEndpointSecurity()
        let run = UninstallRun(controller)
        let requests = try await deactivations()
        service.installed[endpointSecurityID] = states
        service.finish(requests.filter)
        answer(requests.endpointSecurity, .failed)
        await settle()
        #expect(run.isFinished)
        #expect(log.entries.suffix(1) == ["daemon.unregister"])
        #expect(controller.endpointSecurityStep == .idle)
        #expect(
            controller.uninstallStatus
                == "OpenConnection's parts are removed. If macOS asks for a restart, that finishes it. You can now move the app to the Trash.")
    }

    /// macOS asks for the administrator's password for every request, also for an extension that is not there.
    @Test("an extension that is not installed is not asked about")
    func extensionThatIsNotInstalledIsNotAskedAbout() async {
        service.installed = [filterID: [ExtensionState(isEnabled: false, isUninstalling: true, isAwaitingUserApproval: false)], endpointSecurityID: []]
        let run = UninstallRun(controller)
        await settle()
        #expect(run.isFinished)
        #expect(service.submitted.isEmpty)
        #expect(controller.extensionStep == .idle)
        #expect(log.entries.suffix(1) == ["daemon.unregister"])
    }

    @Test("running uninstall again after a failed removal finishes the job")
    func runningUninstallAgainFinishesTheJob() async throws {
        service.installed[filterID] = LookupAfterFailure.stillEnabled.states
        let first = UninstallRun(controller)
        let old = try await deactivations()
        answer(old.filter, .failed)
        service.finish(old.endpointSecurity)
        await settle()
        #expect(first.isFinished)
        #expect(!log.contains("daemon.unregister"))

        let second = UninstallRun(controller)
        let new = try await deactivations(1)
        service.finish(new.filter)
        service.finish(new.endpointSecurity)
        await settle()
        #expect(second.isFinished)
        #expect(log.count(of: "daemon.unregister") == 1)
        #expect(
            controller.uninstallStatus
                == "OpenConnection's parts are removed. If macOS asks for a restart, that finishes it. You can now move the app to the Trash.")
    }
}
