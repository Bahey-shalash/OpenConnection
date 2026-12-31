import Foundation
import PolicyWire
import Testing

@testable import DNSSettingsConversion

/// Uninstall when a saved configuration or the registration cannot be taken away: what is said, and that the rest still happens.
extension DeploymentControllerTests {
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
}
