@testable import OpenConnectionKit
import Foundation
import Testing

/// Opening the app at login: the model shows what macOS reports, not what was asked for.
extension ActivationModelTests {
    @MainActor private final class LoginActivator: SystemExtensionActivating {
        var loginStart = LoginStart.off
        /// What macOS reports after the app asked to be opened at login.
        var afterRegistering = LoginStart.on
        var refusal: CocoaError?
        func state(of c: ActivationComponent) -> ActivationState { .notInstalled }
        func activate(_ c: ActivationComponent) async -> ActivationState { .notInstalled }
        func deactivate(_ c: ActivationComponent) async -> ActivationState { .notInstalled }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String { "" }
        func setOpensAtLogin(_ opens: Bool) async throws {
            if let refusal { throw refusal }
            loginStart = opens ? afterRegistering : .off
        }
    }

    @Test("opening at login follows what macOS reports", arguments: [LoginStart.on, .awaitingUserApproval])
    func openingAtLoginFollowsWhatMacOSReports(reported: LoginStart) async {
        let activator = LoginActivator()
        activator.afterRegistering = reported
        let model = ActivationModel(activator: activator)
        #expect(model.loginStart == .off)
        await model.setOpensAtLogin(true)
        #expect(model.loginStart == reported)
        await model.setOpensAtLogin(false)
        #expect(model.loginStart == .off)
        #expect(model.loginStartProblem == nil)
    }

    @Test("a refusal is shown and the switch stays where macOS has it, and the next success clears it")
    func aRefusalIsShownAndTheSwitchStays() async {
        let activator = LoginActivator()
        activator.refusal = CocoaError(.featureUnsupported)
        let model = ActivationModel(activator: activator)
        await model.setOpensAtLogin(true)
        #expect(model.loginStart == .off)
        #expect(model.loginStartProblem != nil)
        activator.refusal = nil
        await model.setOpensAtLogin(true)
        #expect(model.loginStart == .on)
        #expect(model.loginStartProblem == nil)
    }

    @Test("a change made in System Settings shows after a refresh")
    func aChangeMadeInSystemSettingsShowsAfterARefresh() async {
        let activator = LoginActivator()
        activator.loginStart = .on
        let model = ActivationModel(activator: activator)
        activator.loginStart = .awaitingUserApproval
        await model.refreshFromSystem()
        #expect(model.loginStart == .awaitingUserApproval)
    }
}
