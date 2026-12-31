import Testing

@testable import OpenConnectionKit

extension ActivationModelTests {
    @MainActor private final class Switching: SystemExtensionActivating {
        var states: [ActivationComponent: ActivationState] = [:]
        var onStateChange: (@MainActor () -> Void)?
        func openApprovalSettings() {}
        func state(of c: ActivationComponent) -> ActivationState { states[c] ?? .notInstalled }
        func refreshState() async {}
        func activate(_ c: ActivationComponent) async -> ActivationState {
            states[c] = .active
            return .active
        }
        func deactivate(_ c: ActivationComponent) async -> ActivationState { .turnedOff }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String { "" }
    }

    @Test("turning a part on happens at once, and only turning it off is asked about")
    func onlyTurningOffAsks() async {
        let model = ActivationModel(activator: Switching())
        #expect(!model.pressNeedsConfirmation(.dnsProxy))
        await until("the part is on") { model.state(.dnsProxy) == .active }
        #expect(model.pressNeedsConfirmation(.dnsProxy))
    }
}
