import ServiceManagement
import Testing

@testable import DNSSettingsConversion

/// The daemon step the deployment shows (`DeploymentStep` in `Sources/DeploymentSupport.swift`, BUG-DEP-05).
struct DeploymentStepTests {
    /// Pins BUG-DEP-05: the step comes from what macOS reports. Approval pending is not completed; not registered gives no step.
    @Test(
        "the daemon step follows the registration status",
        arguments: [
            (SMAppService.Status.enabled, DeploymentStep?.some(.completed)), (.requiresApproval, .some(.awaitingApproval)),
            (.notRegistered, nil), (.notFound, nil)
        ])
    func daemonStepFollowsTheRegistrationStatus(status: SMAppService.Status, expected: DeploymentStep?) {
        #expect(DeploymentStep.registration(status) == expected)
    }
}
