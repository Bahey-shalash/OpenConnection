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

    /// The two saved configurations an uninstall can find, and the one that goes wrong.
    enum ConfigurationSide: Sendable, CustomTestStringConvertible {
        case filter, dnsProxy

        var testDescription: String { self == .filter ? "the filter configuration" : "the DNS proxy configuration" }
        /// How uninstall names this configuration in a problem.
        var label: String { self == .filter ? "Network filter" : "DNS proxy" }
    }

    /// What can happen to one saved configuration while uninstall removes it.
    enum RemovalOutcome: Sendable, CustomTestStringConvertible {
        case removed, neverSaved, loadFails, removeFails, removeFailsButIsGone

        var testDescription: String {
            switch self {
            case .removed: "it is removed"
            case .neverSaved: "it was never saved"
            case .loadFails: "it cannot be loaded"
            case .removeFails: "it cannot be removed"
            case .removeFailsButIsGone: "removing it reports an error but it is gone"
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

    @Test(
        "a configuration that cannot be removed is reported and does not stop the rest of the uninstall",
        arguments: [ConfigurationSide.filter, .dnsProxy], [RemovalOutcome.removed, .neverSaved, .loadFails, .removeFails, .removeFailsButIsGone])
    func configurationThatCannotBeRemovedIsReportedAndTheRestGoesOn(side: ConfigurationSide, outcome: RemovalOutcome) async throws {
        holdConfigurations()
        let store: FakeConfigurationStore = side == .filter ? filter : dnsProxy
        switch outcome {
        case .removed: break
        case .neverSaved: store.isConfigured = false
        case .loadFails: store.loadFailure = FakeFailure(message: "no access")
        case .removeFails: store.removeFailure = FakeFailure(message: "denied")
        case .removeFailsButIsGone:
            store.removeFailure = FakeFailure(message: "does not exist")
            store.survivesFailedRemove = false
        }
        let run = UninstallRun(controller)
        let requests = try await deactivations()
        service.finish(requests.filter)
        service.finish(requests.endpointSecurity)
        await settle()
        #expect(run.isFinished)
        let name = store.name
        let calls: (loads: Int, removes: Int)
        let problem: String?
        switch outcome {
        case .removed: (calls, problem) = ((1, 1), nil)
        case .neverSaved: (calls, problem) = ((1, 0), nil)
        case .loadFails: (calls, problem) = ((1, 0), "no access")
        case .removeFails: (calls, problem) = ((2, 1), "denied")
        case .removeFailsButIsGone: (calls, problem) = ((2, 1), nil)
        }
        #expect(log.count(of: "\(name).load") == calls.loads)
        #expect(log.count(of: "\(name).remove") == calls.removes)
        #expect(service.submitted.count == 2, "both extensions are still deactivated")
        #expect(log.entries.suffix(1) == ["daemon.unregister"], "and the daemon is still unregistered")
        let expected =
            problem.map { "Not everything was removed. \(side.label): the settings could not be removed. \($0)" }
            ?? "OpenConnection's parts are removed. If macOS asks for a restart, that finishes it. You can now move the app to the Trash."
        #expect(controller.uninstallStatus == expected)
    }

    /// macOS answers the removal of a service it does not list with an error.
    @Test("a background service macOS does not list is not reported as left behind")
    func aServiceThatIsNotListedIsNotReportedAsLeft() async throws {
        daemon.reportedStep = nil
        daemon.unregisterFailure = FakeFailure(message: "job not found")
        let run = UninstallRun(controller)
        let requests = try await deactivations()
        service.finish(requests.filter)
        service.finish(requests.endpointSecurity)
        await settle()
        #expect(run.isFinished)
        #expect(controller.uninstallStatus == UninstallText.summary(problems: []), "\(controller.uninstallStatus)")
        #expect(controller.daemonStep == .idle)
    }

    @Test("every problem is listed, the filter's, the DNS proxy's and the daemon's, and a daemon that stays is not called gone")
    func everyProblemIsListedAndADaemonThatStaysIsNotCalledGone() async throws {
        daemon.reportedStep = .completed
        try controller.registerPolicyDaemon()
        holdConfigurations()
        filter.loadFailure = FakeFailure(message: "no access")
        dnsProxy.removeFailure = FakeFailure(message: "denied")
        daemon.unregisterFailure = FakeFailure(message: "busy")
        let run = UninstallRun(controller)
        let requests = try await deactivations()
        service.finish(requests.filter)
        service.finish(requests.endpointSecurity)
        await settle()
        #expect(run.isFinished)
        #expect(
            controller.uninstallStatus == """
                Not everything was removed. Network filter: the settings could not be removed. no access \
                DNS proxy: the settings could not be removed. denied Background service could not be removed. busy
                """)
        #expect(controller.daemonStep == .completed)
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
