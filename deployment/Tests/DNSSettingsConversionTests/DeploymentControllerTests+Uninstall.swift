import Foundation
import PolicyWire
import Testing

@testable import DNSSettingsConversion

/// An `uninstallAll()` that is running on the main actor while a test answers for the system.
@MainActor final class UninstallRun {
    private(set) var isFinished = false

    init(_ controller: DeploymentController, beforeServiceLeaves: (@MainActor () async -> String?)? = nil) {
        Task { [self] in
            await controller.uninstallAll(beforeServiceLeaves: beforeServiceLeaves)
            isFinished = true
        }
    }
}

/// Uninstall: the configurations first, then the extensions, and the daemon last, once every extension has answered (K26, BUG-DEP-04).
extension DeploymentControllerTests {
    /// How the system ends one deactivation request.
    enum DeactivationAnswer: Sendable, CustomTestStringConvertible {
        case completed, needsRestart, failed

        var testDescription: String {
            switch self {
            case .completed: "completes"
            case .needsRestart: "completes after a restart"
            case .failed: "fails"
            }
        }

        /// What uninstall shows for this answer about `identifier`.
        func status(for identifier: String) -> String {
            let part = identifier == ServiceNames.filterBundleIdentifier ? "Network filter" : "Packet filter monitoring"
            return switch self {
            case .completed: "\(part) was removed."
            case .needsRestart: "\(part) is removed when you restart this Mac."
            case .failed: "\(part) could not be removed. refused"
            }
        }
    }

    /// The system holds both configurations and the filter is switched on, as after a normal activation.
    func holdConfigurations() {
        filter.isConfigured = true
        filter.isEnabled = true
        dnsProxy.isConfigured = true
        dnsProxy.isEnabled = true
    }

    func answer(_ request: SystemExtensionRequest, _ answer: DeactivationAnswer) {
        switch answer {
        case .completed: service.finish(request)
        case .needsRestart: service.finish(request, .needsRestart)
        case .failed: service.fail(request, "refused")
        }
    }

    /// Waits until the `generation`th uninstall (0 for the first) has submitted both deactivations and is waiting for the extensions, and
    /// returns its two requests.
    func deactivations(
        _ generation: Int = 0, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> (filter: SystemExtensionRequest, endpointSecurity: SystemExtensionRequest) {
        await until("both deactivations of uninstall \(generation + 1) are submitted", sourceLocation: sourceLocation) {
            service.submitted.filter { $0.kind == .deactivation }.count == 2 * (generation + 1)
        }
        await until("uninstall \(generation + 1) waits for the extensions", sourceLocation: sourceLocation) { clock.sleeperCount == 1 }
        return (
            try #require(service.requests(.deactivation, filterID)[safe: generation], sourceLocation: sourceLocation),
            try #require(service.requests(.deactivation, endpointSecurityID)[safe: generation], sourceLocation: sourceLocation)
        )
    }

    @Test("uninstall removes both configurations, then submits both deactivations, and unregisters the daemon last")
    func uninstallRunsInTheOrderThatNeverLeavesConnectionsBlocked() async throws {
        holdConfigurations()
        let run = UninstallRun(controller)
        let requests = try await deactivations()
        #expect(
            log.entries == [
                "filter.load", "filter.remove", "dnsProxy.load", "dnsProxy.remove", "lookup filter", "submit deactivation filter",
                "lookup endpointSecurity", "submit deactivation endpointSecurity"
            ])
        #expect(controller.uninstallStatus == "Waiting for macOS to remove the parts. Allow it if macOS asks…")
        service.finish(requests.filter)
        service.finish(requests.endpointSecurity)
        await settle()
        #expect(run.isFinished)
        #expect(log.entries.suffix(1) == ["daemon.unregister"], "the daemon goes last: \(log.entries)")
        #expect(log.count(of: "daemon.unregister") == 1)
        #expect(
            controller.uninstallStatus
                == "OpenConnection's parts are removed. If macOS asks for a restart, that finishes it. You can now move the app to the Trash.")
    }

    @Test("the deactivation requests are submitted for the filter and Endpoint Security extensions, and no other")
    func deactivationsAreSubmittedForOurTwoExtensions() async throws {
        let run = UninstallRun(controller)
        let requests = try await deactivations()
        #expect(requests.filter.identifier == ServiceNames.filterBundleIdentifier)
        #expect(requests.endpointSecurity.identifier == ServiceNames.endpointSecurityBundleIdentifier)
        #expect(service.submitted.allSatisfy { $0.kind == .deactivation })
        #expect(service.submitted.count == 2)
        service.finish(requests.filter)
        service.finish(requests.endpointSecurity)
        await settle()
        #expect(run.isFinished)
    }

    @Test(
        "the daemon is unregistered only after both extensions have answered and both are gone",
        arguments: [DeactivationAnswer.completed, .needsRestart], [DeactivationAnswer.completed, .needsRestart])
    func daemonIsUnregisteredOnlyAfterEveryDeactivationHasEnded(first: DeactivationAnswer, second: DeactivationAnswer) async throws {
        let run = UninstallRun(controller)
        let requests = try await deactivations()
        answer(requests.filter, first)
        await settle()
        #expect(!run.isFinished, "one extension has not answered")
        #expect(!log.contains("daemon.unregister"))
        answer(requests.endpointSecurity, second)
        await settle()
        #expect(run.isFinished)
        #expect(log.entries.suffix(1) == ["daemon.unregister"])
    }

    @Test("a deactivation that is answered while it is being submitted still ends the wait")
    func deactivationAnsweredWhileBeingSubmittedStillEndsTheWait() async {
        service.answerOnSubmit = .completed
        let run = UninstallRun(controller)
        await settle()
        #expect(run.isFinished, "both requests were recorded before they were submitted, so both answers were counted")
        #expect(log.entries.suffix(1) == ["daemon.unregister"])
    }

    @Test("the extensions may answer in either order")
    func extensionsMayAnswerInEitherOrder() async throws {
        let run = UninstallRun(controller)
        let requests = try await deactivations()
        service.finish(requests.endpointSecurity)
        await settle()
        #expect(!run.isFinished)
        service.finish(requests.filter)
        await settle()
        #expect(run.isFinished)
    }

    @Test("uninstall waits no fixed interval: the daemon is unregistered as soon as the last extension has answered")
    func uninstallWaitsNoFixedIntervalAfterTheLastAnswer() async throws {
        let run = UninstallRun(controller)
        let requests = try await deactivations()
        #expect(clock.sleeperCount == 1, "the one timer is the bounded wait for the answers")
        service.finish(requests.filter)
        service.finish(requests.endpointSecurity)
        await settle()
        #expect(run.isFinished, "no time passed on the clock and uninstall is over")
        #expect(clock.uptime() == 0)
        #expect(clock.sleeperCount == 0, "the bounded wait ended with the answers")
    }

    @Test("when the extensions do not answer in time the daemon stays registered and uninstall says so")
    func extensionsThatDoNotAnswerInTimeLeaveTheDaemonRegistered() async throws {
        daemon.reportedStep = .completed
        try controller.registerPolicyDaemon()
        let run = UninstallRun(controller)
        _ = try await deactivations()
        clock.advance(by: DeploymentController.deactivationWaitLimit - 1)
        await settle()
        #expect(!run.isFinished, "the limit has not passed yet")
        clock.advance(by: 1)
        await settle()
        #expect(run.isFinished)
        #expect(!log.contains("daemon.unregister"))
        #expect(controller.daemonStep == .completed, "the daemon is still registered")
        let reason = "The background service stays until macOS has removed the other parts. Allow that, then uninstall again."
        #expect(controller.uninstallStatus == "Not everything was removed. \(reason)")
    }

    @Test("a late answer is still taken, and a second uninstall waits only for its own requests")
    func lateAnswersAreTakenAndTheSecondUninstallWaitsOnlyForItsOwnRequests() async throws {
        let first = UninstallRun(controller)
        let old = try await deactivations()
        clock.advance(by: DeploymentController.deactivationWaitLimit)
        await settle()
        #expect(first.isFinished)
        service.finish(old.filter)
        service.finish(old.endpointSecurity)
        #expect(controller.uninstallStatus == "Packet filter monitoring was removed.")

        let second = UninstallRun(controller)
        let new = try await deactivations(1)
        service.finish(new.filter)
        await settle()
        #expect(!second.isFinished, "the endpoint security extension has not answered the second request")
        service.finish(new.endpointSecurity)
        await settle()
        #expect(second.isFinished)
        #expect(log.count(of: "daemon.unregister") == 1)
    }

    @Test("a request still unanswered when the wait ran out keeps the next uninstall waiting")
    func unansweredRequestKeepsTheNextUninstallWaiting() async throws {
        let first = UninstallRun(controller)
        let old = try await deactivations()
        clock.advance(by: DeploymentController.deactivationWaitLimit)
        await settle()
        #expect(first.isFinished)

        let second = UninstallRun(controller)
        let new = try await deactivations(1)
        service.finish(new.filter)
        service.finish(new.endpointSecurity)
        await settle()
        #expect(!second.isFinished, "the first uninstall's requests are still pending")
        service.finish(old.filter)
        service.finish(old.endpointSecurity)
        await settle()
        #expect(second.isFinished)
    }

    @Test("each answer is shown as it comes", arguments: [DeactivationAnswer.completed, .needsRestart, .failed])
    func eachDeactivationAnswerIsShownAsItComes(answer: DeactivationAnswer) async throws {
        let run = UninstallRun(controller)
        let requests = try await deactivations()
        self.answer(requests.filter, answer)
        #expect(controller.uninstallStatus == answer.status(for: filterID))
        self.answer(requests.endpointSecurity, answer)
        #expect(controller.uninstallStatus == answer.status(for: endpointSecurityID))
        await settle()
        #expect(run.isFinished)
    }

    @Test(
        "a removed extension's step goes back to idle, and one that could not be removed keeps its step",
        arguments: [DeactivationAnswer.completed, .needsRestart, .failed])
    func removedExtensionStepGoesBackToIdle(answer: DeactivationAnswer) async throws {
        controller.dnsProxySettings = proxySettings()
        try await activateFilterAndAnswer()
        try controller.activateEndpointSecurity()
        let run = UninstallRun(controller)
        let requests = try await deactivations()
        #expect(controller.filterConfigurationStep == .idle, "the configurations were removed before the requests")
        #expect(controller.dnsProxyConfigurationStep == .idle)
        self.answer(requests.filter, answer)
        self.answer(requests.endpointSecurity, answer)
        await settle()
        #expect(run.isFinished)
        let removed = answer != .failed
        #expect(controller.extensionStep == (removed ? .idle : .completed))
        #expect(controller.endpointSecurityStep == (removed ? .idle : .requested))
    }

    @Test("after a clean uninstall the daemon step is idle")
    func afterACleanUninstallTheDaemonStepIsIdle() async throws {
        daemon.reportedStep = .completed
        try controller.registerPolicyDaemon()
        #expect(controller.daemonStep == .completed)
        let run = UninstallRun(controller)
        let requests = try await deactivations()
        service.finish(requests.filter)
        service.finish(requests.endpointSecurity)
        await settle()
        #expect(run.isFinished)
        #expect(controller.daemonStep == .idle)
    }
}

extension Array {
    /// The element at `index`, or nil when there is none.
    fileprivate subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
