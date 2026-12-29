import Foundation
import Testing

@testable import DNSSettingsConversion

/// Opening the app at login: asked for with the first installation, kept as the person chose it afterwards, and gone after an uninstall.
extension DeploymentControllerTests {
    /// Runs the whole uninstall with every extension answering.
    private func uninstall() async {
        let run = UninstallRun(controller)
        await until("both removals were requested") { service.requests(.deactivation, endpointSecurityID).count == 1 }
        for identifier in [filterID, endpointSecurityID] {
            for request in service.requests(.deactivation, identifier) { service.finish(request, .completed) }
        }
        await until("uninstall finished") { run.isFinished }
    }

    @Test("the first installation of the service lets macOS open the app at login")
    func theFirstInstallationOpensTheAppAtLogin() throws {
        daemon.registering = .awaitingApproval
        try controller.registerPolicyDaemon()
        #expect(loginItem.calls == ["register"])
        #expect(controller.loginItemStep == .completed)
    }

    @Test("repairing an installed service leaves the login item as the person chose it")
    func repairingAnInstalledServiceLeavesTheLoginItem() throws {
        daemon.reportedStep = .completed
        try controller.registerPolicyDaemon()
        #expect(loginItem.calls.isEmpty)
    }

    @Test("a refused login item does not fail the installation of the service")
    func aRefusedLoginItemDoesNotFailTheInstallation() throws {
        daemon.registering = .completed
        loginItem.failure = FakeFailure(message: "refused")
        try controller.registerPolicyDaemon()
        #expect(controller.daemonStep == .completed)
    }

    @Test("switching it on and off reaches macOS, and off without a registration asks nothing")
    func switchingItOnAndOffReachesMacOS() async throws {
        try await controller.setOpensAtLogin(false)
        #expect(loginItem.calls.isEmpty)
        try await controller.setOpensAtLogin(true)
        try await controller.setOpensAtLogin(false)
        #expect(loginItem.calls == ["register", "unregister"])
        #expect(controller.loginItemStep == nil)
    }

    @Test("a missing approval is not an error, a refusal is", arguments: [true, false])
    func aMissingApprovalIsNotAnError(awaitingApproval: Bool) async throws {
        loginItem.failure = FakeFailure(message: "Operation not permitted")
        loginItem.registers = awaitingApproval ? .awaitingApproval : nil
        if awaitingApproval {
            try await controller.setOpensAtLogin(true)
            #expect(controller.loginItemStep == .awaitingApproval)
        } else {
            await #expect(throws: FakeFailure(message: "Operation not permitted")) { try await controller.setOpensAtLogin(true) }
        }
    }

    @Test("an unsigned build registers no login item")
    func anUnsignedBuildRegistersNoLoginItem() async {
        signing.team = nil
        await #expect(throws: (any Error).self) { try await controller.setOpensAtLogin(true) }
        #expect(loginItem.calls.isEmpty)
    }

    @Test("uninstall removes the login item, and says so when macOS refuses", arguments: [false, true])
    func uninstallRemovesTheLoginItem(refused: Bool) async {
        loginItem.step = .completed
        if refused { loginItem.failure = FakeFailure(message: "refused") }
        await uninstall()
        #expect(loginItem.calls == ["unregister"])
        #expect(controller.uninstallStatus.contains("still opens at login") == refused)
    }
}
